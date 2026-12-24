import SwiftUI
import XCTest

@testable import Simulacro

/// The board of a flow: its screenshots, what is known of each screen, and the package it travels in.
final class FlowMapTests: XCTestCase {
    func testFlowMapCardsFollowTheTextNotTheLine() {
        let shots = [
            FlowMap.Shot(text: "tap a", image: "0.png"), FlowMap.Shot(text: "tap b", image: "1.png"),
            FlowMap.Shot(text: "tap a", image: "2.png"), FlowMap.Shot(text: "", image: "3.png"),
        ]
        // A comment added on top moves every line: the screenshots still find their steps, and the repeated one keeps its order.
        let moved = FlowMap.cards(Flow.steps("# note\ntap a\ntap b\ntap a\n"), shots)
        XCTAssertEqual(moved.map(\.line), [2, 3, 4, nil])
        XCTAssertEqual(moved.map(\.shot.image), ["0.png", "1.png", "2.png", "3.png"])
        // A step changed since the run has no screenshot, and the old end is not this flow's end.
        let edited = FlowMap.cards(Flow.steps("tap a\ntap b\ntap c\n"), shots)
        XCTAssertEqual(edited.map(\.shot.image), ["0.png", "1.png"])
        XCTAssertTrue(FlowMap.cards(Flow.steps("tap z"), shots).isEmpty)
    }

    func testFlowMapCenterOfAFrame() {
        XCTAssertEqual(FlowMap.center("24,80 40×40")?.x, 44)
        XCTAssertEqual(FlowMap.center("24,80 40×40")?.y, 100)
        XCTAssertNil(FlowMap.center("nonsense"))
    }

    func testPackageListingIsCheckedBeforeExtracting() {
        XCTAssertNil(FlowMap.check(names: ["Demo/", "Demo/Demo.flow", "Demo/Demo.shots/000.png"], bytes: 1000))
        XCTAssertEqual(FlowMap.check(names: ["Demo/../../.zshrc"], bytes: 10), .unsafePath("Demo/../../.zshrc"))
        XCTAssertEqual(FlowMap.check(names: ["/etc/hosts"], bytes: 10), .unsafePath("/etc/hosts"))
        XCTAssertEqual(FlowMap.check(names: ["a"], bytes: FlowMap.maxBytes + 1), .tooBig)
        XCTAssertEqual(FlowMap.check(names: Array(repeating: "a", count: FlowMap.maxEntries + 1), bytes: 1), .tooBig)
    }

    func testZipTotalIsReadForOneFileToo() {
        XCTAssertEqual(FlowMap.uncompressed("1 file, 3 bytes uncompressed, 3 bytes compressed:  0.0%"), 3)
        XCTAssertEqual(FlowMap.uncompressed("2 files, 7000000 bytes uncompressed, 7 bytes compressed:  0.0%"), 7_000_000)
        XCTAssertEqual(FlowMap.uncompressed("garbage"), Int.max)
    }

    func testImportedFlowSaysWhatIsNotATapOrTyping() {
        XCTAssertEqual(
            FlowMap.unusual("# hi\ntap a\ntype \"x\"\nadd evil.pem\nswipe up\nopen https://example.com\nwait a\nrelaunch b\n"),
            ["add evil.pem", "open https://example.com"])
        XCTAssertEqual(FlowMap.safeName("../../etc/passwd"), "-..-etc-passwd")
        XCTAssertEqual(FlowMap.safeName("  .. "), "Imported")
    }

