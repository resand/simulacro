import Foundation

/// Something that happened in the app or was done to it, as the session file keeps it: screens shown, taps,
/// the app coming and going, and what was sent from the panel. Requests and logs have their own lines.
struct EventEntry: Identifiable, Decodable {
    struct Event: Decodable {
        /// Fixed id: screen, tap, swipe, typing, launch, active, inactive, background, foreground, memory, terminate, hang, action.
        let kind: String
        let title: String
        let detail: String?
        /// Of a tap or a typed-in field: its accessibility identifier, where the finger was, whether it hides its text.
        var id: String?
        var x: Double?, y: Double?
        var secure: Bool?
        /// Of a tap: how many elements with the same name come before the one tapped, when it is not the first.
        var index: Int?
        /// Of a tap: the label was shortened or had line breaks, so no element can be looked up by it.
        var cut: Bool?
        /// Of a tap: a lookup by its identifier or label would not reach it (or would reach another): only its point does.
        var unnamed: Bool?
        /// Of a tap: it was a key of a number pad the app draws. Which one is not kept: it may be a PIN.
        var digit: Bool?
        /// Of a screen: the controller in front and the ones it sits in, outwards. The first one of a run also
        /// carries the app's binaries, where a type can be looked up by name.
        var refs: [CodeRef]?
        var images: [String]?
        /// Of a screen: what it shows as its name, read off it. Its accessibility heading and the first text near the top.
        var heading: String?
        var top: String?
        /// The chosen item of the bar at the bottom of the screen: the section it belongs to.
        var selected: String?
        /// Of a freeze: how long the app did not answer, in milliseconds. Its `refs` are what it was doing, innermost first.
        var ms: Int?
    }
    let id = UUID()
    let app: String, time: Double, event: Event
    private enum CodingKeys: String, CodingKey { case app, time, event }
}

/// Everything a session knows, in the order it happened. Nothing here is asked of the app's developer: requests and
/// logs come from the lines the injected library already writes, the rest from its `event` lines and the crash report.
enum Activity {
    struct Item: Identifiable, Hashable {
        let id: UUID
        var time: Double
        /// What the filter goes by: one of `kinds`.
        let kind: String
        /// The exact thing within the kind ("tap", "background", "GET"), fixed English.
        let what: String
        var text: String
        /// Data that reads the same in any language: a type, an identifier, a point, "200 · 12 ms".
        var detail = ""
        /// Fixed ids of what else there is to say, worded by whoever shows it: `secure`, `mocked`, `no_response`.
        var notes: [String] = []
        var failed = false
        /// The other log lines folded into this one: an app that prints a box does it in several writes.
        var lines: [UUID] = []
        /// Of a screen: its controller and the ones around it.
        var refs: [CodeRef] = []
        /// Seconds in which nothing happened before this, when they are worth saying.
        var gap = 0.0
        /// Of a tap or a swipe: where the finger was, "253, 421". Kept out of `detail`: a row does not need it, the
        /// detail, the search and what is copied do.
        var point = ""
        /// Of a request or a freeze: the seconds it took. `time` is when it started.
        var took = 0.0
        /// Of a mark: which one it is in the run, from 1.
        var number = 0
    }

    static let noteWords = ["secure": "secure field", "mocked": "mocked", "no_response": "no response"]

    /// The detail with its notes, in the words given for them (fixed English by default); `point` adds where the
    /// finger was.
    static func detail(_ item: Item, point: Bool = false, word: (String) -> String = { noteWords[$0] ?? $0 }) -> String {
        ([item.detail, point ? item.point : ""].filter { !$0.isEmpty } + item.notes.map(word)).joined(separator: " · ")
    }

