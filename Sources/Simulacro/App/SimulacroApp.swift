import AVFoundation
import ServiceManagement
import SwiftUI
import UniformTypeIdentifiers

let deviceHubBundleID = "com.apple.dt.Devices"

/// With arguments, the binary is the `simulacro` command for agents and scripts; without them, the app.
@main
enum Main {
    static func main() {
        let arguments = Array(CommandLine.arguments.dropFirst())
        if let first = arguments.first, !first.hasPrefix("-") {
            // The command's output is fixed English, system texts included (error descriptions). Set only for this
            // process and before any bundle is asked for a string; the app's own language preference is not touched.
            UserDefaults.standard.setVolatileDomain(["AppleLanguages": ["en"]], forName: UserDefaults.argumentDomain)
            exit(CLI.run(arguments))
        }
        // macOS passes its own launch arguments with one dash; two dashes is someone typing the command wrong.
        // Without this the app itself would open and the caller would wait for ever.
        if arguments.first == "--help" || arguments.first == "-h" { exit(CLI.run(["help"])) }
        if arguments.first == "--version" { exit(CLI.run(["version"])) }
        if let first = arguments.first, first.hasPrefix("--") {
            FileHandle.standardError.write(
                Data("Options go after the command: simulacro <command> [options]. See `simulacro help`.\n".utf8))
            exit(2)
        }
        SimulacroApp.main()
    }
}

