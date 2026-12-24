import Foundation
import Security

/// Requests as a HAR 1.2 file, the format browsers, proxies and API clients import.
enum HAR {
    static func export(_ entries: [NetEntry]) -> Data {
        let stamp = ISO8601DateFormatter()
        stamp.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let pairs = { (all: [String: String]) in all.sorted { $0.key < $1.key }.map { ["name": $0.key, "value": $0.value] } }
        let type = { (headers: [String: String]) in headers.first { $0.key.lowercased() == "content-type" }?.value ?? "" }
        let items = entries.map { entry -> [String: Any] in
            var request: [String: Any] = [
                "method": entry.method, "url": entry.url, "httpVersion": "HTTP/1.1", "cookies": [Any](),
                "headers": pairs(entry.requestHeaders), "queryString": entry.query.map { ["name": $0.key, "value": $0.value] },
                "headersSize": -1, "bodySize": entry.requestBody.utf8.count,
            ]
            // A body the log holds only as a size note (binary) or cut at the cap is not the body: it goes as a comment.
            if !entry.requestBody.isEmpty {
                let whole = NetEntry.whole(entry.requestBody)
                request["postData"] = [
                    "mimeType": type(entry.requestHeaders), "text": whole ? entry.requestBody : "",
                    "comment": whole ? "" : entry.requestBody,
                ]
            }
            let complete = NetEntry.whole(entry.responseBody)
            var item: [String: Any] = [
                "startedDateTime": stamp.string(from: Date(timeIntervalSince1970: entry.time - Double(entry.ms) / 1000)),
                "time": entry.ms, "request": request,
                "response": [
                    "status": entry.status,
                    "statusText": entry.status == 0 ? "" : HTTPURLResponse.localizedString(forStatusCode: entry.status),
                    "httpVersion": "HTTP/1.1", "cookies": [Any](), "headers": pairs(entry.responseHeaders), "redirectURL": "",
                    "headersSize": -1, "bodySize": -1,
                    "content": [
                        "size": entry.responseBody.utf8.count, "mimeType": type(entry.responseHeaders),
                        "text": complete ? entry.responseBody : "", "comment": complete ? "" : entry.responseBody,
                    ] as [String: Any],
                ] as [String: Any],
                "cache": [String: Any](), "timings": ["send": 0, "wait": entry.ms, "receive": 0],
            ]
            // Not part of the format, but allowed (underscore fields): what a reader of the file would otherwise miss.
            if !entry.error.isEmpty { item["_error"] = entry.error }
            if entry.mocked == true { item["_mocked"] = true }
            return item
        }
        let log: [String: Any] = ["log": ["version": "1.2", "creator": ["name": "Simulacro", "version": "1"], "entries": items]]
        return (try? JSONSerialization.data(withJSONObject: log, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])) ?? Data()
    }
}

/// What an error code means: "NSURLErrorDomain -1009", "-1009", "OSStatus -25300", "errno 13", "404".
enum ErrorCodes {
    struct Meaning: Equatable {
        let domain: String, code: Int, text: String
    }

    private static let aliases = [
        "osstatus": NSOSStatusErrorDomain, "errno": NSPOSIXErrorDomain, "posix": NSPOSIXErrorDomain, "http": "HTTP",
    ]

    /// Domain (if one was written) and code. The code is the last whole number in the text.
    static func parse(_ text: String) -> (domain: String?, code: Int)? {
        let words = text.split(whereSeparator: { " \t,:=()".contains($0) }).map(String.init)
        guard let code = words.last(where: { Int($0) != nil }).flatMap(Int.init) else { return nil }
        let word = words.first { Int($0) == nil && !["code", "error", "domain"].contains($0.lowercased()) }
        return (word.map { aliases[$0.lowercased()] ?? $0 }, code)
    }

    static func explain(_ text: String) -> [Meaning] {
        guard let (domain, code) = parse(text) else { return [] }
        // With no domain, every family where that number means something.
        let domains = domain.map { [$0] } ?? [NSURLErrorDomain, NSCocoaErrorDomain, NSPOSIXErrorDomain, NSOSStatusErrorDomain, "HTTP"]
        return domains.compactMap { name in
            describe(name, code).map { Meaning(domain: name, code: code, text: $0) }
        }
    }

    private static func describe(_ domain: String, _ code: Int) -> String? {
        switch domain {
        case "HTTP":
            return (100...599).contains(code) ? HTTPURLResponse.localizedString(forStatusCode: code) : nil
        case NSPOSIXErrorDomain:
            return (1...106).contains(code) ? String(cString: strerror(Int32(code))) : nil
        case NSOSStatusErrorDomain:
            guard let status = Int32(exactly: code), let message = SecCopyErrorMessageString(status, nil) as String? else { return nil }
            return message.hasPrefix("OSStatus ") ? nil : message  // "OSStatus -1": the system does not know it either
        case NSURLErrorDomain:
            // A bare NSError has no text for these: the loader attaches it. It lives in CFNetwork's string table.
            let missing = "\u{0}"  // an empty default would make the bundle answer with the key itself
            let text = Bundle(identifier: "com.apple.CFNetwork")?.localizedString(forKey: "Err\(code)", value: missing, table: nil)
            return text == missing ? nil : text
        default:
            // Foundation answers a stock sentence carrying the domain and the number when it knows nothing; its wording
            // depends on the Mac's language, so it is recognised by asking for a code that cannot exist.
            let unknown = 987_654_321
            let text = NSError(domain: domain, code: code).localizedDescription
            let stock = NSError(domain: domain, code: unknown).localizedDescription.replacingOccurrences(of: "\(unknown)", with: "\(code)")
            return text == stock ? nil : text
        }
    }
}