    /// A screen and what happened while it was showing.
    struct Group: Identifiable, Hashable {
        /// The item that opened it; nil for what happened before the first screen was seen.
        let screen: Item?
        var items: [Item]
        /// Everything that happened on it by kind, plus `failed`, whatever the filter leaves in `items`.
        var counts: [String: Int] = [:]
        var timing = Timing()
        var id: UUID { screen?.id ?? Activity.beforeID }
        var gap: Double { screen?.gap ?? 0 }
    }

    /// How long a screen took and lasted. All of it is read off the order of things: none is measured in the app.
    struct Timing: Hashable {
        /// Seconds it was showing, until the next screen or the app's end, without the time spent in the background.
        /// Nil for the screen that is still showing.
        var stay: Double?
        /// Seconds from the tap that led to it until it appeared.
        var opened: Double?
        /// Seconds until the last request it set off ended, from that tap or else from when it appeared. A guess.
        var ready: Double?
    }

    /// What the list draws: an item, a run of ordinary logs or of swipes the same way folded into one line, or a
    /// stretch with nothing in it.
    enum Row: Identifiable, Hashable {
        case item(Item)
        case logs([Item], open: Bool)
        case swipes([Item], open: Bool)
        case gap(before: UUID, seconds: Double)
        /// Stable while the list is rebuilt around it twice a second. Not a text: the list asks for thousands of them.
        var id: ID {
            switch self {
            case .item(let item): .item(item.id)
            case .logs(let items, _): .logs(items.first?.id)
            case .swipes(let items, _): .swipes(items.first?.id)
            case .gap(let before, _): .gap(before)
            }
        }
        enum ID: Hashable {
            case item(UUID)
            case logs(UUID?)
            case swipes(UUID?)
            case gap(UUID)
        }
        /// The one thing the row stands for; nil for a run of them or a pause, which are not chosen.
        var item: Item? { if case .item(let item) = self { item } else { nil } }
        var isGap: Bool { if case .gap = self { true } else { false } }
    }

    struct Section: Identifiable, Hashable {
        let group: Group
        var rows: [Row]
        var id: UUID { group.id }
    }

    /// A stretch this long with nothing in it is said: it usually separates two things the person did.
    static let pause = 30.0

    static func isRequest(_ item: Item) -> Bool { item.kind == "request" || (item.kind == "web" && item.detail.contains(" ms")) }

    /// A line the app printed that nobody has to look at to follow what happened: not an error, not a warning.
    static func ordinary(_ item: Item) -> Bool {
        // An app's last words before it dies arrive as a plain line of stderr: they are never ordinary.
        ["log", "web", "socket"].contains(item.kind) && !item.failed && item.what != "warn" && !isRequest(item)
            && Crash.lastWords([item.text]).isEmpty
    }

    /// The groups as rows. Two or more swipes the same way in a row become one line that opens, and with `fold` so do
    /// two or more ordinary logs; the run that holds `selected` is always open. A pause before a screen closes the
    /// screen before it.
    static func sections(_ groups: [Group], fold: Bool, open: Set<UUID> = [], collapsed: Set<UUID> = [], selected: UUID? = nil)
        -> [Section]
    {
        var result: [Section] = []
        for group in groups {
            if group.gap >= pause, !result.isEmpty {
                result[result.count - 1].rows.append(.gap(before: group.id, seconds: group.gap))
            }
            var rows: [Row] = []
            var run: [Item] = []  // ordinary logs, or swipes the same way: never both
            func flush() {
                guard let first = run.first else { return }
                if run.count < 2 {
                    rows += run.map { .item($0) }
                } else {
                    let opened = open.contains(first.id) || run.contains { $0.id == selected }
                    rows.append(first.what == "swipe" ? .swipes(run, open: opened) : .logs(run, open: opened))
                    if opened { rows += run.map { .item($0) } }
                }
                run = []
            }
            for item in collapsed.contains(group.id) ? [] : group.items {
                if item.gap >= pause {
                    flush()
                    rows.append(.gap(before: item.id, seconds: item.gap))
                }
                let swipe = item.what == "swipe"
                if swipe || (fold && ordinary(item)) {
                    if let last = run.last, (last.what == "swipe") != swipe || (swipe && last.text != item.text) { flush() }
                    run.append(item)
                } else {
                    flush()
                    rows.append(.item(item))
                }
            }
            flush()
            result.append(Section(group: group, rows: rows))
        }
        return result
    }

