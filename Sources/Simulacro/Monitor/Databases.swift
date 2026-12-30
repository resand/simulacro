import Foundation
import SwiftUI

/// The SQLite databases an app keeps in its data folder (Core Data and SwiftData stores, GRDB, its own files), read
/// from the Mac with the system's `sqlite3`. Read-only: nothing here can change the app's data, a typed query included.
// ponytail: the first 200 rows of an answer, no editing, no paging. Realm and encrypted stores (SQLCipher) are not
// SQLite files and are not listed. Page the answer if 200 rows turn out to be too few to look at.
enum LocalDB {
    struct Rows: Equatable, Sendable {
        var columns: [String] = []
        var rows: [[String]] = []
        /// How many there are in all; when `more`, only that there are more than the ones here.
        var total = 0
        var more = false
        /// What SQLite said, when the query could not be run.
        var error = ""
    }

    static let limit = 200
    private static let sqlite = "/usr/bin/sqlite3"

    /// Every SQLite file under a folder, recognised by its first bytes rather than its name: apps call them anything.
    static func find(in folder: URL, limit: Int = 50) -> [URL] {
        guard let walker = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: [.isRegularFileKey]) else { return [] }
        var found: [URL] = []
        for case let file as URL in walker where found.count < limit {
            guard (try? file.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true,
                let handle = try? FileHandle(forReadingFrom: file)
            else { continue }
            let head = (try? handle.read(upToCount: 16)) ?? Data()
            try? handle.close()
            if head == Data("SQLite format 3\u{0}".utf8) { found.append(file) }
        }
        return found.sorted { $0.path < $1.path }
    }

    /// The data folder of an app in the booted simulator, or nil if the app is not installed there.
    static func dataFolder(of app: String) -> URL? {
        let path = FlowMap.run("/usr/bin/xcrun", ["simctl", "get_app_container", "booted", app, "data"]).output
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return path.hasPrefix("/") ? URL(fileURLWithPath: path) : nil
    }

    /// A name as SQLite wants it inside a statement: in double quotes, with any quote of its own doubled.
    static func quoted(_ name: String) -> String { "\"" + name.replacingOccurrences(of: "\"", with: "\"\"") + "\"" }

    /// What `sqlite3 -quote` prints, as records of values: text comes in single quotes (a quote of its own doubled,
    /// line breaks as they are), a blob as X'hex', the rest bare. Each value keeps that form: see `shown`.
    static func parse(_ output: String) -> [[String]] {
        var records: [[String]] = []
        var record: [String] = []
        var value = ""
        var quoted = false
        var index = output.startIndex
        while index < output.endIndex {
            let character = output[index]
            let next = output.index(after: index)
            if quoted {
                value.append(character)
                if character == "'" {
                    if next < output.endIndex, output[next] == "'" {
                        value.append("'")
                        index = output.index(after: next)
                        continue
                    }
                    quoted = false
                }
            } else if character == "'" {
                quoted = true
                value.append(character)
            } else if character == "," {
                record.append(value)
                value = ""
            } else if character == "\n" || character == "\r\n" {
                record.append(value)
                records.append(record)
                (record, value) = ([], "")
            } else {
                value.append(character)
            }
            index = next
        }
        if !value.isEmpty || !record.isEmpty { records.append(record + [value]) }
        return records
    }

    /// A value as the table shows it: text without its quotes and cut to a line's worth, a blob as its size.
    static func shown(_ raw: String) -> String {
        if raw.hasPrefix("X'") || raw.hasPrefix("x'"), raw.hasSuffix("'") { return "<\((raw.count - 3) / 2) bytes>" }
        // Text with a control character in it (a line break) comes as unistr('…\u000a…').
        let escaped = raw.hasPrefix("unistr('") && raw.hasSuffix("')")
        let quoted = escaped ? String(raw.dropFirst(7).dropLast()) : raw
        guard quoted.hasPrefix("'"), quoted.hasSuffix("'"), quoted.count >= 2 else { return raw }
        var text = quoted.dropFirst().dropLast().replacingOccurrences(of: "''", with: "'")
        if escaped { text = unescaped(text) }
        return text.count > 300 ? String(text.prefix(300)) + "…" : text
    }

