import XCTest

@testable import Simulacro

/// Saved sessions: reading them, filtering them, exporting them.
final class SessionTests: XCTestCase {
    private let session = """
        {"session":{"app":"com.example.app","name":"Example","pid":1,"start":1000}}
        {"app":"a","time":1,"method":"GET","url":"https://api.example.com/users?id=7","status":200,"ms":12,"requestHeaders":{},"requestBody":"","responseHeaders":{},"responseBody":"{}","error":""}
        {"app":"a","time":2,"console":{"level":"app","message":"hello","page":""}}
        {"app":"a","time":3,"method":"POST","url":"https://api.example.com/payments","status":500,"ms":40,"requestHeaders":{},"requestBody":"","responseHeaders":{},"responseBody":"","error":""}
        {"app":"a","time":4,"console":{"level":"error","message":"network failure","page":"","origin":"com.apple.network · connection"}}
        {"app":"a","time":5,"console":{"level":"log","message":"from the web","page":"https://example.com"}}
        {"app":"a","time":6,"method":"GET","url":"https://does-not-exist.invalid/","status":0,"ms":3,"requestHeaders":{},"requestBody":"","responseHeaders":{},"responseBody":"","error":"offline"}
        """

    /// With an app that never ran connected, the monitor showed the latest run of any other as if it were its own.
    func testAnAppWithNoSessionShowsNone() {
        let new = URL(filePath: "/new")
        let old = URL(filePath: "/old")
        let phone = URL(filePath: "/phone")
        let sessions = [(url: phone, app: "a", device: "D"), (url: new, app: "a", device: ""), (url: old, app: "b", device: "")]
        let viewed = { (pinned: URL?, app: String, device: String) in
            PanelModel.viewed(pinned: pinned, app: app, device: device, sessions: sessions)
        }
        XCTAssertEqual(viewed(nil, "b", ""), old)
        XCTAssertNil(viewed(nil, "c", ""))
        XCTAssertEqual(viewed(nil, "", ""), new)
        XCTAssertNil(viewed(nil, "b", "D"), "the run is the simulator's, not the iPhone's")
        XCTAssertEqual(viewed(nil, "a", "D"), phone)
        XCTAssertEqual(viewed(nil, "a", ""), new)
        XCTAssertEqual(viewed(old, "a", "D"), old)
        XCTAssertEqual(viewed(URL(filePath: "/gone"), "a", ""), new)
    }

