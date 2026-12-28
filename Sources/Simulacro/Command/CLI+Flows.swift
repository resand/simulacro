import Foundation

/// Flows from the command: managing the saved ones, running one and recording one.
extension CLI {
    static let plainName = "Give the flow a plain name, not a path."

    /// Saved flows: lists, saves, shows, reports, exports, records and runs them.
    static func flowCommand(_ call: Call) -> Int32 {
        let (positional, options) = (call.positional, call.options)
        guard let name = positional.first else {
            let files = (try? FileManager.default.contentsOfDirectory(at: Flow.folder, includingPropertiesForKeys: nil)) ?? []
            for file in files.filter({ $0.pathExtension == "flow" }).sorted(by: { $0.path < $1.path }) {
                print(file.deletingPathExtension().lastPathComponent)
            }
            return 0
        }
        if ["save", "show", "report", "export"].contains(name) { return manageFlow(call) }
        if name == "record" {
            guard positional.count == 2 else { return fail("Usage: simulacro flow record <name or file> [--seconds <n>] [--replace]") }
            if agent, !Flow.isPlain(positional[1]) { return fail(plainName) }
            // Before the person starts showing the way, not after.
            if FileManager.default.fileExists(atPath: Flow.file(positional[1]).path), options["replace"] == nil {
                return fail("There is already a flow called \(positional[1]): pick another name, or add --replace.")
            }
            return record(Flow.file(positional[1]), seconds: options["seconds"].flatMap(Double.init) ?? 30)
        }
        if agent, !Flow.isPlain(name) { return fail(plainName) }
        guard let text = try? String(contentsOf: Flow.file(name), encoding: .utf8) else {
            return fail("No flow at \(Flow.file(name).path).")
        }
        let values = Flow.values(call.arguments, environment: ProcessInfo.processInfo.environment)
        if let list = options["variants"] { return flowVariants(list, of: name, text: text, values: values, options: options) }
        return flow(
            text, values: values, timeout: options["timeout"], app: options["app"] ?? Flow.app(text),
            mapped: options["map"] == nil ? nil : Flow.file(name), restart: options["restart"] != nil,
            until: options["until"].flatMap(Int.init).map { max($0, 1) })
    }

    /// What is done with a saved flow besides running it.
    static func manageFlow(_ call: Call) -> Int32 {
        let (positional, options) = (call.positional, call.options)
        let name = positional[0]
        guard positional.count >= 2 else { return fail("Usage: simulacro flow \(name) <name>") }
        // Through MCP a flow is a name in the flows folder, never a path: an agent writes and reads nowhere else.
        if agent, !Flow.isPlain(positional[1]) { return fail(plainName) }
        let file = Flow.file(positional[1])
        if name == "save" {
            // Each further argument is a line; a single one may bring its own line breaks.
            let text = positional.dropFirst(2).joined(separator: "\n")
            if let problem = Flow.problem(saving: text, agent: agent) { return fail(problem) }
            if FileManager.default.fileExists(atPath: file.path), options["replace"] == nil {
                return fail("There is already a flow called \(positional[1]): pick another name, or add --replace.")
            }
            do {
                // What it replaces may be a recording made by hand: it goes to the Trash, not away.
                if FileManager.default.fileExists(atPath: file.path) {
                    try FileManager.default.trashItem(at: file, resultingItemURL: nil)
                }
                try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
                try (text.hasSuffix("\n") ? text : text + "\n").write(to: file, atomically: true, encoding: .utf8)
            } catch { return fail(error.localizedDescription) }
            print(file.path)
            return 0
        }
        guard let text = try? String(contentsOf: file, encoding: .utf8) else { return fail("No flow at \(file.path).") }
        switch name {
        case "show": print(text, terminator: text.hasSuffix("\n") ? "" : "\n")
        case "report":
            print(
                FlowMap.report(name: file.deletingPathExtension().lastPathComponent, stops: FlowMap.stops(text: text, flow: file)))
        default:
            // The logs stay behind unless asked for, and an agent cannot ask: apps print tokens in them.
            if agent, options["with-logs"] != nil {
                return fail("Exporting the logs is for the person to do: they can hold tokens.")
            }
            if agent, positional.count > 2 { return fail("The package goes to the captures folder: give no file.") }
            let title = file.deletingPathExtension().lastPathComponent
            let package =
                positional.count > 2
                ? URL(fileURLWithPath: positional[2]) : Prefs.folder.appendingPathComponent(title + ".flow.zip")
            guard FlowMap.export(flow: file, to: package, logs: options["with-logs"] != nil) else {
                return fail("Could not write \(package.path).")
            }
            print(package.path)
        }
        return 0
    }