    /// The escapes of SQLite's unistr(): \\ for a backslash, \uXXXX and \+XXXXXX for a character by its number.
    private static func unescaped(_ text: String) -> String {
        var result = ""
        var rest = Substring(text)
        while let slash = rest.firstIndex(of: "\\") {
            result += rest[..<slash]
            rest = rest[rest.index(after: slash)...]
            let digits = rest.first == "u" ? 4 : rest.first == "+" ? 6 : 0
            if rest.first == "\\" {
                result += "\\"
                rest = rest.dropFirst()
            } else if digits > 0, let code = UInt32(rest.dropFirst().prefix(digits), radix: 16), let scalar = Unicode.Scalar(code) {
                result.unicodeScalars.append(scalar)
                rest = rest.dropFirst(digits + 1)
            } else {
                result += "\\"
            }
        }
        return result + rest
    }

    /// Why a text is not a query to run, or nil. Writing needs no check here: `run` opens the file read-only and in
    /// safe mode. A leading dot is a command of the `sqlite3` shell, not SQL.
    /// The statements that only read. Anything else is refused before it runs, with a plain reason, though the
    /// file being read-only would stop it anyway.
    static let queries: Set<String> = ["select", "with", "explain", "pragma", "values"]

    static func isQuery(_ sql: String) -> Bool {
        queries.contains(sql.trimmingCharacters(in: .whitespacesAndNewlines).prefix { $0.isLetter }.lowercased())
    }

    static func problem(_ sql: String) -> String? {
        let text = sql.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.isEmpty { return "Write a query, e.g. SELECT * FROM a_table." }
        if text.hasPrefix(".") { return "That is a command of the sqlite3 shell, not SQL." }
        if !isQuery(text) { return "Only queries: SELECT, WITH, EXPLAIN or PRAGMA. This database is read-only." }
        if text.utf8.count > 20_000 { return "Too long to be a query." }
        return nil
    }

