import SwiftUI

/// The monitor and Settings windows, made the first time they are asked for.
extension PanelModel {
    /// Whether Simulacro can close: a flow that is not saved, or is being recorded, is asked about.
    func mayQuit() -> Bool {
        !(flowUnsaved || recordingFlow || flowFinishing)
            || Confirm.ask(L("flows.discard_title"), L("flows.discard_message"), button: L("flows.discard"))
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

    /// What changed in each version, read from the changelog that travels inside the app.
    func showNews() {
        if newsWindow == nil {
            let host = NSHostingController(rootView: WhatsNewView(releases: Changelog.bundled))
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
            window.setContentSize(NSSize(width: 1180, height: 720))
            window.isReleasedWhenClosed = false
            window.center()
            networkWindow = window
        }
        networkWindow?.present()
        if monitorTab == "activity" { rebuildActivity(force: true) }  // it is not kept up to date while closed
    }
}