    /// What a folded run of logs says, in one line: its last line with something to read. An app that prints a box
    /// around a request leaves lines that are only its border.
    static func preview(_ items: [Item]) -> String {
        for item in items.reversed() {
            let plain = String(String.UnicodeScalarView(item.text.unicodeScalars.filter { !(0x2500...0x257F).contains($0.value) }))
            let words = plain.split(whereSeparator: \.isWhitespace).joined(separator: " ")
            if !words.isEmpty { return String(words.prefix(300)) }
        }
        return ""
    }

    /// A request counts for a screen's loading when it starts this soon after the one before it ended: what a screen
    /// asks for in a chain. A heartbeat that happens to start then is counted too.
    static let chain = 0.3

    /// How long each screen took to open and to be ready, and how long it stayed, by the screen's id.
    static func timings(_ items: [Item]) -> [UUID: Timing] {
        var result: [UUID: Timing] = [:]
        var showing: (id: UUID, time: Double)?
        var away = 0.0  // seconds in the background while that screen showed
        var left: Double?  // when the app went to the background, while it is there
        var tap: Double?  // the latest tap that no screen has followed yet
        func close(at time: Double) {
            guard let showing else { return }
            let hidden = away + (left.map { max(0, time - $0) } ?? 0)
            result[showing.id, default: Timing()].stay = max(0, time - showing.time - hidden)
        }
        for (index, item) in items.enumerated() {
            switch item.what {
            case "background": if left == nil { left = item.time }
            case "foreground", "active":
                if let gone = left {
                    away += max(0, item.time - gone)
                    left = nil
                }
            case "terminate", "crash":
                close(at: item.time)
                showing = nil
            case "tap": tap = item.time
            case "screen":
                close(at: item.time)
                if left != nil { left = item.time }
                away = 0
                showing = (item.id, item.time)
                var timing = Timing()
                var origin = item.time
                if let tap, item.time - tap <= 5 {
                    timing.opened = item.time - tap
                    origin = tap
                }
                tap = nil
                // The requests it set off: the ones started since the tap, then each that starts before the last one
                // has been over for long. The person doing something else, or another screen, ends the count.
                var first = index
                while first > 0, items[first - 1].time >= origin { first -= 1 }
                var end = item.time
                var any = false
                for other in items[first...] where other.id != item.id {
                    if other.time > item.time, ["touch", "action", "screen"].contains(other.kind) { break }
                    guard isRequest(other) else { continue }
                    if other.time > end + chain { break }
                    end = max(end, other.time + other.took)
                    any = true
                }
                if any { timing.ready = end - origin }
                result[item.id] = timing
            default: break
            }
        }
        return result
    }

    /// What followed a tap or something sent from the panel, up to the next one or to a pause: the screens it
    /// opened, the requests it started and what failed. A guess by order, not a proof of cause.
    static func effects(of id: UUID?, in items: [Item]) -> [Item] {
        guard let start = items.firstIndex(where: { $0.id == id }), ["touch", "action"].contains(items[start].kind) else { return [] }
        var result: [Item] = []
        var previous = items[start].time
        for item in items[(start + 1)...] {
            if ["touch", "action"].contains(item.kind) || item.time - previous >= pause { break }
            previous = max(previous, item.time)
            if item.kind == "screen" || item.failed || isRequest(item) { result.append(item) }
        }
        return result
    }