    /// Runs statements against the file and returns what was printed, and what SQLite complained about.
    /// `-readonly` refuses any write to the database; `-safe` refuses everything that reaches outside it (ATTACH,
    /// writefile, readfile, shell commands); `-init /dev/null` ignores the person's own ~/.sqliterc.
    /// `.timeout` waits for its turn: the first to open a fresh copy of a database in WAL mode locks it for a moment, and
    /// the columns and the rows of a table are asked for at once.
    /// Stopped after ten seconds: a join typed by mistake must not spin for ever.
    private static func run(_ file: URL, _ statements: [String]) -> (output: String, error: String) {
        let process = Process()
        let (out, err) = (Pipe(), Pipe())
        process.executableURL = URL(fileURLWithPath: sqlite)
        process.arguments = ["-init", "/dev/null", "-readonly", "-safe", "-quote", file.path, ".timeout 3000"] + statements
        process.standardOutput = out
        process.standardError = err
        process.standardInput = FileHandle.nullDevice
        do { try process.run() } catch { return ("", error.localizedDescription) }
        let watchdog = DispatchWorkItem { [process] in if process.isRunning { process.terminate() } }
        DispatchQueue.global().asyncAfter(deadline: .now() + 10, execute: watchdog)
        // Errors are short; the answer is drained first so a long one cannot fill its pipe and stall.
        let answer = out.fileHandleForReading.readDataToEndOfFile()
        let complaint = err.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        watchdog.cancel()
        var problem = String(decoding: complaint, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        if process.terminationReason == .uncaughtSignal { problem = "Stopped after 10 seconds: the query takes too long." }
        return (String(decoding: answer, as: UTF8.self), problem)
    }

    static func tables(of file: URL) -> [String] {
        parse(run(file, ["SELECT name FROM sqlite_master WHERE type IN ('table', 'view') ORDER BY name"]).output)
            .compactMap { $0.first.map(shown) }
    }

    /// The answer to one query, at most `limit` rows of it. A SELECT is cut by SQLite itself (wrapped in an outer
    /// LIMIT), so a table of a million rows costs no more than one of ten.
    static func select(_ sql: String, in file: URL) -> Rows {
        if let problem = problem(sql) { return Rows(error: problem) }
        var text = sql.trimmingCharacters(in: .whitespacesAndNewlines)
        while text.hasSuffix(";") { text = String(text.dropLast()).trimmingCharacters(in: .whitespacesAndNewlines) }
        let first = text.prefix { $0.isLetter }.lowercased()
        // The line break before the bracket: the query may end in a `--` comment.
        // Not with a semicolon inside (two statements, or one in a text): that runs as written and is cut on reading.
        let single = (first == "select" || first == "with") && !text.contains(";")
        let statement = single ? "SELECT * FROM (\(text)\n) LIMIT \(limit + 1)" : text
        let (output, error) = run(file, [".headers on", statement])
        var records = parse(output)
        guard !records.isEmpty else { return Rows(error: error) }
        let columns = records.removeFirst().map(shown)
        let more = records.count > limit
        let rows = records.prefix(limit).filter { $0.count == columns.count }.map { $0.map(shown) }
        return Rows(columns: columns, rows: rows, total: rows.count, more: more, error: error)
    }

    /// The first rows of a table, and how many it has.
    static func rows(of table: String, in file: URL) -> Rows {
        var rows = select("SELECT * FROM \(quoted(table))", in: file)
        if rows.more, let count = parse(run(file, ["SELECT count(*) FROM \(quoted(table))"]).output).first?.first.flatMap(Int.init) {
            rows.total = count
        }
        return rows
    }

    /// One line of the query builder: a column, how to compare it, and with what.
    struct Condition: Identifiable, Equatable {
        var id = UUID()
        var column = ""
        var op = "eq"
        var value = ""
    }

    /// The comparisons the builder offers. The last two take no value.
    static let operators = ["eq", "ne", "gt", "ge", "lt", "le", "contains", "starts", "null", "notnull"]
    static func takesValue(_ op: String) -> Bool { op != "null" && op != "notnull" }

    /// A number goes bare, so it compares as a number whatever the column is; anything else as a text literal.
    static func literal(_ value: String) -> String {
        let text = value.trimmingCharacters(in: .whitespaces)
        if Double(text) != nil, text.range(of: #"^-?[0-9]+(\.[0-9]+)?$"#, options: .regularExpression) != nil { return text }
        return "'" + value.replacingOccurrences(of: "'", with: "''") + "'"
    }

    /// One condition as SQL, or nil while it is half filled in (no column, or no value where one is needed).
    static func clause(_ condition: Condition) -> String? {
        guard !condition.column.isEmpty, !takesValue(condition.op) || !condition.value.isEmpty else { return nil }
        let column = quoted(condition.column)
        // What was typed is looked for as it is: its own % and _ are not wildcards.
        let like = { (value: String) in
            value.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "%", with: "\\%")
                .replacingOccurrences(of: "_", with: "\\_").replacingOccurrences(of: "'", with: "''")
        }
        switch condition.op {
        case "ne": return "\(column) <> \(literal(condition.value))"
        case "gt": return "\(column) > \(literal(condition.value))"
        case "ge": return "\(column) >= \(literal(condition.value))"
        case "lt": return "\(column) < \(literal(condition.value))"
        case "le": return "\(column) <= \(literal(condition.value))"
        case "contains": return "\(column) LIKE '%\(like(condition.value))%' ESCAPE '\\'"
        case "starts": return "\(column) LIKE '\(like(condition.value))%' ESCAPE '\\'"
        case "null": return "\(column) IS NULL"
        case "notnull": return "\(column) IS NOT NULL"
        default: return "\(column) = \(literal(condition.value))"
        }
    }

    /// The query the builder's choices make: which table, the conditions (all of them, or any), and the order.
    static func build(table: String, conditions: [Condition] = [], any: Bool = false, order: String = "", descending: Bool = false)
        -> String
    {
        var sql = "SELECT * FROM \(quoted(table))"
        let clauses = conditions.compactMap(clause)
        if !clauses.isEmpty { sql += " WHERE " + clauses.joined(separator: any ? " OR " : " AND ") }
        if !order.isEmpty { sql += " ORDER BY \(quoted(order))" + (descending ? " DESC" : "") }
        return sql
    }

    /// The columns of a table, in its own order.
    static func columns(of table: String, in file: URL) -> [String] {
        let info = select("PRAGMA table_info(\(quoted(table)))", in: file)
        guard let name = info.columns.firstIndex(of: "name") else { return [] }
        return info.rows.compactMap { name < $0.count ? $0[name] : nil }
    }

    /// Tab-separated, header first: what `simulacro db` prints and what Copy puts on the clipboard.
    static func text(_ rows: Rows) -> String {
        let clean = { (value: String) in value.replacingOccurrences(of: "\t", with: " ").replacingOccurrences(of: "\n", with: " ") }
        return ([rows.columns] + rows.rows).map { $0.map(clean).joined(separator: "\t") }.joined(separator: "\n")
    }
}

/// One database of the chosen app: a table picker, a query field and the answer as a table.
struct DatabaseView: View {
    let model: PanelModel
    let file: URL
    /// The window's search field: rows with this text in any column.
    var filter = ""
    @State private var tables: [String] = []
    @State private var table = ""
    @State private var sql = ""
    @State private var rows = LocalDB.Rows()
    @State private var loading = true
    @State private var chosen: Set<Int> = []
    /// Counts the queries asked, so a slow answer to an earlier one is dropped.
    @State private var asked = 0
    /// The query builder: what it holds is written into the query field, so nothing has to be typed.
    @State private var columns: [String] = []
    @State private var conditions: [LocalDB.Condition] = []
    @State private var any = false
    @State private var order = ""
    @State private var descending = false

