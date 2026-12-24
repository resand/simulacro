import Foundation

/// Two runs of the same app, side by side: which calls are new or gone, which answer differently, which got slower,
/// and which screens only one of them reached. What changed between "it worked" and "it does not".
enum Compare {
    /// One run, as much of it as the comparison needs.
    struct Run {
        var title: String
        var requests: [NetEntry]
        /// Screen names in the order they appeared; nil when the run recorded no screens at all (a session written
        /// by an earlier library), which is not the same as having shown none.
        var screens: [String]?
        var crashed = false
        var running = false
    }

    /// How one endpoint behaved in a run.
    struct Side: Equatable {
        var calls = 0
        var failed = 0
        var statuses: [Int] = []
        /// Median, in milliseconds.
        var ms = 0
        var mocked = 0
    }

    struct Change: Equatable, Identifiable {
        /// Fixed id, most worrying first in `kinds`.
        var kind: String
        var endpoint: String
        var before: Side?
        var after: Side?
        var id: String { kind + " " + endpoint }
    }

    struct Result: Equatable {
        var changes: [Change] = []
        /// Endpoints both runs called and that behaved the same.
        var same = 0
        var screensGone: [String] = []
        var screensNew: [String] = []
        /// Fixed ids of what the reader should know before trusting the rest: `same_run`, `other_app`, `no_screens`,
        /// `running_before`, `running_after`, `crashed_before`, `crashed_after`, `mocked`.
        var notes: [String] = []
    }

    static let kinds = ["failing", "fixed", "new", "gone", "status", "slower", "faster", "calls"]
    static let symbols = [
        "failing": "xmark.octagon.fill", "fixed": "checkmark.seal.fill", "new": "plus.circle.fill", "gone": "minus.circle.fill",
        "status": "arrow.left.arrow.right.circle.fill", "slower": "tortoise.fill", "faster": "hare.fill", "calls": "number.circle.fill",
    ]
    static let titles = [
        "failing": "Failing now", "fixed": "No longer failing", "new": "New calls", "gone": "Calls no longer made",
        "status": "Answering with another status", "slower": "Slower", "faster": "Faster", "calls": "Called a different number of times",
    ]
    static let noteWords = [
        "same_run": "Both are the same run: nothing to compare.", "other_app": "The two runs are of different apps.",
        "no_screens": "One of the runs recorded no screens (it was written by an earlier library): screens are not compared.",
        "running_before": "The older run is still going: this is what it has done so far.",
        "running_after": "The newer run is still going: this is what it has done so far.",
        "crashed_before": "The older run ended in a crash.", "crashed_after": "The newer run ended in a crash.",
        "mocked": "Some answers were mocked by a rule, which can be what changed a status or a time.",
    ]

    /// What makes two requests "the same call" across runs: method, host and path, with the parts of the path that
    /// are an id (a number, a UUID, a long hex or base-62 token) made one, so `/trips/41` and `/trips/57` are one
    /// endpoint. Never the query.
    // ponytail: ids are told by their shape; a slug like `/users/rene` stays its own endpoint.
    static func key(_ entry: NetEntry) -> String {
        let path = entry.path.split(separator: "/", omittingEmptySubsequences: false).map { part -> Substring in
            let digits = part.filter(\.isNumber).count
            let hex = part.allSatisfy { $0.isHexDigit || $0 == "-" }
            let token = part.count >= 20 && part.allSatisfy { $0.isLetter || $0.isNumber || $0 == "-" || $0 == "_" } && digits >= 4
            return !part.isEmpty && (digits == part.count || (hex && part.count >= 16 && digits > 0) || token) ? "{id}" : part
        }
        return "\(entry.method) \(entry.host)\(path.joined(separator: "/"))"
    }

    static func sides(_ requests: [NetEntry]) -> [String: Side] {
        Dictionary(grouping: requests, by: key).mapValues { all in
            let times = all.map(\.ms).sorted()
            return Side(
                calls: all.count, failed: all.filter(\.failed).count, statuses: Set(all.map(\.status)).sorted(), ms: times[times.count / 2],
                mocked: all.filter { $0.mocked == true }.count)
        }
    }

    /// A time worth calling different: by half again, and by enough to be felt (a 3 ms call that takes 9 is noise).
    static func slower(_ before: Int, _ after: Int) -> Bool { after - before >= 200 && Double(after) >= Double(before) * 1.5 }

