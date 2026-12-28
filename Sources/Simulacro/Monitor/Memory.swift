import Foundation

/// What a connected app holds in memory, as its library counts it (`Injected/Memory.m`): how many objects of each of
/// its own classes, and the screens that were closed and are still there.
struct MemoryReading: Equatable {
    struct Kind: Equatable { let count: Int, bytes: Int }
    /// `ago` is negative when it is not known. In a Flutter app, also what holds it, from the nearest to the root (a
    /// variable, a closure), and where its class is written.
    struct Screen: Equatable {
        let name: String, title: String, ago: Double
        var kept: [String] = [], file: String?, line: Int?
    }
    let app: String, pid: Int32
    /// What the system charges the app for, in bytes: the figure Xcode shows.
    let memory: Int
    let objects: [String: Kind]
    let screens: [Screen]
    /// "Thread Sanitizer" or "Address Sanitizer": the app was built with it, and then neither its objects nor its leaks can
    /// be looked at, by anyone. The closed screens can.
    let sanitizer: String?
    /// Whether the objects of Dart are among them.
    let dart: Bool
    /// There was no time to look at every widget: none found does not mean there is none.
    let partial: Bool
    /// Screens in the deepest navigation, one over another; nil if the app has none.
    let stack: Int?
    /// What holds the last object of a class, for those it was asked of (`why`): only Dart tells.
    var holders: [String: Holder]
    struct Holder: Equatable { let kept: [String], file: String?, line: Int? }

    init?(_ answer: [String: Any]) {
        guard let app = answer["app"] as? String, let pid = answer["pid"] as? Int, pid > 1, let small = Int32(exactly: pid) else {
            return nil
        }
        self.app = app
        self.pid = small
        memory = answer["memory"] as? Int ?? 0
        sanitizer = answer["sanitizer"] as? String
        dart = answer["dart"] as? Bool ?? false
        partial = answer["partial"] as? Bool ?? false
        stack = answer["stack"] as? Int
        holders = Dictionary(
            (answer["objects"] as? [[String: Any]] ?? []).compactMap { each in
                guard let name = each["name"] as? String, let kept = each["kept"] as? [String] else { return nil }
                return (Source.plain(name), Holder(kept: kept, file: each["file"] as? String, line: each["line"] as? Int))
            }, uniquingKeysWith: { $1 })
        objects = Dictionary(
            (answer["objects"] as? [[String: Any]] ?? []).compactMap { each in
                (each["name"] as? String).map {
                    (Source.plain($0), Kind(count: each["count"] as? Int ?? 0, bytes: each["bytes"] as? Int ?? 0))
                }
            }, uniquingKeysWith: { Kind(count: $0.count + $1.count, bytes: $0.bytes + $1.bytes) })
        screens = (answer["screens"] as? [[String: Any]] ?? []).compactMap { each in
            (each["name"] as? String).map {
                Screen(
                    name: Source.plain($0), title: each["title"] as? String ?? "", ago: each["ago"] as? Double ?? 0,
                    kept: each["kept"] as? [String] ?? [], file: each["file"] as? String, line: each["line"] as? Int)
            }
        }
    }
}

enum Memory {
    struct Row: Identifiable, Equatable {
        let name: String, count: Int, bytes: Int
        /// How many more than in the reading it is compared with.
        let change: Int
        // Each list has ids of its own: the same class in two of them drew the row of one in the place of the other.
        var id: String { "object." + name }
        var grownID: String { "grown." + name }
    }
    struct Closed: Identifiable, Equatable {
        let name: String, title: String, count: Int
        /// Seconds since the first of them went away.
        let ago: Double
        let kept: [String], ref: CodeRef
        var id: String { "closed." + name }
    }
    /// Objects nothing in the app can reach any more, as Apple's `leaks` groups them.
    struct Leak: Identifiable, Equatable {
        let name: String, count: Int
        /// "96 bytes", "1.28K": as the tool says it.
        let size: String
        let cycle: Bool
        /// Whether the type is one of the app's.
        let own: Bool
        /// The tool's own lines: what refers to what, and through which property.
        let tree: String
        var id: String { "leak." + tree }
    }
    struct Leaks: Equatable {
        var found: [Leak] = []
        /// Blocks with no type: a few of the system's are in every app, and there is nothing to do about them.
        var unnamed = 0
    }