    func testPackageRoundTripAndHostileArchive() throws {
        let manager = FileManager.default
        let work = manager.temporaryDirectory.appendingPathComponent("simulacro-test-\(UUID().uuidString)")
        defer { try? manager.removeItem(at: work) }
        let source = work.appendingPathComponent("from")
        let target = work.appendingPathComponent("to")
        try manager.createDirectory(at: source, withIntermediateDirectories: true)
        let flow = source.appendingPathComponent("Demo.flow")
        try "tap a\ntap b\n".write(to: flow, atomically: true, encoding: .utf8)
        // One real image, one file that only claims to be one.
        let shots = try XCTUnwrap(FlowMap.reset(for: flow))
        let image = NSImage(size: NSSize(width: 4, height: 4))
        image.lockFocus()
        NSColor.red.drawSwatch(in: NSRect(x: 0, y: 0, width: 4, height: 4))
        image.unlockFocus()
        let png = try XCTUnwrap(
            image.tiffRepresentation.flatMap { NSBitmapImageRep(data: $0)?.representation(using: .png, properties: [:]) })
        try png.write(to: shots.appendingPathComponent("000.png"))
        try Data("#!/bin/sh\necho gotcha\n".utf8).write(to: shots.appendingPathComponent("001.png"))
        // What is known of a screen travels with it, bounded; a file too big to be that is left behind.
        try png.write(to: shots.appendingPathComponent("002.png"))
        let call = FlowMap.Call(method: "GET", host: "h", path: "/p", status: 200, ms: 3)
        FlowMap.save(.init(at: 7, calls: [call], logs: [String(repeating: "x", count: 900)]), for: "000.png", in: shots)
        FlowMap.save(.init(logs: Array(repeating: String(repeating: "y", count: 4000), count: 400)), for: "002.png", in: shots)
        FlowMap(shots: [
            .init(text: "tap a", image: "000.png", x: 1, y: 2), .init(text: "", image: "../001.png"), .init(text: "x", image: "001.png"),
            .init(text: "tap b", image: "002.png"),
        ])
        .save(in: shots)
        let package = work.appendingPathComponent("Demo.flow.zip")
        XCTAssertTrue(FlowMap.export(flow: flow, to: package))

        let first = try FlowMap.importPackage(package, into: target).get()
        XCTAssertEqual(first, FlowMap.Imported(name: "Demo", text: "tap a\ntap b\n", unusual: []))
        let kept = try XCTUnwrap(FlowMap.load(for: target.appendingPathComponent("Demo.flow")))
        // The fake image and the climbing name are left behind.
        XCTAssertEqual(kept.shots, [.init(text: "tap a", image: "000.png", x: 1, y: 2), .init(text: "tap b", image: "001.png")])
        let landed = target.appendingPathComponent("Demo.shots")
        XCTAssertEqual(try manager.contentsOfDirectory(atPath: landed.path).sorted(), ["000.json", "000.png", "001.png", "map.json"])
        XCTAssertEqual(FlowMap.detail("000.png", in: landed), .init(at: 7, calls: [call], logs: [String(repeating: "x", count: 500)]))
        // Exported without the logs: the requests of each screen travel, what the app printed does not.
        let quiet = work.appendingPathComponent("Quiet.flow.zip")
        XCTAssertTrue(FlowMap.export(flow: flow, to: quiet, logs: false))
        let bare = try FlowMap.importPackage(quiet, into: work.appendingPathComponent("quiet")).get()
        XCTAssertEqual(
            FlowMap.detail("000.png", in: work.appendingPathComponent("quiet/\(bare.name).shots")), .init(at: 7, calls: [call], logs: []))
        // A second import never overwrites the first.
        XCTAssertEqual(try FlowMap.importPackage(package, into: target).get().name, "Demo 2")

        // An archive with a link inside: refused whole.
        let hostile = work.appendingPathComponent("hostile")
        try manager.createDirectory(at: hostile.appendingPathComponent("Evil"), withIntermediateDirectories: true)
        try "tap a\n".write(to: hostile.appendingPathComponent("Evil/Evil.flow"), atomically: true, encoding: .utf8)
        try manager.createSymbolicLink(atPath: hostile.appendingPathComponent("Evil/Evil.shots").path, withDestinationPath: "/etc")
        let zip = work.appendingPathComponent("hostile.zip")
        XCTAssertEqual(
            FlowMap.run("/usr/bin/ditto", ["-c", "-k", "--keepParent", hostile.appendingPathComponent("Evil").path, zip.path]).status, 0)
        guard case .failure(.unsafePath) = FlowMap.importPackage(zip, into: target) else { return XCTFail("a link was accepted") }
        XCTAssertFalse(manager.fileExists(atPath: target.appendingPathComponent("Evil.flow").path))
        // Not a zip at all.
        XCTAssertEqual(
            FlowMap.importPackage(flow.deletingLastPathComponent().appendingPathComponent("nothing.zip"), into: target),
            .failure(.unreadable))
    }