struct SimulacroApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) var delegate
    @AppStorage("panel.hidden") private var hidden = false

    var body: some Scene {
        MenuBarExtra {
            let model = delegate.model
            let record: LocalizedStringKey = model.recording == nil ? "menu.record_video" : "common.stop_recording"
            // What the actions below will act on, as the panel's header says it: app, state and device.
            let app = model.apps.first { $0.id == model.app }
            // Something about how this copy is set up will not work: said first, and Settings says what to do.
            if !model.setupProblems.isEmpty {
                Button(String(format: L("setup.menu"), model.setupProblems.count), systemImage: "exclamationmark.triangle.fill") {
                    model.settingsSection = "general"
                    model.showSettings()
                }
                Divider()
            }
            if let pending = model.updater.pending, !model.updater.busy {
                Button(String(format: L("update.to"), pending.version), systemImage: "arrow.down.circle.fill") { model.showPendingUpdate() }
                Divider()
            }
            // An action started from here or with a shortcut has no panel in sight to say that it failed.
            if !model.error.isEmpty { Label(String(model.error.prefix(90)), systemImage: "exclamationmark.triangle") }
            if let app { Text(verbatim: "\(app.name) · \(L(model.connected ? "common.connected" : "panel.not_connected"))") }
            Text(model.device.isEmpty ? L("panel.no_booted_simulator") : model.device)
            if model.device.isEmpty { Button("menu.open_device_hub", systemImage: "iphone") { model.openDeviceHub() } }
            Divider()
            Button("menu.screenshot", systemImage: "camera") { model.screenshot() }.keyboardShortcut(Self.shortcut("s"))
            Button(record, systemImage: model.recording == nil ? "record.circle" : "stop.circle") { model.toggleRecording() }
                .keyboardShortcut(Self.shortcut("r"))
            Divider()
            Button("menu.requests_logs", systemImage: "arrow.up.arrow.down") { model.showNetwork() }.keyboardShortcut(Self.shortcut("m"))
            Button("menu.mark", systemImage: "bookmark") { model.mark() }.keyboardShortcut(Self.shortcut("b"))
            // Straight to one tab of the monitor.
            Menu("menu.open_tab", systemImage: "rectangle.split.3x1") {
                ForEach(MonitorView.tabs.filter { model.monitorTabs.contains($0.id) }, id: \.id) { tab in
                    Button(LocalizedStringKey(tab.name), systemImage: tab.symbol) {
                        model.monitorTab = tab.id
                        model.showNetwork()
                    }
                }
            }
            Divider()
            Button(LocalizedStringKey(hidden ? "menu.show_panel" : "menu.hide_panel"), systemImage: hidden ? "sidebar.right" : "eye.slash")
            { hidden.toggle() }
            .keyboardShortcut(Self.shortcut("p"))
            if !model.devices.isEmpty {
                Picker("panel.target", selection: Binding(get: { model.target }, set: { model.target = $0 })) {
                    Text("panel.simulator").tag("")
                    ForEach(model.devices) { Text(verbatim: $0.name).tag($0.id) }
                }
            }
            if !model.builds.isEmpty {
                Menu("menu.recent_builds", systemImage: "hammer") {
                    ForEach(model.builds) { build in
                        Button {
                            model.run(build)
                        } label: {
                            Text(verbatim: "\(build.name) · \(build.date.formatted(date: .abbreviated, time: .shortened))")
                        }
                    }
                }
            }
            Divider()
            Button("menu.settings", systemImage: "gearshape") { model.showSettings() }
            Button(model.updater.busy ? "update.menu_busy" : "update.menu", systemImage: "arrow.down.circle") { model.checkForUpdates() }
            Menu("menu.help", systemImage: "questionmark.circle") { HelpItems(model: model) }
            Divider()
            Button("menu.quit_simulacro", systemImage: "power") { NSApp.terminate(nil) }
                .keyboardShortcut("q")
        } label: {
            // A problem with how this copy is set up shows without opening the menu: a badge in the icon, and in words
            // for VoiceOver.
            let attention = !delegate.model.setupProblems.isEmpty
            let pending = delegate.model.updater.pending  // less urgent: a dot, and only when nothing is wrong
            let recording = delegate.model.recording != nil  // started with a shortcut, nothing else on screen says so
            (recording
                ? Image(systemName: "record.circle")
                : Image(nsImage: attention ? Self.iconWithBadge : pending != nil ? Self.iconWithDot : Self.icon))
                .accessibilityLabel(
                    recording
                        ? Text("menu.recording")
                        : attention
                            ? Text(verbatim: String(format: L("setup.menu"), delegate.model.setupProblems.count))
                            : Text(verbatim: pending.map { String(format: L("update.available"), $0.version) } ?? "Simulacro"))
        }
        // The menu bar of the app, there while a window of its own is open.
        .commands {
            CommandGroup(replacing: .appInfo) {
                Button("about.menu") {
                    delegate.model.settingsSection = "about"
                    delegate.model.showSettings()
                }
            }
            CommandGroup(after: .appInfo) {
                Button("update.menu") { delegate.model.checkForUpdates() }
            }
            CommandGroup(replacing: .appSettings) {
                Button("menu.settings") { delegate.model.showSettings() }.keyboardShortcut(",")
            }
            CommandGroup(before: .windowSize) {
                Button("menu.close_window") { NSApp.keyWindow?.performClose(nil) }.keyboardShortcut("w")
            }
            PanelCommands(model: delegate.model)
            CommandGroup(replacing: .help) { HelpItems(model: delegate.model) }  // there is no help book: the item only said so
        }
    }

    /// The global shortcut of an action, shown next to it in the menu while the shortcuts are on (Carbon runs them, not the menu).
    static func shortcut(_ key: KeyEquivalent) -> KeyboardShortcut? {
        Hotkeys.enabled ? KeyboardShortcut(key, modifiers: [.control, .option, .command]) : nil
    }

    /// Language pinned for Simulacro ("" = the system one; English unless it is Spanish).
    static var language: String {
        (UserDefaults.standard.persistentDomain(forName: Bundle.main.bundleIdentifier ?? "")?["AppleLanguages"] as? [String])?.first ?? ""
    }

    /// macOS picks the translations at launch: store the preference and relaunch the app. The model is handed over because
    /// `NSApp.delegate` is SwiftUI's own, not ours: looked for there, nothing reopened and nothing said so (0.3.0 and 0.4.0).
    static func setLanguage(_ code: String, _ model: PanelModel) {
        guard model.mayQuit() else { return }
        if code.isEmpty {
            UserDefaults.standard.removeObject(forKey: "AppleLanguages")
        } else {
            UserDefaults.standard.set([code], forKey: "AppleLanguages")
        }
        model.reopen()
    }

    /// Our own menu bar icon, the mark of the app icon in one colour: a device and, behind it, its fainter likeness.
    /// Kept in step by hand with `Brand/menubar.svg`.
    static let icon = drawIcon()
    static let iconWithBadge = drawIcon(badge: true)
    static let iconWithDot = drawIcon(dot: true)

    private static func drawIcon(badge: Bool = false, dot: Bool = false) -> NSImage {
        let image = NSImage(size: NSSize(width: 18, height: 18), flipped: false) { _ in
            // The likeness is a solid half-strength line here: the dots of the app icon vanish at this size.
            let likeness = NSBezierPath()
            likeness.move(to: NSPoint(x: 5.2, y: 14.75))
            likeness.line(to: NSPoint(x: 3.6, y: 14.75))
            likeness.appendArc(from: NSPoint(x: 2, y: 14.75), to: NSPoint(x: 2, y: 13.15), radius: 1.6)
            likeness.line(to: NSPoint(x: 2, y: 3.85))
            likeness.appendArc(from: NSPoint(x: 2, y: 2.25), to: NSPoint(x: 3.6, y: 2.25), radius: 1.6)
            likeness.line(to: NSPoint(x: 5.2, y: 2.25))
            likeness.lineWidth = 1.5
            likeness.lineCapStyle = .round
            NSColor.black.withAlphaComponent(0.5).set()
            likeness.stroke()
            NSColor.black.set()
            let device = NSBezierPath(roundedRect: NSRect(x: 7.25, y: 1.25, width: 8.5, height: 15.5), xRadius: 2.5, yRadius: 2.5)
            device.lineWidth = 1.5
            device.stroke()
            NSBezierPath(ovalIn: NSRect(x: 10.2, y: 6.3, width: 2.6, height: 2.6)).fill()  // the touch
            if badge {
                // A shape, not a colour: the menu bar paints the icon in one. An exclamation mark cut out of a disc,
                // with a gap around it so it stands off the device.
                NSGraphicsContext.current?.compositingOperation = .clear
                NSBezierPath(ovalIn: NSRect(x: 8.4, y: -0.6, width: 10.2, height: 10.2)).fill()
                NSGraphicsContext.current?.compositingOperation = .sourceOver
                NSBezierPath(ovalIn: NSRect(x: 9.5, y: 0.5, width: 8, height: 8)).fill()
                NSGraphicsContext.current?.compositingOperation = .clear
                NSBezierPath(roundedRect: NSRect(x: 12.8, y: 4, width: 1.4, height: 3.2), xRadius: 0.6, yRadius: 0.6).fill()
                NSBezierPath(ovalIn: NSRect(x: 12.75, y: 1.8, width: 1.5, height: 1.5)).fill()
            }
            if dot {  // a new version: smaller, on top and without the mark, so it is not taken for a problem
                NSGraphicsContext.current?.compositingOperation = .clear
                NSBezierPath(ovalIn: NSRect(x: 10.6, y: 10.6, width: 8, height: 8)).fill()
                NSGraphicsContext.current?.compositingOperation = .sourceOver
                NSBezierPath(ovalIn: NSRect(x: 12, y: 12, width: 5.6, height: 5.6)).fill()
            }
            return true
        }
        image.isTemplate = true  // adapts to a light or dark menu bar
        return image
    }
}

