import Foundation

/// What is read from the saved sessions and the app's files: requests, logs, timeline, databases.
extension CLI {
    /// Sends a request of the log again, as it was or edited.
    static func resendCommand(_ call: Call) -> Int32 {
        let (positional, options) = (call.positional, call.options)
        guard let wanted = positional.first.flatMap(Int.init),
            let items = entries([:].merging(options.filter { $0.key == "session" }) { $1 }, key: "url"),
            let item = items.first(where: { $0.0 == wanted })?.1,
            let data = try? JSONSerialization.data(withJSONObject: item),
            let entry = try? JSONDecoder().decode(NetEntry.self, from: data)
        else { return fail("No request with that number. See `simulacro requests`.") }
        var draft = Resend(entry)
        draft.method = options["method"] ?? draft.method
        if CLI.agent, let url = options["url"], !CLI.sameHost(url, entry.url) {
            return fail("An agent cannot send a logged request, with its tokens, to another host. Run this in a terminal yourself.")
        }
        draft.url = options["url"] ?? draft.url
        draft.body = options["body"] ?? draft.body
        if draft.bodyLost, options["body"] == nil {
            return fail("The log kept only part of that request's body (too long, or binary). Give the body to send with --body.")
        }
        if let given = options["header"] {
            // Each one replaces the header of the same name, or is added.
            let name = { (line: Substring) in HTTPHeader.parse(line)?.name.lowercased() }
            let new = given.split(whereSeparator: \.isNewline)
            let names = Set(new.compactMap(name))
            let others = draft.headers.split(whereSeparator: \.isNewline).filter { !names.contains(name($0) ?? "") }
            draft.headers = (others + new).joined(separator: "\n")
        }
        switch draft.payload {
        case .failure(let problem): return fail(problem.text)
        case .success(let payload): return remote("request", payload) { _ in "sent \(draft.method.uppercased()) \(draft.url)" }
        }
    }

    /// The local databases of an app.
    static func databaseCommand(_ call: Call) -> Int32 {
        let (positional, options) = (call.positional, call.options)
        // The SQLite files of an app's data folder, read-only: `db` lists them, `db <file>` its tables, `db <file> <table>` rows.
        let named = options["app"] ?? (Simctl.device == nil ? lastApp() : nil)
        guard let app = named else { return fail("Name the app with --app <bundle id>.") }
        let folder: URL
        if let device = Simctl.device {
            // A copy, for as long as this command takes.
            switch DeviceData.copy(app, device: device) {
            case .success(let copy): folder = copy
            case .failure(let failure): return fail(failure.message)
            }
        } else {
            guard let found = LocalDB.dataFolder(of: app) else {
                return fail("No data folder: name the app with --app <bundle id>, with the simulator booted.")
            }
            folder = found
        }
        defer { if Simctl.device != nil { try? FileManager.default.removeItem(at: folder) } }
        let files = LocalDB.find(in: folder)
        let relative = { (file: URL) in String(file.path.dropFirst(folder.path.count + 1)) }
        guard let name = positional.first else {
            for file in files { print(relative(file)) }
            return 0
        }
        guard let file = files.first(where: { relative($0) == name }) ?? files.first(where: { $0.lastPathComponent == name }) else {
            return fail("No database called \(name) in \(app). `simulacro db` lists them.")
        }
        if let sql = options["sql"] {
            // Read-only whatever it says: the file is opened that way, and in sqlite3's safe mode.
            let rows = LocalDB.select(sql, in: file)
            if !rows.columns.isEmpty { print(LocalDB.text(rows)) }
            if rows.more { print("# the first \(rows.rows.count) rows") }
            return rows.error.isEmpty ? 0 : fail(rows.error)
        }
        guard positional.count > 1 else {
            for table in LocalDB.tables(of: file) { print(table) }
            return 0
        }
        let rows = LocalDB.rows(of: positional[1], in: file)
        guard !rows.columns.isEmpty else { return fail("No table called \(positional[1]) in \(name).") }
        print(LocalDB.text(rows))
        if rows.total > rows.rows.count { print("# \(rows.rows.count) of \(rows.total) rows") }
        return 0
    }

