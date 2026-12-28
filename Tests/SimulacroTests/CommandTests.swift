import Foundation
import Testing

@testable import Simulacro

/// The terminal command, its server for agents and the check of the set-up.
struct CommandTests {
    /// The install command runs through `sh` (and through AppleScript as root): a path must stay one word.
    /// The guide goes into folders that belong to other tools: only links are touched, never what someone put there.
    @Test func agentGuideOnlyTouchesItsOwnLink() throws {
        let files = FileManager.default
        let home = files.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? files.removeItem(at: home) }
        let source = home.appendingPathComponent("App/skills/simulacro")
        try files.createDirectory(at: source, withIntermediateDirectories: true)
        let folder = home.appendingPathComponent("new/skills").path  // an agent that never had one
        func state() -> AgentGuide.State { AgentGuide.state(in: folder, source: source) }

        #expect(state() == .missing)
        try AgentGuide.install(in: folder, source: source)
        #expect(state() == .installed)
        try AgentGuide.remove(from: folder, source: source)
        #expect(state() == .missing)
        #expect(files.fileExists(atPath: source.path))

        // A link to a copy that is gone is replaced; a real folder is not.
        let link = AgentGuide.link(in: folder)
        try files.createSymbolicLink(atPath: link.path, withDestinationPath: "/gone/simulacro")
        #expect(state() == .other)
        try AgentGuide.install(in: folder, source: source)
        #expect(state() == .installed)
        try AgentGuide.remove(from: folder, source: source)
        try files.createDirectory(at: link, withIntermediateDirectories: true)
        #expect(state() == .taken)
        #expect(throws: (any Error).self) { try AgentGuide.install(in: folder, source: source) }
        #expect(throws: (any Error).self) { try AgentGuide.remove(from: folder, source: source) }
        #expect(files.fileExists(atPath: link.path))
    }

    @Test func commandLinkQuotesPathsForTheShell() {
        #expect(CommandLink.quoted("/Apps/My App.app/x") == "'/Apps/My App.app/x'")
        #expect(CommandLink.quoted("it's") == "'it'\\''s'")
    }

    @Test func mcpHandshakes() throws {
        let modern = try #require(
            mcp(["jsonrpc": "2.0", "id": 1, "method": "server/discover", "params": [:]])?["result"] as? [String: Any])
        #expect(modern["supportedVersions"] as? [String] == [MCP.version])
        #expect(modern["resultType"] as? String == "complete")
        let legacy = try #require(
            mcp(["jsonrpc": "2.0", "id": "a", "method": "initialize", "params": ["protocolVersion": "2025-03-26"]])?["result"]
                as? [String: Any])
        #expect(legacy["protocolVersion"] as? String == "2025-03-26")  // the version the client asked for
        #expect((legacy["capabilities"] as? [String: Any])?["tools"] != nil)
        #expect(mcp(["jsonrpc": "2.0", "method": "notifications/initialized"]) == nil)  // a notification gets no answer
        let unknown = try #require(mcp(["jsonrpc": "2.0", "id": 2, "method": "resources/list"])?["error"] as? [String: Any])
        #expect(unknown["code"] as? Int == -32601)
    }

    @Test func mcpToolCalls() throws {
        let list = try #require(mcp(["jsonrpc": "2.0", "id": 1, "method": "tools/list"])?["result"] as? [String: Any])
        #expect((list["tools"] as? [[String: Any]])?.compactMap { $0["name"] as? String } == ["simulacro", "screenshot"])

        func call(_ name: String, _ arguments: [String: Any], run: @escaping ([String]) -> (Int32, String) = { _ in (0, "") }) throws
            -> [String: Any]
        {
            let message: [String: Any] = [
                "jsonrpc": "2.0", "id": 3, "method": "tools/call", "params": ["name": name, "arguments": arguments],
            ]
            return try #require(mcp(message, run: run)?["result"] as? [String: Any])
        }
        var seen: [String] = []
        let fine = try call("simulacro", ["command": ["tap", "login"]]) {
            seen = $0
            return (0, "activated")
        }
        #expect(seen == ["tap", "login"])
        #expect(fine["isError"] as? Bool == false)
        #expect((fine["content"] as? [[String: Any]])?.first?["text"] as? String == "activated")
        let failed = try call("simulacro", ["command": ["tap", "nope"]]) { _ in (1, "No element") }
        #expect(failed["isError"] as? Bool == true)
        // Never itself (it would wait on its own stdin) and never an option in the command's place.
        for command in [["mcp"], ["--device", "x"], []] {
            var ran = false
            let refused = try call("simulacro", ["command": command]) { _ in
                ran = true
                return (0, "")
            }
            #expect(refused["isError"] as? Bool == true)
            #expect(!ran)
        }
        let shot = try call("screenshot", [:])
        #expect((shot["content"] as? [[String: Any]])?.first?["data"] as? String == "AQID")
    }

    @Test func agentSetupQuotesAPathWithSpaces() {
        let rows = MCP.setup(binary: "/Apps/My Tools/Simulacro")
        #expect(rows.first?.text == "claude mcp add simulacro -- '/Apps/My Tools/Simulacro' mcp")
        #expect(rows.last?.text.contains(#""command": "/Apps/My Tools/Simulacro""#) == true)
        #expect(MCP.setup(binary: "simulacro")[1].text == "devin mcp add -s user simulacro -- simulacro mcp")
        // A downloaded app that was never moved runs from a folder that changes on every launch: its path is not one to hand out.
        #expect(CommandLink.temporary("/private/var/folders/t0/x/T/AppTranslocation/6B1F-22/d/Simulacro.app/Contents/MacOS/Simulacro"))
        #expect(!CommandLink.temporary("/Applications/Simulacro.app/Contents/MacOS/Simulacro"))
        #expect(!CommandLink.temporary("/Users/someone/Downloads/Simulacro.app/Contents/MacOS/Simulacro"))
    }

    /// The log is made to be handed over: what is somebody's must have no way in.
    @Test func theLogKeepsNothingOfAnybody() {
        #expect(Log.command("simctl", ["openurl", "booted", "bank://pay?token=abc"]) == "simctl openurl")
        #expect(Log.command("simctl", ["privacy", "booted", "grant", "photos", "com.client.bank"]) == "simctl privacy grant")
        let stderr = """
            An error was encountered processing the command (domain=NSPOSIXErrorDomain, code=2):
            The file “Ana's passport.pdf” in /Users/ana could not be opened, bank://pay?token=abc
            Underlying error (domain=com.apple.CoreSimulator.SimError, code=405): com.client.bank
            Underlying error (domain=com.client.bank.errors, code=7): secret
            """
        #expect(Log.codes(in: stderr) == "NSPOSIXErrorDomain 2, com.apple.CoreSimulator.SimError 405")
        #expect(Log.codes(in: "ERROR: No (com.apple.dt.CoreDeviceError error 1001 (0x3E9))") == "com.apple.dt.CoreDeviceError 1001")
        #expect(Log.codes(in: "ana@bank.com 1234") == "")
        #expect(Log.codes(in: "Invalid device: Ana's iPhone") == "Invalid device")
        #expect(Log.failure("simctl listapps", 148, "No devices are booted.") == "No simulator is booted.")
        #expect(Log.failure("simctl boot", 148, "Invalid device: X") == "simctl boot: failed with 148 (Invalid device)")
        #expect(Log.failure("simctl boot", 1, "Ana") == "simctl boot: failed with 1")

        let own = ["a": "No se escribió «%@»: otra app está delante.", "b": "Elige una app", "c": "%@: %@"]
        let english = ["a": "“%@” was not typed: another app is in front.", "b": "Choose an app", "c": "%@: %@"]
        #expect(Log.english("Elige una app", own: own, english: english) == "Choose an app")
        #expect(
            Log.english("No se escribió «Clave de Ana»: otra app está delante.", own: own, english: english)
                == "“…” was not typed: another app is in front.")
        // Not a sentence of ours, even if a format without words of its own would take it.
        #expect(Log.english("token: abc", own: own, english: english) == nil)
    }

    @Test func theLogStaysSmall() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appendingPathComponent("a/simulacro.log")
        for number in 1...100 { Log.append("line \(number)\n", to: file, most: 300) }
        let text = try String(contentsOf: file, encoding: .utf8)
        #expect(text.utf8.count <= 300)
        #expect(text.hasPrefix("line "))  // cut between lines, not through one
        #expect(Log.tail(2, of: file) == "line 99\nline 100")
        #expect(try FileManager.default.attributesOfItem(atPath: file.path)[.posixPermissions] as? Int == 0o600)
    }

    @Test func setupProblemsAreFoundWhenTheAppOpens() {
        let good = "/Applications/Simulacro.app/Contents/MacOS/Simulacro"
        // The usual: nothing to say. No link at all, or a login item that is simply off, is not a problem.
        #expect(Setup.problems(path: good, link: nil, linkAlive: false, login: .notRegistered, xcode: true, library: true) == [])
        #expect(Setup.problems(path: good, link: good, linkAlive: true, login: .enabled, xcode: true, library: true) == [])
        #expect(Setup.problems(path: good, link: nil, linkAlive: false, login: .notFound, xcode: true, library: true) == [])
        // A link to another copy that is still there works; one to a copy that was moved or deleted does not.
        #expect(
            Setup.problems(
                path: good, link: "/Users/x/Downloads/Simulacro.app/Contents/MacOS/Simulacro", linkAlive: true, login: .enabled,
                xcode: true, library: true) == [])
        #expect(
            Setup.problems(
                path: good, link: "/Users/x/Downloads/Simulacro.app/Contents/MacOS/Simulacro", linkAlive: false, login: .enabled,
                xcode: true, library: true) == ["command_dead"])
        // Everything at once, worst first, and each with words for the command and a key for the interface.
        let all = Setup.problems(
            path: "/private/var/folders/t0/x/T/AppTranslocation/6B1F/d/Simulacro.app/Contents/MacOS/Simulacro", link: "/gone",
            linkAlive: false,
            login: .requiresApproval, xcode: false, library: false)
        #expect(all == Setup.ids)
        #expect(Set(Setup.words.keys) == Set(Setup.ids))
    }

    @Test func statusSaysWhatIsMissing() throws {
        func list(_ devices: String) -> Data { Data(#"{"devices":{"com.apple.CoreSimulator.SimRuntime.iOS-27-0":[\#(devices)]}}"#.utf8) }
        let one = #"{"name":"iPhone 18 Pro","state":"Booted","udid":"A"}"#
        #expect(Status.simulators(fromList: list(one)) == .init(level: "ok", name: "simulator", detail: "iPhone 18 Pro (iOS 27.0)"))
        #expect(Status.simulators(fromList: list(#"{"name":"iPhone","state":"Shutdown","udid":"B"}"#)).level == "fail")
        // Two booted: `booted` is whichever simctl picks.
        #expect(Status.simulators(fromList: list(one + "," + #"{"name":"iPad","state":"Booted","udid":"C"}"#)).level == "warn")
        #expect(Status.simulators(fromList: Data("not json".utf8)).level == "fail")

        #expect(Status.library(bundled: nil, shared: Data([1])).level == "fail")
        #expect(Status.library(bundled: Data([1]), shared: nil).level == "warn")
        #expect(Status.library(bundled: Data([1]), shared: Data([2])).level == "warn")
        #expect(Status.library(bundled: Data([1]), shared: Data([1])).level == "ok")

        // A run that started before the library was replaced has the one before loaded.
        let installed = Date(timeIntervalSince1970: 1000)
        #expect(Status.outdated(start: installed.addingTimeInterval(-1), library: installed))
        #expect(!Status.outdated(start: installed.addingTimeInterval(1), library: installed))
        #expect(!Status.outdated(start: installed, library: nil))  // nothing to compare with: not said

        #expect(Status.network(mode: "") == nil)
        try #expect(#require(Status.network(mode: "0 0 100 keep")).detail.contains("simulacro network normal"))
        try #expect(!#require(Status.network(mode: "300 200 0")).detail.contains("keep"))
        #expect(Status.line(.init(level: "ok", name: "simulator", detail: "x")) == "ok\tsimulator\tx")
    }

    @Test func aCommandIsReadIntoWordsAndOptions() {
        let call = CLI.Call(["flow", "demo", "--map", "--set", "A=1", "extra", "--last"])
        #expect(call.name == "flow")
        #expect(call.options == ["map": "1", "set": "A=1"])
        // An option left without its value is a word: the command says it does not know it instead of guessing.
        #expect(call.positional == ["demo", "extra", "--last"])
    }

    /// What an agent reads may tell it to open a link: that would carry what it read to whoever wrote it.
    @Test func anAgentOpensOnlyWhatTheAppAlreadyTalksTo() {
        func may(_ link: String) -> Bool { CLI.agentMayOpen(link, hosts: { ["api.example.com"] }, schemes: { ["myapp"] }) }
        for link in ["myapp://profile/3", "MyApp:x", "https://api.example.com/a?b=c", "HTTPS://API.example.com", "http://localhost:3000/x"]
        {
            #expect(may(link), Comment(rawValue: link))
        }
        for link in [
            "https://evil.test/?t=1", "https://api.example.com@evil.test/", "https://api.example.com.evil.test", "https:///x",
            "x-safari-https://evil.test/?t=1", "other://evil.test", "mailto:a@evil.test?body=t", "javascript:x",
            "data:text/html,x", "file:///etc/hosts", "no scheme", "",
        ] {
            #expect(!may(link), Comment(rawValue: link))
        }
    }
}
