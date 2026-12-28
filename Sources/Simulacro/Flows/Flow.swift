import Foundation

/// A flow is a text file of `simulacro` commands, one per line, run in order: the taps and typing that lead to a
/// screen, kept so nobody has to repeat them by hand. Nothing in it is new syntax: whatever the command line
/// accepts, a line accepts.
///
///     # Opens the detail screen
///     tap --label "Sign in"
///     type "${EMAIL}"
///     tap testapp.continue
///     wait testapp.detail
enum Flow {
    /// A look to run a flow under, as the words `simctl ui booted` takes: "dark" → appearance, "xl" or
    /// "accessibility-large" → text size. `nil` for a name that is neither.
    static func variant(_ name: String) -> [String]? {
        let name = name.lowercased()
        if name == "light" || name == "dark" { return ["appearance", name] }
        if let index = PanelModel.textSizeNames.firstIndex(where: { $0.lowercased() == name }) {
            return ["content_size", PanelModel.textSizes[index]]
        }
        return PanelModel.textSizes.contains(name) ? ["content_size", name] : nil
    }

    struct Step: Equatable {
        /// Line of the file, from 1, so a failure can be found in an editor.
        let line: Int
        let text: String
    }

    enum Problem: Error, Equatable {
        case quote(line: Int)
        case missing(name: String, line: Int)

        var text: String {
            switch self {
            case .quote(let line): return "Line \(line): a quote is opened and never closed."
            case .missing(let name, let line):
                return
                    "Line \(line): ${\(name)} has no value. Give it with --set \(name)=<value>, or in the environment as \(Flow.shared)\(name)."
            }
        }
    }

    static var folder: URL {
        FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support/Simulacro/Flows")
    }

    /// A name means a file in the flows folder; anything with a slash or the extension is a path, so a flow can
    /// live in the app's repository.
    static func file(_ name: String) -> URL {
        if name.contains("/") || name.hasSuffix(".flow") { return URL(fileURLWithPath: name) }
        return folder.appendingPathComponent(name + ".flow")
    }

    /// A name in the flows folder, not a path to anywhere else.
    static func isPlain(_ name: String) -> Bool { !name.contains("/") && !name.hasSuffix(".flow") && !name.hasPrefix(".") }

    /// A name typed by a person as the name of a file in the flows folder, or nil if it cannot be one. Without the
    /// extension, if it was typed: `file` would take the name for a path.
    static func cleanName(_ raw: String) -> String? {
        var name = raw.trimmingCharacters(in: .whitespaces)
        if name.lowercased().hasSuffix(".flow") { name = String(name.dropLast(5)).trimmingCharacters(in: .whitespaces) }
        return name.isEmpty || name.contains("/") || name.hasPrefix(".") ? nil : name
    }

    /// Why a text cannot be saved as a flow, or nil if it can. Read whole before a byte is written, as a run does.
    /// `agent`: written by an agent through MCP, which may only use the commands a recording produces; anything
    /// else (a certificate, a resend, a nested flow) would run later with the person's own permissions.
    static func problem(saving text: String, agent: Bool) -> String? {
        guard text.utf8.count <= FlowMap.maxFlowBytes else { return "Too long to be a flow." }
        let steps = Flow.steps(text)
        guard !steps.isEmpty else { return "No steps: a flow is one simulacro command per line." }
        for step in steps {
            guard let command = Flow.words(step.text)?.first else { return Problem.quote(line: step.line).text }
            if command == "mcp" || command.hasPrefix("-") { return "Line \(step.line): not a step: \(step.text)" }
            if agent, !FlowMap.usual.contains(command) {
                return
                    "Line \(step.line): an agent can save only tap, type, swipe, wait, expect and relaunch steps; `\(command)` is for the person to add."
            }
        }
        return nil
    }

