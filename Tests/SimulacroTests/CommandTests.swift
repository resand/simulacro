import XCTest

@testable import Simulacro

/// The terminal command, its server for agents and the check of the set-up.
final class CommandTests: XCTestCase {
    /// The install command runs through `sh` (and through AppleScript as root): a path must stay one word.
    /// The guide goes into folders that belong to other tools: only links are touched, never what someone put there.
    func testAgentGuideOnlyTouchesItsOwnLink() throws {
        let files = FileManager.default
        let home = files.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? files.removeItem(at: home) }
        let source = home.appendingPathComponent("App/skills/simulacro")
        try files.createDirectory(at: source, withIntermediateDirectories: true)
        let folder = home.appendingPathComponent("new/skills").path  // an agent that never had one
        func state() -> AgentGuide.State { AgentGuide.state(in: folder, source: source) }

        XCTAssertEqual(state(), .missing)
        try AgentGuide.install(in: folder, source: source)
        XCTAssertEqual(state(), .installed)
        try AgentGuide.remove(from: folder, source: source)
        XCTAssertEqual(state(), .missing)
        XCTAssertTrue(files.fileExists(atPath: source.path))

        // A link to a copy that is gone is replaced; a real folder is not.
        let link = AgentGuide.link(in: folder)
        try files.createSymbolicLink(atPath: link.path, withDestinationPath: "/gone/simulacro")
        XCTAssertEqual(state(), .other)
        try AgentGuide.install(in: folder, source: source)
        XCTAssertEqual(state(), .installed)
        try AgentGuide.remove(from: folder, source: source)
        try files.createDirectory(at: link, withIntermediateDirectories: true)
        XCTAssertEqual(state(), .taken)
        XCTAssertThrowsError(try AgentGuide.install(in: folder, source: source))
        XCTAssertThrowsError(try AgentGuide.remove(from: folder, source: source))
        XCTAssertTrue(files.fileExists(atPath: link.path))
    }

    func testCommandLinkQuotesPathsForTheShell() {
        XCTAssertEqual(CommandLink.quoted("/Apps/My App.app/x"), "'/Apps/My App.app/x'")
        XCTAssertEqual(CommandLink.quoted("it's"), "'it'\\''s'")
    }

    func testMCPHandshakes() throws {
        let modern = try XCTUnwrap(
            mcp(["jsonrpc": "2.0", "id": 1, "method": "server/discover", "params": [:]])?["result"] as? [String: Any])
        XCTAssertEqual(modern["supportedVersions"] as? [String], [MCP.version])
        XCTAssertEqual(modern["resultType"] as? String, "complete")
        let legacy = try XCTUnwrap(
            mcp(["jsonrpc": "2.0", "id": "a", "method": "initialize", "params": ["protocolVersion": "2025-03-26"]])?["result"]
                as? [String: Any])
        XCTAssertEqual(legacy["protocolVersion"] as? String, "2025-03-26")  // the version the client asked for
        XCTAssertNotNil((legacy["capabilities"] as? [String: Any])?["tools"])
        XCTAssertNil(mcp(["jsonrpc": "2.0", "method": "notifications/initialized"]))  // a notification gets no answer
        let unknown = try XCTUnwrap(mcp(["jsonrpc": "2.0", "id": 2, "method": "resources/list"])?["error"] as? [String: Any])
        XCTAssertEqual(unknown["code"] as? Int, -32601)
    }

    func testMCPToolCalls() throws {
        let list = try XCTUnwrap(mcp(["jsonrpc": "2.0", "id": 1, "method": "tools/list"])?["result"] as? [String: Any])
        XCTAssertEqual((list["tools"] as? [[String: Any]])?.compactMap { $0["name"] as? String }, ["simulacro", "screenshot"])

        func call(_ name: String, _ arguments: [String: Any], run: @escaping ([String]) -> (Int32, String) = { _ in (0, "") }) throws
            -> [String: Any]
        {
            let message: [String: Any] = [
                "jsonrpc": "2.0", "id": 3, "method": "tools/call", "params": ["name": name, "arguments": arguments],
            ]
            return try XCTUnwrap(mcp(message, run: run)?["result"] as? [String: Any])
        }
        var seen: [String] = []
        let fine = try call("simulacro", ["command": ["tap", "login"]]) {
            seen = $0
            return (0, "activated")
        }
        XCTAssertEqual(seen, ["tap", "login"])
        XCTAssertEqual(fine["isError"] as? Bool, false)
        XCTAssertEqual((fine["content"] as? [[String: Any]])?.first?["text"] as? String, "activated")
        let failed = try call("simulacro", ["command": ["tap", "nope"]]) { _ in (1, "No element") }
        XCTAssertEqual(failed["isError"] as? Bool, true)
        // Never itself (it would wait on its own stdin) and never an option in the command's place.
        for command in [["mcp"], ["--device", "x"], []] {
            var ran = false
            let refused = try call("simulacro", ["command": command]) { _ in
                ran = true
                return (0, "")
            }
            XCTAssertEqual(refused["isError"] as? Bool, true)
            XCTAssertFalse(ran)
        }
        let shot = try call("screenshot", [:])
        XCTAssertEqual((shot["content"] as? [[String: Any]])?.first?["data"] as? String, "AQID")
    }

    func testAgentSetupQuotesAPathWithSpaces() {
        let rows = MCP.setup(binary: "/Apps/My Tools/Simulacro")
        XCTAssertEqual(rows.first?.text, "claude mcp add simulacro -- '/Apps/My Tools/Simulacro' mcp")
        XCTAssertTrue(rows.last?.text.contains(#""command": "/Apps/My Tools/Simulacro""#) == true)
        XCTAssertEqual(MCP.setup(binary: "simulacro")[1].text, "devin mcp add -s user simulacro -- simulacro mcp")
        // A downloaded app that was never moved runs from a folder that changes on every launch: its path is not one to hand out.
        XCTAssertTrue(
            CommandLink.temporary("/private/var/folders/t0/x/T/AppTranslocation/6B1F-22/d/Simulacro.app/Contents/MacOS/Simulacro"))
        XCTAssertFalse(CommandLink.temporary("/Applications/Simulacro.app/Contents/MacOS/Simulacro"))
        XCTAssertFalse(CommandLink.temporary("/Users/someone/Downloads/Simulacro.app/Contents/MacOS/Simulacro"))
    }

    func testSetupProblemsAreFoundWhenTheAppOpens() {
        let good = "/Applications/Simulacro.app/Contents/MacOS/Simulacro"
        // The usual: nothing to say. No link at all, or a login item that is simply off, is not a problem.
        XCTAssertEqual(Setup.problems(path: good, link: nil, linkAlive: false, login: .notRegistered, xcode: true, library: true), [])
        XCTAssertEqual(Setup.problems(path: good, link: good, linkAlive: true, login: .enabled, xcode: true, library: true), [])
        XCTAssertEqual(Setup.problems(path: good, link: nil, linkAlive: false, login: .notFound, xcode: true, library: true), [])
        // A link to another copy that is still there works; one to a copy that was moved or deleted does not.
        XCTAssertEqual(
            Setup.problems(
                path: good, link: "/Users/x/Downloads/Simulacro.app/Contents/MacOS/Simulacro", linkAlive: true, login: .enabled,
                xcode: true, library: true), [])
        XCTAssertEqual(
            Setup.problems(
                path: good, link: "/Users/x/Downloads/Simulacro.app/Contents/MacOS/Simulacro", linkAlive: false, login: .enabled,
                xcode: true, library: true),
            ["command_dead"])
        // Everything at once, worst first, and each with words for the command and a key for the interface.
        let all = Setup.problems(
            path: "/private/var/folders/t0/x/T/AppTranslocation/6B1F/d/Simulacro.app/Contents/MacOS/Simulacro", link: "/gone",
            linkAlive: false,
            login: .requiresApproval, xcode: false, library: false)
        XCTAssertEqual(all, Setup.ids)
        XCTAssertEqual(Set(Setup.words.keys), Set(Setup.ids))
    }

    func testStatusSaysWhatIsMissing() throws {
        func list(_ devices: String) -> Data { Data(#"{"devices":{"com.apple.CoreSimulator.SimRuntime.iOS-27-0":[\#(devices)]}}"#.utf8) }
        let one = #"{"name":"iPhone 18 Pro","state":"Booted","udid":"A"}"#
        XCTAssertEqual(Status.simulators(fromList: list(one)), .init(level: "ok", name: "simulator", detail: "iPhone 18 Pro (iOS 27.0)"))
        XCTAssertEqual(Status.simulators(fromList: list(#"{"name":"iPhone","state":"Shutdown","udid":"B"}"#)).level, "fail")
        // Two booted: `booted` is whichever simctl picks.
        XCTAssertEqual(Status.simulators(fromList: list(one + "," + #"{"name":"iPad","state":"Booted","udid":"C"}"#)).level, "warn")
        XCTAssertEqual(Status.simulators(fromList: Data("not json".utf8)).level, "fail")

        XCTAssertEqual(Status.library(bundled: nil, shared: Data([1])).level, "fail")
        XCTAssertEqual(Status.library(bundled: Data([1]), shared: nil).level, "warn")
        XCTAssertEqual(Status.library(bundled: Data([1]), shared: Data([2])).level, "warn")
        XCTAssertEqual(Status.library(bundled: Data([1]), shared: Data([1])).level, "ok")

        // A run that started before the library was replaced has the one before loaded.
        let installed = Date(timeIntervalSince1970: 1000)
        XCTAssertTrue(Status.outdated(start: installed.addingTimeInterval(-1), library: installed))
        XCTAssertFalse(Status.outdated(start: installed.addingTimeInterval(1), library: installed))
        XCTAssertFalse(Status.outdated(start: installed, library: nil))  // nothing to compare with: not said

        XCTAssertNil(Status.network(mode: ""))
        XCTAssertTrue(try XCTUnwrap(Status.network(mode: "0 0 100 keep")).detail.contains("simulacro network normal"))
        XCTAssertFalse(try XCTUnwrap(Status.network(mode: "300 200 0")).detail.contains("keep"))
        XCTAssertEqual(Status.line(.init(level: "ok", name: "simulator", detail: "x")), "ok\tsimulator\tx")
    }

    func testACommandIsReadIntoWordsAndOptions() {
        let call = CLI.Call(["flow", "demo", "--map", "--set", "A=1", "extra", "--last"])
        XCTAssertEqual(call.name, "flow")
        XCTAssertEqual(call.options, ["map": "1", "set": "A=1"])
        // An option left without its value is a word: the command says it does not know it instead of guessing.
        XCTAssertEqual(call.positional, ["demo", "extra", "--last"])
    }

    /// What an agent reads may tell it to open a link: that would carry what it read to whoever wrote it.
    func testAnAgentOpensOnlyWhatTheAppAlreadyTalksTo() {
        func may(_ link: String) -> Bool { CLI.agentMayOpen(link, hosts: { ["api.example.com"] }, schemes: { ["myapp"] }) }
        for link in ["myapp://profile/3", "MyApp:x", "https://api.example.com/a?b=c", "HTTPS://API.example.com", "http://localhost:3000/x"]
        {
            XCTAssertTrue(may(link), link)
        }
        for link in [
            "https://evil.test/?t=1", "https://api.example.com@evil.test/", "https://api.example.com.evil.test", "https:///x",
            "x-safari-https://evil.test/?t=1", "other://evil.test", "mailto:a@evil.test?body=t", "javascript:x",
            "data:text/html,x", "file:///etc/hosts", "no scheme", "",
        ] {
            XCTAssertFalse(may(link), link)
        }
    }
}
