import Foundation

/// What acts on the simulator or on the connected app.
extension CLI {
    /// Reads and writes the user defaults of the connected app.
    static func defaultsCommand(_ call: Call) -> Int32 {
        let (positional, options) = (call.positional, call.options)
        let suite = options["suite"] ?? ""
        switch positional.first {
        case nil:
            switch Remote.defaults(suite: suite) {
            case .success(let dump): print(dump.text)
            case .failure(let failure): return fail(failure.message)
            }
        case "set" where positional.count == 4:
            if let problem = DefaultsItem.problem(type: positional[2], text: positional[3]) {
                return fail(DefaultsItem.problems[problem] ?? problem)
            }
            return remote("defaults-set", ["suite": suite, "key": positional[1], "type": positional[2], "value": positional[3]]) { _ in
                ""
            }
        case "remove" where positional.count == 2:
            return remote("defaults-set", ["suite": suite, "key": positional[1], "type": "remove", "value": ""]) { _ in "" }
        default:
            return fail("Usage: simulacro defaults [--suite <id>] | defaults set <key> <type> <value> | defaults remove <key>")
        }
        return 0
    }

    /// What only `devicectl` does on a simulator.
    static func hardwareCommand(_ call: Call) -> Int32 {
        let positional = call.positional
        let action = call.name == "accessibility" ? positional.first ?? "" : call.name
        let value = (call.name == "accessibility" ? positional.dropFirst().first : positional.first) ?? ""
        guard Simctl.device == nil else { return fail(Simctl.notOnDevice) }
        guard let udid = Hardware.bootedUDID() else { return fail("No booted simulator.") }
        guard call.name != "accessibility" || ["motion", "transparency", "borders"].contains(action),
            let wanted = Hardware.arguments(action, value, device: udid)
        else { return fail("Unknown value. See `simulacro help`.") }
        return tool("devicectl", wanted + ["--quiet"])
    }

    /// The simulated network.
    static func networkCommand(_ call: Call) -> Int32 {
        let positional = call.positional
        let modes = ["normal": "", "offline": "0 0 100", "slow": "300 200 0", "edge": "800 30 0", "flaky": "100 0 30"]
        let wanted = positional.joined(separator: " ")
        if wanted.isEmpty {
            let mode = SharedFile.read(PanelModel.conditionPath).map { String(decoding: $0, as: UTF8.self) } ?? ""
            print(mode.isEmpty ? "normal" : mode.replacingOccurrences(of: " keep", with: ""))
        } else if let mode = modes[wanted] ?? (wanted.split(separator: " ").compactMap({ Int($0) }).count == 3 ? wanted : nil) {
            // ponytail: writes the file the library reads; the panel picker does not notice until it is changed by hand.
            if mode.isEmpty {
                try? FileManager.default.removeItem(atPath: PanelModel.conditionPath)
            } else {
                try? SharedFile.write(Data((mode + " keep").utf8), to: PanelModel.conditionPath)
            }
        } else {
            return fail("Unknown mode. Use normal, offline, slow, edge, flaky or \"<ms> <KB/s> <% failures>\".")
        }
        return 0
    }

    /// The mocked responses.
    static func mockCommand(_ call: Call) -> Int32 {
        let (positional, options) = (call.positional, call.options)
        var rules: [MockRule] = Prefs.load("network.mocks")
        let action = positional.first ?? "list"
        // What an agent may touch: the rules an agent added, never one the person wrote.
        func rule(_ word: String?) -> Int? {
            guard let number = word.flatMap(Int.init), rules.indices.contains(number - 1) else { return nil }
            return number - 1
        }
        switch action {
        case "list":
            if rules.isEmpty { print("No mocked responses. `simulacro mock add <part of the URL> --status 500 --body '{...}'`") }
            for line in MockRule.list(rules) { print(line) }
            return 0
        case "add":
            let made = MockRule.new(pattern: positional.dropFirst().joined(separator: " "), options: options, agent: agent)
            guard let new = made.rule else { return fail(made.problem ?? "Could not make that rule.") }
            // The first rule that matches answers, so a new one goes first: it is the one being tried now.
            rules.insert(new, at: 0)
            if new.contentType.contains("json"), !new.body.isEmpty,
                (try? JSONSerialization.jsonObject(with: Data(new.body.utf8))) == nil
            {
                FileHandle.standardError.write(Data("Note: the body is not valid JSON; the app will get it as written.\n".utf8))
            }
            if Status.running().contains(where: { !$0.kind.takesMocks }) {
                FileHandle.standardError.write(Data("Note: \(AppKind.noMocks).\n".utf8))
            }
            print("Added as no. 1: \(MockRule.list([new])[0].split(separator: "\t").dropFirst().joined(separator: "\t"))")
        case "on", "off", "remove":
            guard let index = rule(positional.dropFirst().first) else {
                return fail("Usage: simulacro mock \(action) <no.> (numbers from `simulacro mock`)")
            }
            guard !agent || rules[index].name.hasPrefix(MockRule.agentMark) else {
                return fail("That rule was written by the person, not added by an agent: it is theirs to change.")
            }
            if action == "remove" { rules.remove(at: index) } else { rules[index].on = action == "on" }
        default:
            return fail(
                "Usage: simulacro mock [list] | add <part of the URL> [--status n --body text --method M --type t --header \"Name: value\" --delay ms --name n] | on|off|remove <no.>"
            )
        }
        Prefs.save(rules, "network.mocks")
        UserDefaults.standard.synchronize()  // this process ends now: the open app must find it written
        // The rules are applied by the open app, which keeps their file alive; closed, nothing is mocked.
        if !Status.appOpen {
            FileHandle.standardError.write(Data("Saved. Mocked responses apply while Simulacro is open: it is not.\n".utf8))
        }
        return 0
    }

    /// Records the screen for a while.
    static func videoCommand(_ call: Call) -> Int32 {
        let positional = call.positional
        guard let seconds = positional.first.flatMap(Double.init), seconds > 0, seconds <= 600 else {
            return fail("Give the seconds to record (up to 600).")
        }
        guard Simctl.device == nil else { return fail(Simctl.notOnDevice) }
        if agent, positional.count > 1 { return fail(ownFile) }
        let file = positional.count > 1 ? positional[1] : Simctl.outputURL("mp4").path
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/xcrun")
        process.arguments = ["simctl", "io", "booted", "recordVideo", "--codec", "h264", "--force", file]
        process.standardError = FileHandle.nullDevice
        do { try process.run() } catch { return fail(error.localizedDescription) }
        Thread.sleep(forTimeInterval: seconds)
        process.interrupt()  // simctl closes the file when it receives SIGINT
        process.waitUntilExit()
        guard FileManager.default.fileExists(atPath: file) else { return fail("The simulator recorded nothing.") }
        guard wait({ await Frame.apply(.saved, toVideo: URL(fileURLWithPath: file)) }) == true else {
            return fail("Recorded, but could not frame it: \(file)")
        }
        print(file)
        return 0
    }

    /// Cuts a recording.
    static func trimCommand(_ call: Call) -> Int32 {
        let positional = call.positional
        guard positional.count == 3, let start = Double(positional[1]), let end = Double(positional[2]) else {
            return fail("Usage: simulacro trim <file> <from seconds> <to seconds>")
        }
        let video = URL(fileURLWithPath: positional[0])
        guard let trimmed = wait({ await Frame.trim(video, from: start, to: end) }) ?? nil else {
            return fail("Could not trim: check the file and that the marks leave something.")
        }
        print(trimmed.path)
        return 0
    }
}
