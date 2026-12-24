import Foundation

/// The rest of what an installed app says about itself: what takes the room, what it links and carries, its
/// privacy manifest, its strings, its data on disk, and (when it is connected) how it is running.
extension AppInfo {
    typealias Item = (String, String, String)  // row id, plain English name, value

    /// Every regular file under a folder with its size, biggest first. Links are not followed.
    static func files(_ root: URL) -> [(path: String, size: Int)] {
        let keys: [URLResourceKey] = [.isRegularFileKey, .fileSizeKey]
        var found: [(path: String, size: Int)] = []
        let base = root.standardizedFileURL.path
        for case let file as URL in FileManager.default.enumerator(at: root, includingPropertiesForKeys: keys) ?? .init() {
            let values = try? file.resourceValues(forKeys: Set(keys))
            guard values?.isRegularFile == true else { continue }
            found.append((String(file.standardizedFileURL.path.dropFirst(base.count + 1)), values?.fileSize ?? 0))
        }
        return found.sorted { $0.size > $1.size }
    }

    /// Room taken per kind of file, biggest first.
    static func kinds(_ files: [(path: String, size: Int)]) -> [(kind: String, size: Int, count: Int)] {
        var totals: [String: (Int, Int)] = [:]
        for file in files {
            let ending = (file.path as NSString).pathExtension.lowercased()
            let kind = ending.isEmpty ? "(no extension)" : "." + ending
            totals[kind] = ((totals[kind]?.0 ?? 0) + file.size, (totals[kind]?.1 ?? 0) + 1)
        }
        return totals.map { (kind: $0.key, size: $0.value.0, count: $0.value.1) }.sorted { ($0.size, $1.kind) > ($1.size, $0.kind) }
    }

    /// The system frameworks and Swift libraries a binary links, from `otool -L`.
    static func linked(_ output: String) -> (frameworks: [String], swift: [String]) {
        var frameworks: Set<String> = []
        var swift: Set<String> = []
        for line in output.split(separator: "\n") {
            let path = line.trimmingCharacters(in: .whitespaces).split(separator: " ").first.map(String.init) ?? ""
            let name = ((path as NSString).lastPathComponent as NSString).deletingPathExtension
            if path.hasPrefix("/System/Library/Frameworks/") { frameworks.insert(name) }
            if path.hasPrefix("/usr/lib/swift/libswift") { swift.insert(String(name.dropFirst("libswift".count))) }
        }
        return (frameworks.sorted(), swift.sorted())
    }

    /// The Swift modules compiled into a binary, with how many symbols each has, from the names `nm` lists.
    /// A mangled Swift name starts with `$s`, the length of the module name and the name.
    // ponytail: a count of symbols, not of bytes; an extension of a system type counts for the system module,
    // which is why `system` is left out. Read the link map if exact sizes are ever needed.
    static func modules(_ symbols: String, system: Set<String>) -> [(name: String, symbols: Int)] {
        var counts: [String: Int] = [:]
        for line in symbols.split(separator: "\n") {
            guard let start = line.range(of: "$s"),
                start.lowerBound <= line.index(line.startIndex, offsetBy: 1, limitedBy: line.endIndex) ?? line.endIndex
            else { continue }
            let rest = line[start.upperBound...]
            let digits = rest.prefix { $0.isNumber }
            guard let length = Int(digits), length > 0, length < 80, rest.count >= digits.count + length else { continue }
            let name = String(rest.dropFirst(digits.count).prefix(length))
            guard name.allSatisfy({ $0.isLetter || $0.isNumber || $0 == "_" }), !name.hasPrefix("_"), !system.contains(name) else {
                continue
            }
            counts[name, default: 0] += 1
        }
        // One or two symbols is a stray reference, not a library.
        return counts.filter { $0.value >= 3 }.map { (name: $0.key, symbols: $0.value) }.sorted {
            ($0.symbols, $1.name) > ($1.symbols, $0.name)
        }
    }

    /// Objective-C libraries known by the prefix of their classes.
    static let prefixes: [(prefix: String, name: String)] = [
        ("FIRCLS", "Firebase Crashlytics"), ("FIR", "Firebase"), ("GUL", "GoogleUtilities"), ("GDT", "GoogleDataTransport"),
        ("GAD", "Google Mobile Ads"), ("GMS", "Google Maps / Places"), ("FBSDK", "Facebook SDK"), ("DTX", "Dynatrace"),
        ("AppsFlyer", "AppsFlyer"), ("SDWebImage", "SDWebImage"), ("SDImage", "SDWebImage"), ("PHG", "PostHog"),
        ("Mixpanel", "Mixpanel"), ("SEG", "Segment"), ("AMP", "Amplitude"), ("Sentry", "Sentry"), ("Lottie", "Lottie"),
    ]

