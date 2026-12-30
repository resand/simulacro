import AVFoundation
import ServiceManagement
import SwiftUI
import UniformTypeIdentifiers

@MainActor @Observable
final class PanelModel {
    nonisolated static let textSizes = [
        "extra-small", "small", "medium", "large", "extra-large", "extra-extra-large", "extra-extra-extra-large",
        "accessibility-medium", "accessibility-large", "accessibility-extra-large",
        "accessibility-extra-extra-large", "accessibility-extra-extra-extra-large",
    ]
    /// Short names for `textSizes`, as iOS labels them (AX = accessibility sizes).
    nonisolated static let textSizeNames = ["XS", "S", "M", "L", "XL", "XXL", "XXXL", "AX1", "AX2", "AX3", "AX4", "AX5"]
    // Services that `simctl privacy` accepts (the camera is not one of them).
    nonisolated static let services: [(id: String, name: String)] = [
        ("all", "panel.all"), ("location", "common.location"), ("location-always", "panel.location_always"),
        ("photos", "panel.photos"), ("photos-add", "panel.add_photos"), ("contacts", "panel.contacts"),
        ("contacts-limited", "panel.contacts_limited"), ("calendar", "panel.calendar"), ("reminders", "panel.reminders"),
        ("microphone", "panel.microphone"), ("media-library", "panel.media_library"), ("motion", "panel.motion"),
        ("siri", "Siri"),
    ]

    var recording: Process?
    /// The file of the recording in progress: tells a recording that just ended from one started after it.
    @ObservationIgnored var recordingFile: URL?
    var busy = ""  // e.g. L("panel.creating_gif")
    var dark = false
    var contrast = false
    /// The booted simulator's identifier: `devicectl` does not take "booted".
    var udid = "" {
        didSet {
            guard udid != oldValue else { return }
            servicesOff = []
            servicesDraft = nil
            servicesCheck = nil
            servicesFailed = false
        }
    }
    /// When the simulator started (`lastUsedAt`, which only a start changes). A location lasts until it restarts, so the one on show is of that start only.
    var bootedAt = "" {
        didSet {
            guard bootedAt != oldValue else { return }
            let kept = UserDefaults.standard.stringArray(forKey: "location.place") ?? []
            place = kept.count == 2 && !bootedAt.isEmpty && kept[0] == udid + bootedAt ? kept[1] : ""
        }
    }
    /// The simulated location, as `Route.place` words it; empty for none.
    // ponytail: only what this panel set. `simctl` cannot be asked for it, so one set from Device Hub, Xcode or the
    // `simulacro` command is not seen.
    var place = "" {
        didSet {
            guard Snapshot.path == nil, !place.isEmpty || !oldValue.isEmpty else { return }
            UserDefaults.standard.set([udid + bootedAt, place], forKey: "location.place")
        }
    }
    var hardwareState = Hardware.State()
    /// Groups of `Services` the simulator starts without, and the ones picked in the panel but not applied yet.
    var servicesOff: Set<String> = []
    /// The last change was left halfway: it can be tried again, although each group already has something off.
    var servicesFailed = false
    var servicesDraft: Set<String>?
    /// What the simulator itself answers: services that are off, and how many of them are running all the same.
    var servicesCheck: (off: Int, running: Int)?
    /// Low-contrast text found in the screenshot taken with the last `inspect()`.
    var contrastIssues: [Audit.Issue] = []
    /// The screenshot taken with the last reading of the screen: what the Inspector draws its outlines over.
    var screenShot: CGImage?
    var trimWindow: NSWindow?
    /// Simulator builds found in DerivedData, newest first.
    var builds: [Hardware.Build] = []
    var textSize = "large"
    var error = "" { didSet { Log.shown(error) } }
    var apps: [SimApp] = []
    var device = ""  // "iPhone 18 Pro · iOS 27.0"
    var app = UserDefaults.standard.string(forKey: "app") ?? "" {
        didSet {
            if Snapshot.path == nil { UserDefaults.standard.set(app, forKey: "app") }
            if app != oldValue {
                loadFlows()
                forgetDeviceData()
            }
        }
    }
    var service = "all"
    let feed = CameraFeed()
    var cameras: [(id: String, name: String)] = []
    // ponytail: not remembered between launches, so opening Simulacro never turns the Mac camera on.
    var camera = "" {  // "" = test image
        didSet {
            feed.start(deviceID: camera) { message in
                self.error = message ?? ""
                if message != nil { self.camera = "" }
            }
        }
    }
    var url = ""
    var coordinates = ""
    /// Ready-made routes of the simulator ("City Run", "Freeway Drive"…).
    var scenarios: [String] = []
    var push = #"{"aps": {"alert": "Hello"}}"#