/// A borderless panel does not accept the keyboard by default; the text fields need it.
final class KeyablePanel: NSPanel {
    override var canBecomeKey: Bool { true }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    let model: PanelModel
    var panel: NSPanel!

    /// `PanelModel` reads preferences and the sessions folder as it is created, so the old names are migrated first.
    override init() {
        Prefs.migrate()
        // Every field here holds URLs, JSON or code: curly quotes and long dashes would silently break them.
        UserDefaults.standard.register(defaults: [
            "NSAutomaticQuoteSubstitutionEnabled": false, "NSAutomaticDashSubstitutionEnabled": false,
        ])
        PanelModel.migrateSessionsFolder()
        model = PanelModel()
        super.init()
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)
        // Smart quotes would break the push JSON.
        UserDefaults.standard.set(false, forKey: "NSAutomaticQuoteSubstitutionEnabled")
        UserDefaults.standard.set(false, forKey: "NSAutomaticDashSubstitutionEnabled")
        panel = KeyablePanel(
            contentRect: .zero,
            styleMask: [.nonactivatingPanel, .borderless],
            backing: .buffered, defer: false)
        panel.level = .floating
        panel.backgroundColor = .clear
        panel.hasShadow = false  // the glass brings its own shadow; the window's would draw a straight edge
        let host = NSHostingController(rootView: PanelView(model: model))
        host.sizingOptions = .preferredContentSize  // the window grows with its content
        panel.contentViewController = host
        // A snapshot is another copy of the app next to the one in use: it must read, and leave everything else alone.
        if let path = Snapshot.path { drawSnapshot(to: path) } else { takeOver() }
        let library = URL.homeDirectory.appendingPathComponent(Simctl.sharedLibrary)
        model.libraryDate = (try? library.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
        model.checkSetup()
        Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { [weak self] _ in
            Task { @MainActor in
                self?.model.readNetwork()
                self?.model.readTouch()
                if Snapshot.path == nil { self?.model.lookForSimulator() }
            }
        }
    }

