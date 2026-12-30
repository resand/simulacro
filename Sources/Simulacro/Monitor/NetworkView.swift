import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// Network tab: sidebar with the requests grouped by domain and, beside it, the detail.
struct NetworkView: View {
    @Bindable var model: PanelModel
    /// Set to show the detail of this one request and nothing else (the sheet a flow screen opens).
    var single: NetEntry?
    @State private var resending: Resend?
    @AppStorage("network.grouped") private var grouped = true
    @AppStorage("monitor.sidebar") private var sidebar = true
    @State private var findingsShown = false
    @AppStorage("network.decrypted") private var clear = true  // the choice of `BodyCard`

    /// The methods that appear in this session, for the filter.
    private var methods: [String] { Set(model.requests.map(\.method)).sorted() }

    /// The domains of this session, from most to least used.
    private var hosts: [(name: String, count: Int)] {
        Dictionary(grouping: model.requests, by: \.host).map { ($0.key, $0.value.count) }
            .sorted { ($0.count, $1.name) > ($1.count, $0.name) }
    }

    private var filters: MonitorFilters.Requests { model.filters.requests }

    /// The filters applied, in words, to see them without opening the menu.
    private var active: [String] {
        [filters.text, filters.host, filters.method, filters.onlyErrors ? L("common.errors_only") : ""].filter { !$0.isEmpty }
    }

    /// Most recent first.
    private var shown: [NetEntry] {
        model.requests.reversed().filter(filters.matches)
    }

    /// The rows chosen when they are several, of the ones in the list. One alone is just the one being read.
    private var several: [NetEntry] {
        guard filters.chosen.count > 1 else { return [] }
        let rows = shown.filter { filters.chosen.contains($0.id) }
        return rows.count > 1 ? rows : []
    }

    /// What is copied or exported: the rows chosen or, without several, all the ones in the list.
    private var exported: [NetEntry] { several.isEmpty ? shown : several }

    /// Whole requests as text, oldest first, as they happened; the list has them the other way round.
    private func text(_ entries: [NetEntry]) -> Exported {
        Exported(model.exportName("requests"), size: entries.reduce(0) { $0 + $1.weight }) {
            NetEntry.report(entries.reversed(), body: Self.pretty)
        }
    }
    private func copyText(_ entries: [NetEntry]) { Task { await model.exporter.copy(text(entries)) } }
    private func saveText(_ entries: [NetEntry]) { Task { await model.exporter.save(text(entries)) } }

    /// By domain, in the order of its most recent request.
    private var groups: [(host: String, entries: [NetEntry])] {
        let byHost = Dictionary(grouping: shown, by: \.host)
        var seen = Set<String>()
        return shown.map(\.host).filter { seen.insert($0).inserted }.map { ($0, byHost[$0] ?? []) }
    }

    var body: some View {
        Group {
            if let single { detail(single) } else { browser }
        }
        .sheet(isPresented: Binding(get: { resending != nil }, set: { if !$0 { resending = nil } })) {
            if let resending { ResendView(model: model, draft: resending) }
        }
        .sheet(item: $model.decrypting) { DecryptView(model: model, entry: $0) }
    }

