import SwiftUI
import UniformTypeIdentifiers

extension PanelModel {
    func loadFlows() {
        let files = (try? FileManager.default.contentsOfDirectory(at: Flow.folder, includingPropertiesForKeys: nil)) ?? []
        allFlows = files.filter { $0.pathExtension == "flow" }.map { $0.deletingPathExtension().lastPathComponent }.sorted()
        // Only the flows of the chosen app: the steps of another app's flow would be run on this one.
        flows = allFlows.filter { Flow.belongs((try? String(contentsOf: Flow.file($0), encoding: .utf8)) ?? "", to: app) }
        // The open flow is of another app now: put it away, unless that would lose work.
        if !flowName.isEmpty, allFlows.contains(flowName), !flows.contains(flowName), !recordingFlow, flowProcess == nil, !flowUnsaved {
            closeFlow()
        }
    }

    private func closeFlow() {
        (flowName, flowText, flowOutput, flowOpen, flowSeen) = ("", "", "", "", "")
        loadFlowMap()
    }

    /// What is in the editor is not what is on disk (or is not on disk at all).
    var flowUnsaved: Bool {
        flowText != ((try? String(contentsOf: Flow.file(flowName.isEmpty ? " " : flowName), encoding: .utf8)) ?? "")
    }

    func openFlow(_ name: String) {
        let text = (try? String(contentsOf: Flow.file(name), encoding: .utf8)) ?? ""
        // The one already open is opened again only if its file changed underneath.
        guard !recordingFlow, !flowFinishing, name != flowOpen || name != flowName || name.isEmpty || text != flowSeen else { return }
        // A recording takes a walk through the app to make again: never thrown away by a click on the list.
        if flowUnsaved, !Confirm.ask(L("flows.discard_title"), L("flows.discard_message"), button: L("flows.discard")) { return }
        (flowName, flowText, flowOutput, flowOpen, flowSeen) = (name, text, "", name, text)
        loadFlowMap()
    }

    /// Reads the open flow's screenshots from its folder.
    func loadFlowMap() {
        let file = Flow.file(flowOpen.isEmpty ? " " : flowOpen)
        flowMap = flowOpen.isEmpty ? nil : FlowMap.load(for: file)
        boardUndo?.removeAllActions(withTarget: self)  // the layouts remembered belong to the map that was replaced
        let folder = FlowMap.folder(for: file)
        flowImages = Dictionary(
            uniqueKeysWithValues: Set(flowMap?.shots.map(\.image) ?? []).compactMap { name in
                NSImage(contentsOf: folder.appendingPathComponent(name)).map { (name, $0) }
            })
        flowDetails = Dictionary(
            uniqueKeysWithValues: flowImages.keys.compactMap { name in FlowMap.detail(name, in: folder).map { (name, $0) } })
        flowSignatures = flowImages.compactMapValues { $0.cgImage(forProposedRect: nil, context: nil, hints: nil).map(FlowMap.signature) }
    }

    /// Leaves a screen where it was dragged on the board (or, with nil, puts every screen back in its row).
    func placeShot(_ image: String?, x: Double = 0, y: Double = 0) {
        guard var map = flowMap else { return }
        for index in map.shots.indices where image == nil || map.shots[index].image == image {
            (map.shots[index].px, map.shots[index].py) = image == nil ? (nil, nil) : (x, y)
        }
        setBoard(map)
    }

    /// Replaces the board (where each screen and note is) and remembers the one before, so that ⌘Z brings it back
    /// and ⇧⌘Z the new one again. Typing in a note is not remembered here: the text field undoes its own typing.
    func setBoard(_ map: FlowMap, undoable: Bool = true) {
        let old = flowMap
        let name = flowOpen  // not the name field: with another flow's name typed there, its board would be written over
        flowMap = map
        map.save(in: FlowMap.folder(for: Flow.file(name)))
        guard undoable, let old, old != map else { return }
        boardUndo?.registerUndo(withTarget: self) { model in
            guard model.flowOpen == name else { return }
            // Where things were, not what the notes said: typing is not part of this stack and must survive it.
            var back = old
            let texts = Dictionary((model.flowMap?.stickies ?? []).map { ($0.id, $0.text) }, uniquingKeysWith: { first, _ in first })
            back.stickies = old.stickies?.map { note in
                var note = note
                note.text = texts[note.id] ?? note.text
                return note
            }
            model.setBoard(back)
        }
    }

