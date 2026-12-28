import AppKit

/// What only `devicectl` can change on the booted simulator: orientation, display accommodations and biometrics.
/// VoiceOver is left out: `devicectl device settings voiceover --enable` answers "did not take effect" on a simulator. The builder and the readers are pure; the panel and the command share them.
// ponytail: simulator only. `devicectl` takes the same arguments for a physical device, but none of this has been
// tried on one; route it there (the target's id instead of the simulator's) once it has.
enum Hardware {
    static let orientations = ["portrait", "landscapeLeft", "portraitUpsideDown", "landscapeRight"]
    static let filters = ["grayscale", "protanopia", "deuteranopia", "tritanopia"]
    private static let switches = ["motion": "--reduce-motion", "transparency": "--reduce-transparency", "borders": "--show-borders"]

    /// The `devicectl` arguments for one of the command's words, or nil when the value is not one it takes.
    static func arguments(_ action: String, _ value: String, device: String) -> [String]? {
        let target = ["--device", device]
        let appearance = ["device", "settings", "appearance"] + target
        switch (action, value) {
        case ("rotate", "left"), ("rotate", "right"): return ["device", "orientation", "rotate"] + target + [value]
        case ("rotate", _) where orientations.contains(value): return ["device", "orientation", "set"] + target + [value]
        case ("motion", "on"), ("motion", "off"), ("transparency", "on"), ("transparency", "off"), ("borders", "on"), ("borders", "off"):
            return appearance + [switches[action] ?? "", value]
        case ("filter", "off"): return appearance + ["--color-filter", "off"]
        case ("filter", _) where filters.contains(value): return appearance + ["--color-filter", "on", "--color-filter-type", value]
        case ("biometrics", "enroll"), ("biometrics", "unenroll"):
            return ["device", "settings", "biometrics"] + target + [value == "enroll" ? "--enable" : "--disable"]
        case ("biometrics", "match"), ("biometrics", "fail"):
            return ["device", "simulate", "biometrics"] + target + [value == "match" ? "--success" : "--failure"]
        default: return nil
        }
    }

    struct State: Equatable {
        var motion = false
        var transparency = false
        var borders = false
        var filter = "off"
        var enrolled = false
    }

    /// Reads what `devicectl device info appearance` and `settings biometrics` print.
    // ponytail: parses their English lines ("Current Reduce Motion: true"); move to --json-output if Apple rewords them.
    static func state(appearance: String, biometrics: String) -> State {
        var values: [String: String] = [:]
        for line in appearance.split(separator: "\n") {
            let parts = line.split(separator: ":", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespaces) }
            if parts.count == 2 { values[parts[0]] = parts[1] }
        }
        var state = State()
        state.motion = values["Current Reduce Motion"] == "true"
        state.transparency = values["Current Reduce Transparency"] == "true"
        state.borders = values["Current Show Borders"] == "true"
        // "enabled=true type=Protanopia intensity=1.0"
        let filter = values["Current Color Filter"] ?? ""
        if filter.contains("enabled=true"), let type = filter.split(separator: " ").first(where: { $0.hasPrefix("type=") }) {
            let name = type.dropFirst(5).lowercased()
            state.filter = filters.contains(name) ? name : "off"
        }
        state.enrolled = biometrics.hasSuffix(": enabled")
        return state
    }

    /// Whether what `devicectl device info appearance` prints is of a dark device; nil if it does not say.
    static func isDark(_ appearance: String) -> Bool? {
        let line = appearance.split(separator: "\n").first { $0.contains("Current User Interface Style:") }
        return line.map { $0.lowercased().hasSuffix("dark") }
    }

    /// The booted simulator's identifier, from `simctl list devices booted -j`. `devicectl` does not take "booted".
    static func udid(fromList data: Data) -> String? {
        let runtimes = ((try? JSONSerialization.jsonObject(with: data)) as? [String: Any])?["devices"] as? [String: [[String: Any]]]
        return runtimes?.values.joined().first?["udid"] as? String
    }

    /// Blocks: for the command, or off the main thread.
    static func bootedUDID() -> String? {
        let process = Process()
        let out = Pipe()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/xcrun")
        process.arguments = ["simctl", "list", "devices", "booted", "-j"]
        process.standardOutput = out
        process.standardError = FileHandle.nullDevice
        guard (try? process.run()) != nil else { return nil }
        let data = out.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return udid(fromList: data)
    }

    /// An app Xcode built for the simulator and left in DerivedData.
    struct Build: Identifiable, Equatable {
        let id: String  // path of the .app
        let name: String
        let bundle: String
        let date: Date
    }

    /// The newest simulator builds, one per bundle identifier. Reads folders: call it off the main thread.
    static func builds(in folder: URL = DerivedData.folder, limit: Int = 6) -> [Build] {
        let files = FileManager.default
        var found: [Build] = []
        for project in DerivedData.projects(in: folder) {
            let products = project.appendingPathComponent("Build/Products")
            for configuration in (try? files.contentsOfDirectory(at: products, includingPropertiesForKeys: nil)) ?? []
            where configuration.lastPathComponent.hasSuffix("-iphonesimulator") {
                for app in (try? files.contentsOfDirectory(at: configuration, includingPropertiesForKeys: [.contentModificationDateKey]))
                    ?? []
                where app.pathExtension == "app" {
                    guard let info = NSDictionary(contentsOf: app.appendingPathComponent("Info.plist")),
                        let bundle = info["CFBundleIdentifier"] as? String
                    else { continue }
                    let date = (try? app.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate ?? .distantPast
                    let name =
                        info["CFBundleDisplayName"] as? String ?? info["CFBundleName"] as? String
                        ?? app.deletingPathExtension().lastPathComponent
                    found.append(Build(id: app.path, name: name, bundle: bundle, date: date))
                }
            }
        }
        var seen = Set<String>()
        return Array(found.sorted { $0.date > $1.date }.filter { seen.insert($0.bundle).inserted }.prefix(limit))
    }
}

