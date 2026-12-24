import Foundation

/// The saved sessions: reading the one being viewed as it grows, what is written into it from here, and tidying up.
extension PanelModel {
    /// The folder was called `Sesiones` before the code moved to English: carry it over once.
    nonisolated static func migrateSessionsFolder() {
        let old = sessionsFolder.deletingLastPathComponent().appendingPathComponent("Sesiones")
        let files = FileManager.default
        guard files.fileExists(atPath: old.path), !files.fileExists(atPath: sessionsFolder.path) else { return }
        do { try files.moveItem(at: old, to: sessionsFolder) } catch {
            // Not fatal: new sessions go to the new folder; the old ones stay where they were.
            NSLog("Simulacro: could not move %@ to %@: %@", old.path, sessionsFolder.path, error.localizedDescription)
        }
    }

    /// Keeps alive the files that tell the library what is on. Not from a snapshot: those belong to the copy in use.
    func heartbeat() {
        keepModes()
        // Only while this window records: a file left by a command that was cut short must die on its own,
        // or connected apps would go on writing every tap and typed text to /tmp.
        if recordingFlow { readRecording() }
        // Rules changed from outside (`simulacro mock`): taken in, or they would not show in Settings and the next
        // edit here would write over them.
        if let stored = UserDefaults.standard.data(forKey: "network.mocks"), stored != mocksStored { mocks = Prefs.load("network.mocks") }
        // The rules file is written here the first time (and again if something removed it).
        if lutimes(Self.mocksPath, nil) != 0, mocks.contains(where: \.on) { writeMocks() }
        decryptor.keepAlive()
    }

    /// The touch alone, on a timer that also runs while a dialog or a menu is open: those stop every other one, and after
    /// ten seconds of a save panel the app was back on the real network.
    func keepModes() {
        // The library ignores a mode file that has not been touched for 10 s, so a mode never outlives Simulacro.
        for path in [ScreenInfo.slowPath, TouchInfo.modePath, Self.conditionPath, Remote.touchesPath] { lutimes(path, nil) }
        if recordingFlow { lutimes(Flow.recordPath, nil) }
        lutimes(Self.mocksPath, nil)
        lutimes(Decryptor.path, nil)
    }

    /// The session on show, of the ones there are, newest first: the pinned one, or the latest of the chosen app. An app with
    /// none has nothing to show: another app's run was taken for its own. Of the place acted on, too: the same app can have
    /// one on the simulator and one on a physical device.
    nonisolated static func viewed(pinned: URL?, app: String, device: String, sessions: [(url: URL, app: String, device: String)]) -> URL? {
        if let pinned, sessions.contains(where: { $0.url == pinned }) { return pinned }
        return sessions.first { $0.device == device && (app.isEmpty || $0.app == app) }?.url
    }