    private var built: String {
        table.isEmpty ? "" : LocalDB.build(table: table, conditions: conditions, any: any, order: order, descending: descending)
    }

    private struct Line: Identifiable {
        let id: Int
        let values: [String]
    }
    private var lines: [Line] {
        rows.rows.enumerated().compactMap { index, row in
            filter.isEmpty || row.contains { $0.localizedCaseInsensitiveContains(filter) } ? Line(id: index, values: row) : nil
        }
    }

    var body: some View {
        let lines = lines
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Picker("data.table", selection: $table) { ForEach(tables, id: \.self) { Text(verbatim: $0).tag($0) } }
                        .fixedSize().help("data.table_help")
                    Spacer()
                    if !rows.columns.isEmpty {
                        Text(verbatim: String(format: L(rows.more ? "data.db_rows_more" : "data.db_rows"), lines.count, rows.total))
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
                builder
                HStack(alignment: .firstTextBaseline) {
                    // Read-only whatever is typed: the file is opened that way.
                    TextField("data.sql", text: $sql, prompt: Text(verbatim: "SELECT * FROM … WHERE …"), axis: .vertical)
                        .font(.callout.monospaced()).lineLimit(1...4).textFieldStyle(.roundedBorder).labelsHidden()
                        .onSubmit { Task { await ask() } }.help("data.sql_help").accessibilityLabel("data.sql")
                    Button("data.sql_run", systemImage: "play.fill") { Task { await ask() } }
                        .keyboardShortcut(.return, modifiers: .command).disabled(loading || sql.isEmpty).help("data.sql_run_help")
                }
                if !rows.error.isEmpty {
                    Label {
                        Text(verbatim: rows.error).textSelection(.enabled)
                    } icon: {
                        Image(systemName: "exclamationmark.triangle")
                    }
                    .font(.caption).foregroundStyle(.orange)
                }
            }
            .padding(.horizontal, 16).padding(.vertical, 8)
            .toolbar {
                ToolbarItem(placement: .primaryAction) {
                    ExportMenu(
                        exporter: model.exporter, enabled: !rows.columns.isEmpty, help: "data.db_copy_help",
                        text: {
                            let shown = LocalDB.Rows(columns: rows.columns, rows: lines.map(\.values))
                            return Exported(model.exportName(table.isEmpty ? "data" : table, now: true)) { LocalDB.text(shown) }
                        })
                }
            }
            Divider()
            ZStack {
                if rows.columns.isEmpty {
                    if !loading {
                        ContentUnavailableView {
                            Label(tables.isEmpty ? "data.db_unreadable" : "data.db_no_rows", systemImage: "tablecells")
                        }
                    }
                } else {
                    // The system's table: columns that resize, a header that stays, rows that can be picked and copied.
                    Table(lines, selection: $chosen) {
                        TableColumnForEach(Array(rows.columns.enumerated()), id: \.offset) { column in
                            TableColumn(Text(verbatim: column.element)) { (line: Line) in
                                let value = column.offset < line.values.count ? line.values[column.offset] : ""
                                Text(verbatim: value.replacingOccurrences(of: "\n", with: " ")).font(.callout.monospaced())
                                    .foregroundStyle(value == "NULL" || value.hasPrefix("<") ? .secondary : .primary)
                                    .lineLimit(1).help(Text(verbatim: value))
                            }
                            .width(min: 60, ideal: 170)
                        }
                    }
                    .onCopyCommand {
                        let picked = lines.filter { chosen.contains($0.id) }
                        return [NSItemProvider(object: LocalDB.text(.init(columns: rows.columns, rows: picked.map(\.values))) as NSString)]
                    }
                    .opacity(loading ? 0.35 : 1)
                }
                if loading {
                    ProgressView { Text("data.db_reading") }.controlSize(.large).padding(24)
                        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12))
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .animation(.smooth(duration: 0.2), value: loading)
        }
        .task(id: file) {
            let file = file
            tables = await Task.detached { LocalDB.tables(of: file) }.value
            if tables.isEmpty { loading = false }
            table = tables.first ?? ""
        }
        // Another table: its own columns, and none of the last one's filters.
        .onChange(of: table) {
            (conditions, order, descending, columns) = ([], "", false, [])
            let (file, table) = (file, table)
            Task { columns = await Task.detached { LocalDB.columns(of: table, in: file) }.value }
        }
        // The table and the builder write the query that shows them: the field always says what is on screen.
        // A moment after the last change, so typing a value does not run a query per letter.
        .task(id: built) {
            guard !built.isEmpty else { return }
            if !conditions.isEmpty { try? await Task.sleep(for: .milliseconds(350)) }
            guard !Task.isCancelled else { return }
            sql = built
            await ask()
        }
    }

