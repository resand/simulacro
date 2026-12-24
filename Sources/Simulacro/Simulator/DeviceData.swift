import Foundation

/// What an app keeps on a physical device, read without touching the app: its data folder copied to this Mac, what the
/// device says of it, and the reports of its crashes. Everything here blocks: call it off the main thread.
enum DeviceData {
    struct File: Equatable {
        let path: String
        let size: Int
    }

    struct Failure: Error, Equatable { let message: String }

    /// Only this user can open it. Emptied when Simulacro opens and when it quits: these are the app's own data.
    static let root = FileManager.default.temporaryDirectory.appendingPathComponent("simulacro-device-data")

    // ponytail: all or nothing. Past this, copying only the databases and the preferences would be the way.
    static let most = 500_000_000

    static func clear() { try? FileManager.default.removeItem(at: root) }

    /// The files (not the folders) of a `devicectl device info files -j` answer.
    static func files(_ json: Data) -> Result<[File], Failure> {
        let answer = (try? JSONSerialization.jsonObject(with: json)) as? [String: Any]
        guard let all = (answer?["result"] as? [String: Any])?["files"] as? [[String: Any]] else {
            return .failure(Failure(message: problem(json) ?? L("data.device_silent")))
        }
        return .success(
            all.compactMap { item in
                guard let path = item["relativePath"] as? String, (item["resources"] as? [String: Any])?["isDirectory"] as? Bool != true
                else { return nil }
                return File(path: path, size: (item["metadata"] as? [String: Any])?["size"] as? Int ?? 0)
            })
    }

    /// Why a `devicectl` command failed, in its own words; nil if it did not.
    static func problem(_ json: Data) -> String? {
        let answer = (try? JSONSerialization.jsonObject(with: json)) as? [String: Any]
        guard let error = answer?["error"] as? [String: Any] else { return nil }
        let words = (error["userInfo"] as? [String: Any])?["NSLocalizedDescription"] as? [String: Any]
        return words?["string"] as? String ?? L("data.device_silent")
    }

    private static func container(_ app: String, _ device: String) -> [String] {
        ["--device", device, "--domain-type", "appDataContainer", "--domain-identifier", app]
    }

    static func list(_ app: String, device: String) -> Result<[File], Failure> {
        files(Devices.query(["device", "info", "files", "--recurse"] + container(app, device), timeout: 20))
    }