    private var browser: some View {
        NavigationSplitView(columnVisibility: Binding(get: { sidebar ? .all : .detailOnly }, set: { sidebar = $0 != .detailOnly })) {
            List(selection: $model.filters.requests.chosen) {
                if grouped {
                    ForEach(groups, id: \.host) { group in
                        Section {
                            ForEach(group.entries) { row($0, showHost: false) }
                        } header: {
                            HStack {
                                Text(group.host).textCase(nil)
                                Spacer()
                                Text("\(group.entries.count)").monospacedDigit()
                                // Shortcut for the domain filter: show only this one, or go back to all.
                                Button(
                                    L(filters.host.isEmpty ? "monitor.show_only_this_domain" : "monitor.show_all_domains"),
                                    systemImage: filters.host.isEmpty
                                        ? "line.3.horizontal.decrease.circle" : "line.3.horizontal.decrease.circle.fill"
                                ) {
                                    model.filters.requests.host = filters.host.isEmpty ? group.host : ""
                                }
                                .labelStyle(.iconOnly).buttonStyle(.borderless)
                                .help(L(filters.host.isEmpty ? "monitor.show_only_this_domain" : "monitor.show_all_domains"))
                            }
                        }
                    }
                } else {
                    ForEach(shown) { row($0, showHost: true) }
                }
            }
            .task(id: "\(model.requests.first?.id.uuidString ?? "") \(model.requests.count) \(model.decryptor.changes)") {
                await model.decryptor.read(model.requests)
            }
            // A list made again highlights only the first of several chosen rows, whatever is set afterwards: rather than say
            // "Chosen: 3" over one, several are let go. One alone comes back as it was.
            .onDisappear { if filters.chosen.count > 1 { model.filters.requests.chosen = [] } }
            .contextMenu(forSelectionType: NetEntry.ID.self) { ids in
                let rows = shown.filter { ids.contains($0.id) }
                if !rows.isEmpty {
                    Button(copyTitle(rows.count), systemImage: "doc.on.doc") { copyText(rows) }
                    Button("monitor.save_text", systemImage: "square.and.arrow.down") { saveText(rows) }
                }
            }
            .overlay {
                if shown.isEmpty, !model.requests.isEmpty { Text("activity.no_match").font(.callout).foregroundStyle(.secondary) }
            }
            .scrollEdgeEffectStyle(.hard, for: .bottom)  // what passes under the filter capsule is blurred and does not mix with its text
            .searchable(text: $model.filters.requests.text, placement: .sidebar, prompt: "monitor.filter_by_url")
            // "bar" and not "inset": that way the system applies the edge effect to the content passing underneath.
            .safeAreaBar(edge: .bottom, spacing: 0) {
                // A single piece of glass floating over the list (the list passes underneath), instead of an
                // opaque bar with loose controls: all the filters in one menu and, beside it, what is applied.
                HStack(spacing: 8) {
                    Menu {
                        Picker("monitor.domain", selection: $model.filters.requests.host) {
                            Text("monitor.all_domains").tag("")
                            ForEach(hosts, id: \.name) { Text(verbatim: "\($0.name) (\($0.count))").tag($0.name) }
                        }
                        Picker("monitor.method", selection: $model.filters.requests.method) {
                            Text("monitor.all_methods").tag("")
                            ForEach(methods, id: \.self) { Text(verbatim: $0).tag($0) }
                        }
                        Toggle("common.errors_only", isOn: $model.filters.requests.onlyErrors)
                        Divider()
                        Toggle("monitor.group_by_domain", isOn: $grouped)
                    } label: {
                        Label(
                            "monitor.filters",
                            systemImage: active.isEmpty ? "line.3.horizontal.decrease.circle" : "line.3.horizontal.decrease.circle.fill")
                    }
                    .menuStyle(.borderlessButton).fixedSize()
                    Text(verbatim: active.isEmpty ? L("monitor.no_filters") : active.joined(separator: " · "))
                        .font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                    if !active.isEmpty {
                        Button("monitor.clear_filters", systemImage: "xmark.circle.fill") { model.filters.requests.clear() }
                            .labelStyle(.iconOnly).buttonStyle(.borderless).help("monitor.clear_filters")
                    }
                    Spacer(minLength: 0)
                    // Says before it is opened whether there is anything: how many findings, and whether any is a failure.
                    let found = NetFindings.find(in: model.requests)
                    let failing = found.contains { $0.kind == "failures" }
                    Button {
                        findingsShown = true
                    } label: {
                        HStack(spacing: 3) {
                            Image(systemName: failing ? "exclamationmark.triangle.fill" : found.isEmpty ? "lightbulb" : "lightbulb.fill")
                            if !found.isEmpty { Text(verbatim: "\(found.count)").font(.caption.monospacedDigit().weight(.semibold)) }
                        }
                        .foregroundStyle(failing ? AnyShapeStyle(.red) : found.isEmpty ? AnyShapeStyle(.secondary) : AnyShapeStyle(.tint))
                    }
                    .buttonStyle(.borderless).disabled(model.requests.isEmpty)
                    .help(found.isEmpty ? L("monitor.findings_none") : String(format: L("monitor.findings_count"), found.count))
                    .accessibilityLabel(Text(verbatim: L("monitor.findings") + ", \(found.count)"))
                    .popover(isPresented: $findingsShown, arrowEdge: .top) { findings }
                }
                .glassBar()
                // On switching session the chosen domain may no longer exist: without this the list would be empty for no visible reason.
                .onChange(of: hosts.map(\.name), initial: true) { _, names in
                    if !filters.host.isEmpty, !names.contains(filters.host) { model.filters.requests.host = "" }
                }
            }
            .measuresSidebar(model)
            .navigationSplitViewColumnWidth(min: 300, ideal: 360, max: 520)
        } detail: {
            if !several.isEmpty {
                chosen(several)
            } else if let entry = model.requests.first(where: { filters.chosen.contains($0.id) }) ?? picked {
                detail(entry)
            } else {
                if model.requests.isEmpty {
                    ConnectHint(
                        model: model, icon: "arrow.up.arrow.down", title: "monitor.no_requests_yet",
                        waiting: L("monitor.empty.requests_help"))
                } else {
                    ContentUnavailableView {
                        Label("monitor.choose_a_request", systemImage: "arrow.up.arrow.down")
                    } description: {
                        Text("monitor.empty.choose_help")
                    }
                }
            }
        }
        .toolbar { ToolbarItem(placement: .primaryAction) { export } }
    }