extension PanelModel {
    /// Runs one of `Hardware`'s actions on the booted simulator and reads the state again.
    func hardware(_ action: String, _ value: String) {
        guard target.isEmpty else {
            error = L("panel.not_on_device")
            return
        }
        guard !udid.isEmpty, let arguments = Hardware.arguments(action, value, device: udid) else {
            error = L("panel.no_simulator")
            return
        }
        Simctl.run(arguments, tool: "devicectl") { status, _, stderr in
            self.error = status == 0 ? "" : stderr
            self.readHardware()
        }
    }

    func readHardware() {
        guard target.isEmpty, !udid.isEmpty else { return }
        readServices()
        let device = ["--device", udid]
        Simctl.run(["device", "info", "appearance"] + device, tool: "devicectl") { _, appearance, _ in
            Simctl.run(["device", "settings", "biometrics"] + device, tool: "devicectl") { _, biometrics, _ in
                self.hardwareState = Hardware.state(appearance: appearance, biometrics: biometrics)
            }
        }
    }

    /// Shuts the booted simulator down; with `restart`, boots it again. Every app in it closes.
    func shutdown(restart: Bool) {
        guard target.isEmpty else {
            error = L("panel.not_on_device")
            return
        }
        let id = udid
        guard !id.isEmpty else {
            error = L("panel.no_simulator")
            return
        }
        let title = L(restart ? "panel.restart_title" : "panel.shutdown_title")
        guard Confirm.ask(title, L("panel.shutdown_message"), button: L(restart ? "panel.restart" : "panel.shutdown")) else { return }
        reboot(id, start: restart)
    }

    func reboot(_ id: String, start: Bool = true) {
        Simctl.run(["shutdown", id]) { status, _, stderr in
            self.error = status == 0 ? "" : stderr
            guard start, status == 0 else { return self.refresh() }
            Simctl.run(["boot", id]) { status, _, stderr in
                self.error = status == 0 ? "" : stderr
                self.refresh()
            }
        }
    }

    /// Installs a build from DerivedData on the simulator and opens it connected.
    func run(_ build: Hardware.Build) {
        guard target.isEmpty else {
            error = L("panel.not_on_device")
            return
        }
        Simctl.run(["install", "booted", build.id]) { status, _, stderr in
            self.error = status == 0 ? "" : stderr
            guard status == 0 else { return }
            self.app = build.bundle
            self.refresh()
            self.relaunch(language: "", zone: "")
        }
    }
}