    /// What stands out in the requests of a session, or one line per endpoint.
    static func findingsCommand(_ call: Call) -> Int32 {
        let options = call.options
        guard let items = entries(options, key: "url") else { return 1 }
        let decoded = items.compactMap { item in
            (try? JSONSerialization.data(withJSONObject: item.1)).flatMap { try? JSONDecoder().decode(NetEntry.self, from: $0) }
        }
        // Neither carries a query value, a header or a body: safe to paste into a ticket or hand to an agent.
        print(call.name == "findings" ? NetFindings.text(decoded) : String(decoding: NetFindings.endpoints(decoded), as: UTF8.self))
        return 0
    }

    /// The requests of a session as a HAR file.
    static func harCommand(_ call: Call) -> Int32 {
        let (positional, options) = (call.positional, call.options)
        if agent, !positional.isEmpty { return fail(ownFile) }
        guard let items = entries(options, key: "url") else { return 1 }
        let decoded = items.compactMap { item in
            (try? JSONSerialization.data(withJSONObject: item.1)).flatMap { try? JSONDecoder().decode(NetEntry.self, from: $0) }
        }
        let url = positional.first.map { URL(fileURLWithPath: $0) } ?? Simctl.outputURL("har")
        // Only the user can read it: it carries the same tokens as the session.
        guard FileManager.default.createFile(atPath: url.path, contents: HAR.export(decoded), attributes: [.posixPermissions: 0o600])
        else { return fail("Could not write \(url.path).") }
        print(url.path)
        return 0
    }

    /// The timeline of a session, or a flow written from it.
    static func activityCommand(_ call: Call) -> Int32 {
        let options = call.options
        let all = sessions()
        let number = options["session"].flatMap(Int.init) ?? 1
        guard all.indices.contains(number - 1) else { return fail("No session \(number). See `simulacro sessions`.") }
        let known = Set(Activity.kinds.map(\.id))
        let wanted = Set((options["kind"] ?? "").split(separator: ",").map(String.init))
        guard wanted.isSubset(of: known) else {
            return fail("Unknown kind. Kinds: \(Activity.kinds.map(\.id).joined(separator: ", ")).")
        }
        var (activity, events) = activity(of: all[number - 1])
        // Only what came after the last mark (`simulacro mark`, or the shortcut): the part someone pointed at.
        if options["since-mark"] != nil {
            guard let mark = activity.last(where: { $0.kind == "mark" }) else {
                return fail("That session has no mark. `simulacro mark` leaves one.")
            }
            activity = Activity.stretch(activity, from: mark.id)
        }
        // What was done in that run, written as a flow: to look at, or to hand to `flow save`.
        if options["flow"] != nil {
            var touches = activity.filter { $0.kind == "touch" }
            if let last = options["last"].flatMap(Int.init), last > 0 { touches = Array(touches.suffix(last)) }
            guard let first = touches.first, let end = touches.last else { return fail("Nothing was tapped in that session.") }
            let names = Dictionary(activity.filter { $0.kind == "screen" }.map { ($0.id, $0.text) }) { first, _ in first }
            print(Flow.draft(events, from: first.id, to: end.id, names: names, app: all[number - 1].app).text, terminator: "")
            return 0
        }
        // The same grouping as the tab: a screen is printed as the heading of what matched under it.
        var items = Activity.groups(activity, kinds: wanted, onlyFailed: options["errors"] != nil)
            .flatMap { ($0.screen.map { [$0] } ?? []) + $0.items }
        if let last = options["last"].flatMap(Int.init), last > 0 { items = Array(items.suffix(last)) }
        for item in items {
            if item.gap >= Activity.pause { print("\t\t(\(FlowRunBar.duration(item.gap)) with nothing happening)\t") }
            let detail = item.kind == "log" ? "" : Activity.detail(item, point: true)
            print(
                "\(Activity.clock(item.time))\t\(item.kind)\t\(Activity.plain(item).replacingOccurrences(of: "\n", with: " "))\t\(detail)"
            )
        }
        return 0
    }