    /// The app the flow is of. Without looking there, a flow of one app would relaunch, and tap, whichever ran last.
    static func variantsApp(options: [String: String], text: String) -> String? {
        options["app"] ?? Flow.app(text) ?? lastApp()
    }

    /// The same flow once per look (light, dark, a text size…), with a screenshot of where each run ends.
    static func flowVariants(_ list: String, of name: String, text: String, values: [String: String], options: [String: String]) -> Int32 {
        let app = variantsApp(options: options, text: text)
        let names = list.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        guard !names.isEmpty, names.count <= 12 else { return fail("Usage: simulacro flow <name> --variants light,dark,xl") }
        guard Simctl.device == nil else { return fail(Simctl.notOnDevice) }
        var looks: [(name: String, words: [String])] = []
        for name in names {
            guard let words = Flow.variant(name) else {
                return fail("Unknown variant \(name). Use light, dark or a text size (xs, s, m, l, xl, xxl, xxxl, ax1…ax5).")
            }
            looks.append((name, words))
        }
        // Whatever happens, the simulator ends as it was found, Ctrl-C included.
        let found = [output(["simctl", "ui", "booted", "appearance"]), output(["simctl", "ui", "booted", "content_size"])]
            .compactMap { Flow.variant($0) }
        let restore: @Sendable () -> Void = { for words in found { _ = tool("simctl", ["ui", "booted"] + words, quiet: true) } }
        let stops = [SIGINT, SIGTERM].map { number in
            signal(number, SIG_IGN)
            let stop = DispatchSource.makeSignalSource(signal: number, queue: .global())
            stop.setEventHandler {
                restore()
                exit(128 + number)
            }
            stop.resume()
            return stop
        }
        defer {
            for stop in stops { stop.cancel() }
            restore()
        }
        let title = Flow.file(name).deletingPathExtension().lastPathComponent
        var failed = 0
        for look in looks {
            print("== \(look.name)")
            fflush(stdout)
            restore()  // each look is that one alone: "dark,xl" is not large text in the dark
            guard tool("simctl", ["ui", "booted"] + look.words, quiet: true) == 0 else {
                failed += 1
                continue
            }
            // Every run from the app's first screen, or the second would start where the first one ended.
            if let app, relaunch(app, timeout: 30) != 0 {
                failed += 1
                continue
            }
            if flow(text, values: values, timeout: options["timeout"], app: app) != 0 { failed += 1 }
            let shot = Prefs.folder.appendingPathComponent("\(title)-\(look.name).png")
            if tool("simctl", ["io", "booted", "screenshot", shot.path], quiet: true) == 0 { print("screenshot\t\(shot.path)") }
        }
        return failed == 0 ? 0 : 1
    }

    /// How deep flows are calling flows; one that calls itself must stop somewhere.
    nonisolated(unsafe) private static var depth = 0