    /// What grew first, the most first; the rest by how many there are.
    static func rows(_ now: MemoryReading, since before: MemoryReading?) -> [Row] {
        now.objects.map { name, kind in
            Row(name: name, count: kind.count, bytes: kind.bytes, change: before.map { kind.count - ($0.objects[name]?.count ?? 0) } ?? 0)
        }
        .sorted { (max($0.change, 0), $0.count, $1.name) > (max($1.change, 0), $1.count, $0.name) }
    }

    /// What there is more of than when the comparison started, the most first. Not the closed screens, which have a list.
    static func grown(_ now: MemoryReading, since before: MemoryReading?) -> [Row] {
        let closed = Set(now.screens.map(\.name))
        return Array(rows(now, since: before).prefix { $0.change > 0 }.filter { !closed.contains($0.name) }.prefix(20))
    }

    /// One line per type of screen: ten copies of the same one are one problem.
    static func closed(_ reading: MemoryReading) -> [Closed] {
        Dictionary(grouping: reading.screens, by: \.name).map { name, all in
            Closed(
                name: name, title: all.first { !$0.title.isEmpty }?.title ?? "", count: all.count, ago: all.map(\.ago).max() ?? 0,
                kept: all[0].kept,
                ref: CodeRef(name: name, own: true, image: nil, base: nil, address: nil, file: all[0].file, line: all[0].line))
        }
        .sorted { ($0.count, $1.name) > ($1.count, $0.name) }
    }

