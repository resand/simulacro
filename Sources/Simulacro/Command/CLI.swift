import Foundation

/// `simulacro <command>`: reads the saved sessions and acts on the booted simulator. Text output, one line
/// per item, readable by a person and by an agent alike. Everything printed is plain English and is never
/// localized: an agent parsing the output needs it stable whatever the Mac's language.
/// `simulacro mcp` serves these same commands to an agent that cannot run them.
enum CLI {
    /// Run by `simulacro mcp` on behalf of an agent, not typed by a person.
    static var agent: Bool { ProcessInfo.processInfo.environment["SIMULACRO_AGENT"] == "1" }

    /// An agent names no output file: one it was talked into naming could be any file of the person's, overwritten.
    static let ownFile = "The file goes to the captures folder: give no name for it."

    /// A web link carries whatever is written in it to its host. An agent opens only those the app already talks to,
    /// or this Mac; and of the other schemes, the app's own (`myapp://`), which is what it needs to move around. The rest
    /// may wrap a web link (`x-safari-https://…`) or reach another app (`mailto:`).
    static func agentMayOpen(_ link: String, hosts: () -> Set<String>, schemes: () -> Set<String>) -> Bool {
        guard let url = URLComponents(string: link), let scheme = url.scheme?.lowercased() else { return false }
        guard ["http", "https"].contains(scheme) else { return schemes().contains(scheme) }
        guard let host = url.host?.lowercased(), !host.isEmpty else { return false }
        return ["localhost", "127.0.0.1"].contains(host) || hosts().contains(host)
    }

    static let unknownHost =
        "An agent can open only links of the connected app's own schemes, or web links to a host it has sent requests to. Run this in a terminal yourself."

    /// The schemes declared by the apps of the latest sessions, as installed in the simulator.
    static func knownSchemes() -> Set<String> {
        Set(
            Set(sessions().prefix(5).map(\.app)).flatMap { app -> [String] in
                let bundle = output(["simctl", "get_app_container", "booted", app]).trimmingCharacters(in: .whitespacesAndNewlines)
                let info = bundle.isEmpty ? nil : NSDictionary(contentsOfFile: bundle + "/Info.plist")
                return (info?["CFBundleURLTypes"] as? [[String: Any]] ?? [])
                    .flatMap { $0["CFBundleURLSchemes"] as? [String] ?? [] }.map { $0.lowercased() }
            })
    }

    /// The hosts of the requests in the latest sessions.
    // ponytail: five sessions, read whole each time; enough for the app at hand, and `open` is rare.
    static func knownHosts() -> Set<String> {
        var hosts = Set<String>()
        for session in sessions().prefix(5) {
            guard let text = try? String(contentsOf: session.url, encoding: .utf8) else { continue }
            for (_, item) in select(from: text, [:], key: "url") {
                if let host = (item["url"] as? String).flatMap(URLComponents.init(string:))?.host { hosts.insert(host.lowercased()) }
            }
        }
        return hosts
    }

