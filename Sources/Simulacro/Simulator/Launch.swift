import AppKit

/// Simulated location: one point, or a route the simulator walks through. Kept pure so it can be tested.
enum Route {
    /// Speeds in metres per second, as `simctl location start --speed` wants them.
    static let speeds: [(id: String, key: String, metersPerSecond: Double)] = [
        ("walk", "panel.speed_walk", 1.4), ("bike", "panel.speed_bike", 5), ("car", "panel.speed_car", 14),
    ]

    /// "lat,lon" pairs separated by spaces, semicolons or new lines; a space after the comma is fine.
    /// `nil` when any pair is not a coordinate on Earth.
    static func points(_ text: String) -> [String]? {
        let tidy = text.replacingOccurrences(of: #"\s*,\s*"#, with: ",", options: .regularExpression)
        let pairs = tidy.split(whereSeparator: { $0.isWhitespace || $0 == ";" }).map(String.init)
        for pair in pairs {
            let numbers = pair.split(separator: ",", omittingEmptySubsequences: false).map { Double($0) }
            guard numbers.count == 2, let latitude = numbers[0], let longitude = numbers[1],
                (-90...90).contains(latitude), (-180...180).contains(longitude)
            else { return nil }
        }
        return pairs
    }

    /// What is typed in each of the two fields, right or not.
    struct Point: Equatable {
        var latitude = "", longitude = ""
    }

    /// `text` for two fields; nil when it has several points.
    static func fields(_ text: String) -> Point? {
        let parts = text.split(separator: ",", omittingEmptySubsequences: false).map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
        return parts.count > 2 ? nil : Point(latitude: parts[0], longitude: parts.count == 2 ? parts[1] : "")
    }

    /// `text` once one of its two fields reads `new`. What a map copies ("19.43, -99.13", or a route) comes in one go and
    /// is taken whole, whichever field it lands in; a comma typed is the decimal one of many keyboards.
    static func typed(_ new: String, in part: WritableKeyPath<Point, String>, of text: String) -> String {
        var point = fields(text) ?? Point()
        if new.count > point[keyPath: part].count + 1, new.contains(","), points(new) != nil { return new }
        point[keyPath: part] = new.replacingOccurrences(of: ",", with: ".").trimmingCharacters(in: .whitespacesAndNewlines)
        return point == Point() ? "" : point.latitude + "," + point.longitude
    }

    /// Arguments after `simctl location booted`: nothing clears, one point sets it, several start a route.
    static func arguments(_ text: String, speed: Double) -> [String]? {
        guard let points = points(text) else { return nil }
        switch points.count {
        case 0: return ["clear"]
        case 1: return ["set", points[0]]
        default: return ["start", "--speed=\(speed)"] + points
        }
    }

    /// Where the simulator is left by these `simctl` arguments: a point, the points of a route or the name of one of its
    /// own. Empty when they clear it, nil when they are not about the location.
    static func place(after arguments: [String]) -> String? {
        guard arguments.count > 2, arguments[0] == "location" else { return nil }
        switch arguments[2] {
        case "clear": return ""
        case "set", "run", "start": return arguments.dropFirst(3).filter { !$0.hasPrefix("--") }.joined(separator: " ")
        default: return nil
        }
    }

    /// Whether a saved location is that place, however its points were typed.
    static func isPlace(_ saved: String, _ place: String) -> Bool {
        !place.isEmpty && points(saved)?.joined(separator: " ") == place
    }

    /// Names from the table `simctl location booted list` prints (name, two or more spaces, description).
    static func scenarios(from list: String) -> [String] {
        guard let rule = list.range(of: #"(?m)^=+$"#, options: .regularExpression) else { return [] }
        return list[rule.upperBound...].split(separator: "\n").compactMap {
            let name = $0.components(separatedBy: "  ").first?.trimmingCharacters(in: .whitespaces) ?? ""
            return name.isEmpty ? nil : name
        }
    }
}

/// Launching an app in another language, region or time zone without changing the simulator's settings.
enum LaunchOptions {
    /// "es-MX" → `-AppleLanguages (es-MX) -AppleLocale es_MX`. Empty = as the simulator is; `nil` = not a language tag.
    static func arguments(language: String) -> [String]? {
        let tag = language.trimmingCharacters(in: .whitespaces)
        if tag.isEmpty { return [] }
        // Checked by shape: the value ends up as an argument of the launched app.
        guard tag.range(of: #"^[A-Za-z]{2,3}([-_][A-Za-z0-9]{2,8})*$"#, options: .regularExpression) != nil else { return nil }
        return [
            "-AppleLanguages", "(\(tag.replacingOccurrences(of: "_", with: "-")))", "-AppleLocale",
            tag.replacingOccurrences(of: "-", with: "_"),
        ]
    }

    /// "America/Mexico_City" → the `TZ` variable of the launched app. Empty = none; `nil` = unknown zone.
    static func environment(zone: String) -> [String: String]? {
        let name = zone.trimmingCharacters(in: .whitespaces)
        if name.isEmpty { return [:] }
        return TimeZone(identifier: name) == nil ? nil : ["SIMCTL_CHILD_TZ": name]
    }
}

/// A question before anything that cannot be undone.
@MainActor
enum Confirm {
    /// For something made by hand in Settings, which has no Trash to come back from.
    static func delete(_ name: String) -> Bool {
        ask(String(format: L("settings.delete_title"), name), L("settings.delete_message"), button: L("settings.delete"))
    }

    static func ask(_ title: String, _ message: String, button: String) -> Bool {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = title
        alert.informativeText = message
        alert.addButton(withTitle: button).hasDestructiveAction = true
        alert.addButton(withTitle: L("common.cancel"))
        NSApp.activate(ignoringOtherApps: true)
        return alert.runModal() == .alertFirstButtonReturn
    }
}

extension PanelModel {
    func setLocation(_ text: String, speed: Double) {
        guard let arguments = Route.arguments(text, speed: speed) else {
            error = L("panel.bad_coordinates")
            return
        }
        act(["location", "booted"] + arguments)
    }

    /// Relaunches the chosen app, connected when the library is there, optionally in another language or time zone. Not
    /// `connected`: without the library, the only way to take it out of an app.
    func relaunch(language: String = "", zone: String = "", connected: Bool = true) {
        guard let arguments = LaunchOptions.arguments(language: language) else {
            error = L("panel.bad_language")
            return
        }
        guard var environment = LaunchOptions.environment(zone: zone) else {
            error = L("panel.bad_time_zone")
            return
        }
        pinned = nil  // what starts now is what there is to see, not a saved session that was open
        if !target.isEmpty { return launchOnDevice(arguments, environment: environment) }
        if !connected {
            environment["SIMCTL_CHILD_SIMULACRO_LOADED"] = "1"  // the pasted connection code sees it and leaves the library out
        } else if let library = Simctl.injectable {
            environment["SIMCTL_CHILD_DYLD_INSERT_LIBRARIES"] = library
        } else if language.isEmpty, zone.isEmpty {
            error = L("panel.injected_library_missing")
            return
        }
        launched = (app, language, zone)
        actOnApp({ ["launch", "--terminate-running-process", "booted", $0] + arguments }, environment: environment)
    }

    /// On a physical device: launched so that its logs come here. They only do from the start of the run.
    private func launchOnDevice(_ arguments: [String], environment: [String: String]) {
        guard !app.isEmpty else {
            error = L("panel.choose_an_app_first")
            return
        }
        var environment = environment
        environment["SIMCTL_CHILD_OS_ACTIVITY_DT_MODE"] = "enable"  // what Xcode sets: `NSLog` and `Logger` go to stderr too
        let words = ["launch", "--terminate-running-process", "booted", app] + arguments
        guard var command = Devices.translate(words, device: target, environment: environment) else { return }
        command.insert("--console", at: 3)
        deviceConsole?.stop()
        error = ""
        deviceConsole = DeviceConsole.start(
            command, app: app, name: apps.first { $0.id == app }?.name ?? app, device: target,
            place: devices.first { $0.id == target }?.name ?? "", in: Self.sessionsFolder
        ) {
            self.error = L("panel.relaunch_flutter_debug")
        } ended: { problem in
            if let problem { self.error = problem }
        }
    }

    func terminate() { actOnApp { ["terminate", "booted", $0] } }

    func uninstall() {
        let name = apps.first { $0.id == app }?.name ?? app
        guard !app.isEmpty,
            Confirm.ask(String(format: L("panel.uninstall_title"), name), L("panel.uninstall_message"), button: L("panel.uninstall"))
        else { return }
        act("uninstall", "booted", app)
    }

    /// `simctl keychain reset` empties the keychain of the whole simulator, not of one app.
    func resetKeychain() {
        guard Confirm.ask(L("panel.keychain_title"), L("panel.keychain_message"), button: L("panel.reset")) else { return }
        act("keychain", "booted", "reset")
    }
}