    static func objectiveC(_ symbols: String) -> [(name: String, classes: Int)] {
        var counts: [String: Int] = [:]
        for line in symbols.split(separator: "\n") {
            guard let mark = line.range(of: "_OBJC_CLASS_$_") else { continue }
            let name = line[mark.upperBound...]
            if let known = prefixes.first(where: { name.hasPrefix($0.prefix) }) { counts[known.name, default: 0] += 1 }
        }
        return counts.map { (name: $0.key, classes: $0.value) }.sorted { ($0.classes, $1.name) > ($1.classes, $0.name) }
    }

    /// What a privacy manifest declares.
    static func privacy(_ manifest: [String: Any]) -> [Item] {
        func short(_ value: Any?, _ prefix: String) -> String { ("\(value ?? "")" as NSString).replacingOccurrences(of: prefix, with: "") }
        let collected = (manifest["NSPrivacyCollectedDataTypes"] as? [[String: Any]] ?? []).map { item -> String in
            let linked = item["NSPrivacyCollectedDataTypeLinked"] as? Bool == true ? ", linked to the user" : ""
            let tracking = item["NSPrivacyCollectedDataTypeTracking"] as? Bool == true ? ", used for tracking" : ""
            return short(item["NSPrivacyCollectedDataType"], "NSPrivacyCollectedDataType") + linked + tracking
        }
        var rows: [Item] = [
            ("tracking", "Tracking", (manifest["NSPrivacyTracking"] as? Bool).map { $0 ? "Yes" : "No" } ?? ""),
            ("trackingdomains", "Tracking domains", (manifest["NSPrivacyTrackingDomains"] as? [String] ?? []).joined(separator: ", ")),
            ("collected", "Data collected", collected.joined(separator: "; ")),
        ]
        for api in manifest["NSPrivacyAccessedAPITypes"] as? [[String: Any]] ?? [] {
            let reasons = (api["NSPrivacyAccessedAPITypeReasons"] as? [String] ?? []).joined(separator: ", ")
            rows.append(
                (
                    "", "API: " + short(api["NSPrivacyAccessedAPIType"], "NSPrivacyAccessedAPICategory"),
                    reasons.isEmpty ? "No reason given" : reasons
                ))
        }
        return rows
    }