    /// What changed between two runs of the same app.
    static func compareCommand(_ call: Call) -> Int32 {
        let positional = call.positional
        // Two runs, the older first: by default the latest and the one before it of the same app.
        let all = sessions()
        let numbers = positional.compactMap(Int.init)
        guard numbers.count == positional.count, positional.count <= 2, !all.isEmpty else {
            return fail("Usage: simulacro compare [session no.] [session no.] (numbers from `simulacro sessions`)")
        }
        let newerIndex = (numbers.count == 2 ? numbers[1] : 1) - 1
        guard all.indices.contains(newerIndex) else { return fail("No session \(newerIndex + 1). See `simulacro sessions`.") }
        let second = all[newerIndex]
        let olderIndex =
            numbers.first.map { $0 - 1 } ?? all.indices.first { $0 > newerIndex && all[$0].app == second.app }
        guard let olderIndex, all.indices.contains(olderIndex) else {
            return fail(
                numbers.isEmpty
                    ? "There is no earlier run of \(second.app) to compare with."
                    : "No session \(numbers[0]). See `simulacro sessions`."
            )
        }
        // Whatever order they were given in, the one that started first is the older: swapped, "failing now"
        // would read as "no longer failing".
        let first = all[olderIndex]
        let (older, newer) = first.start <= second.start ? (first, second) : (second, first)
        let before = Compare.run(older)
        let after = Compare.run(newer)
        let result = Compare.runs(before, after, same: older.url == newer.url, otherApp: older.app != newer.app)
        print(Compare.text(result, before: before, after: after))
        return 0
    }

    /// Leaves a mark in the session of the connected app.
    static func markCommand(_ call: Call) -> Int32 {
        let (positional, options) = (call.positional, call.options)
        // In the latest connected run (of `--app`, if given): the place `activity --since-mark` starts from.
        let running = sessions().first { $0.running && $0.device.isEmpty && (options["app"] == nil || $0.app == options["app"]) }
        let text = String(positional.joined(separator: " ").prefix(200))
        guard let running, let line = Activity.line(app: running.app, kind: "mark", title: text) else {
            return fail("No connected app is running to leave a mark in. `simulacro relaunch <bundle id>` starts one.")
        }
        Activity.append(line, to: running.url)
        print("Marked \(running.app) at \(Activity.clock(Date().timeIntervalSince1970))")
        return 0
    }

    /// Whether two URLs go to the same scheme, host and port: where a request's tokens were already going.
    static func sameHost(_ a: String, _ b: String) -> Bool {
        guard let first = URLComponents(string: a), let second = URLComponents(string: b), let host = first.host?.lowercased(),
            !host.isEmpty
        else { return false }
        return host == second.host?.lowercased() && first.scheme?.lowercased() == second.scheme?.lowercased() && first.port == second.port
    }

    /// The whole timeline of a session, read from its file.
    static func activity(of session: Session) -> (items: [Activity.Item], events: [EventEntry]) {
        let read = session.read()
        let crash = session.running ? nil : Crash.find(session)
        return (Activity.items(requests: read.requests, console: read.console, events: read.events, crash: crash), read.events)
    }

    /// Lines of the session that have `key` ("url" = requests, "console" = log), numbered from 1
    /// before filtering, so the number still works later in `request <no.>`.
    static func entries(_ options: [String: String], key: String) -> [(Int, [String: Any])]? {
        let all = sessions()
        let number = options["session"].flatMap(Int.init) ?? 1
        guard all.indices.contains(number - 1) else {
            _ = fail("No session \(number). See `simulacro sessions`.")
            return nil
        }
        guard let text = try? String(contentsOf: all[number - 1].url, encoding: .utf8) else { return [] }
        return select(from: text, options, key: key)
    }