    /// Physical devices connected now, and the one the panel acts on ("" = the booted simulator).
    var devices: [Device] = []
    var target = "" {
        didSet {
            Simctl.device = target.isEmpty ? nil : target
            if target != oldValue {
                pinned = nil  // a session opened there says nothing of what is here
                defaults = nil  // the other place's rows must not stay under this one's name
                forgetDeviceData()
                refresh()
            }
        }
    }

    /// Reads the real state of the settings and the installed apps from the simulator.
    func refresh() {
        DispatchQueue.global().async {
            guard let found = Devices.parse(Devices.query(["list", "devices"])) else { return }
            DispatchQueue.main.async {
                // An unplugged device hands the panel back to the simulator, and says so: what comes next acts there.
                if !self.target.isEmpty, !found.contains(where: { $0.id == self.target }) {
                    let gone = self.devices.first { $0.id == self.target }?.name ?? ""
                    self.target = ""
                    self.say(String(format: L("panel.device_gone"), gone), for: 12)
                }
                self.devices = found
            }
        }
        if let device = devices.first(where: { $0.id == target }) {
            self.device = "\(device.name) · \(device.system)"
            Simctl.run(["device", "info", "appearance", "--device", device.id], tool: "devicectl") { _, out, _ in
                if self.target == device.id, let dark = Hardware.isDark(out) { self.dark = dark }
            }
            DispatchQueue.global().async {
                let apps = Devices.apps(Devices.query(["device", "info", "apps", "--device", device.id]))
                DispatchQueue.main.async {
                    guard self.target == device.id else { return }
                    self.apps = apps.map { SimApp(id: $0.id, name: $0.name, icon: SimApp.deviceIcons[$0.id] ?? SimApp.placeholder) }
                        .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
                    // An empty answer is a device that did not answer: the choice is kept.
                    if !self.apps.isEmpty, !self.apps.contains(where: { $0.id == self.app }) { self.app = self.apps[0].id }
                    self.readIcons(device.id)
                }
            }
            return
        }
        // None of these answers counts if a device was chosen while they were on their way.
        Simctl.run(["ui", "booted", "appearance"]) { _, out, _ in if self.target.isEmpty { self.dark = out == "dark" } }
        Simctl.run(["ui", "booted", "increase_contrast"]) { _, out, _ in if self.target.isEmpty { self.contrast = out == "enabled" } }
        Simctl.run(["ui", "booted", "content_size"]) { _, out, _ in
            if self.target.isEmpty, Self.textSizes.contains(out) { self.textSize = out }
        }
        Simctl.run(["listapps", "booted"]) { status, out, _ in
            guard self.target.isEmpty else { return }
            self.appsRead = status == 0
            // No simulator to ask, or one still booting: the chosen app is kept for when there is, not forgotten.
            guard status == 0 else {
                self.apps = []
                return
            }
            // simctl prints an old-style plist; PropertyListSerialization understands it.
            let plist = try? PropertyListSerialization.propertyList(from: Data(out.utf8), format: nil)
            let all = plist as? [String: [String: Any]] ?? [:]
            self.apps = all.filter { $0.value["ApplicationType"] as? String == "User" }
                .map { key, value in
                    let bundle = (value["Bundle"] as? String).flatMap(URL.init(string:))
                    return SimApp(
                        id: key, name: value["CFBundleDisplayName"] as? String ?? key,
                        icon: bundle.map(SimApp.icon) ?? SimApp.placeholder,
                        kind: bundle.map(AppKind.init) ?? .native,
                        groups: (value["GroupContainers"] as? [String: Any] ?? [:]).keys.sorted())
                }
                .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
            if !self.apps.contains(where: { $0.id == self.app }) { self.app = self.apps.first?.id ?? "" }
        }
        Simctl.run(["list", "devices", "booted", "-j"]) { _, out, _ in
            guard self.target.isEmpty else { return }
            // {"devices": {"…SimRuntime.iOS-27-0": [{"name": "iPhone 18 Pro", …}]}}
            let runtimes =
                (try? JSONSerialization.jsonObject(with: Data(out.utf8)) as? [String: Any])?["devices"] as? [String: [[String: Any]]]
            let booted = runtimes?.first { !$0.value.isEmpty }
            let system =
                booted?.key.split(separator: ".").last?.split(separator: "-", maxSplits: 1)
                .enumerated().map { $0.offset == 0 ? String($0.element) : $0.element.replacingOccurrences(of: "-", with: ".") }
                .joined(separator: " ") ?? ""
            self.device = (booted?.value.first?["name"] as? String).map { "\($0) · \(system)" } ?? ""
            self.udid = booted?.value.first?["udid"] as? String ?? ""
            self.bootedAt = booted?.value.first?["lastUsedAt"] as? String ?? ""
            self.readHardware()
        }
        if scenarios.isEmpty {
            Simctl.run(["location", "booted", "list"]) { _, out, _ in self.scenarios = Route.scenarios(from: out) }
        }
        cameras = CameraFeed.devices.map { ($0.uniqueID, $0.localizedName) }
        DispatchQueue.global(qos: .utility).async {
            let builds = Hardware.builds()
            DispatchQueue.main.async { self.builds = builds }
        }
    }