    /// The types of a screen whose file can be looked for: the controller's own class, or the app's types inside a
    /// generic name (`UIHostingController<Shop.HomeView>`). `front` is the controller itself; the rest contain it.
    static func code(_ screen: Item, front: Bool = true) -> [CodeRef] {
        (front ? Array(screen.refs.prefix(1)) : Array(screen.refs.dropFirst())).flatMap { ref in
            ref.own ? [ref] : ref.ownTypes.map { CodeRef(name: $0, own: true, image: nil, base: nil, address: nil) }
        }
    }

    /// The kinds, in the order the filter shows them, with their symbol. Ids are fixed; names are localized by key.
    static let kinds: [(id: String, symbol: String)] = [
        ("screen", "rectangle.portrait"), ("touch", "hand.tap"), ("request", "arrow.up.arrow.down"), ("log", "text.alignleft"),
        ("web", "globe"), ("socket", "point.3.connected.trianglepath.dotted"), ("action", "wand.and.sparkles"),
        ("life", "power"), ("hang", "hourglass"), ("crash", "exclamationmark.octagon.fill"), ("mark", "bookmark.fill"),
    ]
    /// What the app was doing when it froze: its own functions, without what the compiler or Flutter's engine put in between.
    static func freeze(_ refs: [CodeRef]) -> [CodeRef] {
        refs.filter {
            !$0.name.isEmpty && !$0.name.contains(" thunk ") && $0.name != "main" && $0.image?.contains("/Flutter.framework/") != true
        }
    }

