import AppKit
import ServiceManagement

/// `simulacro status`: what is in place for the rest to work, and what to do about what is not. It only looks:
/// nothing is launched, installed or changed.
enum Status {
    struct Check: Equatable {
        /// "ok", "warn" (works, but something will surprise) or "fail" (the commands that need it will not work).
        var level: String
        var name: String
        var detail: String
    }

    /// The booted simulators, from `simctl list devices booted -j`.
    static func simulators(fromList data: Data) -> Check {
        struct List: Decodable {
            struct Device: Decodable { let name: String, state: String }
            let devices: [String: [Device]]
        }
        guard let list = try? JSONDecoder().decode(List.self, from: data) else {
            return Check(level: "fail", name: "simulator", detail: "simctl gave no list: is Xcode installed and chosen with xcode-select?")
        }
        // "com.apple.CoreSimulator.SimRuntime.iOS-27-0" → "iOS 27.0"
        let booted = list.devices.sorted { $0.key < $1.key }.flatMap { runtime, devices in
            let system = (runtime.components(separatedBy: "SimRuntime.").last ?? runtime).split(separator: "-")
            let version = ([system.first.map(String.init) ?? ""] + [system.dropFirst().joined(separator: ".")]).joined(separator: " ")
            return devices.filter { $0.state == "Booted" }.map { "\($0.name) (\(version))" }
        }
        switch booted.count {
        case 0:
            return Check(
                level: "fail", name: "simulator", detail: "No simulator is booted. Boot one in Device Hub or with `xcrun simctl boot`.")
        case 1: return Check(level: "ok", name: "simulator", detail: booted[0])
        default:
            return Check(
                level: "warn", name: "simulator",
                detail:
                    "\(booted.count) are booted (\(booted.joined(separator: ", "))): the commands act on whichever simctl picks. Shut the others down."
            )
        }
    }

    /// The copy the pasted connection code loads against the one this build carries.
    static func library(bundled: Data?, shared: Data?) -> Check {
        guard let bundled else {
            return Check(
                level: "fail", name: "library",
                detail: "The library that goes into the app is missing from this build. Build it with ./run.sh.")
        }
        guard let shared else {
            return Check(
                level: "warn", name: "library", detail: "Not installed for the connection code yet. Open Simulacro once: it installs it.")
        }
        return bundled == shared
            ? Check(level: "ok", name: "library", detail: "Installed and the same as this build's")
            : Check(
                level: "warn", name: "library",
                detail:
                    "The installed copy is from another build. Open Simulacro once: it installs this one (apps that pasted the connection code load that copy)."
            )
    }

    /// A connected run started before the library that is installed now was: it has the one before loaded, and what
    /// was added since does not work in it. A reading of two dates, so a warning and not a failure.
    static func outdated(start: Date, library: Date?) -> Bool { library.map { start < $0 } ?? false }

    static func run(_ session: Session, library: Date?) -> Check {
        // With its day when it is not today's: an app left open for days read as if it had just been opened.
        let day = Calendar.current.isDateInToday(session.start) ? "" : session.start.formatted(.iso8601.year().month().day()) + " "
        let since = day + String(Activity.clock(session.start.timeIntervalSince1970).prefix(5))
        let name = "\(session.app) (\(session.kind.badge.map { $0 + ", " } ?? "")pid \(session.pid), since \(since))"
        return outdated(start: session.start, library: library)
            ? Check(
                level: "warn", name: "connected",
                detail:
                    "\(name) started before the current library was installed: relaunch it (`simulacro relaunch \(session.app)`) to load it."
            )
            : Check(level: "ok", name: "connected", detail: name)
    }

    /// The network condition file: on is worth saying, and one left by the command stays until taken off.
    static func network(mode: String) -> Check? {
        let words = mode.split(separator: " ").map(String.init)
        guard !words.isEmpty else { return nil }
        let kept = words.last == "keep"
        let values = words.filter { $0 != "keep" }.joined(separator: " ")
        return Check(
            level: "warn", name: "network",
            detail: "A network condition is on (\(values): ms, KB/s, % failures)"
                + (kept ? ", left on by the command: `simulacro network normal` takes it off." : ", chosen in the panel."))
    }