    @ObservationIgnored private var readingIcons = false
    /// The icons of a device's apps, one at a time and the chosen app's first: each is a question to the device.
    private func readIcons(_ device: String) {
        let missing = apps.map(\.id).filter { SimApp.deviceIcons[$0] == nil }.sorted { a, b in a == app && b != app }
        guard !readingIcons, !missing.isEmpty else { return }
        readingIcons = true
        DispatchQueue.global().async {
            for id in missing {
                guard let data = Devices.icon(of: id, device: device) else { continue }
                DispatchQueue.main.async {
                    guard let icon = NSImage(data: data) else { return }
                    SimApp.deviceIcons[id] = icon
                    if self.target == device, let index = self.apps.firstIndex(where: { $0.id == id }) { self.apps[index].icon = icon }
                }
            }
            DispatchQueue.main.async { self.readingIcons = false }
        }
    }

    /// Nothing told the panel that a simulator was booted from Device Hub: it went on saying there was none. Asked every
    /// few seconds, only while Device Hub is open and there is no simulator, or one whose apps could not be read yet. The one
    /// it has is watched too: closed, with another opened in its place, the panel stayed with the apps of the first.
    func lookForSimulator() {
        guard target.isEmpty, Date() >= nextLook,
            !NSRunningApplication.runningApplications(withBundleIdentifier: deviceHubBundleID).isEmpty
        else { return }
        nextLook = Date().addingTimeInterval(4)
        if !udid.isEmpty, !Simctl.isBooted(udid) { return refresh() }
        guard device.isEmpty || !appsRead else { return }
        Simctl.run(["list", "devices", "booted", "-j"]) { _, out, _ in if out.contains("\"udid\"") { self.refresh() } }
    }
    @ObservationIgnored var nextLook = Date.distantPast
    /// The last `listapps` got an answer.
    @ObservationIgnored var appsRead = false

    /// Changes the simulator setting. Where the system does not propagate it, the library applies it in connected apps.
    func setDark(_ dark: Bool) { act("ui", "booted", "appearance", dark ? "dark" : "light") }

    /// What to show after an action: nothing if it worked, and the panel's own words when a device has no such action.
    nonisolated static func problem(_ status: Int32, _ stderr: String) -> String {
        status == 0 ? "" : stderr == Simctl.notOnDevice ? L("panel.not_on_device") : Devices.reason(stderr)
    }

    /// Runs an action, shows its error if it fails and reads the state again.
    func act(_ arguments: String..., stdin: String? = nil) { act(arguments, stdin: stdin) }