/// Xcode's build products and caches: how much they take, and moving them to the Trash.
enum DerivedData {
    static var folder: URL {
        let custom = UserDefaults(suiteName: "com.apple.dt.Xcode")?.string(forKey: "IDECustomDerivedDataLocation") ?? ""
        return custom.hasPrefix("/")
            ? URL(fileURLWithPath: custom) : URL.libraryDirectory.appendingPathComponent("Developer/Xcode/DerivedData")
    }
    static let previews = URL.libraryDirectory.appendingPathComponent("Developer/Xcode/UserData/Previews")

    /// "Shop-dkxhqtzlvmcqzrfgkzzgxyabcdef" → "Shop": Xcode appends a hash of the project path.
    static func project(_ folder: String) -> String {
        guard let dash = folder.lastIndex(of: "-"), folder[folder.index(after: dash)...].count == 28 else { return folder }
        return String(folder[..<dash])
    }

    static func projects(in folder: URL = folder) -> [URL] {
        let all = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.isDirectoryKey])) ?? []
        return all.filter { (try? $0.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true }
            .sorted { $0.lastPathComponent.localizedCaseInsensitiveCompare($1.lastPathComponent) == .orderedAscending }
    }

    /// Bytes on disk under a folder. Slow on a big one: call it off the main thread.
    static func size(of folder: URL) -> Int64 {
        let keys: Set<URLResourceKey> = [.totalFileAllocatedSizeKey, .isRegularFileKey]
        guard let files = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: Array(keys)) else { return 0 }
        var total: Int64 = 0
        for case let file as URL in files {
            let values = try? file.resourceValues(forKeys: keys)
            if values?.isRegularFile == true { total += Int64(values?.totalFileAllocatedSize ?? 0) }
        }
        return total
    }

    /// To the Trash, never deleted: a wrong click is undone from Finder. Returns what could not be moved.
    static func trash(_ folders: [URL]) -> String? {
        var problems: [String] = []
        for folder in folders where FileManager.default.fileExists(atPath: folder.path) {
            do { try FileManager.default.trashItem(at: folder, resultingItemURL: nil) } catch {
                problems.append(error.localizedDescription)
            }
        }
        return problems.isEmpty ? nil : problems.joined(separator: "\n")
    }
}

/// How long builds take, read from the list of build logs Xcode keeps per project. Read-only.
enum BuildStats {
    struct Build: Equatable, Identifiable {
        let id: String
        let project: String, scheme: String, title: String
        let start: Date
        let seconds: Double
        let status: String  // "S" succeeded, "W" with warnings, "E" failed
        var failed: Bool { status == "E" }
    }

    struct Summary: Identifiable {
        let project: String
        let builds: [Build]  // most recent first
        var id: String { project }
        var last: Build? { builds.first }
        /// Mean of the last ten that succeeded: a failed build stops early and would flatter the number.
        var average: Double {
            let recent = builds.filter { !$0.failed }.prefix(10).map(\.seconds)
            return recent.isEmpty ? 0 : recent.reduce(0, +) / Double(recent.count)
        }
        func total(since date: Date) -> Double { builds.filter { $0.start >= date }.reduce(0) { $0 + $1.seconds } }
    }

    /// The builds listed in one `LogStoreManifest.plist`.
    static func parse(_ data: Data, project: String) -> [Build] {
        guard let plist = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
            let logs = plist["logs"] as? [String: [String: Any]]
        else { return [] }
        return logs.compactMap { id, log in
            guard let start = log["timeStartedRecording"] as? Double, let stop = log["timeStoppedRecording"] as? Double, stop >= start
            else { return nil }
            let status = (log["primaryObservable"] as? [String: Any])?["highLevelStatus"] as? String ?? ""
            return Build(
                id: id, project: project, scheme: log["schemeIdentifier-schemeName"] as? String ?? "", title: log["title"] as? String ?? "",
                start: Date(timeIntervalSinceReferenceDate: start), seconds: stop - start, status: status)
        }
    }

    static func read(from folder: URL = DerivedData.folder) -> [Summary] {
        DerivedData.projects(in: folder).compactMap { url in
            guard let data = FileManager.default.contents(atPath: url.appendingPathComponent("Logs/Build/LogStoreManifest.plist").path)
            else { return nil }
            let builds = parse(data, project: DerivedData.project(url.lastPathComponent)).sorted { $0.start > $1.start }
            return builds.isEmpty ? nil : Summary(project: DerivedData.project(url.lastPathComponent), builds: builds)
        }
        .sorted { ($0.last?.start ?? .distantPast) > ($1.last?.start ?? .distantPast) }
    }