    /// ⌘Q with a flow half written, or being recorded, asked nothing.
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        Snapshot.path != nil || model.mayQuit() ? .terminateNow : .terminateCancel
    }

    /// Opened again from Finder or the Dock: with no window of its own, that looked like nothing happening.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows: Bool) -> Bool {
        if let monitor = model.monitorWindow, monitor.isVisible || monitor.isMiniaturized { return true }
        model.showSettings()
        return false
    }

    /// What only the copy in use does: the global shortcuts, the shared library, and clearing whatever a run that was
    /// killed left behind.
    private func takeOver() {
        Log.start()
        DeviceData.clear()  // left by a run that was cut short
        Hotkeys.action = { [model] id in
            switch id {
            case 1: model.screenshot()
            case 2: model.toggleRecording()
            case 3: model.showNetwork()
            case 5: model.mark()
            default: UserDefaults.standard.set(!UserDefaults.standard.bool(forKey: "panel.hidden"), forKey: "panel.hidden")
            }
        }
        Hotkeys.apply()
        leaveDockWithLastWindow()
        // ponytail: polling at 30 Hz; move to AXObserver if following feels slow or burns CPU.
        Timer.scheduledTimer(withTimeInterval: 1.0 / 30, repeats: true) { [weak self] _ in Task { @MainActor in self?.follow() } }
        // Keeps the copy that pasted connection code loads up to date.
        model.libraryInstalled = Simctl.installSharedLibrary()
        Flow.stopRecording()  // a recording left on by a run that was killed
        try? FileManager.default.removeItem(atPath: "/tmp/simulacro-red.jsonl")  // the single log file of earlier versions
        model.pruneSessions()
        Prefs.writeSystemLogMode()
        model.condition = ""
        model.slow = false
        model.showTouches = false
        model.inspecting = false
        model.feed.stop()  // removes a frame file left by a Simulacro that was killed with the camera on
        model.refresh()  // the menu needs it too, and the panel may be hidden for good
        // In the common modes: it goes on while a dialog or a menu is open. Directly, not through a task, which would wait for them.
        let keep = Timer(timeInterval: 2, repeats: true) { [weak self] _ in MainActor.assumeIsolated { self?.model.keepModes() } }
        RunLoop.main.add(keep, forMode: .common)
        // The first time this version opens, however it got here: what it brings.
        let news = Update.news(
            Changelog.bundled, last: UserDefaults.standard.string(forKey: "version.last"), current: Version.short,
            firstTime: !UserDefaults.standard.bool(forKey: "welcomed"))
        UserDefaults.standard.set(Version.short, forKey: "version.last")
        if !news.isEmpty { model.showNews(news) }
        model.lookForUpdate()
        // The first time, a new icon among many is all there would be to see.
        if !UserDefaults.standard.bool(forKey: "welcomed") {
            UserDefaults.standard.set(true, forKey: "welcomed")
            if model.sessions.isEmpty { model.showSettings() }
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        model.deviceConsole?.stop()
        model.recording?.interrupt()  // do not leave an orphaned recordVideo
        model.feed.stop()
        model.condition = ""  // without Simulacro open, connected apps go back to the normal network
        model.slow = false  // without Simulacro open, connected apps go back to normal speed
        model.showTouches = false
        model.inspecting = false
        Flow.stopRecording()
        if Snapshot.path == nil { DeviceData.clear() }
        Log.stop()
    }

    /// Where the simulator was when the monitor was put beside it, and the monitor's frame before that.
    private var docked: (hub: CGRect, restore: NSRect)?

    /// On the Screen tab the monitor takes the panel's place beside the simulator, so both stay in view.
    /// Placed once per simulator position: after that the user may move or resize it.
    private func dock(_ monitor: NSWindow, hub: CGRect, primary: NSScreen) {
        if let docked, docked.hub == hub { return }
        let top = primary.frame.height - hub.minY  // CGWindow uses a top-left origin; AppKit, bottom-left
        let middle = NSPoint(x: hub.midX, y: top - hub.height / 2)
        let visible = (NSScreen.screens.first { $0.frame.contains(middle) } ?? primary).visibleFrame
        let restore = docked?.restore ?? monitor.frame
        docked = (hub, restore)
        let roomRight = visible.maxX - hub.maxX - 16
        let roomLeft = hub.minX - visible.minX - 16
        let right = roomRight >= 560 || roomRight >= roomLeft
        let width = min(restore.width, right ? roomRight : roomLeft)
        // ponytail: with no room on either side the monitor stays where it is; shrink the simulator to get it docked.
        guard width >= 560 else { return }
        // As tall as the simulator window, clipped to the screen.
        let ceiling = min(top, visible.maxY)
        let y = max(top - hub.height, visible.minY)
        let height = max(ceiling - y, 300)
        let x = right ? hub.maxX + 8 : hub.minX - 8 - width
        monitor.setFrame(NSRect(x: x, y: y, width: width, height: height), display: true)
    }

    /// Sticks the panel to the right edge of the Device Hub window while it is frontmost.
    private func follow() {
        let front = NSWorkspace.shared.frontmostApplication?.bundleIdentifier
        // Screen tab, or recording a flow: the monitor is used while tapping the simulator, so it sits next to it.
        if let monitor = model.monitorWindow, monitor.isVisible, model.monitorTab == "screen" || model.recordingFlow {
            if let hub = deviceHubFrame(), let screen = NSScreen.screens.first { dock(monitor, hub: hub, primary: screen) }
            return panel.orderOut(nil)
        }
        if let docked {  // left the Screen tab or closed the monitor: back to its own size and place
            model.monitorWindow?.setFrame(docked.restore, display: true)
            self.docked = nil
        }
        // With the network window (ours) in front the panel hides: it floats and would cover it.
        // While inspecting you tap the simulator while looking at the monitor: the floating panel would cover it.
        // A drag starts in another app (Finder), which comes to the front: while the mouse is down the panel stays
        // where it was, or there would be nothing to drop on.
        if front != deviceHubBundleID, panel.isVisible, !model.inspecting, !UserDefaults.standard.bool(forKey: "panel.hidden"),
            NSEvent.pressedMouseButtons != 0 || Date() < model.holdPanel
        {
            return
        }
        guard front == deviceHubBundleID, !model.inspecting, !UserDefaults.standard.bool(forKey: "panel.hidden"),
            let hub = deviceHubFrame(), let screen = NSScreen.screens.first
        else { return panel.orderOut(nil) }
        // CGWindow uses a top-left origin; AppKit, bottom-left.
        let top = screen.frame.height - hub.minY
        // If it does not fit on the right, it goes on the left.
        let fitsRight = hub.maxX + 8 + panel.frame.width <= screen.frame.maxX
        let right = Prefs.side == "right" || (Prefs.side == "auto" && fitsRight)
        let x = right ? hub.maxX + 8 : hub.minX - 8 - panel.frame.width
        // Level with the top of the window, without running off the bottom of the screen.
        let floor = (NSScreen.main ?? screen).visibleFrame.minY + 8
        panel.setFrameTopLeftPoint(NSPoint(x: x, y: max(top + PanelView.margin, floor + panel.frame.height)))
        if !panel.isVisible { model.refresh() }
        panel.orderFront(nil)
    }

    private func deviceHubFrame() -> CGRect? {
        guard let pid = NSRunningApplication.runningApplications(withBundleIdentifier: deviceHubBundleID).first?.processIdentifier,
            let windows = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]]
        else { return nil }
        // The list is ordered front to back: the first one is the active window.
        for window in windows
        where window[kCGWindowOwnerPID as String] as? pid_t == pid && window[kCGWindowLayer as String] as? Int == 0 {
            if let bounds = window[kCGWindowBounds as String] as? NSDictionary {
                return CGRect(dictionaryRepresentation: bounds)
            }
        }
        return nil
    }
}
