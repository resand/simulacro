import AppKit

/// What can be read of an app installed in the simulator without running it: its Info.plist, its executable and
/// what is inside its bundle and its data container. Read-only.
struct AppInfo {
    struct Row: Identifiable, Equatable {
        /// A stable name: the row's label is the key `appinfo.row.<id>`; empty for a row named by the app itself (a
        /// framework, a permission), whose `name` is shown as is.
        let id: String
        /// Plain English, for the command and for copying.
        let name: String
        let value: String
    }

    struct Group: Identifiable, Equatable {
        let id: String  // label: `appinfo.group.<id>`
        let name: String
        var rows: [Row]
    }

    /// `DTXcode` packs the version as digits: "2730" is 27.3, "1640" is 16.4.
    static func xcode(_ packed: String) -> String {
        guard packed.count >= 3, packed.allSatisfy(\.isNumber) else { return packed }
        let patch = packed.suffix(1)
        let minor = packed.dropLast().suffix(1)
        let major = packed.dropLast(2)
        return "\(Int(major) ?? 0).\(minor)" + (patch == "0" ? "" : ".\(patch)")
    }

    static func bytes(_ count: Int) -> String { ByteCountFormatter.string(fromByteCount: Int64(count), countStyle: .file) }

    /// Bytes of a file, or of everything under a folder. Links are not followed.
    static func size(_ url: URL) -> Int {
        let keys: Set<URLResourceKey> = [.isRegularFileKey, .fileSizeKey]
        if (try? url.resourceValues(forKeys: keys))?.isRegularFile == true {
            return (try? url.resourceValues(forKeys: keys))?.fileSize ?? 0
        }
        var total = 0
        for case let file as URL in FileManager.default.enumerator(at: url, includingPropertiesForKeys: Array(keys)) ?? .init() {
            let values = try? file.resourceValues(forKeys: keys)
            if values?.isRegularFile == true { total += values?.fileSize ?? 0 }
        }
        return total
    }

    /// The entitlements a simulator build carries in its executable (there is no real signature to ask).
    static func entitlements(of executable: URL) -> [String: Any] {
        // Only a file: handed a folder (a bundle that names no executable), Apple's `segedit` crashes and leaves a
        // crash report on the Mac every time.
        let values = try? executable.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
        guard values?.isRegularFile == true, (values?.fileSize ?? 0) > 0 else { return [:] }
        let out = FileManager.default.temporaryDirectory.appendingPathComponent("simulacro-entitlements-\(UUID().uuidString).plist")
        defer { try? FileManager.default.removeItem(at: out) }
        guard FlowMap.run("/usr/bin/segedit", [executable.path, "-extract", "__TEXT", "__entitlements", out.path]).status == 0 else {
            return [:]
        }
        return (NSDictionary(contentsOf: out) as? [String: Any]) ?? [:]
    }