    /// Filters and order by picking: a column, a comparison and a value per line.
    @ViewBuilder private var builder: some View {
        ForEach($conditions) { $condition in
            HStack {
                Picker("data.filter_column", selection: $condition.column) {
                    ForEach(columns, id: \.self) { Text(verbatim: $0).tag($0) }
                }
                .labelsHidden().frame(maxWidth: 220)
                Picker("data.filter_how", selection: $condition.op) {
                    ForEach(LocalDB.operators, id: \.self) { Text(verbatim: L("data.op.\($0)")).tag($0) }
                }
                .labelsHidden().fixedSize()
                if LocalDB.takesValue(condition.op) {
                    TextField("data.filter_value", text: $condition.value).textFieldStyle(.roundedBorder).frame(maxWidth: 260)
                }
                Button("data.filter_remove", systemImage: "minus.circle") {
                    let id = condition.id  // read before the array changes: the binding points into it
                    conditions.removeAll { $0.id == id }
                }
                .labelStyle(.iconOnly).buttonStyle(.borderless).help("data.filter_remove")
                Spacer()
            }
        }
        HStack {
            Button("data.filter_add", systemImage: "line.3.horizontal.decrease.circle") {
                conditions.append(.init(column: columns.first ?? ""))
            }
            .help("data.filter_add_help").disabled(columns.isEmpty)
            if conditions.count > 1 {
                Picker("data.filter_match", selection: $any) {
                    Text("data.filter_all").tag(false)
                    Text("data.filter_any").tag(true)
                }
                .pickerStyle(.segmented).labelsHidden().fixedSize().help("data.filter_match")
            }
            Picker("data.order", selection: $order) {
                Text("data.order_none").tag("")
                ForEach(columns, id: \.self) { Text(verbatim: $0).tag($0) }
            }
            .fixedSize().disabled(columns.isEmpty)
            if !order.isEmpty {
                Button(
                    LocalizedStringKey(descending ? "data.order_descending" : "data.order_ascending"),
                    systemImage: descending ? "arrow.down" : "arrow.up"
                ) { descending.toggle() }
                .help("data.order_direction_help")
            }
            if !conditions.isEmpty || !order.isEmpty {
                Button("data.filter_clear", systemImage: "xmark.circle") { (conditions, order, descending) = ([], "", false) }
            }
            Spacer()
        }
    }

    private func ask() async {
        asked += 1
        let (file, sql, mine) = (file, sql, asked)
        // Said in the person's language before anything runs; what SQLite itself answers stays as it says it.
        guard LocalDB.isQuery(sql) else {
            rows.error = L("data.sql_only_queries")
            return
        }
        loading = true
        chosen = []
        let fresh = await Task.detached { LocalDB.select(sql, in: file) }.value
        guard mine == asked, !Task.isCancelled else { return }
        // A query that failed keeps the last answer on screen under its error.
        if fresh.columns.isEmpty, !fresh.error.isEmpty { rows.error = fresh.error } else { rows = fresh }
        loading = false
    }
}