    /// The filtering itself, over the text of a session (one JSON line per event).
    static func select(from text: String, _ options: [String: String], key: String) -> [(Int, [String: Any])] {
        var result: [(Int, [String: Any])] = []
        var count = 0
        for line in text.split(separator: "\n") {
            guard let item = try? JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any], item[key] != nil else { continue }
            count += 1
            let console = item["console"] as? [String: Any]
            if let filter = options["filter"],
                !((item["url"] as? String ?? console?["message"] as? String ?? "").localizedCaseInsensitiveContains(filter))
            {
                continue
            }
            if options["errors"] != nil {
                let failed =
                    console.map { $0["level"] as? String == "error" }
                    ?? (!(item["error"] as? String ?? "").isEmpty || (item["status"] as? Int ?? 0) >= 400)
                if !failed { continue }
            }
            if let console {
                let origin = source(console)
                let wanted = options["source"]
                if wanted == nil ? origin == "system" : origin != wanted { continue }
            }
            result.append((count, item))
        }
        return options["last"].flatMap(Int.init).map { Array(result.suffix($0)) } ?? result
    }

    /// When the last step that does something began: `expect` in a flow looks at what the app asked for since then.
    nonisolated(unsafe) static var acted: Double?
    /// The steps that may make the app ask for something.
    static let acting: Set = ["tap", "type", "swipe", "relaunch", "open", "shake", "resend", "network", "defaults", "rotate", "biometrics"]
    /// The app of the flow being run, once it is known.
    nonisolated(unsafe) static var flowApp: String?

    /// `expect <part of the URL> [--status 200|4xx] [--method M]`: waits for the answer to a request. In a flow, one that
    /// came after the last step that did something; on its own, one from now on or already in the latest run.
    static func expectCommand(_ call: Call) -> Int32 {
        guard let url = call.positional.first, call.positional.count == 1 else {
            return fail("Usage: simulacro expect <part of the URL> [--status 200|2xx] [--method M] [--timeout s]")
        }
        let status = call.options["status"]?.lowercased()
        if let status, status.wholeMatch(of: /[1-5]([0-9][0-9]|xx)/) == nil {
            return fail("--status takes a code, such as 200, or a family, such as 2xx.")
        }
        let deadline = Date().addingTimeInterval(call.options["timeout"].flatMap(Double.init) ?? 10)
        var last: [String: Any]?
        // With two apps connected the latest run may be the other one's: it is the one of the flow, or the one in front.
        let several = Set(sessions().filter { $0.device.isEmpty && $0.running }.map(\.app)).count > 1
        let mine = flowApp ?? (several ? ScreenInfo.capture()?.app : nil)
        repeat {
            if let session = sessions().first(where: { $0.device.isEmpty && (mine == nil || $0.app == mine) }),
                let text = try? String(contentsOf: session.url, encoding: .utf8)
            {
                last = answer(in: text, url: url, method: call.options["method"], since: acted) ?? last
                if let last, meets(last, status: status) {
                    // Without its query: this ends up in a report or in an agent's context.
                    var item = last
                    item["url"] = (last["url"] as? String)?.split(separator: "?").first.map(String.init)
                    print(line(item))
                    return 0
                }
            }
            Thread.sleep(forTimeInterval: 0.3)
        } while Date() < deadline
        // Never the text it looked for: in a flow it may carry a variable already filled in, and the step says which it was.
        guard let last else { return fail("Timed out: no such request was answered\(acted == nil ? "" : " after the last step").") }
        if let error = last["error"] as? String, !error.isEmpty { return fail("The request got no answer.") }
        return fail("The request answered \(last["status"] as? Int ?? 0), not \(status ?? "a success").")
    }

    /// The latest request of a session whose URL contains that text and that started after `since`: one already on its way
    /// when the step came is not that step's doing.
    // ponytail: reads the whole session each time; keep the offset if a very long one makes this slow.
    static func answer(in text: String, url: String, method: String?, since: Double?) -> [String: Any]? {
        select(from: text, ["filter": url], key: "url").last { _, item in
            (since.map { (item["time"] as? Double ?? 0) - Double(item["ms"] as? Int ?? 0) / 1000 >= $0 - 0.01 } ?? true)
                && (method.map { ($0.caseInsensitiveCompare(item["method"] as? String ?? "")) == .orderedSame } ?? true)
        }?.1
    }

    /// Whether an answer is the one expected; with no status given, any that is not an error.
    static func meets(_ item: [String: Any], status wanted: String?) -> Bool {
        guard (item["error"] as? String ?? "").isEmpty, let status = item["status"] as? Int, status > 0 else { return false }
        guard let wanted else { return status < 400 }
        return wanted.hasSuffix("xx") ? "\(status / 100)xx" == wanted : "\(status)" == wanted
    }

    static func source(_ console: [String: Any]) -> String {
        if !(console["page"] as? String ?? "").isEmpty { return "web" }
        return (console["origin"] as? String ?? "").hasPrefix("com.apple.") ? "system" : "app"
    }

    static func clock(_ item: [String: Any]) -> String {
        let format = DateFormatter()
        format.locale = Locale(identifier: "en_US_POSIX")  // 24 h even if the system uses 12
        format.dateFormat = "HH:mm:ss.SSS"
        return format.string(from: Date(timeIntervalSince1970: item["time"] as? Double ?? 0))
    }

    static func line(_ item: [String: Any]) -> String {
        let error = item["error"] as? String ?? ""
        let status = error.isEmpty ? "\(item["status"] as? Int ?? 0)" : "ERR"
        return
            "\(clock(item))\t\(item["method"] as? String ?? "")\t\(status)\t\(item["ms"] as? Int ?? 0) ms\t\(item["url"] as? String ?? "")"
            + (error.isEmpty ? "" : "\t\(error)")
    }
}