    /// `closure #1 () -> () in Shop.Cart.load(id: Swift.Int) -> ()` → `Cart.load`: a Swift function as its author calls it.
    static func function(_ name: String) -> String {
        guard !name.hasPrefix("-["), !name.hasPrefix("+[") else { return name }
        var plain = Source.plain(name).replacing(/\(extension in [^)]*\):/, with: "")
        if let last = plain.range(of: " in ", options: .backwards), plain.contains("closure #") {
            plain = String(plain[last.upperBound...])
        }
        plain = plain.replacing(/^(@objc |static |specialized |async |merged )+/, with: "")
        plain = String(plain.prefix { $0 != "(" && $0 != "<" && $0 != " " }).replacing(/\.(getter|setter|modify|read)$/, with: "")
        let parts = plain.split(separator: ".")
        return parts.count > 2 ? parts.dropFirst().joined(separator: ".") : plain
    }

    static func symbol(_ kind: String) -> String { kinds.first { $0.id == kind }?.symbol ?? "circle" }

    /// The filter kind of an event line.
    static func kind(ofEvent event: String) -> String {
        switch event {
        case "screen", "action", "mark", "hang": event
        case "tap", "swipe", "typing", "return": "touch"
        default: "life"
        }
    }

    // ponytail: only the latest stay in the list; the session file and its own tabs keep everything.
    static let limit = 3000

    /// One timeline out of the three kinds of line and the crash. Apple's own messages stay in Logs: thousands per
    /// minute would bury the rest.
    static func items(requests: [NetEntry], console: [ConsoleEntry], events: [EventEntry], crash: Crash?) -> [Item] {
        var all: [Item] = []
        for entry in requests {
            let status = entry.status == 0 ? entry.error : String(entry.status)
            all.append(
                Item(
                    // A request is logged when it ends: it belongs where it started, before the logs it caused.
                    id: entry.id, time: entry.time - Double(entry.ms) / 1000, kind: entry.source == "web" ? "web" : "request",
                    what: entry.method, text: entry.host + entry.path, detail: (status.isEmpty ? "" : status + " · ") + "\(entry.ms) ms",
                    notes: (status.isEmpty ? ["no_response"] : []) + (entry.mocked == true ? ["mocked"] : []), failed: entry.failed,
                    took: Double(entry.ms) / 1000))
        }
        var screens: [UUID: EventEntry.Event] = [:]
        var tapped: [UUID: String] = [:]  // the label of each tap, as the library sent it
        var open: (index: Int, time: Double, kind: String, level: String)?  // the log line the next one may continue
        for entry in console where entry.kind != "system" {
            let socket = entry.console.origin?.hasPrefix("websocket") == true
            let raw = entry.console.message.trimmingCharacters(in: .newlines)
            let message = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !message.isEmpty else { continue }
            // ponytail: one write is one line of the session, so a box printed in several writes arrives in pieces.
            // A piece is joined to the one before when it comes at once and starts indented or with a box-drawing
            // character. Two unrelated prints of the same instant stay apart; a piece that starts flush is not joined.
            if let last = open, last.kind == entry.kind, last.level == entry.console.level, entry.time - last.time <= 0.05,
                all[last.index].lines.count < 40, let first = raw.unicodeScalars.first,
                first == " " || first == "\t" || (0x2500...0x257F).contains(first.value)
            {
                all[last.index].text = String((all[last.index].text + "\n" + raw).prefix(2000))
                all[last.index].lines.append(entry.id)
                open = (last.index, entry.time, last.kind, last.level)
                continue
            }
            open = socket ? nil : (all.count, entry.time, entry.kind, entry.console.level)
            all.append(
                Item(
                    id: entry.id, time: entry.time, kind: socket ? "socket" : entry.kind == "web" ? "web" : "log",
                    what: entry.console.level, text: String(message.prefix(400)),
                    detail: entry.console.page.isEmpty ? entry.console.origin ?? "" : entry.console.page,
                    failed: entry.console.level == "error"))
        }
        // The names given to marks afterwards, each a line of its own (the file is only added to): the last one counts.
        let names = Dictionary(
            events.filter { $0.event.kind == "rename" }.map { ($0.event.detail ?? "", $0.event.title) }, uniquingKeysWith: { $1 })
        for entry in events where entry.event.kind != "rename" {
            let event = entry.event
            let id = event.id ?? ""
            let point = event.x.flatMap { x in event.y.map { "\(Int(x)), \(Int($0))" } } ?? ""
            var text = event.title
            var detail = event.detail ?? ""
            switch event.kind {
            case "screen":
                // Named once everything is in order: what was tapped just before it is one of the things it can be called.
                text = ""
                screens[entry.id] = event
            case "tap":
                tapped[entry.id] = event.title
                // What the person saw, in quotes; failing that what the code calls it; failing that where.
                text = !event.title.isEmpty ? "“\(event.title)”" : !id.isEmpty ? id : event.digit == true ? "" : point
                detail = event.title.isEmpty ? "" : id
            case "swipe": detail = ""
            case "mark": text = names["\(entry.time)"] ?? text
            case "typing", "return": text = id.isEmpty ? event.title : id
            case "hang": text = freeze(event.refs ?? []).first.map { function($0.name) } ?? ""
            default: break
            }
            all.append(
                Item(
                    id: entry.id, time: entry.time, kind: kind(ofEvent: event.kind), what: event.kind, text: text, detail: detail,
                    notes: event.secure == true ? ["secure"] : [], refs: event.kind == "hang" ? freeze(event.refs ?? []) : event.refs ?? [],
                    // Not twice: a tap on something with no label and no identifier is called by its point.
                    point: ["tap", "swipe"].contains(event.kind) && text != point ? point : "", took: Double(event.ms ?? 0) / 1000))
        }
        if let crash {
            all.append(
                Item(
                    id: crashID, time: crash.at.timeIntervalSince1970, kind: "crash", what: "crash", text: crash.headline,
                    detail: crash.kind, failed: true))
        }
        all.sort { $0.time < $1.time }  // stable enough: lines of the same instant keep no promised order
        var tap: (time: Double, label: String)?
        var marks = 0
        for index in all.indices {
            if all[index].kind == "mark" {
                marks += 1
                all[index].number = marks
            }
            if all[index].kind == "touch" { tap = tapped[all[index].id].map { (all[index].time, $0) } }
            guard let event = screens[all[index].id] else { continue }
            // The app's own type of what is in front: the SwiftUI view read from the hosting controller, or the
            // controller's own class. A system class that says nothing ("UIViewController", a hosting controller of
            // `AnyView`) is not a name for a screen.
            let own = event.refs?.first?.ownTypes.first
            let type = own ?? event.detail ?? ""
            let generic = type == "UIViewController" || type.contains("HostingController") || type.hasPrefix("SwiftUI.")
            all[index].text = screenName(
                event.title, type: type, heading: event.heading ?? "", top: event.top ?? "",
                tapped: tap.flatMap { all[index].time - $0.time <= 5 ? $0.label : nil } ?? "", selected: event.selected ?? "",
                system: own == nil && generic && event.refs != nil)
            if let own { all[index].detail = own }
            tap = nil
        }
        return all.count > limit ? Array(all.suffix(limit)) : all
    }

    /// What to call a screen: its navigation title, or else its type without the module (the app's SwiftUI view or view
    /// controller: the same name every time the screen shows). Only when the type is a system class that says nothing
    /// (`system`) is the name read off the screen, from the surest to the least: its accessibility heading, the title of
    /// a bar the app draws itself, what was tapped to get to it, the section chosen in the bar at the bottom. With none
    /// it is empty, and whoever shows it says "untitled".
    static func screenName(
        _ title: String, type: String, heading: String = "", top: String = "", tapped: String = "", selected: String = "",
        system: Bool = false
    ) -> String {
        // The name of an image asset ("arrowLeftIcon", "ic_back") is what a back button is called, not where it leads.
        let asset = !tapped.contains(" ") && tapped.range(of: #"[a-z][A-Z]|_"#, options: .regularExpression) != nil
        let cut = tapped.count > 48 ? String(tapped.prefix(47)) + "…" : tapped
        if !title.isEmpty { return title }
        // Guesses, all of them: a heading can be the one of a section, a tap can also close a screen, and a pushed
        // screen can keep the bar at the bottom with the section it came from.
        if system { return [heading, top, asset ? "" : cut, selected].first { !$0.isEmpty } ?? "" }
        var name = type
        if type.contains("UIHostingController<"),
            let match = type.range(of: #"(?<![\w.])(?!SwiftUI\.|Swift\.)[A-Za-z_]\w*\.[A-Za-z_][\w.]*"#, options: .regularExpression)
        {
            name = String(type[match])
        }
        name = String(name.prefix { $0 != "<" })
        return name.split(separator: ".").last.map(String.init) ?? type
    }

    /// The same id every time for what came before the first screen, so its section keeps its state.
    static let beforeID = UUID(uuid: (0xC0, 0xDE, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 2))

    /// The same id every time, so the crash stays selected while the list is rebuilt around it.
    static let crashID = UUID(uuid: (0xC0, 0xDE, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 1))

    static func matches(_ item: Item, kinds: Set<String>, onlyFailed: Bool, search: String) -> Bool {
        // A screen is always kept while it has something under it; the caller drops the empty ones.
        (kinds.isEmpty || kinds.contains(item.kind)) && (!onlyFailed || item.failed)
            && (search.isEmpty || item.text.localizedCaseInsensitiveContains(search)
                || detail(item, point: true).localizedCaseInsensitiveContains(search) || item.what.localizedCaseInsensitiveContains(search))
    }

    /// Splits the timeline at every screen. With a filter on, a screen stays as the heading of what matched under it
    /// and goes away when nothing did, unless screens themselves were asked for.
    static func groups(_ items: [Item], kinds: Set<String> = [], onlyFailed: Bool = false, search: String = "") -> [Group] {
        var result: [Group] = []
        // Pauses are measured on the whole timeline, so a filter never invents one between two things it kept.
        var previous: Double?
        var gap = 0.0
        let timing = timings(items)
        for var item in items {
            if let previous, item.time - previous >= pause { gap = item.time - previous }
            previous = item.time
            if item.kind == "screen" {
                item.gap = gap
                gap = 0
                result.append(Group(screen: item, items: [], timing: timing[item.id] ?? Timing()))
                continue
            }
            if result.isEmpty { result.append(Group(screen: nil, items: [])) }
            result[result.count - 1].counts[isRequest(item) ? "request" : item.kind, default: 0] += 1
            if item.failed { result[result.count - 1].counts["failed", default: 0] += 1 }
            if matches(item, kinds: kinds, onlyFailed: onlyFailed, search: search) {
                item.gap = gap
                gap = 0
                result[result.count - 1].items.append(item)
            }
        }
        let filtering = !kinds.isEmpty || onlyFailed || !search.isEmpty
        return result.filter { group in
            guard group.items.isEmpty else { return true }
            guard let screen = group.screen else { return false }
            return !filtering || (kinds.contains("screen") && matches(screen, kinds: kinds, onlyFailed: onlyFailed, search: search))
        }
    }

    /// Whether a tap has nothing but its place to be called by: two bare numbers do not say what they are.
    static func isPoint(_ item: Item) -> Bool { item.what == "tap" && item.text.wholeMatch(of: /-?\d+, -?\d+/) != nil }

    /// What an item says in plain English: the words for a command's output and for what is copied.
    static func plain(_ item: Item) -> String {
        switch item.what {
        case "tap": "Tapped \(item.text.isEmpty ? "a number key" : isPoint(item) ? "at " + item.text : item.text)"
        case "swipe": "Swiped \(item.text)"
        case "typing": "Typed in \(item.text.isEmpty ? "a text field" : item.text)"
        case "return": "Pressed Return" + (item.text.isEmpty ? "" : " in \(item.text)")
        case "launch": "The app launched"
        case "active": "The app became active"
        case "inactive": "The app became inactive"
        case "background": "The app went to the background"
        case "foreground": "The app came back to the foreground"
        case "memory": "Memory warning"
        case "terminate": "The app was closed"
        case "crash": "The app crashed: \(item.text)"
        case "hang": "The app froze for \(FlowRunBar.duration(item.took))" + (item.text.isEmpty ? "" : " in \(item.text)")
        case "action": "From Simulacro: \(item.text)"
        case "mark": "Mark \(item.number)" + (item.text.isEmpty ? "" : ": \(item.text)")
        case "screen": item.text.isEmpty ? "Untitled screen" : item.text
        default: isRequest(item) ? "\(item.what) \(item.text)" : item.text
        }
    }

    /// Made once: a list asks for the time of every row it draws.
    private static let clockFormat = {
        let format = DateFormatter()
        format.locale = Locale(identifier: "en_US_POSIX")
        format.dateFormat = "HH:mm:ss.SSS"
        format.timeZone = .autoupdatingCurrent
        return format
    }()
    static func clock(_ time: Double) -> String { clockFormat.string(from: Date(timeIntervalSince1970: time)) }

    /// The timeline as text for an agent, fixed English. Requests carry no query, headers or bodies; of the logs only
    /// the errors go, because an app prints whatever it likes there, keys included.
    static func text(_ groups: [Group], cut: Bool = false) -> String {
        var lines: [String] = []
        for (index, group) in groups.enumerated() {
            if group.gap >= pause { lines.append("  (\(FlowRunBar.duration(group.gap)) with nothing happening)") }
            let times = [
                group.timing.stay.map { "on screen \(FlowRunBar.duration($0))" },
                group.timing.ready.map { "ready in about \(FlowRunBar.duration($0))" },
            ].compactMap { $0 }.joined(separator: ", ")
            // Of a part of the run (`stretch`), the first screen is only where it starts: its times would be made up.
            let known = cut && index == 0 ? "" : times
            lines.append(
                group.screen.map {
                    "Screen: \(plain($0))" + ($0.detail.isEmpty ? "" : "  (\($0.detail))") + (known.isEmpty ? "" : "  [\(known)]")
                } ?? "Before the first screen")
            for item in group.items where !ordinary(item) {
                if item.gap >= pause { lines.append("  (\(FlowRunBar.duration(item.gap)) with nothing happening)") }
                let said = Self.detail(item, point: true)
                let detail = item.kind == "log" || said.isEmpty ? "" : "  \(said)"
                lines.append("  \(clock(item.time))  \(item.kind)\t\(plain(item).replacingOccurrences(of: "\n", with: " "))\(detail)")
            }
        }
        return lines.joined(separator: "\n")
    }

    /// The part of a run a mark opens: from it to the next mark (or the end), under the screen that was showing, so
    /// that what is copied says where it happened. Empty when the mark is not there.
    static func stretch(_ items: [Item], from mark: UUID) -> [Item] {
        guard let start = items.firstIndex(where: { $0.id == mark && $0.kind == "mark" }) else { return [] }
        let end = items[(start + 1)...].firstIndex { $0.kind == "mark" } ?? items.endIndex
        // The screen is there to say where, not when: it takes the mark's time, or the hour it had been showing
        // would read as a pause before the mark.
        var screen = items[..<start].last { $0.kind == "screen" }
        screen?.time = items[start].time
        return (screen.map { [$0] } ?? []) + items[start..<end]
    }

    /// The touches a mark stands for when a flow is cut by it: the first one after it, and the last one before it.
    static func touches(around mark: UUID, in items: [Item]) -> (after: UUID?, before: UUID?) {
        guard let at = items.firstIndex(where: { $0.id == mark }) else { return (nil, nil) }
        return (items[(at + 1)...].first { $0.kind == "touch" }?.id, items[..<at].last { $0.kind == "touch" }?.id)
    }

    /// What the panel did, as one line to add to the session of the app it was done to. `simctl`'s own words, minus
    /// the device: "openurl myapp://cart", "ui appearance dark".
    // ponytail: the words as they are, not a sentence per action; write sentences if they turn out hard to read.
    static func action(_ arguments: [String]) -> String? {
        let words = arguments.filter { $0 != "booted" }
        // Reading the state is not doing something.
        guard let first = words.first, !["list", "listapps", "get_app_container", "io", "spawn"].contains(first),
            !(first == "ui" && words.count < 3)
        else { return nil }
        return String(words.joined(separator: " ").prefix(300))
    }

    /// The line itself, as the library writes its own.
    static func line(app: String, kind: String, title: String, detail: String = "", at time: Double = Date().timeIntervalSince1970) -> Data?
    {
        var data = try? JSONSerialization.data(withJSONObject: [
            "app": app, "time": time, "event": ["kind": kind, "title": title, "detail": detail],
        ])
        data?.append(UInt8(ascii: "\n"))
        return data
    }

    /// Names a mark already left, or takes its name away. The date of a session file says when its run ended, so the one
    /// of a run that is over is put back.
    static func rename(_ mark: Item, to name: String, app: String, in url: URL, running: Bool) {
        let name = name.split(whereSeparator: \.isNewline).joined(separator: " ").trimmingCharacters(in: .whitespaces)
        guard mark.kind == "mark", name != mark.text,
            let line = line(app: app, kind: "rename", title: String(name.prefix(200)), detail: "\(mark.time)")
        else { return }
        let date = running ? nil : try? FileManager.default.attributesOfItem(atPath: url.path)[.modificationDate]
        append(line, to: url)
        if let date { try? FileManager.default.setAttributes([.modificationDate: date], ofItemAtPath: url.path) }
    }

    /// Adds a line to a session file in one write. The library has the same file open with O_APPEND, so lines do not mix.
    static func append(_ line: Data, to url: URL) {
        let file = open(url.path, O_WRONLY | O_APPEND)
        guard file >= 0 else { return }
        defer { close(file) }
        _ = line.withUnsafeBytes { write(file, $0.baseAddress, $0.count) }
    }
}