    /// "1m 03s", "42s".
    static func clock(_ seconds: Double) -> String {
        let whole = Int(seconds.rounded())
        return whole >= 60 ? String(format: "%dm %02ds", whole / 60, whole % 60) : "\(whole)s"
    }

    /// Tab-separated, for the command: project, builds, last, average of ten, total of the last 7 days.
    static func text(_ summaries: [Summary], now: Date = Date()) -> String {
        summaries.map {
            let week = $0.total(since: now.addingTimeInterval(-7 * 86400))
            return "\($0.project)\t\($0.builds.count)\t\(clock($0.last?.seconds ?? 0))\t\(clock($0.average))\t\(clock(week))"
        }
        .joined(separator: "\n")
    }
}

/// What stands out in a list of requests: the calls that fail, the ones repeated in a burst, the slow ones and the
/// most frequent. Counted per endpoint (method, host and path, never the query: no token ends up in the summary).
enum NetFindings {
    struct Finding: Equatable, Identifiable {
        let kind: String  // failures, repeated, slow, frequent
        let endpoint: String, path: String
        let count: Int  // times it failed / most calls within five seconds / slowest time in ms / times called
        var id: String { kind + endpoint }
        var amount: String { kind == "slow" ? "\(count) ms" : kind == "repeated" ? "\(count) in 5 s" : "\(count)×" }
    }

    static let kinds = ["failures", "repeated", "slow", "frequent"]

    static func find(in entries: [NetEntry]) -> [Finding] {
        let groups = Dictionary(grouping: entries, by: \.endpoint)
        func top(_ kind: String, _ value: ([NetEntry]) -> Int, atLeast: Int) -> [Finding] {
            groups.compactMap { name, all -> Finding? in
                let count = value(all)
                return count >= atLeast ? Finding(kind: kind, endpoint: name, path: all[0].path, count: count) : nil
            }
            .sorted { ($0.count, $1.endpoint) > ($1.count, $0.endpoint) }.prefix(8).map { $0 }
        }
        // The most calls to one endpoint that started within any five seconds: two or more is a repeat.
        func burst(_ all: [NetEntry]) -> Int {
            let starts = all.map { $0.time - Double($0.ms) / 1000 }.sorted()
            var best = 0
            var first = 0
            for last in starts.indices {
                while starts[last] - starts[first] > 5 { first += 1 }
                best = max(best, last - first + 1)
            }
            return best
        }
        return top("failures", { $0.filter(\.failed).count }, atLeast: 1) + top("repeated", burst, atLeast: 2)
            + top("slow", { $0.map(\.ms).max() ?? 0 }, atLeast: 1000) + top("frequent", \.count, atLeast: 3)
    }

    /// The API the app used, as JSON: one object per endpoint with how it was called and how it answered. Names only
    /// (of the query parameters, of the content types): no values, headers or bodies, so it can be shared or committed.
    static func endpoints(_ entries: [NetEntry]) -> Data {
        let list = Dictionary(grouping: entries, by: \.endpoint).values.map { all -> [String: Any] in
            let times = all.map(\.ms).sorted()
            let types = Set(all.compactMap { $0.responseHeaders.value("Content-Type")?.components(separatedBy: ";")[0] })
            return [
                "method": all[0].method, "host": all[0].host, "path": all[0].path,
                "query": Set(all.flatMap { $0.query.map(\.key) }).sorted(),
                "calls": all.count, "failed": all.filter(\.failed).count,
                "statuses": Set(all.map(\.status)).sorted(),
                "ms": ["fastest": times.first ?? 0, "median": times[times.count / 2], "slowest": times.last ?? 0],
                "responseTypes": types.sorted(),
            ]
        }
        .sorted {
            ("\($0["host"] ?? "")\($0["path"] ?? "")\($0["method"] ?? "")")
                < ("\($1["host"] ?? "")\($1["path"] ?? "")\($1["method"] ?? "")")
        }
        let options: JSONSerialization.WritingOptions = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        return (try? JSONSerialization.data(withJSONObject: ["requests": entries.count, "endpoints": list], options: options)) ?? Data()
    }

    /// The findings as text, to hand to an agent. Plain English, never localized.
    static func text(_ entries: [NetEntry]) -> String {
        let found = find(in: entries)
        let titles = [
            "failures": "Failing calls (times failed)", "repeated": "Repeated calls (most within 5 s)",
            "slow": "Slow calls (slowest time)", "frequent": "Most requested (times called)",
        ]
        var lines = ["Network findings: \(entries.count) requests, \(entries.filter(\.failed).count) failed"]
        for kind in kinds {
            let rows = found.filter { $0.kind == kind }
            guard !rows.isEmpty else { continue }
            lines += ["", "## \(titles[kind] ?? kind)"] + rows.map { "\($0.amount)\t\($0.endpoint)" }
        }
        if found.isEmpty { lines.append("Nothing stands out.") }
        return lines.joined(separator: "\n")
    }
}