    /// The lines that are steps: not blank, not a `#` comment.
    /// The app a flow was made for: a "# app: <bundle id>" comment line. Part of the text, so it travels with the flow.
    static func app(_ text: String) -> String? {
        for raw in text.split(whereSeparator: \.isNewline) {
            let line = raw.trimmingCharacters(in: .whitespaces)
            guard line.hasPrefix("#") else { continue }
            let body = line.dropFirst().trimmingCharacters(in: .whitespaces)
            if body.lowercased().hasPrefix("app:") { return body.dropFirst(4).trimmingCharacters(in: .whitespaces) }
        }
        return nil
    }

    /// The flow with its app written on top, unless it already names one. The blank line keeps it out of the first step's note.
    static func tagged(_ text: String, app: String) -> String {
        app.isEmpty || Flow.app(text) != nil || steps(text).isEmpty ? text : "# app: \(app)\n\n" + text
    }

    /// Whether a flow belongs in the list while `app` is the chosen one: its own, or one that names no app.
    static func belongs(_ text: String, to app: String) -> Bool {
        guard let own = Flow.app(text), !app.isEmpty else { return true }
        return own == app
    }

    /// Added to a failed run when the app died during it.
    static let crashNote = "The app crashed: "

    /// What the app died of, if a run's output says it crashed.
    static func crashed(_ output: String) -> String? {
        output.split(separator: "\n").first { $0.hasPrefix(crashNote) }.map { String($0.dropFirst(crashNote.count)) }
    }

    static func steps(_ text: String) -> [Step] {
        text.components(separatedBy: .newlines).enumerated().compactMap { index, raw in
            let line = raw.trimmingCharacters(in: .whitespaces)
            return line.isEmpty || line.hasPrefix("#") ? nil : Step(line: index + 1, text: line)
        }
    }

    /// Splits a line as a shell would: spaces separate, single or double quotes group, a backslash keeps the next
    /// character. `\n` is left as two characters, which is how `type` is told to press return. `nil`: open quote.
    static func words(_ line: String) -> [String]? {
        var words: [String] = []
        var word = ""
        var started = false
        var quote: Character?
        var characters = line.makeIterator()
        while let character = characters.next() {
            if character == "\\", quote != "'" {
                guard let next = characters.next() else { break }
                word += next == "n" ? "\\n" : String(next)
                started = true
            } else if let open = quote {
                if character == open { quote = nil } else { word.append(character) }
            } else if character == "\"" || character == "'" {
                quote = character
                started = true
            } else if character == " " || character == "\t" {
                if started { words.append(word) }
                word = ""
                started = false
            } else {
                word.append(character)
                started = true
            }
        }
        guard quote == nil else { return nil }
        if started { words.append(word) }
        return words
    }

    /// Replaces each `${NAME}` by its value. Secrets stay out of the file: the file says where one goes.
    static func fill(_ words: [String], values: [String: String], line: Int) -> Result<[String], Problem> {
        var filled: [String] = []
        for word in words {
            var rest = Substring(word)
            var result = ""
            while let open = rest.range(of: "${"), let close = rest[open.upperBound...].firstIndex(of: "}") {
                let name = String(rest[open.upperBound..<close])
                guard let value = values[name] else { return .failure(.missing(name: name, line: line)) }
                result += rest[..<open.lowerBound] + value
                rest = rest[rest.index(after: close)...]
            }
            filled.append(result + rest)
        }
        return .success(filled)
    }

    /// How a variable of the environment is left for the flows: `SIMULACRO_VAR_PASSWORD` fills `${PASSWORD}`.
    static let shared = "SIMULACRO_VAR_"

    /// `--set NAME=value`, as many times as needed, on top of the variables left for the flows. Never the rest of the
    /// environment: a flow written by an agent, or by someone else, could type a token of the shell on a screen.
    static func values(_ arguments: [String], environment: [String: String]) -> [String: String] {
        var values: [String: String] = [:]
        for (name, value) in environment where name.hasPrefix(shared) { values[String(name.dropFirst(shared.count))] = value }
        for (index, argument) in arguments.enumerated() where argument == "--set" && index + 1 < arguments.count {
            let pair = arguments[index + 1].split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
            if pair.count == 2 { values[String(pair[0])] = String(pair[1]) }
        }
        return values
    }