    /// `before` is the older run. One line per endpoint, under the most telling thing that changed about it.
    static func runs(_ before: Run, _ after: Run, same: Bool = false, otherApp: Bool = false) -> Result {
        var result = Result()
        if same {
            result.notes = ["same_run"]
            return result
        }
        let old = sides(before.requests)
        let new = sides(after.requests)
        for endpoint in Set(old.keys).union(new.keys).sorted() {
            let was = old[endpoint]
            let now = new[endpoint]
            let kind: String?
            switch (was, now) {
            case (nil, _): kind = (now?.failed ?? 0) > 0 ? "failing" : "new"
            case (_, nil): kind = "gone"
            case (let was?, let now?):
                if was.failed == 0, now.failed > 0 {
                    kind = "failing"
                } else if was.failed > 0, now.failed == 0 {
                    kind = "fixed"
                } else if was.statuses != now.statuses {
                    kind = "status"
                } else if slower(was.ms, now.ms) {
                    kind = "slower"
                } else if slower(now.ms, was.ms) {
                    kind = "faster"
                } else if max(was.calls, now.calls) >= 2 * min(was.calls, now.calls), abs(was.calls - now.calls) >= 2 {
                    kind = "calls"
                } else {
                    kind = nil
                }
            }
            if let kind { result.changes.append(Change(kind: kind, endpoint: endpoint, before: was, after: now)) } else { result.same += 1 }
        }
        result.changes.sort { (kinds.firstIndex(of: $0.kind) ?? 0, $0.endpoint) < (kinds.firstIndex(of: $1.kind) ?? 0, $1.endpoint) }
        if otherApp { result.notes.append("other_app") }
        if let was = before.screens, let now = after.screens {
            // By name, each once, in the order the run reached them. A screen with no name cannot be told from another.
            func unique(_ names: [String]) -> [String] {
                var seen = Set<String>()
                return names.filter { !$0.isEmpty && seen.insert($0).inserted }
            }
            result.screensGone = unique(was).filter { !now.contains($0) }
            result.screensNew = unique(now).filter { !was.contains($0) }
        } else {
            result.notes.append("no_screens")
        }
        if before.running { result.notes.append("running_before") }
        if after.running { result.notes.append("running_after") }
        if before.crashed { result.notes.append("crashed_before") }
        if after.crashed { result.notes.append("crashed_after") }
        if (before.requests + after.requests).contains(where: { $0.mocked == true }) { result.notes.append("mocked") }
        return result
    }

    /// "200, 500 · 340 ms · 3 calls"; a run that never made the call says so.
    static func side(_ side: Side?) -> String {
        guard let side else { return "not called" }
        let statuses = side.statuses.map { $0 == 0 ? "no answer" : "\($0)" }.joined(separator: ", ")
        return "\(statuses) · \(side.ms) ms · \(side.calls) call\(side.calls == 1 ? "" : "s")" + (side.mocked > 0 ? " · mocked" : "")
    }

    private static func count(_ run: Run) -> String { "\(run.requests.count) request\(run.requests.count == 1 ? "" : "s")" }

    /// The comparison as text, to hand to an agent. Plain English, never localized; no query, headers or bodies.
    static func text(_ result: Result, before: Run, after: Run) -> String {
        var lines = [
            "Comparing two runs", "  older: \(before.title) (\(count(before)))",
            "  newer: \(after.title) (\(count(after)))",
        ]
        lines += result.notes.map { "  Note: \(noteWords[$0] ?? $0)" }
        guard !result.notes.contains("same_run") else { return lines.joined(separator: "\n") }
        for kind in kinds {
            let rows = result.changes.filter { $0.kind == kind }
            guard !rows.isEmpty else { continue }
            lines.append("\(titles[kind] ?? kind) (\(rows.count))")
            lines += rows.map { "  \($0.endpoint)\n    older: \(side($0.before))\n    newer: \(side($0.after))" }
        }
        if !result.screensGone.isEmpty { lines.append("Screens only the older run reached: \(result.screensGone.joined(separator: ", "))") }
        if !result.screensNew.isEmpty { lines.append("Screens only the newer run reached: \(result.screensNew.joined(separator: ", "))") }
        lines.append(
            result.changes.isEmpty && result.screensGone.isEmpty && result.screensNew.isEmpty
                ? "No difference found: \(result.same) endpoints behaved the same."
                : "\(result.same) other endpoint\(result.same == 1 ? "" : "s") behaved the same.")
        return lines.joined(separator: "\n")
    }

    /// A saved session read for comparing. Reads the whole file: call it off the main thread.
    static func run(_ session: Session) -> Run {
        let read = session.read()
        let items = Activity.items(requests: [], console: [], events: read.events, crash: nil)
        return Run(
            title: "\(session.name), \(Activity.clock(session.start.timeIntervalSince1970).prefix(8))", requests: read.requests,
            screens: read.events.contains { $0.event.kind == "screen" } ? items.filter { $0.kind == "screen" }.map(\.text) : nil,
            crashed: !session.running && Crash.find(session) != nil, running: session.running)
    }
}