    /// Runs the steps in order and stops at the first that fails, saying which and leaving a screenshot of that moment.
    static func flow(
        _ text: String, values: [String: String], timeout: String?, app: String? = nil, mapped: URL? = nil, restart: Bool = false,
        until: Int? = nil
    ) -> Int32 {
        guard depth < 5 else { return fail("Flows nested more than five deep: one of them is calling itself.") }
        depth += 1
        defer { depth -= 1 }
        // Every line is read before any runs: a flow with a typo or a missing value must not stop halfway through a form.
        var ready: [(step: Flow.Step, words: [String])] = []
        for step in Flow.steps(text) {
            guard let words = Flow.words(step.text) else { return fail(Flow.Problem.quote(line: step.line).text) }
            switch Flow.fill(words, values: values, line: step.line) {
            case .success(let filled):
                guard let command = filled.first, command != "mcp" else { return fail("Line \(step.line): not a step: \(step.text)") }
                ready.append((step, filled))
            case .failure(let problem): return fail(problem.text)
            }
        }
        // Nobody listening (app closed, in the background, or opened without the library): open it connected instead
        // of timing out on the first step. A flow that starts with its own `relaunch` does that itself.
        // Nor when the one answering is another app (`--app` says which is meant): its taps would land in the wrong one.
        let front = depth == 1 && ready.first?.words.first != "relaunch" ? ScreenInfo.capture()?.app : app
        var relaunched = false
        // `--restart`: asked to begin from the app's first screen, wherever it is now.
        if depth == 1, ready.first?.words.first != "relaunch", restart || front == nil || (app != nil && front != app) {
            guard let app = app ?? front ?? lastApp() else { return fail(ScreenInfo.noAnswerText) }
            print(
                restart && front == app
                    ? "Relaunching \(app) to begin from its first screen."
                    : front == nil
                        ? "No connected app answered: relaunching \(app) connected."
                        : "\(front ?? "") is in front: relaunching \(app) connected.")
            print(Flow.startingNote)
            fflush(stdout)
            guard relaunch(app, timeout: 30) == 0 else { return 1 }
            relaunched = true
        }
        // The last direction scrolled: a tap whose element is not on screen goes on that way to find it.
        var scrolled: String?
        var map = FlowMap()
        // Made at the first screenshot, not before: a flow that stops on a typo keeps the map of its last good run.
        var shots: URL?
        var before: [FlowMap.Shot] = []  // the last run's, for where each screen was left on the board
        // What each screenshot is made of, noted as the flow goes and completed when it ends (see `FlowMap.Detail`).
        var details: [String: FlowMap.Detail] = [:]
        var touches: [String: TouchInfo] = [:]
        var bundle: String?
        let began = Date().timeIntervalSince1970
        func annotate() {
            guard let shots else { return }
            let images = map.shots.map(\.image)
            FlowMap.fill(&details, images: images, began: began, bundle: bundle)
            // Slow (it reads the app's symbols), which is why it waits until the flow is over. File names only: a
            // path on this Mac says nothing on another and should not travel in a package.
            if !touches.isEmpty {
                print("Looking up the code behind \(touches.count) taps…")
                fflush(stdout)
            }
            var found: [CodeRef: Source.Location] = [:]  // shared: the same views come up tap after tap
            for (image, touch) in touches {
                for item in touch.references where found[item.ref] == nil {
                    found[item.ref] = Source.locate(item.ref, images: touch.images)
                }
                func place(_ location: Source.Location?) -> String {
                    location.map { " — \(($0.file as NSString).lastPathComponent):\($0.line)" } ?? ""
                }
                var code = touch.references.filter { $0.what == "inspect.action" || $0.what == "inspect.gesture" }
                    .map { $0.title + place(found[$0.ref]) }
                code += touch.mentions { found[$0] }.prefix(3).map { $0.via + place($0.location) }
                details[image]?.touched = .init(
                    identifier: touch.identifier ?? "", label: touch.label ?? "", control: touch.control ?? "", code: code)
            }
            for image in images { details[image].map { FlowMap.save($0, for: image, in: shots) } }
        }
        func settle(finished: Bool) {
            annotate()
            // The board may have been touched while this ran: where its screens and notes are now, not at the start.
            if finished, let shots, let mapped, let now = FlowMap.load(for: mapped) {
                map.stickies = now.stickies
                map.shots = FlowMap.placed(map.shots, like: now.shots)
                map.save(in: shots)
            }
            if let shots, let mapped { FlowMap.settle(shots, for: mapped, finished: finished) }
        }
        // Whether a step has acted yet: until one does, an element that is missing means the app is somewhere else.
        var acted = false
        // Whoever started the run (the Flows window) can hold it between steps through this file.
        let control = depth == 1 ? ProcessInfo.processInfo.environment["SIMULACRO_FLOW_CONTROL"] : nil
        for (index, (step, filled)) in ready.enumerated() {
            // `--until N`: the app is left as step N left it. The map of the last whole run is kept.
            if let until, depth == 1, index >= until {
                settle(finished: false)
                print("Stopped after step \(until) of \(ready.count), as asked.")
                return 0
            }
            if let control, Flow.holds(try? String(contentsOfFile: control, encoding: .utf8), before: index + 1) {
                try? "pause".write(toFile: control, atomically: true, encoding: .utf8)
                print("\(Flow.pausedNote)\(index + 1)")
                fflush(stdout)
                while true {
                    Thread.sleep(forTimeInterval: 0.2)
                    // The window is gone: nobody is left to say "go on".
                    if getppid() == 1 { return fail("Flow stopped: whoever paused it is gone.") }
                    let order = (try? String(contentsOfFile: control, encoding: .utf8)) ?? ""
                    // "step": this one, then hold again.
                    if order == "step" { try? "pause".write(toFile: control, atomically: true, encoding: .utf8) }
                    if order != "pause" { break }
                }
            }
            let command = filled[0]
            if command == "swipe" { scrolled = filled.dropFirst().first ?? "up" }
            // The line as written, never as filled: a secret must not end up in a terminal or an agent's context.
            print("> \(step.line)\t\(step.text)")
            fflush(stdout)  // so the line comes before what its step writes to the error stream
            // A tap waits for its element first. Only the waiting is repeated: a step that already acted is never run twice.
            var reached = true
            var early = false
            if command == "tap", let target = target(filled) {
                // An app that was already open and answering has its first element on screen or does not: no need to
                // wait the whole time to say it is somewhere else. One just relaunched is still loading and gets it all.
                // ponytail: four seconds; raise it if a flow is meant to start on a screen that is still loading.
                early = !acted && depth == 1 && !relaunched && ready.first?.words.first != "relaunch"
                let usual = Double(timeout ?? "") ?? 10
                // An app that answers is not an app that is ready: a splash, a session check and a first load come
                // before its first screen. The first element after a relaunch gets longer, and is acted on as soon
                // as it shows and stays still.
                // ponytail: 45 s; `--timeout` with more raises it.
                if relaunched {
                    print(Flow.startingNote)
                    fflush(stdout)
                }
                reached = reach(
                    target, scrolled: scrolled, timeout: relaunched ? String(max(usual, 45)) : early ? String(min(usual, 4)) : timeout)
                if !reached {
                    _ = fail("Timed out: that element did not appear." + (relaunched ? "\n" + Flow.notReadyNote : ""))
                }
                relaunched = false
            }
            // The screen as the step finds it, and where a tap lands on it: the flow's map.
            if let mapped, depth == 1, shots == nil {
                let last = FlowMap.load(for: mapped)
                before = last?.shots ?? []
                map.stickies = last?.stickies  // the notes on the board are the person's, not the run's
                shots = FlowMap.staging(for: mapped)
            }
            if let shots, reached {
                var shot = FlowMap.Shot(text: step.text, image: String(format: "%03d.png", map.shots.count))
                if command == "tap" {
                    let numbers = Call(filled).positional.compactMap { Double($0) }  // not the seconds of `--hold`
                    if let target = target(filled) {
                        let frame = find(identifier: target.identifier, label: target.label, timeout: "1")?.frame
                        if let center = frame.flatMap(FlowMap.center) { (shot.x, shot.y) = (center.x, center.y) }
                    } else if numbers.count == 2 {
                        (shot.x, shot.y) = (numbers[0], numbers[1])
                    }
                }
                let screen = ScreenInfo.capture()
                bundle = bundle ?? screen?.app
                if FlowMap.capture(to: shots.appendingPathComponent(shot.image)) {
                    map.shots.append(shot)
                    map.shots = FlowMap.placed(map.shots, like: before)
                    map.save(in: shots)
                    if let x = shot.x, let y = shot.y, let touch = TouchInfo.ask("\(x) \(y) quiet") {
                        touches[shot.image] = touch
                    }
                    // The time is the last thing noted: what comes after it is this step's doing.
                    details[shot.image] = .init(at: Date().timeIntervalSince1970, elements: screen?.elements ?? [])
                }
            }
            // What only looks does not move the mark: a `screenshot` between a tap and its `expect` leaves it at the tap.
            if Self.acting.contains(command) { Self.acted = Date().timeIntervalSince1970 }
            Self.flowApp = bundle ?? app ?? Self.flowApp
            if !reached || run(command == "flow" ? filled + passed(values) : filled) != 0 {
                let shot = FileManager.default.temporaryDirectory.appendingPathComponent("simulacro-flow-line-\(step.line).png")
                let saved = tool("simctl", ["io", "booted", "screenshot", shot.path], quiet: true) == 0
                settle(finished: false)
                // The first thing the flow looks for is not there: not a broken step, a different starting point.
                let elsewhere = !reached && !acted && depth == 1 && early ? "\n" + Flow.elsewhereNote : ""
                // The app is gone: say that it crashed instead of leaving "that element did not appear" as the cause.
                var crashed = ""
                // The latest run of the flow's own app: with two apps connected, another one's crash is not this flow's.
                let mine = bundle ?? app
                if let session = sessions().first(where: { $0.device.isEmpty && (mine == nil || $0.app == mine) }), !session.running,
                    session.end.timeIntervalSince1970 >= began
                {
                    for _ in 0..<8 where crashed.isEmpty {  // the report takes a few seconds to be written
                        if let crash = Crash.find(session) {
                            crashed = "\n\(Flow.crashNote)\(crash.headline)" + (crash.report.map { "\nReport: \($0.path)" } ?? "")
                        } else {
                            usleep(500_000)
                        }
                    }
                }
                return fail(
                    "Flow stopped at line \(step.line): \(step.text)" + crashed + elsewhere
                        + (saved ? "\n\(Flow.screenshotPrefix)\(shot.path)" : ""))
            }
            acted = true
            if command == "relaunch" { relaunched = true }  // the next element waits for the app to finish starting
        }
        if let shots {
            Thread.sleep(forTimeInterval: 0.8)  // let the last step's transition finish: this is the screen the flow ends on
            let last = FlowMap.Shot(text: "", image: String(format: "%03d.png", map.shots.count))
            let screen = ScreenInfo.capture()
            if FlowMap.capture(to: shots.appendingPathComponent(last.image)) {
                map.shots.append(last)
                map.shots = FlowMap.placed(map.shots, like: before)
                map.save(in: shots)
                details[last.image] = .init(at: Date().timeIntervalSince1970, elements: screen?.elements ?? [])
            }
            settle(finished: true)
        }
        return 0
    }