    func testSessionHeaderIsReadFromTheFirstLine() throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".jsonl")
        try session.write(to: file, atomically: true, encoding: .utf8)
        defer { try? FileManager.default.removeItem(at: file) }
        let read = try XCTUnwrap(Session(url: file))
        XCTAssertEqual(read.app, "com.example.app")
        XCTAssertEqual(read.name, "Example")
        XCTAssertEqual(read.start, Date(timeIntervalSince1970: 1000))
    }

    /// Made with Flutter or native: from the bundle, from the session's header, and native for a header that says nothing.
    func testKindOfApp() throws {
        let bundle = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: bundle) }
        try FileManager.default.createDirectory(at: bundle, withIntermediateDirectories: true)
        XCTAssertEqual(AppKind(bundle: bundle), .native)
        try FileManager.default.createDirectory(
            at: bundle.appendingPathComponent("Frameworks/Flutter.framework"), withIntermediateDirectories: true)
        XCTAssertEqual(AppKind(bundle: bundle), .flutter)
        for (said, kind) in [(#","kind":"flutter""#, AppKind.flutter), (#","kind":"native""#, .native), ("", .native)] {
            let file = bundle.appendingPathComponent("one.jsonl")
            try Data(#"{"session":{"app":"a.b","name":"B","pid":1,"start":1\#(said)}}"#.utf8).write(to: file)
            let session = try XCTUnwrap(Session(url: file))
            XCTAssertEqual(session.kind, kind)
            XCTAssertEqual(session.kind.takesMocks, kind == .native)
        }
    }

    func testFileWithoutHeaderIsNotASession() throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".jsonl")
        try "this is not JSON\n".write(to: file, atomically: true, encoding: .utf8)
        defer { try? FileManager.default.removeItem(at: file) }
        XCTAssertNil(Session(url: file))
    }

    func testRequestNumbersSurviveFiltering() {
        // The number is used later for `request <no.>`: it must not change when filtering.
        XCTAssertEqual(CLI.select(from: session, [:], key: "url").map(\.0), [1, 2, 3])
        XCTAssertEqual(CLI.select(from: session, ["errors": "1"], key: "url").map(\.0), [2, 3])
        XCTAssertEqual(CLI.select(from: session, ["filter": "PAYMENTS"], key: "url").map(\.0), [2])
        XCTAssertEqual(CLI.select(from: session, ["last": "1"], key: "url").map(\.0), [3])
    }

    func testLogsHideSystemNoiseUnlessAsked() {
        let message = { (options: [String: String]) in
            CLI.select(from: self.session, options, key: "console").compactMap {
                ($0.1["console"] as? [String: Any])?["message"] as? String
            }
        }
        XCTAssertEqual(message([:]), ["hello", "from the web"])
        XCTAssertEqual(message(["source": "system"]), ["network failure"])
        XCTAssertEqual(message(["source": "web"]), ["from the web"])
        XCTAssertEqual(message(["source": "system", "errors": "1"]), ["network failure"])
    }

    func testConsoleEntryKind() throws {
        let kind = { (json: String) in try JSONDecoder().decode(ConsoleEntry.self, from: Data(json.utf8)).kind }
        XCTAssertEqual(try kind(#"{"app":"a","time":1,"console":{"level":"app","message":"m","page":""}}"#), "app")
        XCTAssertEqual(try kind(#"{"app":"a","time":1,"console":{"level":"log","message":"m","page":"https://x.y"}}"#), "web")
        XCTAssertEqual(
            try kind(#"{"app":"a","time":1,"console":{"level":"info","message":"m","page":"","origin":"com.apple.UIKit · x"}}"#), "system")
        XCTAssertEqual(
            try kind(#"{"app":"a","time":1,"console":{"level":"info","message":"m","page":"","origin":"com.example · network"}}"#), "app")
    }

    func testOriginIdsHaveALabelKeyAndAnEnglishName() {
        // The ids are state; the label comes from a key and exported text uses the English name.
        XCTAssertEqual(ConsoleEntry.origins.map(\.id), ["appweb", "app", "web", "system", "errors", "all"])
        XCTAssertEqual(ConsoleEntry.originKey("system"), "common.system")
        XCTAssertEqual(ConsoleEntry.originKey("appweb"), "monitor.app_web")
        XCTAssertEqual(ConsoleEntry.originName("appweb"), "App & Web")
    }

    func testExportTakesTheWholeSessionWithTheChosenFilter() {
        let lines = { (origin: String, filter: String) in
            ConsoleEntry.export(session: self.session, origin: origin, filter: filter).split(separator: "\n").map(String.init)
        }
        XCTAssertEqual(lines("all", "").count, 3)
        XCTAssertEqual(lines("appweb", "").count, 2)
        XCTAssertEqual(lines("errors", ""), lines("system", ""))
        XCTAssertEqual(lines("all", "WEB").count, 1)
        XCTAssertTrue(
            lines("system", "")[0].hasSuffix("[SYSTEM] [error] network failure  (com.apple.network · connection)"), lines("system", "")[0])
        XCTAssertNotNil(
            lines("app", "")[0].range(
                of: #"^\d{4}-\d{2}-\d{2} \d{2}:\d{2}:\d{2}\.\d{3} \[APP\] \[app\] hello$"#, options: .regularExpression))
    }

    func testSessionIsRunningOnlyWhileItsOwnProcessLives() {
        let me = getpid()
        XCTAssertTrue(Session.alive(pid: me, since: Date()))
        // Same pid, but the session predates the process: the pid was reused, it is not the same run.
        XCTAssertFalse(Session.alive(pid: me, since: Date(timeIntervalSinceNow: -30 * 86400)))
        XCTAssertFalse(Session.alive(pid: 99_999_999, since: Date()))
    }

    func testAnEmptyTabSaysWhyAndANewRecordingGetsAFreeName() {
        XCTAssertEqual(ConnectHint.state(app: "a", physical: true, connected: false), "device")
        XCTAssertEqual(ConnectHint.state(app: "a", physical: true, connected: true), "waiting", "its logs are on their way")
        XCTAssertEqual(ConnectHint.state(app: "", physical: false, connected: false), "no_app")
        XCTAssertEqual(ConnectHint.state(app: "a", physical: false, connected: false), "not_connected")
        XCTAssertEqual(ConnectHint.state(app: "a", physical: false, connected: true), "waiting")
        XCTAssertEqual(Flow.freeName("Flow", taken: []), "Flow")
        XCTAssertEqual(Flow.freeName("Flow", taken: ["Flow", "Flow 2"]), "Flow 3")
        XCTAssertEqual(Flow.freeName("Flow", taken: ["flow"]), "Flow 2")
    }

    func testACrashReportIsReadIntoWhatHappenedAndWhere() throws {
        let body: [String: Any] = [
            "pid": 4593, "captureTime": "2026-12-19 01:08:11.7557 -0600", "bundleInfo": ["CFBundleIdentifier": "com.example.shop"],
            "exception": ["type": "EXC_BAD_ACCESS", "signal": "SIGSEGV", "subtype": "KERN_INVALID_ADDRESS at 0x0"],
            "threads": [
                ["frames": [["imageOffset": 1, "symbol": "idle", "imageIndex": 0]]],
                [
                    "triggered": true,
                    "frames": [
                        ["imageOffset": 16, "symbol": "swift_getObjectType", "imageIndex": 0],
                        ["imageOffset": 32, "symbol": "Cart.total()", "imageIndex": 1],
                        ["imageOffset": 48, "symbol": "broken", "imageIndex": 9],
                    ],
                ],
            ],
            "usedImages": [
                ["base": 4096, "name": "libswiftCore.dylib", "path": "/usr/lib/swift/libswiftCore.dylib"],
                [
                    "base": 8192, "name": "Shop.debug.dylib",
                    "path": "/Users/USER/Sim/data/Containers/Bundle/Application/ABC/Shop.app/Shop.debug.dylib",
                ],
            ],
        ]
        let json = String(decoding: try JSONSerialization.data(withJSONObject: body), as: UTF8.self)
        let crash = try XCTUnwrap(Crash.parse("{\"bug_type\":\"309\"}\n" + json))
        XCTAssertEqual(crash.app, "com.example.shop")
        XCTAssertEqual(crash.pid, 4593)
        XCTAssertEqual(crash.kind, "EXC_BAD_ACCESS (SIGSEGV)")
        XCTAssertFalse(crash.thrown)
        XCTAssertEqual(crash.frames.map(\.own), [false, true, false])  // an image index out of range is not a crash of ours
        XCTAssertEqual(crash.culprits.first?.symbol, "Cart.total()")
        XCTAssertEqual(crash.culprits.first?.address, 8192 + 31)  // a return address: one back, to stay on the calling line
        XCTAssertEqual(crash.frames.first?.address, 4096 + 16)
        XCTAssertEqual(crash.blamed?.symbol, "swift_getObjectType")
        XCTAssertEqual(crash.culprits.first?.path.hasPrefix(NSHomeDirectory() + "/Sim/"), true)  // the report says /Users/USER
        XCTAssertEqual(crash.headline, "EXC_BAD_ACCESS (SIGSEGV): KERN_INVALID_ADDRESS at 0x0")
        XCTAssertEqual(crash.at.timeIntervalSince1970, 1_797_664_091.7557, accuracy: 0.01)
        XCTAssertTrue(crash.text().contains("  * Shop.debug.dylib  Cart.total()"))
        // Not a report, a report of something that is not an app, and one cut short.
        XCTAssertNil(Crash.parse("nothing"))
        XCTAssertNil(Crash.parse("{}\n{\"pid\": 1}"))
        XCTAssertNil(Crash.parse("{}\n" + json.dropLast(20)))
    }

    func testTheLastWordsOfAnAppAreItsExceptionOrFatalError() {
        let thrown =
            "*** Terminating app due to uncaught exception 'NSInvalidArgumentException', reason: 'cannot be added'\n*** First throw call stack:\n(0x1)"
        XCTAssertEqual(Crash.lastWords(["hello", thrown, "later"]), "NSInvalidArgumentException: cannot be added")
        XCTAssertEqual(Crash.lastWords(["Shop/Cart.swift:12: Fatal error: Index out of range\n"]), "Fatal error: Index out of range")
        XCTAssertEqual(Crash.lastWords(["hello"]), "")
        XCTAssertEqual(Flow.crashed("Flow stopped at line 3: tap Pay\n\(Flow.crashNote)Fatal error: x\nReport: /a.ips"), "Fatal error: x")
        XCTAssertNil(Flow.crashed("Flow stopped at line 3: tap Pay"))
    }

    /// What the Activity list draws: ordinary logs folded, pauses said, counts of the whole screen, and what followed a tap.
    func testTwoRunsAreCompared() throws {
        func request(_ method: String, _ url: String, _ status: Int, _ ms: Int, mocked: Bool = false) throws -> NetEntry {
            try JSONDecoder().decode(
                NetEntry.self,
                from: Data(
                    """
                    {"app":"a","method":"\(method)","url":"\(url)","time":1,"status":\(status),"ms":\(ms),"requestHeaders":{},\
                    "requestBody":"","responseHeaders":{},"responseBody":"","error":"","mocked":\(mocked)}
                    """.utf8))
        }
        // The parts of a path that are an id are one; the query never counts; a word stays.
        XCTAssertEqual(
            try Compare.key(request("GET", "https://x.example/trips/41/rating?token=abc", 200, 1)), "GET x.example/trips/{id}/rating")
        XCTAssertEqual(
            try Compare.key(request("GET", "https://x.example/u/3F2504E0-4F89-11D3-9A0C-0305E82C3301", 200, 1)), "GET x.example/u/{id}")
        XCTAssertEqual(try Compare.key(request("GET", "https://x.example/users/rene/v2", 200, 1)), "GET x.example/users/rene/v2")
        XCTAssertEqual(try Compare.key(request("GET", "https://x.example", 200, 1)), "GET x.example/")

        let before = Compare.Run(
            title: "old",
            requests: try [
                request("GET", "https://x.example/trips/41", 200, 100), request("POST", "https://x.example/pay", 200, 100),
                request("GET", "https://x.example/old", 200, 5), request("GET", "https://x.example/slow", 200, 300),
                request("GET", "https://x.example/tiny", 200, 3), request("GET", "https://x.example/broken", 500, 10),
                request("GET", "https://x.example/poll", 200, 10), request("GET", "https://x.example/code", 200, 10),
            ], screens: ["Home", "Cart", "Home", ""])
        let after = Compare.Run(
            title: "new",
            requests: try [
                request("GET", "https://x.example/trips/57", 200, 110), request("POST", "https://x.example/pay", 500, 90, mocked: true),
                request("GET", "https://x.example/new", 200, 5), request("GET", "https://x.example/slow", 200, 900),
                request("GET", "https://x.example/tiny", 200, 9), request("GET", "https://x.example/broken", 200, 10),
                request("GET", "https://x.example/code", 204, 10),
            ] + (0..<4).map { _ in try request("GET", "https://x.example/poll", 200, 10) }, screens: ["Home", "Offer"], crashed: true)
        let result = Compare.runs(before, after)
        XCTAssertEqual(
            result.changes.map { "\($0.kind) \($0.endpoint)" },
            [
                "failing POST x.example/pay", "fixed GET x.example/broken", "new GET x.example/new", "gone GET x.example/old",
                "status GET x.example/code", "slower GET x.example/slow", "calls GET x.example/poll",
            ])
        XCTAssertEqual(result.same, 2)  // the trip with another id, and the call whose 3 ms became 9
        XCTAssertEqual([result.screensGone, result.screensNew], [["Cart"], ["Offer"]])
        XCTAssertEqual(result.notes, ["crashed_after", "mocked"])
        let text = Compare.text(result, before: before, after: after)
        XCTAssertTrue(
            text.contains(
                "Failing now (1)\n  POST x.example/pay\n    older: 200 · 100 ms · 1 call\n    newer: 500 · 90 ms · 1 call · mocked"))
        XCTAssertTrue(text.contains("Screens only the newer run reached: Offer"))
        XCTAssertFalse(text.contains("token"))

        // The same run, a run with no screens recorded, and a call that fails from its first time.
        XCTAssertEqual(Compare.runs(before, before, same: true), Compare.Result(notes: ["same_run"]))
        var blind = after
        blind.screens = nil
        blind.running = true
        let unseen = Compare.runs(before, blind, otherApp: true)
        XCTAssertEqual(unseen.notes, ["other_app", "no_screens", "running_after", "crashed_after", "mocked"])
        XCTAssertTrue(unseen.screensGone.isEmpty)  // not "every screen is gone"
        let born = Compare.runs(
            Compare.Run(title: "a", requests: []), Compare.Run(title: "b", requests: try [request("GET", "https://x.example/n", 0, 1)]))
        XCTAssertEqual(born.changes.map(\.kind), ["failing"])
        XCTAssertEqual(Compare.side(born.changes[0].after), "no answer · 1 ms · 1 call")
        XCTAssertTrue(
            Compare.text(Compare.runs(before, before), before: before, after: before).contains("No difference found: 8 endpoints"))
    }
}