    /// Keys of every `.strings` table per language, and how many of all the keys each language lacks.
    static func strings(in bundle: URL) -> [Item] {
        let manager = FileManager.default
        var keys: [String: Set<String>] = [:]
        for folder in (try? manager.contentsOfDirectory(at: bundle, includingPropertiesForKeys: nil)) ?? []
        where folder.pathExtension == "lproj" {
            var found: Set<String> = []
            for table in (try? manager.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
            where table.pathExtension == "strings" {
                // The table name is part of the key: the same key in two tables is two texts.
                let name = table.deletingPathExtension().lastPathComponent
                for key in (NSDictionary(contentsOf: table) as? [String: Any] ?? [:]).keys { found.insert(name + "/" + key) }
            }
            keys[folder.deletingPathExtension().lastPathComponent] = found
        }
        let all = keys.values.reduce(into: Set<String>()) { $0.formUnion($1) }
        guard !all.isEmpty else { return [] }
        return keys.sorted { $0.key < $1.key }.map { language, found in
            let missing = all.subtracting(found)
            let example = missing.sorted().prefix(3).map { $0.split(separator: "/", maxSplits: 1).last.map(String.init) ?? $0 }
            return (
                "", language,
                "\(found.count) texts"
                    + (missing.isEmpty
                        ? "" : ", \(missing.count) missing (\(example.joined(separator: ", "))\(missing.count > 3 ? "…" : ""))")
            )
        }
    }

    /// Everything `read` adds after the basics. `executable` is the binary with the code (the debug library of a debug build).
    static func more(bundle: URL, data: URL?, info: [String: Any], code: URL) -> [(String, String, [Item])] {
        let manager = FileManager.default
        func list(_ url: URL) -> [URL] { (try? manager.contentsOfDirectory(at: url, includingPropertiesForKeys: nil)) ?? [] }
        func strings(_ key: String) -> [String] { info[key] as? [String] ?? [] }
        var groups: [(String, String, [Item])] = []

        let inside = files(bundle)
        groups.append(("biggest", "Biggest files in the bundle", inside.prefix(10).map { ("", $0.path, bytes($0.size)) }))
        groups.append(
            ("kinds", "Bundle size by kind of file", kinds(inside).prefix(10).map { ("", $0.kind, "\(bytes($0.size)) in \($0.count)") }))

        let links = linked(FlowMap.run("/usr/bin/otool", ["-L", code.path]).output)
        let symbols = FlowMap.run("/usr/bin/nm", ["-jU", code.path]).output
        let uuid =
            FlowMap.run("/usr/bin/dwarfdump", ["--uuid", code.path]).output.split(separator: " ").dropFirst().first.map(String.init) ?? ""
        let symbolFiles = list(bundle).filter { $0.pathExtension == "dSYM" }.map(\.lastPathComponent)
        groups.append(
            (
                "binary", "Binary",
                [
                    ("uuid", "UUID", uuid),
                    ("dsym", "Debug symbols file", symbolFiles.joined(separator: ", ")),
                    (
                        "linked", "System frameworks linked",
                        links.frameworks.isEmpty ? "" : "\(links.frameworks.count): \(links.frameworks.joined(separator: ", "))"
                    ),
                ]
            ))
        let system = Set(links.frameworks + links.swift + ["Swift", "SwiftUICore", "__C", "ObjectiveC", "Dispatch", "Darwin", "Element"])
        let swift = modules(symbols, system: system)
        groups.append(
            (
                "libraries", "Libraries compiled into the executable",
                swift.prefix(40).map { ("", $0.name, "\($0.symbols) Swift symbols") }
                    + objectiveC(symbols).map { ("", $0.name, "\($0.classes) Objective-C classes") }
            ))

        let transport = info["NSAppTransportSecurity"] as? [String: Any]
        let style = info["UIUserInterfaceStyle"] as? String ?? ""
        let scenes = (info["UIApplicationSceneManifest"] as? [String: Any])?["UIApplicationSupportsMultipleScenes"] as? Bool
        groups.append(
            (
                "settings", "More from Info.plist",
                [
                    (
                        "orientations", "Orientations",
                        strings("UISupportedInterfaceOrientations").map { $0.replacingOccurrences(of: "UIInterfaceOrientation", with: "") }
                            .joined(separator: ", ")
                    ),
                    ("style", "Forced appearance", style == "Automatic" ? "" : style),
                    ("fonts", "Own fonts", strings("UIAppFonts").joined(separator: ", ")),
                    ("queries", "Apps it asks about", strings("LSApplicationQueriesSchemes").joined(separator: ", ")),
                    ("tasks", "Background task identifiers", strings("BGTaskSchedulerPermittedIdentifiers").joined(separator: ", ")),
                    (
                        "exceptions", "Network security exceptions",
                        (transport?["NSExceptionDomains"] as? [String: Any] ?? [:]).keys.sorted().joined(separator: ", ")
                    ),
                    ("required", "Required device capabilities", strings("UIRequiredDeviceCapabilities").joined(separator: ", ")),
                    ("adnetworks", "Ad network identifiers", (info["SKAdNetworkItems"] as? [Any]).map { "\($0.count)" } ?? ""),
                    (
                        "encryption", "Uses non-exempt encryption",
                        (info["ITSAppUsesNonExemptEncryption"] as? Bool).map { $0 ? "Yes" : "No" } ?? ""
                    ),
                    ("scenes", "Multiple windows", scenes.map { $0 ? "Yes" : "No" } ?? ""),
                ]
            ))

        let manifests = inside.filter { ($0.path as NSString).lastPathComponent == "PrivacyInfo.xcprivacy" }.map(\.path)
        var declared: [Item] = []
        if let own = NSDictionary(contentsOf: bundle.appendingPathComponent("PrivacyInfo.xcprivacy")) as? [String: Any] {
            declared = privacy(own)
        }
        let others = manifests.filter { $0.contains("/") }.map { ($0 as NSString).deletingLastPathComponent }
        declared.append(
            ("sdkmanifests", "Manifests of libraries inside", others.isEmpty ? "" : "\(others.count): \(others.joined(separator: ", "))"))
        groups.append(("privacy", "Privacy manifest", declared))

        groups.append(("strings", "Texts per language", self.strings(in: bundle)))

        groups.append(
            (
                "extensions", "Extensions",
                list(bundle.appendingPathComponent("PlugIns")).filter { $0.pathExtension == "appex" }.map { plugin in
                    let plist = NSDictionary(contentsOf: plugin.appendingPathComponent("Info.plist")) as? [String: Any] ?? [:]
                    let point = (plist["NSExtension"] as? [String: Any])?["NSExtensionPointIdentifier"] as? String ?? ""
                    let parts = [plist["CFBundleIdentifier"] as? String ?? "", point, bytes(size(plugin))].filter { !$0.isEmpty }
                    return ("", plugin.lastPathComponent, parts.joined(separator: " · "))
                }
            ))

        if let data {
            let kept = files(data)
            let stores = ["sqlite", "sqlite3", "db", "realm", "store"]
            groups.append(
                (
                    "data", "Data on disk",
                    [
                        ("files", "Files", "\(kept.count)"),
                        ("caches", "Caches", bytes(size(data.appendingPathComponent("Library/Caches")))),
                        ("preferences", "Preferences", bytes(size(data.appendingPathComponent("Library/Preferences")))),
                    ]
                ))
            groups.append(
                (
                    "databases", "Databases",
                    kept.filter { stores.contains(($0.path as NSString).pathExtension.lowercased()) }.prefix(15).map {
                        ("", $0.path, bytes($0.size))
                    }
                ))
            groups.append(("biggestdata", "Biggest files in its data", kept.prefix(10).map { ("", $0.path, bytes($0.size)) }))
        }
        return groups
    }

    /// The booted simulator, from `simctl list devices booted -j`.
    static func simulator(_ json: Data) -> Group? {
        guard let root = try? JSONSerialization.jsonObject(with: json) as? [String: Any],
            let devices = root["devices"] as? [String: [[String: Any]]]
        else { return nil }
        for (runtime, list) in devices {
            guard let device = list.first(where: { $0["state"] as? String == "Booted" }) else { continue }
            let system = (runtime.split(separator: ".").last.map(String.init) ?? runtime).split(separator: "-")
            let version = system.isEmpty ? runtime : "\(system[0]) \(system.dropFirst().joined(separator: "."))"
            let model = (device["deviceTypeIdentifier"] as? String ?? "").split(separator: ".").last.map(String.init) ?? ""
            let rows = [
                Row(id: "simname", name: "Name", value: device["name"] as? String ?? ""),
                Row(id: "simsystem", name: "System", value: version),
                Row(id: "simmodel", name: "Device type", value: model),
                Row(id: "udid", name: "UDID", value: device["udid"] as? String ?? ""),
            ]
            return Group(id: "simulator", name: "Simulator", rows: rows.filter { !$0.value.isEmpty })
        }
        return nil
    }

    static func span(_ seconds: Double) -> String {
        let whole = Int(seconds)
        return whole >= 3600
            ? "\(whole / 3600) h \(whole % 3600 / 60) min"
            : whole >= 60 ? "\(whole / 60) min \(whole % 60) s" : String(format: "%.1f s", seconds)
    }

    /// What the connected app answered to `runtime`: how it is running right now.
    static func running(_ answer: [String: Any], now: Double = Date().timeIntervalSince1970) -> [Group] {
        func text(_ key: String) -> String { answer[key].map { "\($0)" } ?? "" }
        let started = answer["started"] as? Double ?? 0
        let active = answer["active"] as? Double ?? 0
        let own = answer["own"] as? [String] ?? []
        var rows: [Item] = [
            ("memory", "Memory in use", (answer["memory"] as? Int).map { bytes($0) } ?? ""),
            ("threads", "Threads", text("threads")),
            ("uptime", "Running for", started > 0 ? span(now - started) : ""),
            ("launch", "Launch to first active", started > 0 && active > started ? String(format: "%.2f s", active - started) : ""),
            (
                "loaded", "Libraries loaded",
                (answer["libraries"] as? Int).map {
                    "\($0), \(own.count) of the app" + (own.isEmpty ? "" : ": " + own.joined(separator: ", "))
                } ?? ""
            ),
            ("locale", "Region", text("locale")), ("language", "Language", text("language")), ("timezone", "Time zone", text("timezone")),
            ("screen", "Screen", text("screen")), ("system", "System", text("system")),
            ("arguments", "Launch arguments", (answer["arguments"] as? [String] ?? []).joined(separator: " ")),
        ]
        rows = rows.filter { !$0.2.isEmpty }
        func group(_ id: String, _ name: String, _ items: [Item]) -> Group? {
            items.isEmpty ? nil : Group(id: id, name: name, rows: items.map { Row(id: $0.0, name: $0.1, value: $0.2) })
        }
        let permissions = (answer["permissions"] as? [String: String] ?? [:]).sorted { $0.key < $1.key }.map { ("", $0.key, $0.value) }
        let environment = (answer["environment"] as? [String: String] ?? [:]).sorted { $0.key < $1.key }.map { ("", $0.key, $0.value) }
        return [
            group("running", "Running now", rows), group("granted", "Permissions right now", permissions),
            group("environment", "Environment it was launched with", environment),
        ].compactMap { $0 }
    }
}