    // MARK: Recording

    /// While this file exists (and Simulacro keeps touching it) the connected app notes each tap, scroll and text
    /// entry in `recordingPath` (`Injected/Recorder.m`).
    static let recordPath = "/tmp/simulacro-record", recordingPath = "/tmp/simulacro-recording.json"

    /// One thing the user did, as the app noted it.
    struct Recorded: Decodable, Equatable {
        var `do`: String
        var id: String?, label: String?, index: Int?, x: Double?, y: Double?
        var direction: String?, text: String?, secret: Bool?, hold: Double?, double: Bool?
    }

    /// Ends any recording and removes what it noted: the steps carry what was typed.
    static func stopRecording() {
        try? FileManager.default.removeItem(atPath: recordPath)
        try? FileManager.default.removeItem(atPath: recordingPath)
    }

    static func recorded() -> [Recorded] {
        SharedFile.read(recordingPath).flatMap { try? JSONDecoder().decode([Recorded].self, from: $0) } ?? []
    }

    /// The steps of the runs before this one, given the last two readings: a list that got shorter is a new run's.
    static func kept(before: [Recorded], last: [Recorded], now: [Recorded]) -> [Recorded] {
        now.count < last.count ? before + last : before
    }

    /// Whether saving `text` would take away something the person has not seen. `seen`: the file as it was opened, nil
    /// for a flow that is not the open one.
    static func replaces(_ onDisk: String?, with text: String, seen: String?) -> Bool {
        guard let onDisk else { return false }
        return onDisk != text && onDisk != seen
    }