    static func run(_ arguments: [String]) -> Int32 {
        let call = Call(arguments)
        let (positional, options) = (call.positional, call.options)
        Simctl.device = options["device"]
        switch call.name {
        case "devices":
            guard let devices = Devices.parse(Devices.query(["list", "devices"])) else { return fail("`devicectl` did not answer.") }
            for device in devices { print("\(device.id)\t\(device.name)\t\(device.system)") }
        case "sessions":
            let format = DateFormatter()
            format.locale = Locale(identifier: "en_US_POSIX")  // 24 h even if the system uses 12
            format.dateFormat = "yyyy-MM-dd HH:mm:ss"
            for (number, session) in sessions().enumerated() {
                print(
                    "\(number + 1)\t\(session.app)\t\(format.string(from: session.start))\t\(session.running ? "running" : "ended")\t\(session.url.path)"
                        + (session.place.isEmpty ? "" : "\t\(session.place)")
                )
            }
        case "requests":
            guard let items = entries(options, key: "url") else { return 1 }
            for (number, item) in items { print("\(number)\t\(line(item))") }
        case "request":
            guard let wanted = positional.first.flatMap(Int.init),
                let items = entries([:].merging(options.filter { $0.key == "session" }) { $1 }, key: "url"),
                let item = items.first(where: { $0.0 == wanted })?.1,
                let data = try? JSONSerialization.data(
                    withJSONObject: item, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
            else { return fail("No request with that number. See `simulacro requests`.") }
            print(String(decoding: data, as: UTF8.self))
        case "resend": return resendCommand(call)
        case "db": return databaseCommand(call)
        case "findings", "endpoints": return findingsCommand(call)
        case "har": return harCommand(call)
        case "explain":
            let meanings = ErrorCodes.explain(positional.joined(separator: " "))
            if meanings.isEmpty { return fail("No known meaning. Write the domain and the code, e.g. NSURLErrorDomain -1009.") }
            for meaning in meanings { print("\(meaning.domain)\t\(meaning.code)\t\(meaning.text)") }
        case "activity": return activityCommand(call)
        case "crash":
            let all = sessions()
            let number = options["session"].flatMap(Int.init) ?? 1
            guard all.indices.contains(number - 1) else { return fail("No session \(number). See `simulacro sessions`.") }
            guard let crash = Crash.find(all[number - 1]) else {
                return fail("No crash report for that session. macOS writes it a few seconds after the app closes.")
            }
            print(crash.text(location: crash.location()))
        case "info":
            guard let app = positional.first ?? options["app"] ?? (Simctl.device == nil ? lastApp() : nil)
            else {
                return fail("Usage: simulacro info <bundle id>")
            }
            if let device = Simctl.device {
                let groups = DeviceData.info(app, device: device)
                guard !groups.isEmpty else {
                    return fail("The device did not answer, or \(app) is not one of the apps installed from Xcode.")
                }
                let crashes = DeviceData.crashes(app, device: device)
                defer { DeviceData.discardReports(app) }
                print(
                    ([AppInfo.text(groups)]
                        + crashes.map { crash in
                            var crash = crash
                            crash.report = nil  // gone when this command ends
                            return crash.text()
                        }).joined(separator: "\n\n"))
                return 0
            }
            guard let groups = AppInfo.installed(app) else { return fail("\(app) is not installed in the booted simulator.") }
            print(AppInfo.text(groups))
        case "builds":
            print(BuildStats.text(BuildStats.read()))
        case "logs":
            guard let items = entries(options, key: "console") else { return 1 }
            for (_, item) in items {
                let console = item["console"] as? [String: Any] ?? [:]
                print("\(clock(item))\t\(source(console))\t\(console["level"] as? String ?? "")\t\(console["message"] as? String ?? "")")
            }
        case "add":
            guard !positional.isEmpty else { return fail("Usage: simulacro add <file or link>... [--app <bundle id>]") }
            for item in positional {
                // A relative path means the caller's folder; `simctl` would look in its own.
                let whole = item.contains("://") || item.hasPrefix("/") ? item : FileManager.default.currentDirectoryPath + "/" + item
                // `simctl addmedia` crashes over a file it cannot read, instead of saying so.
                guard whole.contains("://") || FileManager.default.isReadableFile(atPath: whole) else {
                    return fail("Cannot read \(whole).")
                }
                switch Drop.step(whole, app: options["app"] ?? "") {
                case .failure(let problem): return fail(problem.text)
                case .success(let step):
                    if CLI.agent, step.kind == .certificate {
                        return fail("A root certificate is a decision of trust: run `simulacro add` in a terminal yourself.")
                    }
                    // It could be any file of the person's, and what is in Files can be opened and read on the screen.
                    if CLI.agent, step.kind == .document {
                        return fail("An agent cannot put a document in Files. Run `simulacro add` in a terminal yourself.")
                    }
                    if CLI.agent, step.kind == .link, !agentMayOpen(whole, hosts: knownHosts, schemes: knownSchemes) {
                        return fail(unknownHost)
                    }
                    if step.kind == .document {
                        guard Simctl.device == nil else { return fail(Simctl.notOnDevice) }
                        do {
                            print("files\t\(try Drop.place(whole, groups: output(["simctl"] + Drop.filesGroups)).lastPathComponent)")
                        } catch {
                            return fail((error as? Drop.Problem)?.text ?? error.localizedDescription)
                        }
                        continue
                    }
                    guard simctl(step.arguments) == 0 else { return 1 }
                    print("\(step.arguments[0] == "keychain" ? "trusted" : step.arguments[0])\t\(item)")
                }
            }
        case "relaunch":
            // Starts the app again, connected: the known place a flow can begin from.
            guard let app = positional.first ?? lastApp() else {
                return fail("Usage: simulacro relaunch <bundle id> (no earlier session to take the app from)")
            }
            return relaunch(app, timeout: options["timeout"].flatMap(Double.init) ?? 15)
        case "screenshot":
            if agent, !positional.isEmpty { return fail(ownFile) }
            let url = positional.first.map { URL(fileURLWithPath: $0) } ?? Simctl.outputURL("png")
            guard simctl(["io", "booted", "screenshot", url.path]) == 0 else { return 1 }
            // Plain by default: an agent reads positions off it. `--framed` dresses it as the panel does, to show to people.
            if options["framed"] != nil, !Frame.apply(.saved, to: url) { return fail("Could not frame the screenshot.") }
            print(url.path)
        case "screen":
            guard let screen = ScreenInfo.capture() else { return fail(ScreenInfo.noAnswerText) }
            print(screen.text)
        case "inspect":
            guard positional.count == 2, Double(positional[0]) != nil, Double(positional[1]) != nil else {
                return fail("Usage: simulacro inspect <x> <y>")
            }
            guard let touch = TouchInfo.ask("\(positional[0]) \(positional[1])") else { return fail(ScreenInfo.noAnswerText) }
            var found: [CodeRef: Source.Location] = [:]
            for item in touch.references { found[item.ref] = Source.locate(item.ref, images: touch.images) }
            print(touch.text({ found[$0] }, mentions: touch.mentions { found[$0] }))
        case "tap":
            var query: [String: Any] = ["index": options["index"].flatMap(Int.init) ?? 0]
            if let label = options["label"] {
                query["label"] = label
            } else if positional.count == 2, let x = Double(positional[0]), let y = Double(positional[1]) {
                query["x"] = x
                query["y"] = y
            } else if positional.count == 1 {
                query["id"] = positional[0]
            } else {
                return fail("Usage: simulacro tap <identifier> | --label <text> | <x> <y>")
            }
            if let hold = options["hold"] {
                guard let seconds = Double(hold), (0.1...10).contains(seconds) else {
                    return fail("--hold takes the seconds, from 0.1 to 10.")
                }
                query["hold"] = seconds
            }
            if options["double"] != nil { query["double"] = true }
            let done = remote("tap", query) { "\($0["how"] ?? "")\t\($0["identifier"] ?? "")\t\($0["label"] ?? "")\t\($0["point"] ?? "")" }
            // The app answers when the finger goes down: the next step must not start before it is up.
            if done == 0 { Thread.sleep(forTimeInterval: pressing(hold: query["hold"] as? Double, double: options["double"] != nil)) }
            return done
        case "type":
            guard let text = positional.first else { return fail("Usage: simulacro type <text> [--clear]") }
            // A typed "\n" means the return key, as in a shell string.
            return remote("type", ["text": text.replacingOccurrences(of: "\\n", with: "\n"), "clear": options["clear"] != nil]) { _ in "" }
        case "swipe":
            var query: [String: Any] = ["direction": positional.first ?? "up"]
            if positional.count == 3, let x = Double(positional[1]), let y = Double(positional[2]) {
                query["x"] = x
                query["y"] = y
            }
            return remote("swipe", query) { $0["moved"] as? Bool == true ? "moved" : "already at the end" }
        case "wait":
            guard options["label"] != nil || positional.count == 1 else {
                return fail("Usage: simulacro wait <identifier> | --label <text> [--gone]")
            }
            if options["gone"] != nil {
                guard let answered = gone(identifier: positional.first, label: options["label"], timeout: options["timeout"]) else {
                    return fail(ScreenInfo.noAnswerText)
                }
                return answered ? 0 : fail("Timed out: that element is still on screen.")
            }
            guard let found = find(identifier: positional.first, label: options["label"], timeout: options["timeout"]) else {
                return fail("Timed out: that element did not appear.")
            }
            print("\(found.identifier)\t\(found.label)\t\(found.frame)")
        case "expect": return expectCommand(call)
        case "flow": return flowCommand(call)
        case "audit":
            guard let screen = ScreenInfo.capture() else { return fail(ScreenInfo.noAnswerText) }
            let issues = Audit.issues(screen.elements) + Audit.contrast(screen.elements)
            print(Audit.text(issues))
            return issues.isEmpty ? 0 : 2
        case "leaks": return leaksCommand(call)
        case "defaults": return defaultsCommand(call)
        case "shake", "memory":
            guard ScreenInfo.send(arguments[0]) != nil else { return fail(ScreenInfo.noAnswerText) }
        case "record": return videoCommand(call)
        case "trim": return trimCommand(call)
        case "open":
            guard let url = positional.first else { return fail("Missing URL.") }
            if agent, !agentMayOpen(url, hosts: knownHosts, schemes: knownSchemes) { return fail(unknownHost) }
            return simctl(["openurl", "booted", url])
        case "rotate", "filter", "biometrics", "accessibility": return hardwareCommand(call)
        case "network": return networkCommand(call)
        case "compare": return compareCommand(call)
        case "mark": return markCommand(call)
        case "mock": return mockCommand(call)
        case "status":
            // Read-only: what is in place for the rest to work. Fails only when something the commands need is missing.
            let checks = Status.all()
            for check in checks { print(Status.line(check)) }
            if checks.contains(where: { $0.level == "fail" }) { return 1 }
        case "mcp":
            MCP.serve()
        case "version":
            print("\(Version.number)\t\(Version.built.map(Simctl.stamp) ?? "")")
        case "help", "--help":
            print(help)
        default:
            return fail("Unknown command: \(arguments[0])\n\n\(help)")
        }
        return 0
    }

    /// How long the finger is at it: two presses have a moment between them.
    static func pressing(hold: Double?, double: Bool) -> Double {
        guard let hold else { return double ? 0.3 : 0 }
        return double ? hold * 2 + 0.2 : hold
    }

    /// A command as typed: its name, its words and its options. An option takes the next word as its value unless it is
    /// one of `flags`.
    struct Call {
        static let flags: Set = [
            "--errors", "--clear", "--map", "--framed", "--replace", "--with-logs", "--restart", "--flow", "--since-mark",
            "--gone", "--double", "--objects",
        ]
        let arguments: [String]
        var name: String { arguments[0] }
        private(set) var positional: [String] = []
        private(set) var options: [String: String] = [:]

        init(_ arguments: [String]) {
            self.arguments = arguments
            var index = 1
            while index < arguments.count {
                let argument = arguments[index]
                if Self.flags.contains(argument) {
                    options[String(argument.dropFirst(2))] = "1"
                } else if argument.hasPrefix("--"), index + 1 < arguments.count {
                    let (name, value) = (String(argument.dropFirst(2)), arguments[index + 1])
                    // `--header` may come more than once: one per line. Of any other option the last one counts.
                    options[name] = name == "header" ? [options[name], value].compactMap { $0 }.joined(separator: "\n") : value
                    index += 1
                } else {
                    positional.append(argument)
                }
                index += 1
            }
        }
    }
}