    /// Whether the app is open (this process is the command, not it).
    static var appOpen: Bool {
        NSRunningApplication.runningApplications(withBundleIdentifier: Bundle.main.bundleIdentifier ?? "dev.renes.simulacro")
            .contains { $0.processIdentifier != ProcessInfo.processInfo.processIdentifier }
    }

    static func line(_ check: Check) -> String { "\(check.level)\t\(check.name)\t\(check.detail)" }

    /// The connected apps that are open, the last one first.
    static func running() -> [Session] {
        ((try? FileManager.default.contentsOfDirectory(at: PanelModel.sessionsFolder, includingPropertiesForKeys: nil)) ?? [])
            .filter { $0.pathExtension == "jsonl" }.compactMap(Session.init).filter { $0.running && $0.device.isEmpty }.sorted {
                $0.start > $1.start
            }
    }

    /// Everything, looked at now. `open`: whether the app is; it says so itself when it is the one asking.
    static func all(open: Bool = appOpen) -> [Check] {
        var checks: [Check] = []
        let list = FlowMap.run("/usr/bin/xcrun", ["simctl", "list", "devices", "booted", "-j"])
        checks.append(simulators(fromList: Data(list.output.utf8)))

        let shared = URL.homeDirectory.appendingPathComponent(Simctl.sharedLibrary)
        let files = FileManager.default
        checks.append(
            library(bundled: Simctl.injectable.flatMap { files.contents(atPath: $0) }, shared: files.contents(atPath: shared.path)))

        checks.append(
            open
                ? Check(level: "ok", name: "simulacro", detail: "Open")
                : Check(
                    level: "warn", name: "simulacro",
                    detail:
                        "Not open. Sessions are still written, but mocked responses, slow animations and inspect-on-tap only last while it is."
                ))

        let sessions = running()
        let installed = (try? shared.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
        if sessions.isEmpty {
            checks.append(
                Check(
                    level: "warn", name: "connected",
                    detail: "No connected app is running. `simulacro relaunch <bundle id>`, the bolt in the panel, or the connection code.")
            )
        } else {
            checks += sessions.map { run($0, library: installed) }
            // The one question asked of the app: the same reading as `simulacro screen`.
            if let screen = ScreenInfo.capture() {
                checks.append(
                    Check(level: "ok", name: "answers", detail: "\(screen.app) answers (\(screen.elements.count) elements on screen)"))
            } else {
                checks.append(
                    Check(
                        level: "warn", name: "answers",
                        detail: "No app answered. Only the one in front does: bring it to the front, or relaunch it."))
            }
        }

        if let check = network(mode: SharedFile.read(PanelModel.conditionPath).map { String(decoding: $0, as: UTF8.self) } ?? "") {
            checks.append(check)
        }
        let rules: [MockRule] = Prefs.load("network.mocks")
        let on = rules.filter(\.on).count
        if on > 0 {
            checks.append(
                Check(
                    level: open ? "ok" : "warn", name: "mocks",
                    detail: "\(on) mocked response\(on == 1 ? "" : "s") on" + (open ? "" : ", but not applied: Simulacro is not open")))
            let deaf = sessions.filter { !$0.kind.takesMocks }.map(\.app)
            if !deaf.isEmpty {
                checks.append(Check(level: "warn", name: "mocks", detail: "\(deaf.joined(separator: ", ")): \(AppKind.noMocks)."))
            }
        }
        // How this copy is set up; Xcode, the library and the command have their own lines.
        let setup = Setup.problems(library: true).filter { $0 == "temporary" || $0 == "login_approval" }
        checks += setup.map { Check(level: $0 == "login_approval" ? "warn" : "fail", name: "setup", detail: Setup.words[$0] ?? $0) }
        checks.append(
            CommandLink.installed
                ? Check(level: "ok", name: "command", detail: "\(CommandLink.path) runs this build")
                : Check(
                    level: "warn", name: "command",
                    detail: CommandLink.usable || (try? FileManager.default.destinationOfSymbolicLink(atPath: CommandLink.path)) == nil
                        ? "`simulacro` is not on the PATH for this build: Settings ▸ General ▸ Terminal command."
                        : Setup.words["command_dead"] ?? ""))
        if files.fileExists(atPath: Log.file.path) {
            checks.append(Check(level: "ok", name: "log", detail: "~/Library/Logs/Simulacro/simulacro.log"))
        }
        return checks
    }
}

/// What is wrong with how this copy of the app is set up, looked at when it opens: the things that would otherwise
/// fail later and somewhere else (a dead link, an agent that cannot start the server, a login item that never opens).
enum Setup {
    /// Fixed ids, worst first. The interface has words for each (`setup.<id>`); the command says `words`.
    static let ids = ["temporary", "no_xcode", "library", "command_dead", "login_approval"]
    static let words = [
        "temporary":
            "Running from a temporary folder (a downloaded app that was never moved): its path changes on every launch. "
            + "Move Simulacro.app to Applications, or to an Applications folder in your home if you are not an administrator, "
            + "and open it from there.",
        "no_xcode": "Xcode's simulator tools were not found (`xcrun simctl`): install Xcode, or choose it with `xcode-select -s`.",
        "library": "The library for connected apps could not be installed in Application Support: apps cannot be connected.",
        "command_dead": "\(CommandLink.path) points to a copy of Simulacro that is no longer there: Settings ▸ General ▸ Terminal command.",
        "login_approval": "Open at login is on, but macOS is waiting for it to be allowed in System Settings ▸ General ▸ Login Items.",
    ]