    /// Adds, changes or (with nil) removes a loose note on the board.
    func setSticky(_ id: String, undoable: Bool = true, _ change: ((inout FlowMap.Sticky) -> Void)?, at place: CGPoint = .zero) {
        guard var map = flowMap else { return }
        var notes = map.stickies ?? []
        if let index = notes.firstIndex(where: { $0.id == id }) {
            if let change { change(&notes[index]) } else { notes.remove(at: index) }
        } else if change != nil, notes.count < 100 {
            notes.append(.init(id: id, text: "", x: place.x, y: place.y))
        }
        map.stickies = notes.isEmpty ? nil : notes
        setBoard(map, undoable: undoable)
    }

    /// Where the screenshots taken while recording wait until the flow has a name to be kept under.
    nonisolated static var recordShotsFolder: URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("simulacro-record-shots")
    }

    /// Screenshots taken while recording become the flow's first map: the screen before each step is the one taken
    /// after the step before it. Rough (a transition may still be moving); the first run with the map replaces them.
    func keepRecordedShots(_ recorded: [Flow.Recorded], check: String?, for file: URL) {
        let manager = FileManager.default
        let folder = FlowMap.folder(for: file)
        try? manager.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        var map = FlowMap.load(for: file) ?? FlowMap()
        if map.shots.last?.text.isEmpty == true { map.shots.removeLast() }  // that end is no longer the end
        let stamp = Int(Date().timeIntervalSince1970)
        // When each screenshot was taken says when its step happened (0.7 s before, plus up to half a second to
        // notice it): what the app did from one step to the next belongs to the screen that step led to.
        func taken(_ index: Int) -> Double? {
            let file = Self.recordShotsFolder.appendingPathComponent("\(index).png")
            return (try? file.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate?.timeIntervalSince1970
        }
        let began = taken(0) ?? Date().timeIntervalSince1970
        var details: [String: FlowMap.Detail] = [:]
        var names: [String] = []
        func keep(_ shot: Int, text: String, x: Double?, y: Double?) {
            // The newest screenshot that is not later than this moment: quick taps may have skipped one.
            guard
                let source = (0...shot).reversed().map({ Self.recordShotsFolder.appendingPathComponent("\($0).png") })
                    .first(where: { manager.fileExists(atPath: $0.path) })
            else { return }
            let name = "r\(stamp)-\(String(format: "%03d", map.shots.count)).png"
            guard (try? manager.copyItem(at: source, to: folder.appendingPathComponent(name))) != nil else { return }
            map.shots.append(FlowMap.Shot(text: text, image: name, x: x, y: y))
            // This screen lasts until the next step; the last one, until the recording stopped.
            let until = shot >= recorded.count ? nil : ((shot + 1)...recorded.count).lazy.compactMap { taken($0) }.first.map { $0 - 1 }
            details[name] = FlowMap.Detail(at: until ?? .greatestFiniteMagnitude, elements: [], calls: [], logs: [])
            names.append(name)
        }
        var written = 0
        for (index, step) in recorded.enumerated() {
            let lines = Flow.lines(Array(recorded.prefix(index + 1)))
            guard let text = lines.dropFirst(written).last(where: { !$0.hasPrefix("#") }) else { continue }
            written = lines.count
            keep(index, text: text, x: step.do == "tap" ? step.x : nil, y: step.do == "tap" ? step.y : nil)
        }
        // The closing `wait` looks at the screen the recording ended on, and so does the end.
        if let check { keep(recorded.count, text: check, x: nil, y: nil) }
        keep(recorded.count, text: "", x: nil, y: nil)
        map.save(in: folder)
        FlowMap.fill(&details, images: names, began: began, bundle: app.isEmpty ? nil : app)
        for name in names { details[name].map { FlowMap.save($0, for: name, in: folder) } }
        try? manager.removeItem(at: Self.recordShotsFolder)
    }

    /// One screenshot per recorded step, a moment after it so the screen it led to has settled.
    private func shootRecording(_ count: Int, after delay: Double) {
        recordShots = count
        DispatchQueue.global().asyncAfter(deadline: .now() + delay) {
            FlowMap.capture(to: Self.recordShotsFolder.appendingPathComponent("\(count).png"))
        }
    }

    /// A zip with the flow and its screenshots, for someone with the same project to import.
    func exportFlow() {
        guard let file = saveFlow() else { return }
        // The screenshots are of the real app with real data in it: said before they leave in a file.
        // The logs stay behind unless asked for: apps print tokens and personal data in them.
        var logs = false
        if flowMap?.shots.isEmpty == false {
            let alert = NSAlert()
            alert.alertStyle = .warning
            alert.messageText = L("flows.export_warning_title")
            alert.informativeText = L("flows.export_warning_message")
            alert.addButton(withTitle: L("flows.export"))
            alert.addButton(withTitle: L("common.cancel"))
            let include = NSButton(checkboxWithTitle: L("flows.export_logs"), target: nil, action: nil)
            include.state = .off
            alert.accessoryView = include
            NSApp.activate(ignoringOtherApps: true)
            guard alert.runModal() == .alertFirstButtonReturn else { return }
            logs = include.state == .on
        }
        let panel = NSSavePanel()
        panel.nameFieldStringValue = flowName + ".flow.zip"
        guard panel.runModal() == .OK, let target = panel.url else { return }
        if !FlowMap.export(flow: file, to: target, logs: logs) {
            flowOutput = L("flows.export_failed")
            flowFailed = true
        }
    }

    /// Brings in a package someone exported (or a bare `.flow`). It is opened to be read, never run.
    func importFlow() {
        guard !recordingFlow, !flowFinishing else { return }
        if flowUnsaved, !Confirm.ask(L("flows.discard_title"), L("flows.discard_message"), button: L("flows.discard")) { return }
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.zip] + [UTType(filenameExtension: "flow")].compactMap { $0 }
        guard panel.runModal() == .OK, let package = panel.url else { return }
        switch FlowMap.importPackage(package, into: Flow.folder) {
        case .failure(let problem):
            flowOutput = L(problem.key)
            flowFailed = true
        case .success(let imported):
            loadFlows()
            (flowName, flowText, flowOutput, flowOpen, flowSeen) = (imported.name, imported.text, "", imported.name, imported.text)
            loadFlowMap()
            if !imported.unusual.isEmpty {
                let alert = NSAlert()
                alert.alertStyle = .warning
                alert.messageText = L("flows.import_unusual_title")
                alert.informativeText = L("flows.import_unusual_message") + "\n\n" + imported.unusual.prefix(12).joined(separator: "\n")
                alert.runModal()
            }
        }
    }

    /// Saves the flow under its name and returns where. What is there and is not what was opened (another flow with that
    /// name, or this one changed by an agent or another editor) is asked about first, and goes to the Trash.
    @discardableResult
    func saveFlow() -> URL? {
        guard let name = Flow.cleanName(flowName) else {
            flowOutput = L("flows.needs_name")
            flowFailed = true
            return nil
        }
        let file = Flow.folder.appendingPathComponent(name + ".flow")
        // A flow of another app is not in the list, so its name looks free: never written over.
        if let other = try? String(contentsOf: file, encoding: .utf8), !Flow.belongs(other, to: app) {
            flowOutput = L("flows.name_taken")
            flowFailed = true
            return nil
        }
        let text = Flow.tagged(flowText, app: app)
        let same = name.caseInsensitiveCompare(flowOpen) == .orderedSame  // as the disk sees it
        let onDisk = try? String(contentsOf: file, encoding: .utf8)
        let manager = FileManager.default
        if Flow.replaces(onDisk, with: text, seen: same ? flowSeen : nil) {
            guard Confirm.ask(String(format: L("flows.replace_title"), name), L("flows.replace_message"), button: L("flows.replace"))
            else { return nil }
            do {
                try manager.trashItem(at: file, resultingItemURL: nil)
                if !same, manager.fileExists(atPath: FlowMap.folder(for: file).path) {
                    try manager.trashItem(at: FlowMap.folder(for: file), resultingItemURL: nil)
                }
            } catch {
                flowOutput = error.localizedDescription
                flowFailed = true
                return nil
            }
        }
        flowText = text
        do {
            try FileManager.default.createDirectory(
                at: Flow.folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            try flowText.write(to: file, atomically: true, encoding: .utf8)
        } catch {
            flowOutput = error.localizedDescription
            flowFailed = true
            return nil
        }
        // Saved under another name: its screenshots, places and notes go with it.
        if !same, !flowOpen.isEmpty {
            try? manager.copyItem(at: FlowMap.folder(for: Flow.file(flowOpen)), to: FlowMap.folder(for: file))
        }
        (flowName, flowOpen, flowSeen) = (name, name, text)
        loadFlows()
        return file
    }

    /// Why a flow cannot be made from the viewed session right now, in words; nil when it can.
    var activityFlowProblem: String? {
        if recordingFlow || flowFinishing { return L("activity.flow.recording") }
        if flowProcess != nil { return L("activity.flow.running") }
        // A flow is listed and run for the app chosen in the panel: one written from another app's session would be
        // saved and then not be there.
        if let session, !app.isEmpty, session.app != app { return L("activity.flow.other_app") }
        return nil
    }

    /// Saves a flow written from the activity under a new name, with the pictures of its screens as its first map, and
    /// opens it in Flows. Returns what went wrong, "" when the person chose to keep the unsaved flow that is open, and
    /// nil when it is done. Never writes over a flow, and never over unsaved work without asking.
    func createFlow(_ draft: Flow.Draft, named raw: String) -> String? {
        if let problem = activityFlowProblem { return problem }
        guard let name = Flow.cleanName(raw) else { return L("flows.needs_name") }
        // The disk does not tell "Trips" from "trips", and a flow of another app is not in the list but is in the folder.
        loadFlows()
        guard !allFlows.contains(where: { $0.caseInsensitiveCompare(name) == .orderedSame }),
            !FileManager.default.fileExists(atPath: Flow.file(name).path)
        else { return L("activity.flow.name_taken") }
        guard !draft.text.isEmpty else { return L("activity.flow.none") }
        if flowUnsaved, !Confirm.ask(L("flows.discard_title"), L("flows.discard_message"), button: L("flows.discard")) { return "" }
        let before = (flowName, flowText, flowOutput, flowFailed, flowOpen)
        (flowName, flowText, flowOpen) = (name, draft.text, "")
        guard let file = saveFlow() else {
            let problem = flowOutput
            (flowName, flowText, flowOutput, flowFailed, flowOpen) = before
            return problem.isEmpty ? L("flows.needs_name") : problem
        }
        flowOutput = ""
        flowFailed = false
        // The screen each step was done on, as it looked when it appeared. Rough, like the ones of a recording: the
        // first run replaces them.
        let folder = FlowMap.folder(for: file)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        var map = FlowMap()
        let stamp = Int(Date().timeIntervalSince1970)
        func keep(_ text: String, screen: Double?, x: Double? = nil, y: Double? = nil) {
            guard let png = screen.flatMap({ screenShots[$0]?.png }) else { return }
            let image = "a\(stamp)-\(String(format: "%03d", map.shots.count)).png"
            let target = folder.appendingPathComponent(image)
            guard (try? png.write(to: target, options: .atomic)) != nil else { return }
            try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: target.path)
            map.shots.append(FlowMap.Shot(text: text, image: image, x: x, y: y))
        }
        for step in draft.steps { keep(step.line, screen: step.screen, x: step.x, y: step.y) }
        keep("", screen: draft.end)
        if !map.shots.isEmpty { map.save(in: folder) }
        loadFlowMap()
        monitorTab = "flows"
        return nil
    }

    /// To the Trash, never erased: a flow is someone's work.
    func deleteFlow(_ name: String? = nil) {
        let target = name ?? flowOpen
        guard Confirm.ask(String(format: L("flows.delete_title"), target), L("flows.delete_message"), button: L("flows.delete")) else {
            return
        }
        do { try FileManager.default.trashItem(at: Flow.file(target), resultingItemURL: nil) } catch {
            flowOutput = error.localizedDescription
            flowFailed = true
            return
        }
        try? FileManager.default.trashItem(at: FlowMap.folder(for: Flow.file(target)), resultingItemURL: nil)
        if target == flowOpen { closeFlow() }
        loadFlows()
    }

    /// Starts or stops noting what is done in the connected app. What was already written stays: recording adds to it.
    func toggleFlowRecording() {
        if recordingFlow {
            readRecording()
            recordingFlow = false
            flowFinishing = true
            let recorded = recordedBefore + recordedLast
            try? FileManager.default.removeItem(atPath: Flow.recordPath)
            // Where it ended is checked by the flow from now on: without that line it would "pass" on any screen.
            DispatchQueue.global().async {
                let check = ScreenInfo.capture().flatMap { Flow.check($0.elements) }
                DispatchQueue.main.async {
                    if let check, !self.flowText.hasSuffix(check + "\n") { self.flowText += check + "\n" }
                    // Kept at once when it has a name; without one, opening another flow asks first.
                    if !self.flowName.trimmingCharacters(in: .whitespaces).isEmpty, let file = self.saveFlow() {
                        self.keepRecordedShots(recorded, check: check, for: file)
                        self.loadFlowMap()
                    }
                    try? FileManager.default.removeItem(atPath: Flow.recordingPath)
                    self.flowFinishing = false
                }
            }
        } else if !flowFinishing {
            try? FileManager.default.removeItem(atPath: Flow.recordingPath)
            try? SharedFile.write(Data(), to: Flow.recordPath)
            flowBase = flowText.isEmpty || flowText.hasSuffix("\n") ? flowText : flowText + "\n"
            flowOutput = ""
            (recordedBefore, recordedLast) = ([], [])
            recordingFlow = true
            try? FileManager.default.removeItem(at: Self.recordShotsFolder)
            try? FileManager.default.createDirectory(
                at: Self.recordShotsFolder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            shootRecording(0, after: 0)
        }
    }

    /// The steps noted so far, after what the flow already had.
    func readRecording() {
        let now = Flow.recorded()
        // Fewer than before: the app started again, and with it its list. What the run before noted stays.
        recordedBefore = Flow.kept(before: recordedBefore, last: recordedLast, now: now)
        recordedLast = now
        let recorded = recordedBefore + now
        if recorded.count > recordShots { shootRecording(recorded.count, after: 0.7) }
        let lines = Flow.lines(recorded)
        flowText = flowBase + lines.map { $0 + "\n" }.joined()
    }

    /// Saves and runs the flow with this same binary as a command, and shows what it printed.
    /// `restart`: relaunch the app first, so the flow begins from the app's first screen wherever it was left.
    /// Tells the running flow what to do between steps: "pause", "step" (one more, then hold), or nil to go on.
    func flowControl(_ order: String?) {
        if let order {
            FileManager.default.createFile(atPath: Flow.controlPath, contents: Data(order.utf8), attributes: [.posixPermissions: 0o600])
        } else {
            try? FileManager.default.removeItem(atPath: Flow.controlPath)
        }
        if order != "pause" { flowPaused = false }
    }

    /// `control`: how it begins — "pause" to go step by step from the first, "until N" to hold after step N.
    func runFlow(values: [String: String], restart: Bool = false, control: String? = nil) {
        guard !flowRunning, let file = saveFlow() else { return }
        let process = Process()
        let pipe = Pipe()
        process.executableURL = URL(fileURLWithPath: Bundle.main.executablePath ?? CommandLine.arguments[0])
        // `--app`: the one to open if none answers.
        process.arguments = ["flow", file.path, "--map"] + (app.isEmpty ? [] : ["--app", app]) + (restart ? ["--restart"] : [])
        // Through the environment, not the arguments: those show in the process list, and one of these is a password.
        process.environment = ProcessInfo.processInfo.environment
        for (name, value) in values where !value.isEmpty { process.environment?[Flow.shared + name] = value }
        process.environment?["SIMULACRO_FLOW_CONTROL"] = Flow.controlPath
        flowControl(control)
        process.standardOutput = pipe
        process.standardError = pipe
        flowRunning = true
        flowOutput = ""
        flowStep = 0
        flowStepText = ""
        flowTotal = Flow.steps(flowText).count
        flowStarted = Date()
        flowStopped = false
        flowStarting = false
        flowPaused = false
        flowPausedSeconds = 0
        flowProcess = process
        DispatchQueue.global().async {
            do { try process.run() } catch {
                return DispatchQueue.main.async {
                    self.flowOutput = error.localizedDescription
                    self.flowFailed = true
                    self.flowRunning = false
                    self.flowProcess = nil
                }
            }
            // Read as it comes: the command prints "> line<tab>text" as each step starts, which is the progress.
            var output = ""
            while true {
                let data = pipe.fileHandleForReading.availableData
                if data.isEmpty { break }
                let piece = String(decoding: data, as: UTF8.self)
                output += piece
                let started = piece.split(separator: "\n").filter { $0.hasPrefix("> ") }
                // Until the next step begins: the note comes right after the line of the step that waits.
                let starting = piece.contains(Flow.startingNote)
                if starting || !started.isEmpty { DispatchQueue.main.async { self.flowStarting = starting } }
                let paused = Flow.paused(output)
                DispatchQueue.main.async { self.flowPaused = paused }
                guard let last = started.last else { continue }
                let text = last.split(separator: "\t", maxSplits: 1).last.map(String.init) ?? ""
                DispatchQueue.main.async {
                    // ponytail: a nested flow prints its own steps too, so the count is capped at the total.
                    self.flowStep = min(self.flowStep + started.count, max(self.flowTotal, 1))
                    self.flowStepText = text
                }
            }
            process.waitUntilExit()
            let whole = output
            DispatchQueue.main.async {
                self.flowOutput = whole
                self.flowFailed = process.terminationStatus != 0
                // Stop ends the command with a signal; a step that fails ends it with a status.
                self.flowStopped = process.terminationReason == .uncaughtSignal
                self.flowEnded = Date()
                self.flowStarting = false
                self.flowControl(nil)
                self.flowPaused = false
                self.flowSeconds = max(Date().timeIntervalSince(self.flowStarted ?? Date()) - self.flowPausedSeconds, 0)
                self.flowProcess = nil
                self.flowRunning = false
                self.loadFlowMap()
            }
        }
    }
}
