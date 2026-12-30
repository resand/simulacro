import AppKit

/// Reviewing the interface without screen recording permission: `SIMULACRO_SNAPSHOT=<png>` draws one view to a file
/// and exits. The glass does not show in that image, nor do scroll views in a side column: it is for checking layout.
///
/// `SIMULACRO_SNAPSHOT_VIEW` chooses the view; without it, the panel:
/// - `notices`: the panel with a note, an error and a new version. `design`: the measuring window. `news`: what changed in each version (`news:<version>`: as after an update). `update:<step>`: the window of a new version, without asking GitHub. `device`: the panel as it is for a physical device.
/// - `monitor:<tab>`: a tab of the monitor. `monitor:flows:<name or path>` opens that flow,
///   `monitor:activity:<kind>` selects the latest row of that kind, `monitor:compare` compares with the run before.
///   `monitor:requests:<part of a URL>` selects that request, `monitor:requests:*` all of them, and `monitor:decrypt:<part>` opens its sheet to decrypt.
/// - `settings:<section>`: a section of Settings.
///
/// `SIMULACRO_SNAPSHOT_DEVICE=<identifier>` (`simulacro devices`) draws it with that physical device as the target.
///
/// `SIMULACRO_SNAPSHOT_KEY=<key>` reads the encrypted bodies with it, without a rule or the keychain.
enum Snapshot {
    static let path = ProcessInfo.processInfo.environment["SIMULACRO_SNAPSHOT"]
    static let key = path == nil ? nil : ProcessInfo.processInfo.environment["SIMULACRO_SNAPSHOT_KEY"]
    static let view = ProcessInfo.processInfo.environment["SIMULACRO_SNAPSHOT_VIEW"] ?? ""
}

extension NSWindow {
    /// To the front, with the app. A snapshot only needs the window to exist: it must not take the focus. `quietly`: nobody
    /// asked for it, so it does not take the keyboard from what is being typed elsewhere.
    func present(quietly: Bool = false) {
        guard Snapshot.path == nil else { return orderBack(nil) }
        NSApp.setActivationPolicy(.regular)
        if quietly { return orderFrontRegardless() }
        makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }
}

extension AppDelegate {
    /// Simulacro lives in the menu bar, but while a window of its own is open (`present`) it is an app like any other,
    /// in the Dock and in ⌘Tab: covered by another app, there was no way back to the window. The last one closed, the
    /// icon goes. The panel does not count: it comes and goes with the simulator.
    func leaveDockWithLastWindow() {
        NotificationCenter.default.addObserver(forName: NSWindow.willCloseNotification, object: nil, queue: .main) { _ in
            // On the next turn, when the window that is closing no longer counts as open.
            DispatchQueue.main.async {
                let open = NSApp.windows.contains {
                    $0.styleMask.contains(.titled) && !($0 is NSPanel) && ($0.isVisible || $0.isMiniaturized)
                }
                if !open { NSApp.setActivationPolicy(.accessory) }
            }
        }
    }

    func drawSnapshot(to path: String) {
        let words = Snapshot.view.split(separator: ":", maxSplits: 2).map(String.init)
        let detail = words.count > 2 ? words[2] : nil
        // The identifier of a physical device to act on (`simulacro devices`).
        if let device = ProcessInfo.processInfo.environment["SIMULACRO_SNAPSHOT_DEVICE"] { model.target = device }
        model.refresh()  // what following the simulator does when the panel shows
        switch words.first {
        case "notices":
            model.updater.pending = Update.Release(version: "9.9.9", notes: "", size: 1)
            DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [model] in
                model.dropNote = L("panel.drop.done_one") + ". " + L("panel.drop.in_files")
                model.error = String(format: L("panel.drop.refused"), "IMG_0008.JPEG")
            }
        case "news": model.showNews(words.count > 1 ? Changelog.bundled.filter { $0.id == words[1] } : [])
        case "update":
            // With the notes of the version in use: nothing is asked of GitHub.
            let notes =
                String(
                    decoding: (Bundle.main.url(forResource: "CHANGELOG", withExtension: "md").flatMap { try? Data(contentsOf: $0) })
                        ?? Data(),
                    as: UTF8.self
                )
                .components(separatedBy: "## [\(Version.short)]").last?.components(separatedBy: "\n## [").first ?? ""
            model.updater.release = Update.Release(version: "9.9.9", notes: notes, size: 5_560_325)
            let steps: [String: Updater.Step] = [
                "checking": .checking, "current": .current, "downloading": .downloading(3_200_000), "verifying": .verifying,
                "failed": .failed(Update.Problem(key: "update.cannot_write", detail: "/Applications")),
            ]
            model.updater.official = words.last != "built"
            model.updater.step = steps[words.last ?? ""] ?? .available
            model.showUpdate()
        case "about": model.showAbout()
        case "design": model.showDesign()  // opened now so it has loaded by the time it is drawn
        case "monitor":
            let tab = words.count > 1 ? words[1] : ""
            model.monitorTab = tab == "compare" ? "activity" : tab == "decrypt" ? "requests" : tab
            model.showNetwork()
            if tab == "flows", let detail { model.openFlow(detail) }
            if tab == "activity" { model.activityPick = detail }
            if tab == "requests" || tab == "decrypt" { model.requestPick = detail }
            if tab == "requests", detail == "*" {
                DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [model] in
                    model.filters.requests.chosen = Set(model.requests.map(\.id))
                }
            }
            if tab == "decrypt" {
                DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [model] in
                    model.decrypting = model.requests.last { $0.url.contains(detail ?? "") }
                }
            }
            if tab == "screen" { model.inspect() }
            if tab == "compare" {
                DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [model] in
                    let others = model.sessions.filter { $0.app == model.session?.app && $0.url != model.session?.url }
                    if let other = others.first { model.compare(with: other) }
                }
            }
        case "settings":
            model.settingsSection = words.count > 1 ? words[1] : "general"
            model.showSettings()
        default: break
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + (model.target.isEmpty ? 4 : 9)) { [self] in  // a device takes longer to answer
            let window =
                model.newsWindow ?? model.updateWindow ?? model.designWindow ?? model.monitorWindow?.attachedSheet ?? model.monitorWindow
                ?? model.shownSettings ?? NSApp.windows.first { $0 != panel && $0.styleMask.contains(.titled) }  // About: made by the Mac
            let shown = window?.contentView ?? panel.contentView
            guard let view = shown, let bitmap = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { exit(1) }
            view.cacheDisplay(in: view.bounds, to: bitmap)
            model.forgetDeviceData()
            try? bitmap.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path))
            exit(0)
        }
    }
}