    /// Lists the saved sessions and reads the new lines of the one being viewed. Called every half second.
    func readNetwork() {
        if Snapshot.path == nil { heartbeat() }
        let files =
            (try? FileManager.default.contentsOfDirectory(
                at: Self.sessionsFolder, includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
        let known = Dictionary(uniqueKeysWithValues: sessions.map { ($0.url, $0) })
        sessions = files.filter { $0.pathExtension == "jsonl" }
            .compactMap { known[$0]?.refreshed() ?? Session(url: $0) }
            .sorted { $0.start > $1.start }
        let wanted = Self.viewed(
            pinned: pinned, app: app, device: target, sessions: sessions.map { ($0.url, $0.app, $0.device) })
        if wanted != current {
            current = wanted
            reload()
            if wanted == nil { lookForCrash() }  // forgets the one of the session that was on show
        }
        guard let current, let file = try? FileHandle(forReadingFrom: current) else { return }
        defer { try? file.close() }
        guard (try? file.seek(toOffset: networkOffset)) != nil else { return }
        // At most this much at a time: a session of 40 MB read in one go held the window for about a second.
        let fresh = (try? file.read(upToCount: 8 << 20)) ?? Data()
        lookForCrash()
        guard !fresh.isEmpty else { return }
        networkOffset += UInt64(fresh.count)
        var lines = (networkRest + fresh).split(separator: UInt8(ascii: "\n"), omittingEmptySubsequences: false)
        networkRest = Data(lines.removeLast())
        for line in lines {
            if let entry = try? JSONDecoder().decode(NetEntry.self, from: Data(line)) {
                requests.append(entry)
            } else if let entry = try? JSONDecoder().decode(ConsoleEntry.self, from: Data(line)) {
                console.append(entry)
            } else if let entry = try? JSONDecoder().decode(EventEntry.self, from: Data(line)) {
                if let images = entry.event.images, !images.isEmpty { appImages = images }
                events.append(entry)
                if entry.event.kind == "screen" { screenAppeared(entry) }
            } else if let entry = try? JSONDecoder().decode(Decryptor.Sealed.self, from: Data(line)) {
                decryptor.take(entry)
            }
        }
        // ponytail: only the latest entries stay in memory; the session file keeps everything.
        if requests.count > 1000 { requests.removeFirst(requests.count - 1000) }
        // Apple's frameworks write thousands of lines per minute: they are trimmed separately so they do not push out the app's.
        let system = console.count { $0.kind == "system" }
        if system > 4000 {
            var extra = system - 4000
            console.removeAll { entry in
                guard extra > 0, entry.kind == "system" else { return false }
                extra -= 1
                return true
            }
        }
        if console.count > 20000 { console.removeFirst(console.count - 20000) }
        if events.count > 5000 { events.removeFirst(events.count - 5000) }
        rebuildActivity()
    }

    /// Forgets what was read: the next pass reads the chosen session from its start.
    func reload() {
        requests = []
        decryptor.forget()
        console = []
        events = []
        activity = []
        forgetScreenShots()
        appImages = []
        consoleFocus = nil
        networkOffset = 0
        networkRest = Data()
    }

    /// Only while its tab is the one shown: merging and sorting up to 20,000 lines twice a second is not free.
    func rebuildActivity(force: Bool = false) {
        // And only while the monitor is open: showing it rebuilds what was missed.
        guard force || (monitorTab == "activity" && (monitorWindow?.isVisible == true || monitorWindow?.isMiniaturized == true)) else {
            return
        }
        activity = Activity.items(requests: requests, console: console, events: events, crash: crash)
        if let pick = activityPick, let item = activity.last(where: { $0.kind == pick }) { activitySelection = item.id }
        locateScreens()
    }

    /// Writes what was just done from here into the session of the chosen app, so Activity shows it in its place
    /// among what the app did next. With no connected run of that app there is nowhere to write it.
    func note(_ arguments: [String]) {
        guard let text = Activity.action(arguments.filter { $0 != app }),
            let running = runningSession,
            let line = Activity.line(app: app, kind: "action", title: text)
        else { return }
        Activity.append(line, to: running.url)
    }

    /// Leaves a mark in the run of the chosen app, at this moment: a place to find again in Activity, to cut a flow
    /// by, or to copy from. Says so in the panel, and says why not when no connected run is there to hold it.
    @discardableResult
    func mark(_ text: String = "") -> Bool {
        guard let running = runningSession,
            let line = Activity.line(app: app, kind: "mark", title: String(text.prefix(200)))
        else {
            error = L("activity.mark.no_app")
            return false
        }
        Activity.append(line, to: running.url)
        say(String(format: L("activity.mark.done"), ActivityView.time(Date().timeIntervalSince1970)), for: 4)
        return true
    }

    /// Looks for the report of the viewed session once it has ended. macOS writes it a few seconds after the crash,
    /// so a session that has just ended is asked about several times; an old one, once.
    func lookForCrash() {
        guard let session else {
            crash = nil
            crashFor = nil
            return
        }
        if crashFor != session.url {
            crash = nil
            crashPlace = nil
            crashFor = session.url
            crashTries = 0
            crashNext = .distantPast
        }
        let recent = Date().timeIntervalSince(session.end) < 30
        guard !session.running, crash == nil, crashTries < (recent ? 10 : 1), Date() >= crashNext else { return }
        crashTries += 1
        crashNext = Date().addingTimeInterval(2)
        let url = session.url
        DispatchQueue.global(qos: .utility).async {
            guard let found = Crash.find(session) else { return }
            let place = found.location()
            DispatchQueue.main.async {
                guard self.crashFor == url else { return }
                self.crash = found
                self.crashPlace = place
                self.rebuildActivity()
            }
        }
    }

    /// Compares the run being viewed with another one, the older of the two first.
    func compare(with other: Session) {
        guard let session else { return }
        let (older, newer) = other.start <= session.start ? (other, session) : (session, other)
        comparison = nil
        comparing = true
        DispatchQueue.global(qos: .userInitiated).async {
            let before = Compare.run(older)
            let after = Compare.run(newer)
            let result = Compare.runs(before, after, same: older.url == newer.url, otherApp: older.app != newer.app)
            DispatchQueue.main.async {
                // Not if the sheet was closed meanwhile, or the next one would open showing this.
                if self.comparing { self.comparison = Comparison(before: before, after: after, result: result) }
            }
        }
    }

    /// Clears what is shown. What is saved stays untouched: choosing the session again brings it back.
    func clearView() {
        requests = []
        console = []
        events = []
        activity = []
        forgetScreenShots()
        consoleFocus = nil
    }

    /// What a button does: asks first, and the files go to the Trash, where they can be put back. Before, one
    /// click in a menu erased every saved session for good (user report, 2026-12-19).
    func askToDelete(_ chosen: [Session]) {
        guard !chosen.isEmpty else { return }
        let targets = chosen.filter { !$0.running }
        guard !targets.isEmpty else {
            error = L("monitor.delete_running")
            return
        }
        let title =
            targets.count == 1
            ? String(format: L("monitor.delete_session_title"), targets[0].name)
            : String(format: L("monitor.delete_sessions_title"), targets.count)
        let message = L("monitor.delete_sessions_message") + (targets.count < chosen.count ? "\n\n" + L("monitor.delete_running") : "")
        guard Confirm.ask(title, message, button: L("tools.trash")) else { return }
        delete(targets, toTrash: true)
    }

    func delete(_ targets: [Session], toTrash: Bool = false) {
        // Never the one being written: its app has the file open and would go on writing to it, in the Trash, unseen.
        for target in targets where !target.running {
            // A volume with no Trash refuses: then the file is removed, which is what was asked and confirmed.
            if toTrash, (try? FileManager.default.trashItem(at: target.url, resultingItemURL: nil)) != nil { continue }
            try? FileManager.default.removeItem(at: target.url)
        }
        pinned = nil
        current = nil
        reload()
    }

    /// When Simulacro opens: keep only the most recent sessions (100 by default).
    func pruneSessions() {
        readNetwork()
        delete(Array(sessions.dropFirst(Prefs.keepSessions)))
    }
}
