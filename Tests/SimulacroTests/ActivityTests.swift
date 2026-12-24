import XCTest

@testable import Simulacro

/// The timeline of a session, and the flow written from it.
final class ActivityTests: XCTestCase {
    func testActivityPutsEverythingInOrderUnderItsScreen() throws {
        func decode<T: Decodable>(_ json: String) throws -> T { try JSONDecoder().decode(T.self, from: Data(json.utf8)) }
        let request: NetEntry = try decode(
            #"{"app":"a","method":"GET","url":"https://api.example.com/cart?token=secret","time":105,"status":500,"ms":3000,"#
                + #""requestHeaders":{},"requestBody":"","responseHeaders":{},"responseBody":"","error":""}"#)
        let log: ConsoleEntry = try decode(#"{"app":"a","time":103,"console":{"level":"app","message":"loading cart","page":""}}"#)
        let failure: ConsoleEntry = try decode(#"{"app":"a","time":106,"console":{"level":"error","message":"boom","page":""}}"#)
        let system: ConsoleEntry = try decode(
            #"{"app":"a","time":104,"console":{"level":"info","message":"noise","page":"","origin":"com.apple.UIKit"}}"#)
        let socket: ConsoleEntry = try decode(
            #"{"app":"a","time":107,"console":{"level":"app","message":"↑ hello","page":"","origin":"websocket ws://x"}}"#)
        func event(_ time: Double, _ kind: String, _ title: String) throws -> EventEntry {
            try decode(String(decoding: try XCTUnwrap(Activity.line(app: "a", kind: kind, title: title, at: time)), as: UTF8.self))
        }
        // What the library sends is data; the words are put here. A tap is named by its label, then its identifier, then the point.
        func touch(_ json: String) throws -> Activity.Item {
            let entry: EventEntry = try decode(#"{"app":"a","time":1,"event":\#(json)}"#)
            return try XCTUnwrap(Activity.items(requests: [], console: [], events: [entry], crash: nil).first)
        }
        let labelled = try touch(#"{"kind":"tap","title":"Pay","detail":"","id":"cart.pay","x":10.4,"y":20}"#)
        XCTAssertEqual([labelled.text, labelled.detail, labelled.point], ["“Pay”", "cart.pay", "10, 20"])
        let named = try touch(#"{"kind":"tap","title":"","detail":"","id":"cart.pay","x":10,"y":20}"#)
        XCTAssertEqual([named.text, named.detail, named.point], ["cart.pay", "", "10, 20"])
        let bare = try touch(#"{"kind":"tap","title":"","detail":"","x":10,"y":20}"#)
        XCTAssertEqual([bare.text, bare.detail], ["10, 20", ""])
        XCTAssertEqual([bare, named, labelled].map(Activity.plain), ["Tapped at 10, 20", "Tapped cart.pay", "Tapped “Pay”"])
        XCTAssertEqual(Activity.plain(try touch(#"{"kind":"tap","title":"","detail":"","digit":true}"#)), "Tapped a number key")
        let secret = try touch(#"{"kind":"typing","title":"Password","detail":"","id":"","secure":true}"#)
        XCTAssertEqual([secret.text, Activity.detail(secret), Activity.plain(secret)], ["Password", "secure field", "Typed in Password"])
        XCTAssertEqual(Activity.detail(secret) { "<\($0)>" }, "<secure>")
        XCTAssertEqual(Activity.plain(try touch(#"{"kind":"typing","title":"","detail":""}"#)), "Typed in a text field")

        let events = [
            try event(100, "launch", ""), try event(101, "screen", "Home"), try event(101.5, "tap", "Cart"),
            try event(101.8, "screen", "Cart"), try event(108, "action", "openurl shop://x"),
        ]
        let items = Activity.items(requests: [request], console: [log, failure, system, socket], events: events, crash: nil)
        // The request ended at 105 after 3 s: it started at 102, before the log it caused. Apple's message is left out.
        XCTAssertEqual(items.map(\.what), ["launch", "screen", "tap", "screen", "GET", "app", "error", "app", "action"])
        XCTAssertEqual(items.map(\.kind), ["life", "screen", "touch", "screen", "request", "log", "log", "socket", "action"])
        XCTAssertEqual(items[4].text, "api.example.com/cart")  // never the query
        XCTAssertTrue(items[4].failed)

        let groups = Activity.groups(items)
        XCTAssertEqual(groups.map { $0.screen?.text ?? "-" }, ["-", "Home", "Cart"])
        XCTAssertEqual(groups.map(\.items.count), [1, 1, 5])
        // A filter keeps a screen only as the heading of what matched under it.
        XCTAssertEqual(Activity.groups(items, onlyFailed: true).map { $0.screen?.text ?? "-" }, ["Cart"])
        XCTAssertEqual(Activity.groups(items, kinds: ["touch"]).map { $0.screen?.text ?? "-" }, ["Home"])
        XCTAssertEqual(Activity.groups(items, kinds: ["screen"]).count, 2)
        XCTAssertEqual(Activity.groups(items, search: "OPENURL").first?.items.first?.what, "action")

        // For an agent: no query, and of the logs only the error.
        let text = Activity.text(groups)
        XCTAssertTrue(text.contains("Screen: Cart"))
        XCTAssertTrue(text.contains("GET api.example.com/cart  500 · 3000 ms"))
        XCTAssertTrue(text.contains("boom"))
        XCTAssertTrue(text.contains("Tapped “Cart”"))
        XCTAssertFalse(text.contains("secret"))
        XCTAssertFalse(text.contains("loading cart"))
        XCTAssertFalse(text.contains("hello"))

        // A screen with no title is called by its type; in SwiftUI, by the app's view inside the hosting controller.
        XCTAssertEqual(Activity.screenName("Cart", type: "Shop.CartController"), "Cart")
        XCTAssertEqual(Activity.screenName("", type: "Shop.CartController"), "CartController")
        XCTAssertEqual(Activity.screenName("", type: "UIViewController", tapped: "Ratings", selected: "Menu", system: true), "Ratings")
        XCTAssertEqual(Activity.screenName("", type: "UIViewController", tapped: "arrowLeftIcon", selected: "Menu", system: true), "Menu")
        // The app's own type before anything read off the screen: a heading can be the one of a section.
        XCTAssertEqual(Activity.screenName("", type: "Shop.CartView", heading: "Offers", top: "Hello", selected: "Menu"), "CartView")
        // The SwiftUI view read from the hosting controller comes first among the references: it names the screen
        // when nothing it shows does, and it is what its file is looked up by.
        let erased = try JSONDecoder().decode(
            EventEntry.self,
            from: Data(
                (#"{"app":"a","time":1,"event":{"kind":"screen","title":"","detail":"SwiftUI.NavigationStackHostingController<SwiftUI.AnyView>","#
                    + #""heading":"Offers","refs":[{"name":"Shop.CartView","own":true},"#
                    + #"{"name":"SwiftUI.NavigationStackHostingController<SwiftUI.AnyView>","own":false}]}}"#).utf8))
        // Apple's own modules with an underscore are not the app's: a `Map` pushed as it is has no type of the app.
        XCTAssertEqual(
            CodeRef(
                name: "SwiftUI.ModifiedContent<_MapKit_SwiftUI.Map<__C.UIView>, Shop.Pin>", own: false, image: nil, base: nil, address: nil
            )
            .ownTypes, ["Shop.Pin"])
        let cart = Activity.items(requests: [], console: [], events: [erased], crash: nil)[0]
        XCTAssertEqual([cart.text, cart.detail], ["CartView", "Shop.CartView"])
        XCTAssertEqual(Activity.code(cart).map(\.name), ["Shop.CartView"])
        // A screen is called after the tap that led to it, not after a tap from before another screen or long ago.
        func screenEvent(_ time: Double, _ kind: String, _ more: String) throws -> EventEntry {
            let refs = #""detail":"UIViewController","refs":[{"name":"UIViewController","own":false}]"#
            return try JSONDecoder().decode(
                EventEntry.self, from: Data(#"{"app":"a","time":\#(time),"event":{"kind":"\#(kind)",\#(refs),\#(more)}}"#.utf8))
        }
        let led = Activity.items(
            requests: [], console: [],
            events: [
                try screenEvent(1, "screen", #""title":"","selected":"Home""#), try screenEvent(2, "tap", #""title":"Ratings""#),
                try screenEvent(3, "screen", #""title":"""#), try screenEvent(4, "screen", #""title":"""#),
                try screenEvent(5, "tap", #""title":"Trips""#),
                try screenEvent(20, "screen", #""title":"","selected":"Menu""#),
            ], crash: nil)
        XCTAssertEqual(led.filter { $0.kind == "screen" }.map(\.text), ["Home", "Ratings", "", "Menu"])
        XCTAssertEqual(Activity.screenName("", type: "SwiftUI.UIHostingController<Shop.HomeView>"), "HomeView")
        XCTAssertEqual(
            Activity.screenName("", type: "SwiftUI.NavigationStackHostingController<SwiftUI.AnyView>"), "NavigationStackHostingController")
        XCTAssertEqual(Activity.screenName("", type: "UIAlertController"), "UIAlertController")

        // What the panel did: the command's own words without the device; reading the state is not an action.
        XCTAssertEqual(Activity.action(["openurl", "booted", "shop://x"]), "openurl shop://x")
        XCTAssertEqual(Activity.action(["ui", "booted", "appearance", "dark"]), "ui appearance dark")
        XCTAssertNil(Activity.action(["ui", "booted", "appearance"]))
        XCTAssertNil(Activity.action(["listapps", "booted"]))

        // An event line is one the other readers skip: it is neither a request nor a log line.
        let line = String(decoding: try XCTUnwrap(Activity.line(app: "a", kind: "tap", title: "Cart")), as: UTF8.self)
        XCTAssertTrue(line.hasSuffix("\n"))
        // Added to a session file in one write, after what is there.
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("simulacro-activity-\(UUID().uuidString).jsonl")
        defer { try? FileManager.default.removeItem(at: file) }
        try Data("{\"session\":{}}\n".utf8).write(to: file)
        Activity.append(Data(line.utf8), to: file)
        XCTAssertEqual(try String(contentsOf: file, encoding: .utf8), "{\"session\":{}}\n" + line)
        Activity.append(Data(line.utf8), to: file.appendingPathExtension("missing"))  // no file: nothing is created
        XCTAssertFalse(FileManager.default.fileExists(atPath: file.appendingPathExtension("missing").path))
        XCTAssertTrue(CLI.select(from: line, [:], key: "url").isEmpty)
        XCTAssertTrue(CLI.select(from: line, [:], key: "console").isEmpty)
        XCTAssertNil(try? JSONDecoder().decode(NetEntry.self, from: Data(line.utf8)))
        XCTAssertNil(try? JSONDecoder().decode(ConsoleEntry.self, from: Data(line.utf8)))
    }

    /// The timeline is rebuilt while its tab is shown, each time lines arrive: a full session must not stall the window.
    func testActivityOfAFullSessionIsBuiltQuickly() throws {
        let decoder = JSONDecoder()
        let console = try (0..<20000).map { index in
            try decoder.decode(
                ConsoleEntry.self,
                from: Data(#"{"app":"a","time":\#(Double(index)),"console":{"level":"app","message":"line \#(index)","page":""}}"#.utf8))
        }
        let requests = try (0..<1000).map { index in
            try decoder.decode(
                NetEntry.self,
                from: Data(
                    (#"{"app":"a","method":"GET","url":"https://x.example/\#(index)","time":\#(Double(index * 20)),"status":200,"ms":5,"#
                        + #""requestHeaders":{},"requestBody":"","responseHeaders":{},"responseBody":"","error":""}"#).utf8))
        }
        let start = Date()
        let items = Activity.items(requests: requests, console: console, events: [], crash: nil)
        let groups = Activity.groups(items)
        let seconds = Date().timeIntervalSince(start)
        XCTAssertEqual(items.count, Activity.limit)
        XCTAssertEqual(groups.count, 1)
        print("Activity of 21,000 lines: \(Int(seconds * 1000)) ms")
        XCTAssertLessThan(seconds, 0.5)
    }

    func testMarksAreNumberedAndCutARun() throws {
        func event(_ time: Double, _ kind: String, _ title: String = "") throws -> EventEntry {
            let line = try XCTUnwrap(Activity.line(app: "a", kind: kind, title: title, at: time))
            return try JSONDecoder().decode(EventEntry.self, from: line)
        }
        let events = try [
            event(0, "launch"), event(1, "screen", "Home"), event(2, "tap", "Cart"), event(3, "mark"), event(4, "screen", "Cart"),
            event(5, "tap", "Pay"), event(6, "mark", "after paying"), event(7, "tap", "Done"),
        ]
        let items = Activity.items(requests: [], console: [], events: events, crash: nil)
        let marks = items.filter { $0.kind == "mark" }
        XCTAssertEqual(marks.map(\.number), [1, 2])
        XCTAssertEqual(marks.map(Activity.plain), ["Mark 1", "Mark 2: after paying"])
        // Named afterwards, by a line added to the file; the last name counts, and an empty one takes it away.
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".jsonl")
        defer { try? FileManager.default.removeItem(at: folder) }
        try Data().write(to: folder)
        let old = Date(timeIntervalSince1970: 1_000_000)
        try FileManager.default.setAttributes([.modificationDate: old], ofItemAtPath: folder.path)
        Activity.rename(marks[0], to: "first", app: "a", in: folder, running: false)
        Activity.rename(marks[0], to: " before\npaying ", app: "a", in: folder, running: false)
        Activity.rename(marks[1], to: "", app: "a", in: folder, running: false)
        XCTAssertEqual(try FileManager.default.attributesOfItem(atPath: folder.path)[.modificationDate] as? Date, old)
        let added = try Data(contentsOf: folder).split(separator: UInt8(ascii: "\n")).map {
            try JSONDecoder().decode(EventEntry.self, from: Data($0))
        }
        let renamed = Activity.items(requests: [], console: [], events: events + added, crash: nil)
        XCTAssertEqual(renamed.count, items.count)
        XCTAssertEqual(renamed.filter { $0.kind == "mark" }.map(Activity.plain), ["Mark 1: before paying", "Mark 2"])
        // From a mark to the next one, under the screen that was showing when it was left.
        XCTAssertEqual(Activity.stretch(items, from: marks[0].id).map(Activity.plain), ["Home", "Mark 1", "Cart", "Tapped “Pay”"])
        XCTAssertEqual(Activity.stretch(items, from: marks[1].id).map(Activity.plain), ["Cart", "Mark 2: after paying", "Tapped “Done”"])
        XCTAssertTrue(Activity.stretch(items, from: items[2].id).isEmpty)  // not a mark
        XCTAssertTrue(Activity.text(Activity.groups(Activity.stretch(items, from: marks[0].id))).contains("Mark 1"))
        // The screen it was left on may have been showing for an hour: that is not a pause before the mark.
        let late = try Activity.items(requests: [], console: [], events: [event(1, "screen", "Home"), event(4000, "mark")], crash: nil)
        let part = try Activity.stretch(
            Activity.items(
                requests: [], console: [], events: [event(1, "screen", "Home"), event(4000, "mark"), event(4005, "screen", "Cart")],
                crash: nil),
            from: late[1].id)
        XCTAssertFalse(Activity.text(Activity.groups(Activity.stretch(late, from: late[1].id)), cut: true).contains("nothing happening"))
        XCTAssertTrue(part.isEmpty)  // another run's mark is not in this one
        let cut = try Activity.items(
            requests: [], console: [], events: [event(1, "screen", "Home"), event(4000, "mark"), event(4005, "screen", "Cart")], crash: nil)
        let told = Activity.text(Activity.groups(Activity.stretch(cut, from: cut[1].id)), cut: true)
        XCTAssertTrue(told.hasPrefix("Screen: Home\n"), told)  // not "[on screen 5.0 s]": it had been showing for an hour
        // A mark stands for the touches next to it when a flow is cut by it.
        let near = Activity.touches(around: marks[0].id, in: items)
        XCTAssertEqual([near.before, near.after], [events[2].id, events[5].id])
        XCTAssertNil(Activity.touches(around: marks[1].id, in: Array(items.dropLast())).after)
        // A mark is not something done to the app: the flow still starts by relaunching and still finds its end.
        let draft = Flow.draft(events, from: events[2].id, to: events[2].id)
        XCTAssertTrue(draft.relaunches)
        XCTAssertEqual(draft.check, "Cart")
        XCTAssertFalse(draft.text.contains("Mark"))
        // Nor does it stop what followed a tap from being told.
        XCTAssertEqual(Activity.effects(of: events[2].id, in: items).map(\.text), ["Cart"])
        XCTAssertTrue(Activity.kinds.contains { $0.id == "mark" })
    }

    func testAStretchOfActivityBecomesAFlow() throws {
        func event(_ time: Double, _ kind: String, _ more: String = "") throws -> EventEntry {
            try JSONDecoder().decode(
                EventEntry.self,
                from: Data(
                    #"{"app":"com.shop","time":\#(time),"event":{"kind":"\#(kind)","detail":""\#(more.isEmpty ? "" : ",")\#(more)}}"#.utf8))
        }
        let long = String(repeating: "a", count: 80) + "…"
        let events = try [
            event(0, "launch", #""title":"""#), event(1, "screen", #""title":"""#), event(2, "tap", #""title":"Trips","x":30,"y":40"#),
            event(3, "screen", #""title":"My trips""#), event(4, "tap", #""title":"Open","id":"trip.row","index":2,"x":1,"y":2"#),
            event(5, "swipe", #""title":"up","x":5,"y":600"#), event(6, "tap", #""title":"\#(long)","x":10,"y":20"#),
            event(7, "typing", #""title":"Name","id":"trip.name","secure":false"#),
            event(8, "typing", #""title":"","secure":true"#), event(9, "tap", #""title":"Save","x":7,"y":8"#),
            event(10, "screen", #""title":"","heading":"Saved""#), event(11, "tap", #""title":"Later","x":1,"y":1"#),
            event(12, "screen", #""title":"""#),
        ]
        let names = [events[1].id: "Home", events[3].id: "My trips", events[10].id: "Saved"]
        let whole = Flow.draft(events, from: events[2].id, to: events[9].id, names: names, app: "com.shop")
        XCTAssertEqual(
            whole.text,
            """
            # app: com.shop

            relaunch
            # screen: Home
            tap --label Trips
            # screen: My trips
            tap trip.row --index 2
            swipe up 5 600
            # By position: nothing there has an identifier or a label. Breaks if the layout changes.
            tap 10 20
            tap trip.name
            \(Flow.typedNote)
            type "${TEXT}" --clear
            \(Flow.typedNote)
            type "${PASSWORD}" --clear
            tap --label Save
            # screen: Saved
            wait --label Saved

            """)
        XCTAssertEqual([whole.byPosition, whole.typed, whole.steps.count], [1, 2, 10])
        XCTAssertEqual([whole.start, whole.check], ["Home", "Saved"])
        XCTAssertTrue(whole.relaunches)  // nothing was touched before it: the flow starts the app itself
        XCTAssertEqual(whole.steps.map(\.screen), [nil, 1, 3, 3, 3, 3, 3, 3, 3, 10])
        XCTAssertEqual([whole.steps[1].x, whole.steps[1].y, whole.end], [30, 40, 10])
        // What it writes is a flow as any other: every line is one a saved flow may hold, and its holes are found.
        XCTAssertNil(Flow.problem(saving: whole.text, agent: true))
        XCTAssertEqual(Flow.placeholders(whole.text), ["TEXT", "PASSWORD"])
        XCTAssertEqual(Flow.app(whole.text), "com.shop")
        XCTAssertEqual(Flow.screens(whole.text).values.sorted(), ["Home", "My trips", "Saved"])

        // From the middle: no relaunch, it says where it starts, and it ends on the screen it was on.
        let middle = Flow.draft(events, from: events[4].id, to: events[5].id, names: names)
        XCTAssertEqual(middle.text, "# screen: My trips\ntap trip.row --index 2\nswipe up 5 600\nwait --label \"My trips\"\n")
        XCTAssertEqual([middle.relaunches ? "relaunch" : "", middle.start, middle.check], ["", "My trips", "My trips"])
        // A last screen that says nothing: no check, and the text says so.
        let blind = Flow.draft(events, from: events[11].id, to: events[11].id)
        XCTAssertEqual(blind.text, "tap --label Later\n\(Flow.noCheckNote)\n")
        XCTAssertEqual(blind.check, "")
        // Back on a screen of the same name with nothing done in between: named once. A field that was tapped is not tapped again.
        let again = try [
            event(1, "screen", #""title":"Home""#), event(2, "tap", #""title":"","id":"home.search","x":1,"y":2"#),
            event(3, "typing", #""title":"Search","id":"home.search","secure":false"#), event(4, "screen", #""title":"Results""#),
            event(5, "screen", #""title":"Home""#), event(6, "tap", #""title":"Go","x":1,"y":2"#),
        ]
        XCTAssertEqual(
            Flow.draft(
                again, from: again[1].id, to: again[5].id, names: [again[0].id: "Home", again[3].id: "Results", again[4].id: "Home"]
            ).text,
            "# screen: Home\ntap home.search\n\(Flow.typedNote)\ntype \"${TEXT}\" --clear\ntap --label Go\nwait --label Home\n")
        // Nothing to call it by, or a name that would not find it again (the app says so): by its point, with the warning.
        let nameless = try [
            event(1, "tap", #""title":"","x":40,"y":97"#), event(2, "tap", #""title":"Open","id":"row","unnamed":true,"x":5,"y":6"#),
        ]
        let byPoint = Flow.draft(nameless, from: nameless[0].id, to: nameless[1].id)
        let warning = "# By position: nothing there has an identifier or a label. Breaks if the layout changes."
        XCTAssertEqual(byPoint.text, "\(warning)\ntap 40 97\n\(warning)\ntap 5 6\n\(Flow.noCheckNote)\n")
        XCTAssertEqual(byPoint.byPosition, 2)

        // A PIN on the app's own number pad: said once, never which keys.
        let pin = try [
            event(1, "tap", #""title":"","digit":true"#), event(2, "tap", #""title":"","digit":true"#),
            event(3, "tap", #""title":"Go","x":1,"y":2"#),
        ]
        XCTAssertEqual(Flow.draft(pin, from: pin[0].id, to: pin[2].id).text, "\(Flow.digitNote)\ntap --label Go\n\(Flow.noCheckNote)\n")

        // Something sent from the panel: the flow does not start with a relaunch that would not get there, says where
        // it was sent, and does not take for its end a screen that the panel brought or that came much later.
        let panel = try [
            event(0, "launch", #""title":"""#), event(1, "screen", #""title":"Home""#),
            event(2, "action", #""title":"openurl shop://cart""#),
            event(3, "screen", #""title":"Cart""#), event(4, "tap", #""title":"Pay","x":1,"y":2"#),
            event(5, "action", #""title":"push""#), event(6, "screen", #""title":"Offer""#),
        ]
        let sent = Flow.draft(panel, from: panel[4].id, to: panel[4].id)
        XCTAssertEqual([sent.relaunches, sent.check.isEmpty], [false, false])
        XCTAssertEqual(sent.check, "Cart")
        let late = try [event(1, "tap", #""title":"Go","x":1,"y":2"#), event(1 + Flow.settle + 1, "screen", #""title":"Timed out""#)]
        XCTAssertEqual(Flow.draft(late, from: late[0].id, to: late[0].id).check, "")
        let within =
            Flow.draft(panel, from: panel[4].id, to: panel[4].id).sent + Flow.draft(panel + late, from: panel[4].id, to: late[0].id).sent
        XCTAssertEqual(within, 1)  // only the push sent inside the second stretch
        XCTAssertTrue(Flow.draft(panel + late, from: panel[4].id, to: late[0].id).text.contains("# Here the panel sent: push."))

        // The first map: each step's picture is found again by the step as the flow's text has it, and the end follows.
        let shots = whole.steps.enumerated().map { FlowMap.Shot(text: $1.line, image: "\($0).png", x: $1.x, y: $1.y) }
        let cards = FlowMap.cards(Flow.steps(whole.text), shots + [FlowMap.Shot(text: "", image: "end.png", x: nil, y: nil)])
        XCTAssertEqual(cards.count, whole.steps.count + 1)
        XCTAssertEqual(cards.map(\.shot.image), (0..<whole.steps.count).map { "\($0).png" } + ["end.png"])
        XCTAssertNil(cards.last?.line)

        // Backwards, or ids that are not there (the session was read again): nothing.
        XCTAssertEqual(Flow.draft(events, from: events[9].id, to: events[2].id), Flow.Draft())
        XCTAssertEqual(Flow.draft(events, from: UUID(), to: events[2].id), Flow.Draft())
        // Only screens in between: no steps, no flow.
        XCTAssertEqual(Flow.draft(events, from: events[0].id, to: events[1].id), Flow.Draft())
    }

    func testActivityGroupsSwipesCleansPreviewsAndTimesScreens() throws {
        func item(_ time: Double, _ kind: String, _ what: String, _ text: String = "", took: Double = 0) -> Activity.Item {
            Activity.Item(id: UUID(), time: time, kind: kind, what: what, text: text, took: took)
        }
        // Swipes the same way, one after another, are one row; another way, or something in between, starts again.
        let swipes = [
            item(1, "screen", "screen", "List"), item(2, "touch", "tap", "Open"), item(3, "touch", "swipe", "up"),
            item(4, "touch", "swipe", "up"), item(5, "touch", "swipe", "up"), item(6, "touch", "swipe", "down"),
            item(7, "log", "app", "loaded"), item(8, "touch", "swipe", "down"),
        ]
        func shape(_ rows: [Activity.Row]) -> [String] {
            rows.map {
                switch $0 {
                case .item(let item): item.what
                case .logs(let items, _): "logs \(items.count)"
                case .swipes(let items, let open): "swipes \(items.count)\(open ? " open" : "")"
                case .gap: "gap"
                }
            }
        }
        XCTAssertEqual(shape(Activity.sections(Activity.groups(swipes), fold: true)[0].rows), ["tap", "swipes 3", "swipe", "app", "swipe"])
        // The one that is selected is never hidden inside the run.
        XCTAssertEqual(
            shape(Activity.sections(Activity.groups(swipes), fold: true, selected: swipes[3].id)[0].rows),
            ["tap", "swipes 3 open", "swipe", "swipe", "swipe", "swipe", "app", "swipe"])

        // The hint of a folded run is its last line with words: the border of a printed box says nothing.
        XCTAssertEqual(
            Activity.preview([
                item(1, "log", "app", "Creating request  ┌──────┐\n│ 📥 REQUEST │"), item(2, "log", "app", "├────────┤\n└──┘"),
            ]),
            "Creating request 📥 REQUEST")
        XCTAssertEqual(Activity.preview([item(1, "log", "app", "└────┘")]), "")

        // Times, read off the order of things.
        let first = item(0, "screen", "screen", "Home")
        let second = item(10.6, "screen", "screen", "Trips")
        let third = item(60, "screen", "screen", "Trip")
        let fourth = item(100, "screen", "screen", "Rating")
        let timeline = [
            first, item(10, "touch", "tap", "Trips"), item(10.2, "request", "GET", "x/trips", took: 0.5), second,
            item(10.75, "request", "GET", "x/more", took: 0.4),  // started before the one before it had been over for long: counts
            item(12, "request", "POST", "x/heartbeat", took: 0.1),  // on its own, later: does not
            item(20, "life", "background"), item(50, "life", "foreground"), third, item(60.1, "request", "GET", "x/trip", took: 0.2),
            fourth, item(100.1, "request", "GET", "x/a", took: 1), item(100.5, "touch", "tap", "Skip"),
            item(100.6, "request", "GET", "x/b", took: 5),  // after the person moved on: not this screen's loading
            item(130, "life", "terminate"),
        ]
        let timings = Activity.timings(timeline)
        func near(_ value: Double?, _ expected: Double, line: UInt = #line) {
            XCTAssertEqual(value ?? -1, expected, accuracy: 0.001, line: line)
        }
        near(timings[first.id]?.stay, 10.6)
        XCTAssertNil(timings[first.id]?.opened)
        XCTAssertNil(timings[first.id]?.ready)  // no request: nothing to say
        near(timings[second.id]?.opened, 0.6)
        near(timings[second.id]?.ready, 1.15)  // from the tap to the end of the chained request
        near(timings[second.id]?.stay, 19.4)  // 49.4 s until the next screen, 30 of them in the background
        XCTAssertNil(timings[third.id]?.opened)  // no tap led to it
        near(timings[third.id]?.ready, 0.3)  // from when it appeared
        near(timings[fourth.id]?.ready, 1.1)
        near(timings[fourth.id]?.stay, 30)  // until the app was closed
        // The screen still showing has no time on screen yet.
        XCTAssertNil(Activity.timings(Array(timeline.dropLast()))[fourth.id]?.stay)
        XCTAssertEqual(Activity.groups(timeline).map { $0.timing.opened != nil }, [false, true, false, false])

        // Where the finger was stays out of the row and in what is searched and copied.
        let taps = try [
            #"{"app":"a","time":1,"event":{"kind":"tap","title":"Pay","detail":"","id":"shop.pay","x":253,"y":421}}"#,
            #"{"app":"a","time":2,"event":{"kind":"tap","title":"","detail":"","x":40,"y":97}}"#,
            #"{"app":"a","time":3,"event":{"kind":"swipe","title":"up","detail":"","x":10,"y":600}}"#,
        ].map { try JSONDecoder().decode(EventEntry.self, from: Data($0.utf8)) }
        let touched = Activity.items(requests: [], console: [], events: taps, crash: nil)
        XCTAssertEqual(touched.map { Activity.detail($0) }, ["shop.pay", "", ""])
        XCTAssertEqual(touched.map { Activity.detail($0, point: true) }, ["shop.pay · 253, 421", "", "10, 600"])
        XCTAssertEqual(touched[1].text, "40, 97")  // nothing else to call it by: the point is its name, said once
        XCTAssertEqual(Activity.groups(touched, search: "253").first?.items.count, 1)
    }

    func testActivityFoldsLogsSaysPausesAndFollowsATap() throws {
        func item(_ time: Double, _ kind: String, _ what: String, _ text: String, detail: String = "", failed: Bool = false)
            -> Activity.Item
        {
            Activity.Item(id: UUID(), time: time, kind: kind, what: what, text: text, detail: detail, failed: failed)
        }
        let tap = item(10, "touch", "tap", "Pay")
        let request = item(10.2, "request", "POST", "x.example/pay", detail: "500 · 80 ms", failed: true)
        let items = [
            item(1, "screen", "screen", "Cart"), item(2, "log", "app", "one"), item(3, "log", "app", "two"), item(4, "log", "app", "three"),
            item(5, "log", "error", "boom", failed: true), item(6, "log", "app", "alone"), tap, request,
            item(10.5, "screen", "screen", "Paid"),
            item(11, "log", "app", "after"), item(100, "touch", "tap", "Done"),
            item(100.1, "request", "GET", "x.example/later", detail: "200 · 5 ms"),
        ]
        let groups = Activity.groups(items)
        XCTAssertEqual(groups.map(\.items.count), [7, 3])
        XCTAssertEqual(groups[0].counts, ["log": 5, "touch": 1, "request": 1, "failed": 2])
        XCTAssertEqual(groups[1].items[1].gap, 89, "a pause is measured from the last thing that happened")

        // Folded: a run of two or more ordinary logs is one row; an error and a lone log stay as they are.
        let rows = Activity.sections(groups, fold: true)
        XCTAssertEqual(
            rows[0].rows.map { row -> String in
                switch row {
                case .item(let item): item.text
                case .logs(let items, let open): "\(items.count) logs \(open ? "open" : "folded")"
                case .swipes(let items, _): "\(items.count) swipes"
                case .gap(_, let seconds): "gap \(Int(seconds))"
                }
            }, ["3 logs folded", "boom", "alone", "Pay", "x.example/pay"])
        XCTAssertEqual(rows[1].rows.count, 4)
        if case .gap(_, let seconds) = rows[1].rows[1] { XCTAssertEqual(seconds, 89) } else { XCTFail("no pause before the late tap") }
        // An app's last words before it dies are a plain line, and never folded away.
        XCTAssertFalse(Activity.ordinary(item(1, "log", "stderr", "Shop/Cart.swift:12: Fatal error: nil")))
        XCTAssertTrue(Activity.ordinary(item(1, "log", "stderr", "a line like any other")))
        // The run that holds the selection opens itself, and ids do not change when it does.
        let opened = Activity.sections(groups, fold: true, selected: items[2].id)
        XCTAssertEqual(opened[0].rows.count, 8)
        XCTAssertEqual(opened[0].rows[0].id, rows[0].rows[0].id)
        XCTAssertEqual(Activity.sections(groups, fold: false)[0].rows.count, 7)
        XCTAssertEqual(Activity.sections(groups, fold: true, collapsed: [groups[0].id])[0].rows.count, 0)
        // A filter leaves the counts of the screen alone and never invents a pause between two things it kept.
        let failed = Activity.groups(items, onlyFailed: true)
        XCTAssertEqual(failed.map(\.items.count), [2])
        XCTAssertEqual(failed[0].counts["log"], 5)
        XCTAssertEqual(failed[0].items.map(\.gap), [0, 0])
        XCTAssertEqual(groups[0].id, Activity.groups(items)[0].id)

        // What followed the tap: the request it started and the screen it opened, not what came after the pause.
        XCTAssertEqual(Activity.effects(of: tap.id, in: items).map(\.text), ["x.example/pay", "Paid"])
        XCTAssertEqual(Activity.effects(of: request.id, in: items), [])
        XCTAssertTrue(Activity.text(groups).contains("(1 min 29 s with nothing happening)"))

        // A box printed in several writes is one log; two unrelated prints of the same instant stay two.
        let decoder = JSONDecoder()
        func line(_ time: Double, _ message: String) throws -> ConsoleEntry {
            let data = try JSONSerialization.data(withJSONObject: [
                "app": "a", "time": time, "console": ["level": "app", "message": message, "page": ""],
            ])
            return try decoder.decode(ConsoleEntry.self, from: data)
        }
        let console = [
            try line(1, "┌──────\n│ REQUEST"), try line(1.001, "│ URL: https://x.example\n│ Method: POST"), try line(1.002, "└──────"),
            try line(1.003, "unrelated"), try line(1.004, "also unrelated"), try line(9, "  indented but late"),
        ]
        let logs = Activity.items(requests: [], console: console, events: [], crash: nil)
        XCTAssertEqual(logs.map(\.lines.count), [2, 0, 0, 0])
        XCTAssertEqual(logs[0].id, console[0].id)
        XCTAssertTrue(logs[0].text.hasSuffix("│ Method: POST\n└──────"))

        // What a screen is called: what it shows before what its class is called, and never a system class.
        XCTAssertEqual(Activity.screenName("Cart", type: "UIViewController", heading: "Your cart", top: "Hello"), "Cart")
        XCTAssertEqual(Activity.screenName("", type: "UIViewController", heading: "Your cart", top: "Hello", system: true), "Your cart")
        XCTAssertEqual(Activity.screenName("", type: "UIViewController", top: "Trip details", system: true), "Trip details")
        XCTAssertEqual(Activity.screenName("", type: "UIViewController", system: true), "")
        XCTAssertEqual(Activity.screenName("", type: "Shop.CartController"), "CartController")
        let untitled = try decoder.decode(
            EventEntry.self,
            from: Data(
                #"{"app":"a","time":1,"event":{"kind":"screen","title":"","detail":"UIViewController","refs":[{"name":"UIViewController","own":false}]}}"#
                    .utf8))
        let named = try decoder.decode(
            EventEntry.self,
            from: Data(
                (#"{"app":"a","time":2,"event":{"kind":"screen","title":"","detail":"UIViewController","top":"Trip details","#
                    + #""refs":[{"name":"UIViewController","own":false}]}}"#).utf8))
        let screens = Activity.items(requests: [], console: [], events: [untitled, named], crash: nil)
        XCTAssertEqual(screens.map(\.text), ["", "Trip details"])
        XCTAssertEqual(Activity.plain(screens[0]), "Untitled screen")

        // The types whose file can be looked for: the app's own inside a generic name, the controller itself first.
        let hosting = CodeRef(name: "SwiftUI.UIHostingController<Shop.CartView>", own: false, image: nil, base: nil, address: nil)
        let own = CodeRef(name: "Shop.RootController", own: true, image: nil, base: nil, address: nil)
        var screen = item(1, "screen", "screen", "Cart")
        screen.refs = [hosting, own]
        XCTAssertEqual(Activity.code(screen).map(\.name), ["Shop.CartView"])
        XCTAssertEqual(Activity.code(screen, front: false), [own])
    }
}