    private var export: some View {
        let entries = exported
        return ExportMenu(
            exporter: model.exporter, enabled: !entries.isEmpty,
            title: String(format: L(several.isEmpty ? "monitor.export_listed" : "monitor.export_chosen"), entries.count),
            help: "monitor.text_help", text: { text(entries) },
            more: { formats(entries) })
    }

    /// What only requests can also be saved as.
    @ViewBuilder private func formats(_ entries: [NetEntry]) -> some View {
        Button("monitor.export_har") {
            let har = Exported(name: model.exportName("requests"), type: UTType(filenameExtension: "har") ?? .json) {
                HAR.export(entries.reversed())
            }
            Task { await model.exporter.save(har) }
        }
        .help("monitor.export_har_help")
        Button("monitor.export_endpoints") {
            let list = Exported(name: model.exportName("endpoints"), type: .json) { NetFindings.endpoints(entries) }
            Task { await model.exporter.save(list) }
        }
        .help("monitor.export_endpoints_help")
    }

    /// "Copy" for one, with the number for more.
    private func copyTitle(_ count: Int) -> String {
        count == 1 ? L("monitor.copy_text") : String(format: L("monitor.copy_text_count"), count)
    }

    /// In place of the detail while several rows are chosen: what can be done with all of them.
    private func chosen(_ entries: [NetEntry]) -> some View {
        ContentUnavailableView {
            Label(String(format: L("monitor.export_chosen"), entries.count), systemImage: "checklist")
        } description: {
            Text("monitor.text_help")
        } actions: {
            Button("monitor.copy_text", systemImage: model.exporter.copied ? "checkmark" : "doc.on.doc") { copyText(entries) }
            Button("monitor.save_text", systemImage: "square.and.arrow.down") { saveText(entries) }
        }
    }

    /// For a snapshot: the latest request whose URL has this.
    private var picked: NetEntry? { model.requestPick.flatMap { part in model.requests.last { $0.url.contains(part) } } }

    /// Follows what the bodies are shown as: open when decrypted, closed when as they travelled. Orange, only the ones that
    /// cannot be read.
    private func padlock(_ locked: Bool, chosen: Bool) -> some View {
        let color: Color = locked ? .orange : clear ? .green : .secondary
        let label = locked ? "monitor.decrypt.looks" : clear ? "monitor.decrypt.clear" : "monitor.decrypt.as_sent"
        let help = locked ? "monitor.decrypt.row_locked" : clear ? "monitor.decrypt.row_open" : "monitor.decrypt.as_sent_help"
        return Image(systemName: locked || !clear ? "lock.fill" : "lock.open.fill")
            .font(.callout)
            .foregroundStyle(chosen ? .primary : color)  // on the chosen row the accent colour is behind
            .help(L(help)).accessibilityLabel(L(label))
    }