    /// Copies the app's data folder to a new folder of this Mac.
    static func copy(_ app: String, device: String) -> Result<URL, Failure> {
        list(app, device: device).flatMap { files in
            let total = files.map(\.size).reduce(0, +)
            guard total <= most else {
                return .failure(Failure(message: String(format: L("data.device_too_big"), AppInfo.bytes(total), AppInfo.bytes(most))))
            }
            let folder = root.appendingPathComponent(UUID().uuidString)
            do {
                try FileManager.default.createDirectory(
                    at: root, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            } catch { return .failure(Failure(message: error.localizedDescription)) }
            let answer = Devices.query(
                ["device", "copy", "from"] + container(app, device) + ["--source", ".", "--destination", folder.path], timeout: 180)
            if !answer.isEmpty, problem(answer) == nil, FileManager.default.fileExists(atPath: folder.path) { return .success(folder) }
            try? FileManager.default.removeItem(at: folder)  // half a copy would pass for all there is
            return .failure(Failure(message: problem(answer) ?? L("data.device_silent")))
        }
    }

    /// Where a file of a copy is inside it: the same from one copy to the next.
    static func inside(_ file: URL) -> String {
        let parts = file.pathComponents
        guard let start = parts.firstIndex(of: root.lastPathComponent) else { return file.path }
        return parts.dropFirst(start + 2).joined(separator: "/")
    }

    // MARK: Preferences

    /// The stores in a copied data folder, by name: the app's own is named after its bundle id.
    static func stores(in folder: URL) -> [String] {
        let preferences = folder.appendingPathComponent("Library/Preferences")
        return ((try? FileManager.default.contentsOfDirectory(at: preferences, includingPropertiesForKeys: nil)) ?? [])
            .filter { $0.pathExtension == "plist" }.map { $0.deletingPathExtension().lastPathComponent }.sorted()
    }

    /// The user defaults kept in a store of a copied data folder. A store with no file yet has no keys.
    static func defaults(_ app: String, suite: String, in folder: URL) -> DefaultsDump {
        let store = suite.isEmpty ? app : suite
        let values = NSDictionary(contentsOf: folder.appendingPathComponent("Library/Preferences/\(store).plist")) as? [String: Any] ?? [:]
        return DefaultsDump(id: "", app: app, suite: store, items: values.keys.sorted().map { DefaultsItem($0, values[$0]!) })
    }

    // MARK: Info

    /// What the device says of an app: which one it is, whether it is open, and what its data takes.
    static func info(_ app: String, device: String) -> [AppInfo.Group] {
        let about = ["--device", device]
        let answers = Devices.queries([
            ["device", "info", "apps", "--bundle-id", app] + about, ["device", "info", "processes"] + about, ["list", "devices"],
            ["device", "info", "files", "--recurse"] + container(app, device),
        ])
        return info(app, device: device, apps: answers[0], processes: answers[1], devices: answers[2], files: answers[3])
    }

    static func info(_ app: String, device: String, apps: Data, processes: Data, devices: Data, files: Data) -> [AppInfo.Group] {
        func result(_ json: Data, _ key: String) -> [[String: Any]] {
            let answer = (try? JSONSerialization.jsonObject(with: json)) as? [String: Any]
            return (answer?["result"] as? [String: Any])?[key] as? [[String: Any]] ?? []
        }
        guard let about = result(apps, "apps").first(where: { $0["bundleIdentifier"] as? String == app }) else { return [] }
        func group(_ id: String, _ name: String, _ rows: [(String, String, String)]) -> AppInfo.Group {
            AppInfo.Group(
                id: id, name: name, rows: rows.filter { !$0.2.isEmpty }.map { AppInfo.Row(id: $0.0, name: $0.1, value: $0.2) })
        }
        // By its folder: several apps call their executable the same ("Runner").
        let bundle = folder(about)
        let running = result(processes, "runningProcesses").first {
            // Not the extensions inside it: those run on their own.
            let path = location($0["executable"])
            return !bundle.isEmpty && path.hasPrefix(bundle + "/") && !path.dropFirst(bundle.count + 1).contains("/")
        }
        var groups = [
            group(
                "general", "General",
                [
                    ("name", "Name", about["name"] as? String ?? ""), ("bundle", "Bundle ID", app),
                    ("version", "Version", about["version"] as? String ?? ""),
                    ("build", "Build", about["bundleVersion"] as? String ?? ""),
                ])
        ]
        if !result(processes, "runningProcesses").isEmpty {
            let pid = running?["processIdentifier"].map { "Yes (pid \($0))" }
            groups.append(group("running", "Running now", [("open", "Open", pid ?? "No")]))
        }
        if case .success(let files) = Self.files(files) {
            func size(_ prefix: String) -> String {
                AppInfo.bytes(files.filter { $0.path.hasPrefix(prefix) }.map(\.size).reduce(0, +))
            }
            groups.append(
                group(
                    "data", "Data on disk",
                    [
                        ("data", "Data container", size("")), ("files", "Files", "\(files.count)"),
                        ("documents", "Documents", size("Documents/")), ("library", "Library", size("Library/")),
                        ("caches", "Caches", size("Library/Caches/")), ("tmp", "tmp", size("tmp/")),
                    ]))
            let biggest = files.filter { $0.size > 0 }.sorted { $0.size > $1.size }.prefix(10)
            if !biggest.isEmpty {
                groups.append(
                    group("biggestdata", "Biggest files in its data", biggest.map { ("", $0.path, AppInfo.bytes($0.size)) }))
            }
        }
        if let found = result(devices, "devices").first(where: { $0["identifier"] as? String == device }) {
            let hardware = found["hardwareProperties"] as? [String: Any] ?? [:]
            let properties = found["deviceProperties"] as? [String: Any] ?? [:]
            groups.append(
                group(
                    "device", "Device",
                    [
                        ("simname", "Name", properties["name"] as? String ?? ""),
                        ("simsystem", "System", "\(hardware["platform"] ?? "") \(properties["osVersionNumber"] ?? "")"),
                        ("simmodel", "Device type", hardware["marketingName"] as? String ?? ""),
                        ("udid", "UDID", hardware["udid"] as? String ?? ""),
                    ]))
        }
        return groups
    }

    /// The path of a "file://…" address, without the "/private" that only some answers carry.
    private static func location(_ address: Any?) -> String {
        guard let text = address as? String else { return "" }
        let path = text.hasPrefix("file:") ? URL(string: text)?.path ?? "" : text
        return path.hasPrefix("/private/") ? String(path.dropFirst(8)) : path
    }

    /// Where an app of `devicectl device info apps` is installed.
    private static func folder(_ app: [String: Any]) -> String { location(app["url"]) }

    // MARK: Crashes

    /// Of the reports a device holds, the latest of an app whose executable is called `name` ("Runner-2026-12-21-231551.ips").
    static func reports(_ files: [File], of name: String, limit: Int = 5) -> [String] {
        let stamped = files.map(\.path).filter { path in
            path.hasPrefix(name + "-") && path.dropFirst(name.count + 1).wholeMatch(of: /\d{4}-\d{2}-\d{2}-\d{6}.*\.ips/) != nil
        }
        return Array(stamped.sorted(by: >).prefix(limit))
    }

    /// Of this process: the command must not take away the ones the app has open.
    private static func reports(_ app: String) -> URL { root.appendingPathComponent("reports-\(getpid())-\(app)") }

    static func discardReports(_ app: String) { try? FileManager.default.removeItem(at: reports(app)) }

    /// The latest crashes of an app, newest first. The reports stay in `root` so that they can be opened.
    // ponytail: the file is looked for by the name of the bundle ("Runner.app"), which is the executable's unless the
    // project says otherwise; and among the last ones with that name, which several Flutter apps share.
    static func crashes(_ app: String, device: String) -> [Crash] {
        let about = ["--device", device]
        let logs = about + ["--domain-type", "systemCrashLogs"]
        let answers = Devices.queries([["device", "info", "apps", "--bundle-id", app] + about, ["device", "info", "files"] + logs])
        let answer = (try? JSONSerialization.jsonObject(with: answers[0])) as? [String: Any]
        guard let found = ((answer?["result"] as? [String: Any])?["apps"] as? [[String: Any]])?.first,
            case .success(let files) = files(answers[1])
        else { return [] }
        let name = ((folder(found) as NSString).lastPathComponent as NSString).deletingPathExtension
        let names = name.isEmpty ? [] : reports(files, of: name, limit: 12)
        let into = reports(app)
        try? FileManager.default.createDirectory(at: into, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        // A report never changes: one that is already here is not asked for again.
        let missing = names.filter { !FileManager.default.fileExists(atPath: into.appendingPathComponent($0).path) }
        _ = Devices.queries(
            missing.map { ["device", "copy", "from"] + logs + ["--source", $0, "--destination", into.appendingPathComponent($0).path] })
        return Array(
            names.compactMap { name -> Crash? in
                let file = into.appendingPathComponent(name)
                guard let text = try? String(contentsOf: file, encoding: .utf8), var crash = Crash.parse(text), crash.app == app else {
                    return nil
                }
                crash.report = file
                return crash
            }.prefix(5))
    }
}

extension DefaultsItem {
    /// A value read from a preferences file. Mirrors `SMCDefaultsItem`, which reads it inside the app: keep both alike.
    init(_ key: String, _ value: Any) {
        var type = "other"
        var text = "\(value)"
        func json(_ object: Any) -> String? {
            guard JSONSerialization.isValidJSONObject(object) else { return nil }
            return (try? JSONSerialization.data(withJSONObject: object, options: [.prettyPrinted, .sortedKeys]))
                .map { String(decoding: $0, as: UTF8.self) }
        }
        switch value {
        case let string as String: (type, text) = ("string", string)
        case let number as NSNumber:
            if CFGetTypeID(number) == CFBooleanGetTypeID() {
                (type, text) = ("bool", number.boolValue ? "true" : "false")
            } else {
                type = CFNumberIsFloatType(number) ? "real" : "int"
            }
        case let date as Date: (type, text) = ("date", ISO8601DateFormatter().string(from: date))
        case let data as Data:
            type = "data"
            let plain = String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            if let object = try? JSONSerialization.jsonObject(with: data), let pretty = json(object) {
                text = pretty
            } else if !plain.isEmpty, plain.rangeOfCharacter(from: .controlCharacters) == nil {
                text = plain
            } else {
                text = "<\(data.count) bytes, not text> " + data.prefix(24).map { String(format: "%02x", $0) }.joined()
                if data.count > 24 { text += "…" }
            }
        default: if let object = json(value) { (type, text) = ("json", object) }
        }
        self.init(key: key, type: type, value: String(text.prefix(16384)), truncated: text.count > 16384)
    }
}