    func testBoardShowsARunOfSwipesOnce() {
        let texts = ["tap a", "swipe up 1 2", "swipe up 3 4", "swipe down", "tap b", "swipe up", "tap c", ""]
        let cards = texts.enumerated().map { FlowMap.Card(line: $1.isEmpty ? nil : $0 + 1, shot: .init(text: $1, image: "\($0).png")) }
        let stops = FlowMap.condensed(cards)
        XCTAssertEqual(stops.map(\.card.shot.image), ["0.png", "1.png", "4.png", "5.png", "6.png", "7.png"])
        XCTAssertEqual(stops.map(\.swipes), [0, 3, 0, 1, 0, 0])
    }

    func testBoardPlacesSurviveANewRunAndLinesFaceTheirStart() {
        let old = [
            FlowMap.Shot(text: "tap a", image: "0.png", px: 10, py: 20), FlowMap.Shot(text: "tap b", image: "1.png"),
            FlowMap.Shot(text: "tap a", image: "2.png", px: 30, py: 40),
        ]
        let fresh = ["tap a", "tap new", "tap a"].map { FlowMap.Shot(text: $0, image: "x.png") }
        XCTAssertEqual(FlowMap.placed(fresh, like: old).map(\.px), [10, nil, 30])

        let rect = CGRect(x: 100, y: 100, width: 50, height: 100)
        XCTAssertEqual(FlowMap.link(from: CGPoint(x: 0, y: 0), to: rect).end, CGPoint(x: 95, y: 150))  // from the left: its left side
        XCTAssertEqual(FlowMap.link(from: CGPoint(x: 300, y: 0), to: rect).end, CGPoint(x: 155, y: 150))
        XCTAssertEqual(FlowMap.link(from: CGPoint(x: 120, y: 0), to: rect).end, CGPoint(x: 125, y: 95))  // from above: its top
        XCTAssertEqual(FlowMap.link(from: CGPoint(x: 120, y: 400), to: rect).end, CGPoint(x: 125, y: 205))
    }