    /// `raw`: the arguments are already `devicectl` ones (an action only a device has).
    func act(_ arguments: [String], stdin: String? = nil, raw: Bool = false) {
        if raw {
            Simctl.run(arguments, tool: "devicectl") { status, _, stderr in self.error = Self.problem(status, stderr) }
            return
        }
        Simctl.run(arguments, stdin: stdin) { status, _, stderr in
            self.error = Self.problem(status, stderr)
            if status == 0 { self.note(arguments) }
            if status == 0, self.target.isEmpty, let place = Route.place(after: arguments) { self.place = place }
            // UNErrorDomain 2003: the push target cannot receive notifications.
            if stderr.contains("code=2003") {
                self.error = L("panel.push_rejected_that_app_hasnt")
            }
            self.refresh()
        }
    }

    /// Like `act`, but for actions that need a chosen app.
    func actOnApp(_ arguments: (String) -> [String], stdin: String? = nil, environment: [String: String] = [:]) {
        guard !app.isEmpty else {
            error = L("panel.choose_an_app_first")
            return
        }
        let words = arguments(app)
        Simctl.run(words, stdin: stdin, environment: environment) { status, _, stderr in
            self.error = Self.problem(status, stderr)
            if status == 0 { self.note(words) }
            if stderr.contains("code=2003") {
                self.error = L("panel.push_rejected_that_app_hasnt")
            }
        }
    }