    /// A word as a flow line needs it: bare when it can be, otherwise in double quotes.
    static func quoted(_ text: String) -> String {
        let plain = !text.isEmpty && text.allSatisfy { $0.isLetter || $0.isNumber || "._-:/@".contains($0) } && !text.hasPrefix("-")
        if plain { return text }
        let escaped = text.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"")
        return "\"" + escaped.replacingOccurrences(of: "\n", with: "\\n") + "\""
    }

    /// The return key as a step. A line of its own, so it is there also when nothing was typed before it.
    static let returnKey = #"type "\n""#

    /// The recorded steps as flow lines. An element is named by its identifier, else by its label; only when it has
    /// neither is the point kept, with a comment saying that step will break if the layout changes.
    static func lines(_ steps: [Recorded]) -> [String] {
        var lines: [String] = []
        var secrets = 0
        for step in steps {
            let point = "\(Int(step.x ?? 0)) \(Int(step.y ?? 0))"
            switch step.do {
            case "tap":
                // Ten seconds is the most `tap` takes.
                let which =
                    ((step.index ?? 0) > 0 ? " --index \(step.index ?? 0)" : "") + (step.hold.map { " --hold \(min($0, 10))" } ?? "")
                    + (step.double == true ? " --double" : "")
                if let id = step.id, !id.isEmpty {
                    lines.append("tap \(quoted(id))\(which)")
                } else if let label = step.label, !label.isEmpty {
                    lines.append("tap --label \(quoted(label))\(which)")
                } else {
                    lines.append("# By position: nothing there has an identifier or a label. Breaks if the layout changes.")
                    lines.append("tap \(point)\(which)")
                }
            case "swipe":
                lines.append("swipe \(step.direction ?? "up") \(point)")
            case "type":
                if step.secret == true {
                    secrets += 1
                    lines.append("type \"${PASSWORD\(secrets > 1 ? "\(secrets)" : "")}\" --clear")
                } else {
                    lines.append("type \(quoted(step.text ?? "")) --clear")
                }
            case "return": lines.append(returnKey)
            default: break
            }
        }
        return lines
    }

    // MARK: From the activity of a session

    /// A flow written from what was already done in a session: nobody has to press Record first.
    struct Draft: Equatable {
        /// A step line, with the screen it was done on (the time of its `screen` event) and where it tapped: what
        /// the flow's first map is made of.
        struct Step: Equatable {
            var line: String
            var screen: Double?
            var x: Double?, y: Double?
        }
        var text = ""
        var steps: [Step] = []
        /// The screen the last step left the app on.
        var end: Double?
        /// Steps that tap a point: nothing there had a name a step could use.
        var byPosition = 0
        /// Texts to fill in: what was typed is never in a session.
        var typed = 0
        /// Things sent from the panel in the stretch, which the flow leaves as a comment.
        var sent = 0
        var relaunches = false
        /// The screen the first step was done on, when it has a name.
        var start = ""
        /// What the last line waits for; empty when the last screen says nothing a `wait` can look for.
        var check = ""
    }

    /// A screen that appears this many seconds after the last step, or after the screen before it, is not where the
    /// step led.
    static let settle = 10.0
    static let typedNote = "# What was typed is not kept: give it when running, or write it here."
    static let digitNote = "# Number keys were tapped here: which ones is not kept. Add a line for each: tap --label <digit>"
    static let noCheckNote = "# No check at the end: add a `wait` for something on the last screen, or this passes on any screen."

    /// The taps, swipes and text entries from `from` to `to` (ids of events, both included) as a flow. `events` is the
    /// whole session in order; `names` is what each screen is called, by the id of its event.
    ///
    /// The same rules as a recording (identifier, then label, then the point with a warning), with what a session
    /// cannot give said in the text itself: typed text is a `${TEXT}` to fill in, and the last line waits for the
    /// title of the screen it ended on, or says that nothing checks the end.
    static func draft(_ events: [EventEntry], from: UUID, to: UUID, names: [UUID: String] = [:], app: String = "") -> Draft {
        let touches: Set<String> = ["tap", "swipe", "typing", "return"]
        guard let first = events.firstIndex(where: { $0.id == from }), let last = events.firstIndex(where: { $0.id == to }), first <= last
        else { return Draft() }
        var draft = Draft()
        var lines: [String] = []
        var screen = events[..<first].last { $0.event.kind == "screen" }
        var written: UUID?  // the screen the last `# screen:` line was for
        var writtenName = ""
        var focused: String?  // the identifier the last step tapped: where typing goes
        var texts = 0
        var secrets = 0
        func name(_ entry: EventEntry?) -> String {
            // One line, and not a comment within the comment.
            (entry.flatMap { names[$0.id] } ?? "").split(whereSeparator: \.isNewline).joined(separator: " ").trimmingCharacters(
                in: .whitespaces)
        }
        func add(_ step: [String], x: Double? = nil, y: Double? = nil) {
            // A name of the screen right above its first step: the flow's map and its report call it that.
            // Not again when the app came back to a screen of the same name with nothing done in between.
            if let screen, screen.id != written, !name(screen).isEmpty, name(screen) != writtenName {
                lines.append("# screen: \(name(screen))")
                writtenName = name(screen)
            }
            written = screen?.id
            lines += step
            if let line = step.last { draft.steps.append(Draft.Step(line: line, screen: screen?.time, x: x, y: y)) }
        }
        // From the app's first screen: the flow starts the app itself, so it begins where this run began. Not when
        // something was sent from the panel first (a deep link, a push): a relaunch alone would not get there.
        let acts = touches.union(["action"])
        let before = events[..<first]
        if before.contains(where: { $0.event.kind == "launch" }), !before.contains(where: { acts.contains($0.event.kind) }) {
            draft.relaunches = true
            lines.append("relaunch")
            draft.steps.append(Draft.Step(line: "relaunch"))
        }
        draft.start = name(screen)
        for entry in events[first...last] {
            let event = entry.event
            switch event.kind {
            case "screen": screen = entry
            case "action":
                // Sent from the panel, not done in the app: the flow cannot do it, and what follows may depend on it.
                let sent = event.title.split(whereSeparator: \.isNewline).joined(separator: " ")
                lines.append("# Here the panel sent: \(sent.prefix(120)). The flow does not; add it if the next steps need it.")
                draft.sent += 1
            case "tap" where event.digit == true:
                if lines.last != digitNote { lines.append(digitNote) }
                focused = nil
            case "tap":
                // A name that was cut cannot be looked up. `index` counts by the identifier when there is one, so
                // without it (cut, or the app said its name does not find it) the tap goes by its point.
                let cut = { (text: String, limit: Int) in text.count > limit && text.hasSuffix("…") }
                let named = event.unnamed != true && !cut(event.id ?? "", 120)
                let id = named ? event.id : nil
                let label = named && event.cut != true && !cut(event.title, 80) ? event.title : nil
                let step = Flow.lines([Recorded(do: "tap", id: id, label: label, index: event.index, x: event.x, y: event.y)])
                if step.count > 1 { draft.byPosition += 1 }
                add(step, x: event.x, y: event.y)
                focused = id
            case "swipe":
                let ways = ["up", "down", "left", "right"]
                add(Flow.lines([Recorded(do: "swipe", x: event.x, y: event.y, direction: ways.contains(event.title) ? event.title : "up")]))
                focused = nil
            case "typing":
                draft.typed += 1
                let hole: String
                if event.secure == true {
                    secrets += 1
                    hole = "PASSWORD" + (secrets > 1 ? "\(secrets)" : "")
                } else {
                    texts += 1
                    hole = "TEXT" + (texts > 1 ? "\(texts)" : "")
                }
                // The field got the keyboard some other way than a tap on it (the Next key, the app itself, or a tap on
                // a part of it with another name): the flow taps it, or the text would go wherever the keyboard is.
                if let id = event.id, !id.isEmpty, !(id.count > 120 && id.hasSuffix("…")), id != focused {
                    add(["tap \(quoted(id))"])
                    focused = id
                }
                add([typedNote, "type \"${\(hole)}\" --clear"])
            case "return": add([returnKey])
            default: break
            }
        }
        guard !draft.steps.isEmpty, draft.steps.contains(where: { $0.line != "relaunch" }) else { return Draft() }
        // Where it ended: the screen that appeared after the last step, before anything else was done to the app,
        // and soon enough to be its doing (a `wait` gives up after that long anyway).
        var latest = events[last].time
        for entry in events[(last + 1)...] {
            if acts.contains(entry.event.kind) || entry.time - latest > settle { break }
            if entry.event.kind == "screen" {
                screen = entry
                latest = entry.time
            }
        }
        draft.end = screen?.time
        let said = [screen?.event.title, screen?.event.heading, screen?.event.top].compactMap { $0 }
            .first { !$0.isEmpty && !$0.hasSuffix("…") && !$0.contains(where: \.isNewline) }
        if let said {
            draft.check = said
            add(["wait --label \(quoted(said))"])
        } else {
            lines.append(noCheckNote)
        }
        // The blank line keeps the app's line out of the first step's note.
        draft.text = (app.isEmpty ? "" : "# app: \(app)\n\n") + lines.joined(separator: "\n") + "\n"
        return draft
    }

    /// The line that checks where a recording ended: a header of the screen if it has one, else its first named element.
    static func check(_ elements: [ScreenInfo.Element]) -> String? {
        if let header = elements.first(where: { ($0.traits ?? "").contains("header") && !$0.label.isEmpty }) {
            return "wait --label \(quoted(header.label))"
        }
        // Not a bare container: UIKit names its bars itself ("Toolbar"), and those are on every screen.
        return elements.first { !$0.identifier.isEmpty && $0.accessible != false }.map { "wait \(quoted($0.identifier))" }
    }

    /// The `${NAME}` placeholders of a flow, in order, once each: what has to be given to run it.
    static func placeholders(_ text: String) -> [String] {
        var names: [String] = []
        var rest = Substring(text)
        while let open = rest.range(of: "${"), let close = rest[open.upperBound...].firstIndex(of: "}") {
            let name = String(rest[open.upperBound..<close])
            if !name.isEmpty, !names.contains(name) { names.append(name) }
            rest = rest[rest.index(after: close)...]
        }
        return names
    }

    // MARK: Notes

    /// The note of each step, by line: the `#` comment lines right above it. A note is part of the flow's text, so it
    /// is saved, exported and read in any editor with it.
    /// The name written for a screen in a comment line ("# screen: Sign in"), or nil if the line is not one.
    /// As typed but for the one space after the colon: trimming is for whoever shows it (`FlowMap.screenName`).
    static func screenName(_ raw: Substring) -> String? {
        let line = raw.drop(while: { $0 == " " || $0 == "\t" })
        guard line.hasPrefix("#") else { return nil }
        let body = line.dropFirst().drop(while: { $0 == " " })
        guard body.lowercased().hasPrefix("screen:") else { return nil }
        let name = body.dropFirst(7)
        return String(name.hasPrefix(" ") ? name.dropFirst() : name)
    }

    /// The "line" of the screen the flow ends on: its name is a "# screen:" comment after the last step.
    static let endLine = 0

    private static func isStep(_ line: String) -> Bool {
        let text = line.trimmingCharacters(in: .whitespaces)
        return !text.isEmpty && !text.hasPrefix("#")
    }

    /// Screen names by the line of the step they sit right above (the name of the screen that step is done on),
    /// and under `endLine` the one written after the last step.
    static func screens(_ text: String) -> [Int: String] {
        var names: [Int: String] = [:]
        var pending: String?
        let lines = text.components(separatedBy: .newlines)
        for (index, raw) in lines.enumerated() {
            let line = raw.drop(while: { $0 == " " || $0 == "\t" })
            if let name = screenName(line) {
                pending = name
            } else if !line.hasPrefix("#") {
                // A blank line ends a comment block, as it does for a note: the name must touch its step.
                if !line.isEmpty, let pending, !pending.isEmpty { names[index + 1] = pending }
                pending = nil
            }
        }
        if let last = lines.lastIndex(where: isStep), let name = lines[(last + 1)...].compactMap({ screenName($0[...]) }).last,
            !name.isEmpty
        {
            names[endLine] = name
        }
        return names
    }

    /// The flow with the screen of the step on `line` named (empty removes the name). Its note stays.
    static func setScreen(_ text: String, line: Int, name: String) -> String {
        var lines = text.components(separatedBy: "\n")
        // One line: a name with a line break would turn its second half into a step.
        let clean = name.components(separatedBy: .newlines).joined(separator: " ")
        if line == endLine {
            // The end screen's name goes after the last step: any there already is replaced.
            guard let last = lines.lastIndex(where: isStep) else { return text }
            var tail = lines[(last + 1)...].filter { screenName($0[...]) == nil }
            while tail.last?.trimmingCharacters(in: .whitespaces).isEmpty == true { tail.removeLast() }
            lines.replaceSubrange((last + 1)..., with: tail + (clean.isEmpty ? [] : ["# screen: " + clean]))
            return lines.joined(separator: "\n")
        }
        let index = line - 1
        guard lines.indices.contains(index) else { return text }
        var start = index
        while start > 0, lines[start - 1].drop(while: { $0 == " " || $0 == "\t" }).hasPrefix("#") { start -= 1 }
        let kept = lines[start..<index].filter { screenName($0[...]) == nil }
        lines.replaceSubrange(start..<index, with: (clean.isEmpty ? [] : ["# screen: " + clean]) + kept)
        return lines.joined(separator: "\n")
    }

    static func notes(_ text: String) -> [Int: String] {
        var notes: [Int: String] = [:]
        var pending: [String] = []
        for (index, raw) in text.components(separatedBy: .newlines).enumerated() {
            let line = raw.drop(while: { $0 == " " || $0 == "\t" })
            if screenName(line) != nil {
                // The screen's name, not part of the step's note.
            } else if line.hasPrefix("#") {
                // One space after the mark is the mark's; any other is the writer's (a trailing one while still typing).
                let body = line.dropFirst()
                pending.append(String(body.hasPrefix(" ") ? body.dropFirst() : body))
            } else {
                if !line.isEmpty, !pending.isEmpty { notes[index + 1] = pending.joined(separator: "\n") }
                pending = []
            }
        }
        return notes
    }

    /// The flow with the note of the step on `line` replaced (empty removes it).
    static func setNote(_ text: String, line: Int, note: String) -> String {
        var lines = text.components(separatedBy: "\n")
        let index = line - 1
        guard lines.indices.contains(index) else { return text }
        var start = index
        while start > 0, lines[start - 1].drop(while: { $0 == " " || $0 == "\t" }).hasPrefix("#") { start -= 1 }
        let fresh = note.isEmpty ? [] : note.components(separatedBy: .newlines).map { "# " + $0 }
        let named = lines[start..<index].filter { screenName($0[...]) != nil }
        lines.replaceSubrange(start..<index, with: named + fresh)
        return lines.joined(separator: "\n")
    }

    static let screenshotPrefix = "Screen at that moment: "

    /// What a run says when the first element it looks for is not on screen: the app is not where the flow begins.
    static let elsewhereNote =
        "The app is not on the screen this flow starts from: go there first, or run it again with --restart to begin from the app's first screen."

    /// "Flow", then "Flow 2", "Flow 3"…: the first one no saved flow has.
    static func freeName(_ base: String, taken: [String]) -> String {
        // The disk does not tell "flow" from "Flow": neither does this.
        let used = Set(taken.map { $0.lowercased() })
        if !used.contains(base.lowercased()) { return base }
        return (2...).lazy.map { "\(base) \($0)" }.first { !used.contains($0.lowercased()) } ?? base
    }

    /// Printed while a run waits for a relaunched app to reach its first screen: the window shows it as "starting".
    static let startingNote = "Waiting for the app to finish starting…"
    /// What a run says when a relaunched app never showed the first element.
    static let notReadyNote =
        "The app was relaunched and that element never showed: it may open on another screen (a sign-in, a notice), or need longer (--timeout <seconds>)."

    /// Printed when a run holds between two steps, followed by the number of the step it will do next.
    static let pausedNote = "Paused before step "
    static var controlPath: String { NSTemporaryDirectory() + "simulacro-flow-control" }

    /// Whether a run holds before this step (counted from 1): the control file says "pause", or "until N" and
    /// step N is done. Anything else, or no file, goes on.
    static func holds(_ order: String?, before step: Int) -> Bool {
        guard let order = order?.trimmingCharacters(in: .whitespacesAndNewlines) else { return false }
        if order == "pause" { return true }
        if order.hasPrefix("until "), let last = Int(order.dropFirst(6)) { return step > last }
        return false
    }

    /// Whether what a run printed last is that it is holding, not a step that began after it.
    static func paused(_ output: String) -> Bool {
        let lines = "\n" + output  // so the first line counts as a line too
        guard let note = lines.range(of: "\n" + pausedNote, options: .backwards) else { return false }
        guard let step = lines.range(of: "\n> ", options: .backwards) else { return true }
        return note.lowerBound > step.lowerBound
    }

    /// A step as a menu row: without the `--label` word and cut in the middle, where a long accessibility label
    /// (a whole card read aloud) says the least.
    static func brief(_ step: String, limit: Int = 48) -> String {
        let text = step.replacingOccurrences(of: "--label ", with: "")
        guard text.count > limit else { return text }
        return text.prefix(limit / 2) + "…" + text.suffix(limit / 2 - 1)
    }

    static func startedElsewhere(_ output: String) -> Bool { output.contains(elsewhereNote) }

    /// The screenshot a failed run says it left, if the file is still there.
    static func screenshot(in output: String) -> URL? {
        guard let line = output.split(separator: "\n").last(where: { $0.hasPrefix(screenshotPrefix) }) else { return nil }
        let url = URL(fileURLWithPath: String(line.dropFirst(screenshotPrefix.count)))
        return FileManager.default.fileExists(atPath: url.path) ? url : nil
    }
}