    func testBoardNotesReadFromOldMapsAndAreBoundedOnImport() throws {
        // A map written before there were notes still reads.
        let old = try JSONDecoder().decode(FlowMap.self, from: Data(#"{"shots":[{"text":"tap a","image":"0.png"}]}"#.utf8))
        XCTAssertNil(old.stickies)
        let hostile = (0..<300).map {
            FlowMap.Sticky(id: "../x", text: String(repeating: "a", count: 5000), x: -5, y: .infinity + Double($0))
        }
        let sane = try XCTUnwrap(FlowMap.sane(hostile))
        XCTAssertEqual(sane.count, 100)
        XCTAssertEqual(sane[1], FlowMap.Sticky(id: "n1", text: String(repeating: "a", count: 2000), x: 0, y: 0))
        XCTAssertNil(FlowMap.sane([]))
    }

    func testWhatAStepSetsOffBelongsToTheScreenItLedTo() {
        // Screenshots at 10, 20 and 30; the flow began at 5.
        let times = [10.0, 20, 30]
        XCTAssertNil(FlowMap.window(of: 4, in: times, from: 5))  // before the flow
        XCTAssertEqual(FlowMap.window(of: 6, in: times, from: 5), 0)  // loaded the first screen
        XCTAssertEqual(FlowMap.window(of: 10.5, in: times, from: 5), 1)  // set off by the first step: shows on the second
        XCTAssertEqual(FlowMap.window(of: 29.9, in: times, from: 5), 2)
        XCTAssertNil(FlowMap.window(of: 31, in: times, from: 5))  // after the last screenshot
    }

    func testSameScreenIsOneAndAPackagedDetailIsBounded() {
        let a = [UInt8](repeating: 200, count: 1000)
        var counter = a  // a counter changed: a few cells
        for index in 0..<10 { counter[index] = 60 }
        var other = a  // another tab: a third of the screen
        for index in 0..<350 { other[index] = 40 }
        XCTAssertTrue(FlowMap.same(a, counter))
        XCTAssertFalse(FlowMap.same(a, other))
        var scrolled = a  // a list scrolled a little: one cell in twenty
        for index in 0..<50 { scrolled[index] = 100 }
        XCTAssertFalse(FlowMap.same(a, scrolled))
        XCTAssertFalse(FlowMap.same(a, []))
        // Going there and back: the third screenshot is the first screen again.
        XCTAssertEqual(FlowMap.groups([a, other, counter, nil, other]), [0, 1, 0, 3, 1])

        let long = String(repeating: "x", count: 900)
        let hostile = FlowMap.Detail(
            at: .nan,
            elements: (0..<900).map { _ in
                .init(type: long, identifier: long, label: long, value: long, frame: long, traits: long, accessible: true)
            },
            touched: .init(identifier: long, label: long, control: long, code: Array(repeating: long, count: 50)),
            calls: Array(repeating: .init(method: long, host: long, path: long, status: 200, ms: 1), count: 500),
            logs: Array(repeating: long + long, count: 500))
        let sane = FlowMap.sane(hostile)
        XCTAssertEqual([sane.elements.count, sane.calls.count, sane.logs.count, sane.touched?.code.count ?? 0], [400, 100, 60, 12])
        XCTAssertEqual(
            [sane.elements[0].label.count, sane.elements[0].frame.count, sane.calls[0].method.count, sane.logs[0].count],
            [300, 60, 16, 500])
        XCTAssertEqual(sane.at, 0)

        let report = FlowMap.report(
            name: "Demo",
            stops: [
                (
                    "tap a",
                    .init(
                        elements: [
                            .init(
                                type: "UIButton", identifier: "a", label: "", value: "", frame: "0,0 20×20", traits: "button",
                                accessible: true)
                        ],
                        touched: .init(identifier: "a", label: "", control: "UIButton", code: ["touchUpInside → A.b — A.swift:3"]),
                        calls: [.init(method: "GET", host: "h", path: "/p", status: 0, ms: 12)])
                ), ("end of the flow", nil),
            ].map {
                FlowMap.Stop(title: $0.0, screen: $0.1 == nil ? nil : "Sign in", note: $0.1 == nil ? nil : "First\nsecond", detail: $0.1)
            })
        XCTAssertTrue(report.contains("Step 1: tap a\n  Screen: Sign in\n  Note: First\n        second"))
        XCTAssertTrue(report.contains("Step 2: end of the flow\n  (nothing recorded"))
        XCTAssertTrue(report.contains("ERR GET h/p 12 ms"))
        XCTAssertTrue(report.contains("Tapped here: no accessibility label, a, UIButton"))
        XCTAssertTrue(report.contains("touchUpInside → A.b — A.swift:3"))
        XCTAssertTrue(report.contains("(nothing recorded: run the flow with --map)"))
    }

    func testAFlowThatStopsKeepsTheMapOfItsLastWholeRun() throws {
        let manager = FileManager.default
        let work = manager.temporaryDirectory.appendingPathComponent("simulacro-test-\(UUID().uuidString)")
        defer { try? manager.removeItem(at: work) }
        try manager.createDirectory(at: work, withIntermediateDirectories: true)
        let flow = work.appendingPathComponent("Demo.flow")
        func run(_ text: String, finished: Bool) throws {
            let staged = try XCTUnwrap(FlowMap.staging(for: flow))
            FlowMap(shots: [.init(text: text, image: "000.png")]).save(in: staged)
            FlowMap.settle(staged, for: flow, finished: finished)
            XCTAssertFalse(manager.fileExists(atPath: staged.path))
        }
        try run("half", finished: false)  // no map yet: half a run is kept
        XCTAssertEqual(FlowMap.load(for: flow)?.shots.first?.text, "half")
        try run("whole", finished: true)
        XCTAssertEqual(FlowMap.load(for: flow)?.shots.first?.text, "whole")
        try run("stopped", finished: false)  // the whole one stays
        XCTAssertEqual(FlowMap.load(for: flow)?.shots.first?.text, "whole")
    }

    func testSessionLinesAreSharedOutAmongScreensByTime() throws {
        let manager = FileManager.default
        let folder = manager.temporaryDirectory.appendingPathComponent("simulacro-test-\(UUID().uuidString)")
        defer { try? manager.removeItem(at: folder) }
        try manager.createDirectory(at: folder, withIntermediateDirectories: true)
        let now = Date().timeIntervalSince1970
        func line(_ fields: [String: Any]) -> String {
            String(decoding: (try? JSONSerialization.data(withJSONObject: fields)) ?? Data(), as: UTF8.self)
        }
        let lines = [
            line(["app": "a", "time": now + 1.5, "ms": 1000, "method": "GET", "url": "https://x.test/one?token=1", "status": 200]),
            line([
                "app": "a", "time": now + 3, "ms": 100, "method": "POST", "url": "https://x.test/two", "status": 500,
                "requestHeaders": [:], "requestBody": "", "responseHeaders": [:], "responseBody": "{}", "error": "",
            ]),
            line(["app": "other", "time": now + 3, "ms": 100, "method": "GET", "url": "https://x.test/no", "status": 200]),
            line(["app": "a", "time": now - 5, "ms": 1, "method": "GET", "url": "https://x.test/before", "status": 200]),
        ]
        try lines.joined(separator: "\n").write(to: folder.appendingPathComponent("s.jsonl"), atomically: true, encoding: .utf8)
        var details = [
            "a.png": FlowMap.Detail(at: now + 2, elements: [], calls: [], logs: []),
            "b.png": FlowMap.Detail(at: now + 10, elements: [], calls: [], logs: []),
        ]
        FlowMap.fill(&details, images: ["a.png", "b.png"], began: now, bundle: "a", in: folder)
        XCTAssertEqual(details["a.png"]?.calls.map(\.path), ["/one"])  // where it started, and without its query
        XCTAssertEqual(details["b.png"]?.calls.map(\.path), ["/two"])
        XCTAssertNotNil(details["b.png"]?.calls.first?.at)
        // The call of a screen leads back to the whole request: by its moment, or by what it called in an older map.
        var call = try XCTUnwrap(details["b.png"]?.calls.first)
        XCTAssertEqual(FlowMap.entry(of: call, in: folder)?.url, "https://x.test/two")
        call.at = nil
        XCTAssertEqual(FlowMap.entry(of: call, in: folder)?.status, 500)
        call.path = "/gone"
        XCTAssertNil(FlowMap.entry(of: call, in: folder))
    }

    func testTheBoardFollowsTheStepThatIsRunning() {
        let steps = Flow.steps("tap a\nswipe up\nswipe up\ntap b\ntap new\ntap c")
        // Stops: tap a (1), the run of swipes (2), tap b (4), tap c (6) and the end; "tap new" has no screenshot yet.
        let lines: [Int?] = [1, 2, 4, 6, nil]
        XCTAssertNil(FlowMap.runningStop(step: 0, steps: steps, lines: lines))
        XCTAssertEqual(FlowMap.runningStop(step: 1, steps: steps, lines: lines), 0)
        XCTAssertEqual(FlowMap.runningStop(step: 3, steps: steps, lines: lines), 1)  // the second swipe: still that stop
        XCTAssertEqual(FlowMap.runningStop(step: 5, steps: steps, lines: lines), 2)  // no stop of its own: the one before
        XCTAssertEqual(FlowMap.runningStop(step: 6, steps: steps, lines: lines), 3)
        XCTAssertEqual(FlowMap.runningStop(step: 99, steps: steps, lines: lines), 3)  // a nested flow printed more lines
        XCTAssertNil(FlowMap.runningStop(step: 1, steps: [], lines: lines))
        XCTAssertNil(FlowMap.runningStop(step: 1, steps: steps, lines: []))
    }

    func testTheBoardLaysOutScreensAndTakesLinesAroundThem() {
        let step = { (text: String, image: String, x: Double?, y: Double?) in FlowMap.Shot(text: text, image: image, x: x, y: y) }
        let shots = [step("tap a", "0", 201, 437), step("tap b", "1", nil, nil), step("tap c", "2", nil, nil), step("", "3", nil, nil)]
        let cards = FlowMap.cards(Flow.steps("tap a\ntap b\ntap c\n"), shots)
        // The last screen is the first one again.
        let grey = { (value: UInt8) in [UInt8](repeating: value, count: 24 * 45) }
        let signatures = ["0": grey(10), "1": grey(120), "2": grey(230), "3": grey(10)]
        let layout = FlowBoardLayout(cards, signatures: signatures, pictures: [:], distinct: true, zoom: 1)
        XCTAssertEqual(layout.screenOf, [0, 1, 2, 0])
        XCTAssertEqual(layout.nodes, [0, 1, 2])
        XCTAssertEqual(layout.members[0], [0, 3])
        XCTAssertLessThan(layout.screen(0).maxX, layout.screen(1).minX, "in a row, not on top of each other")
        // A tap in the middle of the screen is in the middle of its card.
        XCTAssertEqual(layout.touch(0)?.x ?? 0, layout.screen(0).midX, accuracy: 0.5)
        XCTAssertNil(layout.touch(1))
        // From the third screen back to the first, the second is in the way: that line goes around it.
        XCTAssertEqual(layout.edges.map(\.step), [0, 1, 2])
        XCTAssertEqual(layout.edges.map(\.lane), [nil, nil, 0])
        // Off, every step has its own card.
        XCTAssertEqual(FlowBoardLayout(cards, signatures: signatures, pictures: [:], distinct: false, zoom: 1).nodes, [0, 1, 2, 3])
        // A drag moves only its screen, and never off the top or the left.
        let moved = FlowBoardLayout(
            cards, signatures: signatures, pictures: [:], distinct: true, zoom: 1, drag: ("1", CGSize(width: -9999, height: 50)))
        XCTAssertEqual(moved.origin(1), CGPoint(x: 0, y: 50))
        XCTAssertEqual(moved.origin(2), layout.origin(2))
    }

    /// A flow kept in a repository brings its own map: an image outside its folder would travel in the exported package.
    func testAMapNamesOnlyImagesOfItsOwnFolder() throws {
        let files = FileManager.default
        let work = files.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? files.removeItem(at: work) }
        let flow = work.appendingPathComponent("Demo.flow")
        let shots = FlowMap.folder(for: flow)
        try files.createDirectory(at: shots, withIntermediateDirectories: true)
        try "tap a\n".write(to: flow, atomically: true, encoding: .utf8)
        let names = ["../secret.txt", "/etc/hosts", "..", ".hidden", "", "001.png"]
        FlowMap(shots: names.map { .init(text: "tap a", image: $0) }).save(in: shots)
        XCTAssertEqual(FlowMap.load(for: flow)?.shots.map(\.image), ["001.png"])
    }

    func testANumberNoScreenHasIsNotAFrame() {
        XCTAssertEqual(Audit.rect("16,668 370×52"), CGRect(x: 16, y: 668, width: 370, height: 52))
        for frame in ["0,0 1e300×10", "inf,0 10×10", "0,nan 10×10", "0,0 -inf×10"] {
            XCTAssertNil(Audit.rect(frame), frame)
            XCTAssertNil(Audit.size(frame), frame)
        }
    }
}