    /// Notes what is done in the connected app for that long and saves it as a flow. For an agent that asks the
    /// person to show the way once.
    static func record(_ file: URL, seconds: Double) -> Int32 {
        guard ScreenInfo.capture() != nil else { return fail(ScreenInfo.noAnswerText) }
        try? FileManager.default.removeItem(atPath: Flow.recordingPath)
        try? SharedFile.write(Data(), to: Flow.recordPath)
        defer { try? FileManager.default.removeItem(atPath: Flow.recordPath) }
        FileHandle.standardError.write(Data("Recording for \(Int(seconds)) s: use the app in the simulator.\n".utf8))
        let end = Date().addingTimeInterval(min(max(seconds, 1), 600))
        while Date() < end {
            lutimes(Flow.recordPath, nil)  // the app stops noting if this file goes ten seconds untouched
            Thread.sleep(forTimeInterval: 0.5)
        }
        var lines = Flow.lines(Flow.recorded())
        guard !lines.isEmpty else { return fail("Nothing was done in the app in that time: no flow saved.") }
        if let check = ScreenInfo.capture().flatMap({ Flow.check($0.elements) }) { lines.append(check) }
        let text = lines.map { $0 + "\n" }.joined()
        do {
            try FileManager.default.createDirectory(
                at: file.deletingLastPathComponent(), withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            if FileManager.default.fileExists(atPath: file.path) { try FileManager.default.trashItem(at: file, resultingItemURL: nil) }
            try text.write(to: file, atomically: true, encoding: .utf8)
        } catch { return fail(error.localizedDescription) }
        print(text, terminator: "")
        FileHandle.standardError.write(Data("Saved: \(file.path)\n".utf8))
        return 0
    }

    /// Waits for the element of a tap. A recorded scroll is "about a page", not a distance, and a list can grow:
    /// when the flow has scrolled before and the element is not there, it scrolls on the same way, page by page,
    /// until it shows or the list ends. Never without an earlier swipe: a screen still loading must not be scrolled.
    static func reach(_ target: (identifier: String?, label: String?), scrolled: String?, timeout: String?) -> Bool {
        guard let scrolled else { return find(identifier: target.identifier, label: target.label, timeout: timeout, still: true) != nil }
        for page in 0..<10 {
            if find(identifier: target.identifier, label: target.label, timeout: page == 0 ? "2" : "1", still: true) != nil { return true }
            guard case .success(let answer) = Remote.request("swipe", ["direction": scrolled]), answer["moved"] as? Bool == true else {
                break
            }
        }
        return find(identifier: target.identifier, label: target.label, timeout: timeout, still: true) != nil
    }

    /// What a `tap` line names, when it names an element and not a point.
    static func target(_ words: [String]) -> (identifier: String?, label: String?)? {
        var plain: [String] = []
        var index = 1
        while index < words.count {
            if words[index] == "--label", index + 1 < words.count { return (nil, words[index + 1]) }
            if Call.flags.contains(words[index]) {
            } else if words[index].hasPrefix("--") {
                index += 1
            } else {
                plain.append(words[index])
            }
            index += 1
        }
        return plain.count == 1 ? (plain[0], nil) : nil
    }

    /// A flow called from a flow gets the same values. Only those given with `--set`: the environment is inherited anyway.
    static func passed(_ values: [String: String]) -> [String] {
        let environment = ProcessInfo.processInfo.environment
        return values.filter { environment[Flow.shared + $0.key] != $0.value }.flatMap { ["--set", "\($0.key)=\($0.value)"] }
    }
}