    /// Result of the last permission change, so it is visible that the button did something.
    var permissionNote = ""
    /// iOS ended the app to apply that change, as it does with most of them: it is opened again, and said: it looked like a crash.
    var permissionClosed = false
    /// How the app was last launched from here, to open it again the same way.
    var launched: (app: String, language: String, zone: String)?
    /// What the last drop on the panel did, e.g. "3 added to the simulator".
    var dropNote = ""
    /// Says it in the panel. It goes away on its own, unless something else has been said there since.
    func say(_ note: String, for seconds: Double) {
        dropNote = note
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds) { [weak self] in if self?.dropNote == note { self?.dropNote = "" } }
    }
    /// The panel stays up until then even if another app is in front: a drop comes from Finder, and its result must be seen.
    var holdPanel = Date.distantPast

    /// `simctl privacy` says nothing on success: what was set is noted here.
    func setPermission(_ action: String) {
        guard !app.isEmpty else {
            error = L("panel.choose_an_app_first")
            return
        }
        let name = L(Self.services.first { $0.id == service }?.name ?? service)
        let result = ["grant": L("panel.allowed"), "revoke": L("panel.denied")][action] ?? L("panel.reset_the_app_will_ask")
        permissionNote = ""
        permissionClosed = false
        let run = runningSession
        let simulator = udid
        Simctl.run(["privacy", "booted", action, service, app]) { status, _, stderr in
            self.error = Self.problem(status, stderr)
            if status == 0 {
                self.permissionNote = "\(name): \(result)"
                self.note(["privacy", action, self.service])
                // The system ends it at once, but a moment after the command has answered.
                DispatchQueue.main.asyncAfter(deadline: .now() + 1) {
                    // By now an iPhone or another simulator may have been chosen: what is open there is not to be touched.
                    guard let run, run.app == self.app, run.device == self.target, simulator == self.udid, !run.refreshed().running
                    else { return }
                    self.permissionClosed = true
                    let last = self.launched?.app == run.app ? self.launched : nil
                    self.relaunch(language: last?.language ?? "", zone: last?.zone ?? "")
                }
            }
        }
    }

    // MARK: Network and per-session log

    /// The run in course of the chosen app: the one that receives what is done from here.
    var runningSession: Session? { sessions.first { $0.app == app && $0.device == target && $0.running } }
    /// What brings the logs of the app last launched on a physical device.
    var deviceConsole: DeviceConsole?
    /// What the panel and the menu call connected: that run, on a simulator that is there. Never with a physical
    /// device as the target: the library does not load on one.
    var connected: Bool { target.isEmpty && !device.isEmpty && runningSession != nil }

    /// Where the library keeps one file per run of each connected app.
    nonisolated static let sessionsFolder = URL.applicationSupportDirectory.appendingPathComponent("Simulacro/Sessions")

    nonisolated static let conditionPath = "/tmp/simulacro-network-mode"
    /// Value = what the library reads: "<latency ms> <KB/s> <% of failures>". Empty = normal network.
    nonisolated static let builtInConditions: [(id: String, name: String)] = [
        ("", "panel.normal_connection"), ("0 0 100", "panel.offline"), ("300 200 0", "panel.slow_3g"),
        ("800 30 0", "panel.very_slow_edge"), ("100 0 30", "panel.unstable_30_fail"),
    ]
    var profiles: [NetProfile] = Prefs.load("network.profiles") {
        didSet {
            Prefs.save(profiles, "network.profiles")
            // If the active condition is edited or deleted, go back to normal instead of leaving old values applied.
            if !conditions.contains(where: { $0.id == condition }) { condition = "" }
        }
    }
    /// Built-in plus custom ones; the id is the values, so two identical ones count as one.
    var conditions: [(id: String, name: String)] { Self.conditions(adding: profiles) }

    nonisolated static func conditions(adding profiles: [NetProfile]) -> [(id: String, name: String)] {
        var list = builtInConditions.map { (id: $0.id, name: L($0.name)) }
        for profile in profiles {
            let id = "\(profile.latency) \(profile.kbps) \(profile.failures)"
            if !list.contains(where: { $0.id == id }) { list.append((id, profile.name.isEmpty ? id : profile.name)) }
        }
        return list
    }
    var actions: [SavedAction] = Prefs.load("actions") { didSet { Prefs.save(actions, "actions") } }

    // Commands for the connected app in the foreground (the library handles them, `Injected/Inspector.m`).
    var slow = false {
        didSet {
            if slow {
                try? SharedFile.write(Data(), to: ScreenInfo.slowPath)
            } else {
                try? FileManager.default.removeItem(atPath: ScreenInfo.slowPath)
            }
        }
    }
    /// Dots under every touch in connected apps, so a recording shows where the screen was tapped.
    var showTouches = false {
        didSet {
            if showTouches {
                try? SharedFile.write(Data(), to: Remote.touchesPath)
            } else {
                try? FileManager.default.removeItem(atPath: Remote.touchesPath)
            }
        }
    }
    /// User defaults of the connected app, as last read (`DefaultsView`).
    var defaults: DefaultsDump?
    /// The store they were asked of ("" = the app's own).
    var defaultsSuite = ""
    var defaultsNote = ""
    /// What is being looked at: the same app on the simulator and on a device are two.
    var subject: String { target + "/" + app }
    /// The copy on this Mac of what the chosen app keeps on the physical device, and how many have been taken.
    var deviceFolder: URL?
    var deviceCopies = 0
    var deviceCopying = false
    /// The latest crashes of the chosen app on the physical device (the Info tab).
    var deviceCrashes: [Crash] = []
    /// The Flows tab: saved flows, the one being edited, and the result of its last run.
    var flows: [String] = []
    /// Every flow on disk, those of other apps too: `flows` is what the list shows.
    var allFlows: [String] = []
    var flowName = ""
    var flowText = ""
    /// The flow that was opened, whatever the name field says since, and its text on disk when it was last read or
    /// written: the board belongs to the first, and the second tells whether someone else changed the file meanwhile.
    var flowOpen = ""
    var flowSeen = ""
    var flowOutput = ""
    var flowFailed = false
    var flowRunning = false
    /// How far the run is: the step it is on (1-based), its text, how many there are and when it began or how long it took.
    var flowStep = 0
    var flowStepText = ""
    var flowTotal = 0
    var flowStarted: Date?
    var flowSeconds = 0.0
    /// The last run was ended with Stop, not by a step that failed.
    var flowStopped = false
    /// The run is waiting for a relaunched app to reach its first screen.
    var flowStarting = false
    /// The run is holding between two steps, until Continue or Next step.
    var flowPaused = false {
        didSet {
            // Time held does not count as time the flow took.
            if flowPaused, !oldValue { flowPausedAt = Date() }
            if !flowPaused, let since = flowPausedAt {
                flowPausedSeconds += Date().timeIntervalSince(since)
                flowPausedAt = nil
            }
        }
    }
    var flowPausedAt: Date?
    var flowPausedSeconds = 0.0
    var flowEnded: Date?
    var flowProcess: Process?
    /// The connected app is noting what is done in it; `flowBase` is what the flow had before.
    var recordingFlow = false
    var flowBase = ""
    /// What the runs of the app before this one noted (it was relaunched, or crashed, while recording), and the last
    /// reading of this one: a new run starts its list again from nothing.
    @ObservationIgnored var recordedBefore: [Flow.Recorded] = []
    @ObservationIgnored var recordedLast: [Flow.Recorded] = []
    /// Stop was pressed and the closing check has not come back: nothing else is opened or recorded until it is kept.
    var flowFinishing = false
    /// The screenshots of the open flow's steps (`FlowMap`), with their images already read: the view redraws on every keystroke.
    var flowMap: FlowMap?
    /// The monitor window's undo stack: moving, tidying and removing things on the board can be undone with ⌘Z.
    @ObservationIgnored weak var boardUndo: UndoManager?
    /// What the chosen app's bundle says (the Info tab of the monitor).
    var memory = MemoryState()
    var appInfo: [AppInfo.Group] = []
    var appInfoLoading = false
    /// The `subject` `appInfo` is about: until a read of the chosen one ends, the tab shows that it is reading, not "nothing".
    var appInfoOf = ""
    var flowImages: [String: NSImage] = [:]
    /// What is known about each screenshot (see `FlowMap.Detail`), and the picture that tells one screen from another.
    var flowDetails: [String: FlowMap.Detail] = [:]
    var flowSignatures: [String: [UInt8]] = [:]
    /// How many recorded steps the last screenshot taken while recording saw.
    var recordShots = 0
    var screen: ScreenInfo?
    var screenNote = ""  // why there is no answer
    /// The tab on show: the chosen one, or Logs while the chosen one is not there. It comes back with its place.
    var monitorTab: String {
        get { monitorTabs.contains(chosenTab) ? chosenTab : "logs" }
        set { chosenTab = newValue }
    }
    var monitorTabs: [String] {
        Self.monitorTabs(physical: !target.isEmpty, saved: pinned != nil, recording: recordingFlow)
    }
    /// The tabs there is something to see in. On a physical device only what is read from outside the app, and the ones
    /// a saved session fills when one is opened there.
    nonisolated static func monitorTabs(physical: Bool, saved: Bool, recording: Bool) -> [String] {
        guard physical else { return ["activity", "requests", "logs", "screen", "data", "flows", "memory", "info"] }
        return (saved ? ["activity", "requests"] : []) + ["logs", "data"] + (recording ? ["flows"] : []) + ["info"]
    }
    private var chosenTab = "requests" {  // activity, requests, logs, screen, data, flows, info, memory
        didSet {
            if chosenTab == "activity", oldValue != chosenTab { rebuildActivity(force: true) }
            if oldValue == "logs", chosenTab != "logs" { consoleFocus = nil }
        }
    }

    /// Inspect on tap: while it is on, the connected app does not receive the touches; it describes them.
    var inspecting = false {
        didSet {
            if inspecting {
                // The app may have been rebuilt since the last time: what was learned about its binary is stale.
                sources = [:]
                searched = []
                Source.forget()
                try? SharedFile.write(Data(), to: TouchInfo.modePath)
            } else {
                try? FileManager.default.removeItem(atPath: TouchInfo.modePath)
            }
        }
    }
    var touch: TouchInfo?
    /// File and line of each reference found so far, and the references already looked up (found or not).
    /// Both are kept between touches: the same view is tapped again and again, and looking it up is slow.
    var sources: [CodeRef: Source.Location] = [:]
    var searched: Set<CodeRef> = []
    /// Where the touched element's identifier or label is written in the project's code.
    var mentions: [Source.Mention] = []

    /// What is shown under "what you touched" is the screen as a whole (asked by the Inspector itself on each
    /// reading), not something the person tapped or clicked.
    var touchWhole = false
    /// It was picked with a click in the Inspector, not tapped on the simulator.
    var touchClicked = false

    func shake() {
        if target.isEmpty { send("shake") } else { act(["device", "simulate", "shake", "--device", target], raw: true) }
    }
    func memoryWarning() { send("memory") }

    /// If no app obeys, the panel says so: a button that silently does nothing is useless.
    private func send(_ name: String) {
        DispatchQueue.global().async {
            let done = ScreenInfo.send(name) != nil
            DispatchQueue.main.async {
                self.error = done ? "" : L(ScreenInfo.noAnswer)
                if done { self.note([name]) }
            }
        }
    }

    var watchingScreen = false
    /// Readings of the Inspector under way, and whether one is of a screen other than the one on show.
    var readings = 0 { didSet { if readings == 0 { readingAnother = false } } }
    var readingAnother = false

    func run(_ action: SavedAction) {
        switch action.kind {
        case "link": act("openurl", "booted", action.value)
        case "push": actOnApp({ ["push", "booted", $0, "-"] }, stdin: action.value)
        case "text": enter(action)
        default: setLocation(action.value, speed: Prefs.speed)
        }
    }

    // Not remembered between launches: opening Simulacro never leaves an app offline by surprise.
    var condition = "" {
        didSet {
            if condition != oldValue {
                note(["network", conditions.first { $0.id == condition }?.name ?? (condition.isEmpty ? "normal" : condition)])
            }
            if condition.isEmpty {
                try? FileManager.default.removeItem(atPath: Self.conditionPath)  // already absent = normal network
            } else {
                // If the file cannot be written the picker would claim a condition that no app is seeing.
                do { try SharedFile.write(Data(condition.utf8), to: Self.conditionPath) } catch {
                    Log.failed("The network condition could not be written", error)
                    self.error = error.localizedDescription
                }
            }
        }
    }
    var sessions: [Session] = []  // most recent first
    /// Session being viewed. `nil` = always follow the most recent one.
    var pinned: URL? { didSet { if pinned != oldValue { reload() } } }
    var requests: [NetEntry] = []
    var filters = MonitorFilters()
    let exporter = Exporter()
    /// Of the list on the left of Network and Flows.
    var sidebarWidth = 360
    /// The screen of the flow whose details are on show (kept here: the tab's view is rebuilt on every visit).
    var flowSelected: String?
    var console: [ConsoleEntry] = []
    var current: URL?
    var networkOffset: UInt64 = 0
    var networkRest = Data()  // a half-written line
    var networkWindow: NSWindow?
    var monitorWindow: NSWindow? { networkWindow }
    var designWindow: NSWindow?

    var session: Session? { sessions.first { $0.url == current } }
    /// When the library that connected apps load was last replaced (set at launch, after installing it): a run that
    /// started before has the one before.
    var libraryDate: Date?

    /// The crash that ended the session being viewed, and where in the app's code it happened.
    var crash: Crash?
    var crashPlace: Source.Location?
    var crashHidden: Set<URL> = []
    var crashFor: URL?
    var crashTries = 0
    var crashNext = Date.distantPast

    /// Requests, logs, events and the crash of the viewed session in one timeline. Rebuilt when lines arrive, never
    /// while a view is drawn: there can be 20,000 lines behind it.
    var activity: [Activity.Item] = []
    var events: [EventEntry] = []

    var activitySelection: Activity.Item.ID?
    /// For the snapshot: the kind whose latest row is selected once there is one ("monitor:activity:request").
    var activityPick: String?
    /// The same for Network: part of the URL of the request to show.
    var requestPick: String?
    /// Bodies the app encrypts by itself, and the request being decrypted by hand.
    let decryptor = Decryptor()
    var decrypting: NetEntry?

    // MARK: How this copy is set up

    /// Ids of `Setup.ids`: what was found wrong when the app opened. Empty is the usual.
    var setupProblems: [String] = []
    /// Whether the library for connected apps got to Application Support, as `installSharedLibrary` said.
    var libraryInstalled = true

    func checkSetup() {
        let library = libraryInstalled
        DispatchQueue.global(qos: .utility).async {
            let found = Setup.problems(library: library)
            DispatchQueue.main.async {
                guard self.setupProblems != found else { return }
                self.setupProblems = found
                for id in found { Log.write("Set-up: \(Setup.words[id] ?? id)") }
            }
        }
    }

    /// The problems as the interface says them, one line each.
    var setupNotes: [String] { setupProblems.map { L("setup.\($0)") } }

    // MARK: Two runs compared

    struct Comparison {
        let before: Compare.Run, after: Compare.Run
        let result: Compare.Result
    }
    /// The sheet is up; `comparison` arrives a moment later (the other run is read from its file).
    var comparing = false
    var comparison: Comparison?

    // MARK: A picture of each screen

    /// The simulator's screen as a screen of the viewed session appeared: at one pixel per point, and small for a row.
    struct ScreenShot: @unchecked Sendable {
        let png: Data
        let thumb: CGImage
    }

    /// By the time of the screen's event, which is the same every time the session is read. In memory only: they show
    /// whatever the app showed. They reach the disk only as the map of a flow made from them.
    var screenShots: [Double: ScreenShot] = [:]
    @ObservationIgnored var shooting = false
    /// The newest screen that still wants its picture: one is taken at a time, and an older one is not worth taking.
    @ObservationIgnored var wantsShot: Double?
    @ObservationIgnored var lastShot: (time: Double, ended: Double)?

    /// The log line the Logs tab should show and mark: set from the detail of a log in Activity. Let go when the
    /// tab is left or its lines are thrown away: while it is set, Logs does not follow what arrives.
    var consoleFocus: UUID?

    /// The viewed session's own binaries. The library sends them once, with its first screen: kept apart from
    /// `events`, which is trimmed and cleared.
    var appImages: [String] = []

    nonisolated static let mocksPath = "/tmp/simulacro-mocks.json"
    /// Mocked responses. Remembered between launches, unlike the network condition: they are rules the user wrote,
    /// and every mocked request is labelled in the monitor.
    var mocks: [MockRule] = Prefs.load("network.mocks") {
        didSet {
            Prefs.save(mocks, "network.mocks")
            mocksStored = UserDefaults.standard.data(forKey: "network.mocks")
            writeMocks()
        }
    }
    /// The rules as this process last read or wrote them: what is stored being different means someone else wrote.
    @ObservationIgnored var mocksStored = UserDefaults.standard.data(forKey: "network.mocks")

    func writeMocks() {
        let file = MockRule.file(mocks)
        // The library ignores a rules file over 4 MB (Network.m): say so instead of leaving every rule silently off.
        if file.count > 4 * 1024 * 1024 { error = L("settings.mocks_too_big") }
        do {
            try SharedFile.write(file, to: Self.mocksPath)
        } catch {
            Log.failed("The mocked responses could not be written", error)
            self.error = error.localizedDescription
        }
    }

    /// Starts a rule from a request seen in the monitor and opens it for editing.
    /// A request that already has a rule opens that rule instead of piling up a copy.
    func mock(_ entry: NetEntry) {
        if let existing = mockRule(for: entry) {
            editingMock = existing.id
        } else {
            let rule = MockRule(from: entry)
            mocks.insert(rule, at: 0)
            editingMock = rule.id
        }
        settingsSection = "network"
        showSettings()
    }

    func mockRule(for entry: NetEntry) -> MockRule? { mocks.first { $0.matches(method: entry.method, url: entry.url) } }

    /// The rule unfolded in Settings; the others show only their summary line.
    var editingMock: UUID?
    var settingsSection = "general"
    var settingsWindow: NSWindow?
    var newsWindow: NSWindow?
    var updateWindow: NSWindow?
    let updater = Updater()
    /// Closing to open again, with what is half done already asked about.
    @ObservationIgnored var reopening = false
    var shownSettings: NSWindow? { settingsWindow }

    /// For apps launched from Xcode: they load the library themselves at startup.
    func copyConnectionCode() {
        guard Simctl.installSharedLibrary() else {
            error = L("panel.injected_library_missing")
            return
        }
        let code = Simctl.connectionCode(comment: L("panel.simulacro_simulated_camera_network_monitor"))
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(code, forType: .string)
        say(L("panel.code_copied"), for: 4)
    }

    func openDataFolder() {
        guard !app.isEmpty else {
            error = L("panel.choose_an_app_first")
            return
        }
        Simctl.run(["get_app_container", "booted", app, "data"]) { status, out, stderr in
            self.error = Self.problem(status, stderr)
            if status == 0 { NSWorkspace.shared.open(URL(fileURLWithPath: out)) }
        }
    }

    /// Last saved capture; the panel announces it for a few seconds.
    var saved: URL?

}
