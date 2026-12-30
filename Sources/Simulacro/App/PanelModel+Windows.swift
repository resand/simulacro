import SwiftUI

/// The monitor and Settings windows, made the first time they are asked for.
extension PanelModel {
    /// Whether Simulacro can close: a flow that is not saved, or is being recorded, is asked about.
    func mayQuit() -> Bool {
        reopening || !(flowUnsaved || recordingFlow || flowFinishing)
            || Confirm.ask(L("flows.discard_title"), L("flows.discard_message"), button: L("flows.discard"))
    }

    /// Opens the app that is at `place` and closes this one.
    func reopen(_ place: URL = Bundle.main.bundleURL) {
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.createsNewApplicationInstance = true
        NSWorkspace.shared.openApplication(at: place, configuration: configuration) { _, error in
            let opened = error == nil
            DispatchQueue.main.async {
                guard opened else {
                    self.updater.step = .failed(Update.Problem(key: "update.open_by_hand"))
                    return self.showUpdate()
                }
                self.reopening = true
                NSApp.terminate(nil)
            }
        }
    }

    /// Asks GitHub for the latest version, unless one is already on its way, and shows it.
    func checkForUpdates() {
        updater.check()
        showUpdate()
    }

    /// When Simulacro opens. The window comes up once for each version, and "Later" is an answer: from then on only the
    /// marks in the menu bar and the panel say it.
    func lookForUpdate() {
        guard UserDefaults.standard.object(forKey: "update.auto") as? Bool ?? true else { return }
        Task {
            guard let found = await updater.look(), UserDefaults.standard.string(forKey: "update.told") != found.version else { return }
            UserDefaults.standard.set(found.version, forKey: "update.told")
            showUpdate(quietly: true)
        }
    }

    /// The version the marks are about.
    func showPendingUpdate() {
        updater.offer()
        showUpdate()
    }

    func installUpdate() {
        updater.install {
            // Closing would cut a recording short, or a video that is being saved.
            guard self.recording == nil, self.busy.isEmpty else {
                self.updater.step = .failed(Update.Problem(key: "update.recording"))
                return false
            }
            return self.mayQuit()
        } reopen: {
            self.reopen($0)
        }
    }

    func showUpdate(quietly: Bool = false) {
        if updateWindow == nil {
            let window = NSWindow(contentViewController: NSHostingController(rootView: UpdateView(model: self)))
            window.title = L("update.title")
            window.setContentSize(NSSize(width: 600, height: 520))
            window.isReleasedWhenClosed = false
            window.center()
            updateWindow = window
        }
        updateWindow?.present(quietly: quietly)
    }

    func openDeviceHub() {
        guard let hub = NSWorkspace.shared.urlForApplication(withBundleIdentifier: deviceHubBundleID) else {
            error = L("setup.no_xcode")
            return
        }
        NSWorkspace.shared.openApplication(at: hub, configuration: NSWorkspace.OpenConfiguration())
    }

    func showSettings() {
        if settingsWindow == nil {
            let window = NSWindow(contentViewController: NSHostingController(rootView: SettingsView(model: self)))
            window.title = L("panel.simulacro_settings")
            window.styleMask.insert(.fullSizeContentView)
            window.setContentSize(NSSize(width: 780, height: 520))
            window.isReleasedWhenClosed = false
            window.center()
            settingsWindow = window
        }
        settingsWindow?.present()
        checkSetup()  // the app may have been moved, or Xcode installed, since it opened
    }

    /// The Mac's own About window: the icon, the version and the copyright come from Info.plist. The rest is in Settings ▸ About.
    func showAbout() {
        let by = "\(L("about.by")) [René Sandoval](https://renes.dev) · [GitHub](\(HelpItems.project))"
        let credits = NSMutableAttributedString(
            attributedString: NSAttributedString((try? AttributedString(markdown: by)) ?? AttributedString(by)))
        let centered = NSMutableParagraphStyle()
        centered.alignment = .center
        credits.addAttributes(
            [
                .font: NSFont.systemFont(ofSize: NSFont.smallSystemFontSize), .foregroundColor: NSColor.labelColor,
                .paragraphStyle: centered,
            ],
            range: NSRange(location: 0, length: credits.length))
        NSApp.orderFrontStandardAboutPanel(options: [.credits: credits])
        if Snapshot.path == nil { NSApp.activate(ignoringOtherApps: true) }  // from the menu bar, Simulacro is not in front
    }

    /// What changed in each version, read from the changelog that travels inside the app. `fresh`: only those, just updated.
    func showNews(_ fresh: [Changelog.Release] = []) {
        if newsWindow == nil {
            let host = NSHostingController(rootView: WhatsNewView(all: Changelog.bundled, fresh: fresh))
            host.sceneBridgingOptions = [.toolbars]
            let window = NSWindow(contentViewController: host)
            window.title = L("news.title")
            window.styleMask.insert(.fullSizeContentView)
            window.toolbarStyle = .unified
            window.setContentSize(NSSize(width: 940, height: 640))
            window.isReleasedWhenClosed = false
            window.center()
            newsWindow = window
        }
        newsWindow?.present()
    }

    func showNetwork() {
        if networkWindow == nil {
            let host = NSHostingController(rootView: MonitorView(model: self))
            host.sceneBridgingOptions = [.toolbars]  // the SwiftUI toolbar becomes the window's toolbar
            let window = NSWindow(contentViewController: host)
            window.title = L("panel.monitor")
            window.styleMask.insert(.fullSizeContentView)  // the content runs under the glass toolbar
            window.toolbarStyle = .unified
            window.titleVisibility = .hidden  // the title took room from the tabs; it still shows in Mission Control
            window.setContentSize(NSSize(width: 1280, height: 760))
            window.isReleasedWhenClosed = false
            window.center()
            networkWindow = window
        }
        networkWindow?.present()
        if monitorTab == "activity" { rebuildActivity(force: true) }  // it is not kept up to date while closed
    }
}