    /// Reads the output of `leaks --groupByType`; `own`, the app's types as the library names them.
    static func leaks(in output: String, own: Set<String> = []) -> Leaks {
        // The tool leaves the module out: `OrderNode` for `Shop.OrderNode`.
        let own = Set(own.map { String($0.split(separator: ".").last ?? "") })
        var result = Leaks()
        for block in output.components(separatedBy: "\n\n") {
            var lines = block.split(separator: "\n").map(String.init)
            guard let start = lines.firstIndex(where: { $0.contains(") ROOT ") }),
                let match = lines[start].wholeMatch(of: /\s*(\d+) \(([^)]+)\) ROOT (LEAK|CYCLE): (.+)/)
            else { continue }
            lines.removeFirst(start)
            let count = Int(match.1) ?? 1
            guard lines.contains(where: { !$0.contains("malloc<") }) else {
                result.unnamed += count
                continue
            }
            let edge = lines.map { $0.prefix { $0 == " " }.count }.min() ?? 0
            let name = String(match.4)
            result.found.append(
                Leak(
                    name: name, count: count, size: String(match.2), cycle: match.3 == "CYCLE",
                    // A closure that keeps the object that has it: the tool may start by the closure.
                    own: lines.contains { line in
                        line.split { !$0.isLetter && !$0.isNumber && $0 != "_" }.contains { own.contains(String($0)) }
                    },
                    tree: lines.map { String($0.dropFirst(edge)) }.joined(separator: "\n")))
        }
        result.found.sort { ($0.own ? 1 : 0, $0.count) > ($1.own ? 1 : 0, $1.count) }
        return result
    }

    /// Asks Apple's tool, which looks at a copy of the app: about five seconds, and the app is stopped only for an
    /// instant. `--noContent`: what the objects hold (texts, tokens) is not even read out. Blocks; nil if it could not look.
    static func search(_ reading: MemoryReading) -> Leaks? {
        let process = Process()
        let pipe = Pipe()
        let errors = Pipe()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/leaks")
        process.arguments = ["--quiet", "--nostacks", "--noContent", "--groupByType", String(reading.pid)]
        process.standardOutput = pipe
        process.standardError = errors
        guard (try? process.run()) != nil else { return nil }
        // An app with a great deal in memory takes longer; past a minute and a half something is wrong.
        DispatchQueue.global().asyncAfter(deadline: .now() + 90) { if process.isRunning { process.terminate() } }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        // A few lines at most: they fit in the pipe while the output is read.
        let said = String(decoding: errors.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        process.waitUntilExit()
        guard !said.contains("analysis will be incomplete") else { return nil }
        // 0, nothing found; 1, something found.
        guard process.terminationReason == .exit, process.terminationStatus <= 1 else { return nil }
        let output = String(decoding: data, as: UTF8.self)
        return output.contains("total leaked bytes") ? leaks(in: output, own: Set(reading.objects.keys)) : nil
    }

    static func bytes(_ count: Int) -> String {
        count.formatted(.byteCount(style: .memory).locale(Locale(identifier: "en_US_POSIX")))
    }

    static let cut = "Not every widget could be looked at: the app has too many for one reading, and there may be more."

    static func blind(_ sanitizer: String) -> String {
        "Its objects and leaks cannot be looked at: the app was built with \(sanitizer). Turn it off in Xcode, in the scheme's Run ▸ Diagnostics, and build it again."
    }

    /// The report in plain English: a command's output and what is copied.
    static func text(_ reading: MemoryReading, since before: MemoryReading? = nil, leaks: Leaks?, objects: Bool) -> String {
        var lines = ["Memory in use: \(bytes(reading.memory))"]
        if let stack = reading.stack { lines.append("Screens in the navigation stack: \(stack)") }
        let grown = grown(reading, since: before)
        if !grown.isEmpty { lines.append("Growing since the comparison started:") }
        lines += grown.map {
            let kept = reading.holders[$0.name]?.kept ?? []
            return "  \($0.name) +\($0.change), now \($0.count)" + (kept.isEmpty ? "" : ", held by " + kept.joined(separator: " ← "))
        }
        let closed = closed(reading)
        lines.append("Closed screens still in memory: \(reading.screens.count)")
        lines += closed.map {
            "  \($0.name) ×\($0.count)" + ($0.ago < 0 ? "" : ", closed \(Int($0.ago)) s ago")
                + ($0.kept.isEmpty ? "" : ", held by " + $0.kept.joined(separator: " ← "))
        }
        if reading.partial { lines.append(cut) }
        if let sanitizer = reading.sanitizer { lines.append(blind(sanitizer)) }
        if let leaks {
            let own = leaks.found.filter(\.own)
            let others = leaks.found.count - own.count
            lines.append("Leaked types of the app: \(own.count)")
            for leak in own {
                lines.append("  \(leak.name) ×\(leak.count) (\(leak.size))" + (leak.cycle ? ", they keep each other alive" : ""))
                lines += leak.tree.split(separator: "\n").map { "    " + $0 }
            }
            if others + leaks.unnamed > 0 { lines.append("Also \(others) system types and \(leaks.unnamed) blocks without a type.") }
        }
        if objects, reading.sanitizer == nil {
            lines.append("Objects of the app's classes:")
            lines += rows(reading, since: before).map {
                "  \($0.count)\t\($0.name)\t\(bytes($0.bytes))" + ($0.change == 0 ? "" : "\t\($0.change > 0 ? "+" : "")\($0.change)")
            }
        }
        return lines.joined(separator: "\n")
    }
}

extension CLI {
    /// `leaks [--objects]`: 2 when a closed screen or a type of the app was found, as `audit` does.
    static func leaksCommand(_ call: Call) -> Int32 {
        switch Remote.request("objects", seconds: 10) {
        case .failure(let failure): return fail(failure.message)
        case .success(let answer):
            guard let reading = MemoryReading(answer) else { return fail("The answer of the app could not be read.") }
            let leaks = reading.sanitizer == nil ? Memory.search(reading) : nil
            print(Memory.text(reading, leaks: leaks, objects: call.options["objects"] != nil))
            // Never a clean bill of health for what was not looked at.
            if reading.sanitizer != nil { return reading.screens.isEmpty ? 1 : 2 }
            guard let leaks else { return fail("Apple's leaks tool could not look at the app.") }
            if !reading.screens.isEmpty || leaks.found.contains(where: \.own) { return 2 }
            return reading.partial ? 1 : 0
        }
    }
}