    private func row(_ entry: NetEntry, showHost: Bool) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            badge(entry)
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(entry.method).font(.caption.monospaced().weight(.bold)).foregroundStyle(.secondary)
                    Text(entry.path).lineLimit(1).truncationMode(.middle)
                    if entry.source == "web" { chip("WEB") }
                    if entry.mocked == true { chip(L("monitor.mocked").uppercased()) }
                    if let locked = model.decryptor.known[entry.id]?.locked { padlock(locked, chosen: filters.chosen.contains(entry.id)) }
                }
                Text((showHost ? entry.host + " · " : "") + "\(entry.clock) · \(entry.ms) ms")
                    .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                if entry.failed {
                    Text(
                        verbatim: entry.error.isEmpty
                            ? HTTPURLResponse.localizedString(forStatusCode: entry.status).capitalized : entry.error
                    )
                    .font(.caption).foregroundStyle(.red).lineLimit(1)
                }
            }
        }
        .padding(.vertical, 2)
    }

    /// Why it failed, first thing under the summary: no response (with the system's code and what it means) or the
    /// server's own status.
    private func failure(_ entry: NetEntry) -> some View {
        let meaning = entry.failure.flatMap { ErrorCodes.explain($0).first?.text }
        let title =
            entry.status == 0
            ? L("monitor.no_response")
            : "HTTP \(entry.status) · " + HTTPURLResponse.localizedString(forStatusCode: entry.status).capitalized
        return VStack(alignment: .leading, spacing: 6) {
            Label {
                Text(verbatim: title).font(.headline)
            } icon: {
                Image(systemName: "exclamationmark.octagon.fill")
            }
            .foregroundStyle(.red)
            if !entry.error.isEmpty { Text(verbatim: entry.error).textSelection(.enabled) }
            if let code = entry.failure {
                Text(verbatim: code).font(.caption.monospaced()).foregroundStyle(.secondary).textSelection(.enabled)
            }
            if let meaning, meaning != entry.error { Text(verbatim: meaning).font(.callout).foregroundStyle(.secondary) }
            if entry.status == 0 { Text("monitor.no_response_help").font(.caption).foregroundStyle(.secondary) }
        }
        .padding(12).frame(maxWidth: .infinity, alignment: .leading)
        .background(.red.opacity(0.1), in: RoundedRectangle(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(.red.opacity(0.35)))
    }

    /// The findings of the session on show; a row narrows the list to that endpoint.
    private var findings: some View {
        let found = NetFindings.find(in: model.requests)
        return VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("monitor.findings").font(.headline)
                Spacer()
                Button("monitor.copy_for_agent", systemImage: "doc.on.doc") { copy(NetFindings.text(model.requests)) }
                    .help("monitor.copy_for_agent_help")
            }
            if found.isEmpty { Text("monitor.findings_none").foregroundStyle(.secondary) }
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    ForEach(NetFindings.kinds.filter { kind in found.contains { $0.kind == kind } }, id: \.self) { kind in
                        VStack(alignment: .leading, spacing: 4) {
                            Text(verbatim: L("monitor.finding.\(kind)")).font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                            ForEach(found.filter { $0.kind == kind }) { finding in
                                Button {
                                    // The findings are of the whole session: a domain or method left on could hide them all.
                                    model.filters.requests.clear()
                                    model.filters.requests.text = finding.path
                                    model.filters.requests.onlyErrors = kind == "failures"
                                    findingsShown = false
                                } label: {
                                    HStack(spacing: 8) {
                                        Text(
                                            verbatim: kind == "repeated"
                                                ? String(format: L("monitor.finding_burst"), finding.count) : finding.amount
                                        )
                                        .font(.caption.monospaced().weight(.semibold))
                                        .foregroundStyle(kind == "failures" ? AnyShapeStyle(.red) : AnyShapeStyle(.primary))
                                        .frame(width: 76, alignment: .trailing)
                                        Text(verbatim: finding.endpoint).font(.callout).lineLimit(1).truncationMode(.middle)
                                        Spacer(minLength: 0)
                                    }
                                    .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain).help("monitor.finding_help")
                            }
                        }
                    }
                }
            }
        }
        .padding(16).frame(width: 520).frame(maxHeight: 460)
    }

    private func badge(_ entry: NetEntry) -> some View {
        let color: Color = entry.failed ? .red : entry.status >= 300 ? .orange : .green
        let symbol = entry.failed ? "exclamationmark.circle.fill" : entry.status >= 300 ? "arrow.turn.down.right" : "checkmark"
        return Label(entry.status == 0 ? "ERR" : "\(entry.status)", systemImage: symbol)
            .labelStyle(.titleAndIcon)
            .font(.caption.monospaced().weight(.semibold))
            .padding(.horizontal, 6).padding(.vertical, 2)
            .foregroundStyle(color)
            .background(color.opacity(0.18), in: Capsule())
    }

    /// Status, method and path. The first two never shrink; the path gives way and is cut in the middle.
    private func name(_ entry: NetEntry) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            badge(entry).fixedSize()
            Text(entry.method).font(.title3.monospaced().weight(.bold)).fixedSize()
            CopyButton(text: entry.path, help: "monitor.copy_endpoint") {
                Text(entry.path).font(.title3.monospaced()).lineLimit(1).truncationMode(.middle).frame(minWidth: 60, alignment: .leading)
            }
        }
    }

    private func actions(_ entry: NetEntry) -> some View {
        HStack(spacing: 8) {
            // With a rule already answering this request, the button edits it instead of adding another.
            let ruled = model.mockRule(for: entry) != nil
            Button(LocalizedStringKey(ruled ? "monitor.edit_mock" : "monitor.mock_response"), systemImage: "theatermasks") {
                model.mock(entry)
            }
            .help(LocalizedStringKey(ruled ? "monitor.edit_mock_help" : "monitor.mock_response_help"))
            Button("monitor.resend", systemImage: "arrow.uturn.forward") { resending = Resend(entry) }
                .help("monitor.resend_help")
            Menu("monitor.copy", systemImage: "doc.on.doc") {
                Button("monitor.full_request") { copy(entry.report(body: Self.pretty)) }
                Divider()
                Button("URL") { copy(entry.url) }
                Button("cURL") { copy(entry.curl) }
                Button("monitor.response_body") { copy(Self.pretty(entry.responseBody)) }
            }
            .fixedSize().help("monitor.copy_help")
        }
    }

    private func chip(_ text: String) -> some View {
        Text(text).font(.caption2.weight(.semibold)).padding(.horizontal, 6).padding(.vertical, 2)
            .background(.quaternary, in: Capsule())
    }

    /// A single page ordered by what is looked at most: bodies first, headers last and folded.
    private func detail(_ entry: NetEntry) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                VStack(alignment: .leading, spacing: 10) {
                    // In a narrow column (the detail of Activity, a flow's sheet) the buttons go under the name: squeezed
                    // into one row the method broke in two and the status lost its number (user screenshot, 2026-12-19).
                    ViewThatFits(in: .horizontal) {
                        HStack(alignment: .firstTextBaseline, spacing: 8) {
                            name(entry).layoutPriority(1)
                            Spacer(minLength: 8)
                            actions(entry).fixedSize()
                        }
                        VStack(alignment: .leading, spacing: 10) {
                            name(entry)
                            // Narrower still: the buttons keep their symbol and lose their name, which the help
                            // on hover and VoiceOver still say. Cut names ("S…", "E…") say nothing.
                            ViewThatFits(in: .horizontal) {
                                actions(entry).fixedSize()
                                actions(entry).labelStyle(.iconOnly)
                            }
                        }
                    }
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        // Still a text to select: a part of it is often what is wanted.
                        Text(entry.url).font(.caption.monospaced()).foregroundStyle(.secondary).textSelection(.enabled)
                            .fixedSize(horizontal: false, vertical: true)
                        CopyButton(text: entry.url, help: "monitor.copy_url") {}
                    }
                    HStack(spacing: 6) {
                        chip(entry.clock)
                        chip("\(entry.ms) ms")
                        if let size = entry.responseHeaders.value("Content-Length").flatMap(Int64.init) {
                            chip(size.formatted(.byteCount(style: .file)))
                        }
                        if let type = entry.responseHeaders.value("Content-Type") { chip(type.components(separatedBy: ";")[0]) }
                        if entry.source == "web" { chip("WEB") }
                        if entry.mocked == true { chip(L("monitor.mocked").uppercased()) }
                    }
                    .lineLimit(1)
                }
                .padding(14)
                .frame(maxWidth: .infinity, alignment: .leading)
                .glassEffect(.regular, in: .rect(cornerRadius: 16))

                if entry.failed { failure(entry) }

                let sides = model.decryptor.known[entry.id] ?? .init()
                BodyCard(title: "monitor.response", text: entry.responseBody, side: sides.response) { model.decrypting = entry }
                if !entry.requestBody.isEmpty {
                    BodyCard(title: "monitor.request_body", text: entry.requestBody, side: sides.request) { model.decrypting = entry }
                }
                if !entry.query.isEmpty { Card("monitor.url_parameters", copying: lines(entry.query)) { pairs(entry.query) } }
                let responseHeaders = entry.responseHeaders.sorted { $0.key < $1.key }
                let requestHeaders = entry.requestHeaders.sorted { $0.key < $1.key }
                if !responseHeaders.isEmpty {
                    Card("monitor.response_headers", count: responseHeaders.count, open: false, copying: lines(responseHeaders)) {
                        pairs(responseHeaders)
                    }
                }
                if !requestHeaders.isEmpty {
                    Card("monitor.request_headers", count: requestHeaders.count, open: false, copying: lines(requestHeaders)) {
                        pairs(requestHeaders)
                    }
                }
            }
            .padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .task(id: "\(entry.id) \(model.decryptor.changes)") {
            await model.decryptor.read(entry)
        }
    }

    private func lines(_ items: [(key: String, value: String)]) -> String {
        items.map { "\($0.key): \($0.value)" }.joined(separator: "\n")
    }

    /// Key → value table (parameters, headers).
    private func pairs(_ items: [(key: String, value: String)]) -> some View {
        Grid(alignment: .topLeading, horizontalSpacing: 14, verticalSpacing: 6) {
            ForEach(Array(items.enumerated()), id: \.offset) { _, item in
                GridRow {
                    Text(item.key).foregroundStyle(.secondary)
                    Text(item.value).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        }
        .font(.caption.monospaced())
    }

    @ViewBuilder static func code(_ text: String) -> some View {
        if text.utf16.count > BodyText.threshold {
            BodyText(text: text).frame(height: BodyText.height)
        } else {
            Text(AttributedString(highlighted(text))).font(.callout.monospaced()).textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func copy(_ text: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }

    /// Indented JSON if the body is JSON; otherwise as is.
    nonisolated static func pretty(_ body: String) -> String {
        guard let object = try? JSONSerialization.jsonObject(with: Data(body.utf8), options: .fragmentsAllowed),
            object is [Any] || object is [String: Any],
            let data = try? JSONSerialization.data(withJSONObject: object, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
        else { return body }
        // Foundation writes `"key" : value`; it is left as everywhere else, `"key": value`.
        return String(decoding: data, as: UTF8.self)
            .replacingOccurrences(of: #"(?m)^(\s*"[^"\\]*(?:\\.[^"\\]*)*") : "#, with: "$1: ", options: .regularExpression)
    }

    /// `nil` only if the pattern were invalid; then JSON is simply shown uncolored (`testHighlightKeepsTheTextIntact`
    /// fails if that ever happens).
    /// A body can be one string of hundreds of thousands of characters. Written `[^"\\]*`, the engine takes a stretch in one
    /// step; with `(a|b)*` or `*+` it keeps a state per character, runs out of room and finds nothing, without an error.
    nonisolated private static let token = try? NSRegularExpression(
        pattern: #"("[^"\\]*(?:\\.[^"\\]*)*")(\s*:)?|\b(true|false|null)\b|-?\b\d+(?:\.\d+)?(?:[eE][+-]?\d+)?\b"#)

    /// Colors for JSON: keys, strings, numbers and literals. On text that is not JSON it paints almost nothing.
    // ponytail: painted at once, 13 ms for 320,000 characters; above two million it is left uncolored.
    nonisolated static func highlighted(_ text: String) -> NSAttributedString {
        let result = NSMutableAttributedString(string: text, attributes: [.foregroundColor: NSColor.labelColor])
        guard let token, text.utf16.count < 2_000_000, text.first == "{" || text.first == "[" else { return result }
        for match in token.matches(in: text, range: NSRange(location: 0, length: text.utf16.count)) {
            let isString = match.range(at: 1).location != NSNotFound
            let color: NSColor =
                isString
                ? (match.range(at: 2).location != NSNotFound ? .systemTeal : .systemGreen)
                : match.range(at: 3).location != NSNotFound ? .systemPurple : .systemOrange
            result.addAttribute(.foregroundColor, value: color, range: isString ? match.range(at: 1) : match.range)
        }
        return result
    }
}