    static func read(bundle: URL, data: URL? = nil) -> [Group] {
        let manager = FileManager.default
        let info = (NSDictionary(contentsOf: bundle.appendingPathComponent("Info.plist")) as? [String: Any]) ?? [:]
        func text(_ key: String) -> String { info[key].map { "\($0)" } ?? "" }
        func list(_ url: URL) -> [URL] { (try? manager.contentsOfDirectory(at: url, includingPropertiesForKeys: nil)) ?? [] }
        let executable = bundle.appendingPathComponent(text("CFBundleExecutable"))
        let debugLibrary = bundle.appendingPathComponent(text("CFBundleExecutable") + ".debug.dylib")
        let rights = entitlements(of: executable)
        let frameworks = list(bundle.appendingPathComponent("Frameworks")).map { (name: $0.lastPathComponent, size: size($0)) }
            .sorted { $0.size > $1.size }
        var groups: [Group] = []
        func add(_ id: String, _ name: String, _ rows: [(String, String, String)]) {
            let kept = rows.filter { !$0.2.isEmpty }.map { Row(id: $0.0, name: $0.1, value: $0.2) }
            if !kept.isEmpty { groups.append(Group(id: id, name: name, rows: kept)) }
        }

        let families = (info["UIDeviceFamily"] as? [Int] ?? []).map {
            [1: "iPhone", 2: "iPad", 3: "Apple TV", 4: "Apple Watch", 7: "Vision"][$0] ?? "\($0)"
        }
        let languages = list(bundle).filter { $0.pathExtension == "lproj" }.map { $0.deletingPathExtension().lastPathComponent }.sorted()
        add(
            "general", "General",
            [
                ("name", "Name", text("CFBundleDisplayName").isEmpty ? text("CFBundleName") : text("CFBundleDisplayName")),
                ("bundle", "Bundle ID", text("CFBundleIdentifier")),
                ("version", "Version", text("CFBundleShortVersionString")),
                ("build", "Build", text("CFBundleVersion")),
                ("minimum", "Minimum iOS", text("MinimumOSVersion")),
                ("devices", "Devices", families.joined(separator: ", ")),
                ("languages", "Languages", languages.isEmpty ? "" : "\(languages.count): \(languages.joined(separator: ", "))"),
                ("executable", "Executable", text("CFBundleExecutable")),
            ])

        let sanitizers = frameworks.map(\.name).compactMap { name -> String? in
            guard name.hasPrefix("libclang_rt.") else { return nil }
            return ["tsan": "Thread Sanitizer", "asan": "Address Sanitizer", "ubsan": "Undefined Behavior Sanitizer"].first {
                name.contains($0.key)
            }?.value
        }
        let debug = manager.fileExists(atPath: debugLibrary.path) || rights["get-task-allow"] as? Bool == true
        let installed = (try? bundle.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
        add(
            "build", "Build",
            [
                (
                    "architectures", "Architectures",
                    FlowMap.run("/usr/bin/lipo", ["-archs", executable.path]).output.trimmingCharacters(in: .whitespacesAndNewlines)
                ),
                ("configuration", "Debug build", manager.fileExists(atPath: executable.path) ? (debug ? "Yes" : "No sign of it") : ""),
                ("sanitizers", "Sanitizers", sanitizers.joined(separator: ", ")),
                ("xcode", "Built with Xcode", text("DTXcode").isEmpty ? "" : "\(xcode(text("DTXcode"))) (\(text("DTXcodeBuild")))"),
                ("sdk", "SDK", text("DTSDKName")),
                ("installed", "Installed", installed.map { $0.formatted(date: .abbreviated, time: .shortened) } ?? ""),
                ("path", "Bundle", bundle.path),
            ])

        var sizes: [(String, String, String)] = [
            ("app", "App bundle", bytes(size(bundle))),
            ("code", "Executable", bytes(size(executable) + size(debugLibrary))),
            ("frameworks", "Frameworks", frameworks.isEmpty ? "" : bytes(frameworks.map(\.size).reduce(0, +))),
            (
                "assets", "Asset catalog",
                manager.fileExists(atPath: bundle.appendingPathComponent("Assets.car").path)
                    ? bytes(size(bundle.appendingPathComponent("Assets.car"))) : ""
            ),
        ]
        if let data {
            sizes += [
                ("data", "Data container", bytes(size(data))),
                ("documents", "Documents", bytes(size(data.appendingPathComponent("Documents")))),
                ("library", "Library", bytes(size(data.appendingPathComponent("Library")))),
                ("tmp", "tmp", bytes(size(data.appendingPathComponent("tmp")))),
                ("datapath", "Data folder", data.path),
            ]
        }
        add("size", "Size", sizes)

        let schemes = (info["CFBundleURLTypes"] as? [[String: Any]] ?? []).flatMap { $0["CFBundleURLSchemes"] as? [String] ?? [] }
        let transport = (info["NSAppTransportSecurity"] as? [String: Any])?["NSAllowsArbitraryLoads"] as? Bool
        func right(_ key: String) -> String {
            (rights[key] as? [String])?.joined(separator: ", ") ?? (rights[key] as? String) ?? ""
        }
        add(
            "capabilities", "Capabilities",
            [
                ("schemes", "URL schemes", schemes.joined(separator: ", ")),
                ("domains", "Associated domains", right("com.apple.developer.associated-domains")),
                ("background", "Background modes", (info["UIBackgroundModes"] as? [String] ?? []).joined(separator: ", ")),
                ("groups", "App groups", right("com.apple.security.application-groups")),
                ("keychain", "Keychain groups", right("keychain-access-groups")),
                ("push", "Push environment", right("aps-environment")),
                ("transport", "Arbitrary network loads", transport.map { $0 ? "Allowed" : "Not allowed" } ?? ""),
                (
                    "extensions", "Extensions",
                    list(bundle.appendingPathComponent("PlugIns")).map(\.lastPathComponent).sorted().joined(separator: ", ")
                ),
            ])

        add(
            "permissions", "Permissions it can ask for",
            info.keys.filter { $0.hasSuffix("UsageDescription") }.sorted().map { ("", $0, text($0)) })
        add("frameworks", "Frameworks inside", frameworks.map { ("", $0.name, bytes($0.size)) })
        let code = manager.fileExists(atPath: debugLibrary.path) ? debugLibrary : executable
        for group in more(bundle: bundle, data: data, info: info, code: code) { add(group.0, group.1, group.2) }
        return groups
    }

    /// Plain English, for the command and for copying.
    static func text(_ groups: [Group]) -> String {
        groups.map { group in "\(group.name)\n" + group.rows.map { "  \($0.name)\t\($0.value)" }.joined(separator: "\n") }.joined(
            separator: "\n\n")
    }

    /// The installed app in the booted simulator; nil if it is not installed (or nothing is booted).
    static func installed(_ app: String) -> [Group]? {
        func container(_ kind: String) -> URL? {
            let found = FlowMap.run("/usr/bin/xcrun", ["simctl", "get_app_container", "booted", app, kind])
            let path = found.output.trimmingCharacters(in: .whitespacesAndNewlines)
            return found.status == 0 && path.hasPrefix("/") ? URL(fileURLWithPath: path) : nil
        }
        guard let bundle = container("app") else { return nil }
        var groups = read(bundle: bundle, data: container("data"))
        // How it is running, if it is connected and in front (nobody else answers for it).
        if case .success(let answer) = Remote.request("runtime"), answer["app"] as? String == app {
            groups.insert(contentsOf: running(answer), at: min(1, groups.count))
        }
        let booted = FlowMap.run("/usr/bin/xcrun", ["simctl", "list", "devices", "booted", "-j"]).output
        if let simulator = simulator(Data(booted.utf8)) { groups.append(simulator) }
        return groups
    }
}