    /// `link` is where the terminal command's link points (nil: there is none) and `linkAlive` whether that is still there.
    static func problems(path: String, link: String?, linkAlive: Bool, login: SMAppService.Status, xcode: Bool, library: Bool) -> [String] {
        var found: [String] = []
        if CommandLink.temporary(path) { found.append("temporary") }
        if !xcode { found.append("no_xcode") }
        if !library { found.append("library") }
        if link != nil, !linkAlive { found.append("command_dead") }
        // Not registered and not found are both "off"; only this one is on and still not going to happen.
        if login == .requiresApproval { found.append("login_approval") }
        return found
    }

    /// Of this copy, now. Runs `xcrun`: not for the main thread.
    static func problems(library: Bool) -> [String] {
        let link = try? FileManager.default.destinationOfSymbolicLink(atPath: CommandLink.path)
        return problems(
            path: CommandLink.target, link: link, linkAlive: link.map { FileManager.default.fileExists(atPath: $0) } ?? false,
            login: SMAppService.mainApp.status, xcode: FlowMap.run("/usr/bin/xcrun", ["--find", "simctl"]).status == 0, library: library)
    }
}

/// Which Simulacro this is. The date tells two builds of the same version apart.
enum Version {
    /// "0.2.0".
    static var short: String { Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "?" }
    static var number: String {
        let info = Bundle.main.infoDictionary ?? [:]
        return "\(info["CFBundleShortVersionString"] as? String ?? "?") (\(info["CFBundleVersion"] as? String ?? "?"))"
    }
    /// What to paste in a report. Nothing about the person or their apps.
    static var report: String {
        // From the file: `operatingSystemVersionString` answers in the language of the app.
        let system = NSDictionary(contentsOfFile: "/System/Library/CoreServices/SystemVersion.plist")
        let macOS = "\(system?["ProductVersion"] ?? "?") (\(system?["ProductBuildVersion"] ?? "?"))"
        return "Simulacro \(number), built \(built.map(Simctl.stamp) ?? "?"), macOS \(macOS)"
    }
    static var built: Date? {
        (try? Bundle.main.executableURL?.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
    }
}
