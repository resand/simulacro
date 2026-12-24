import SwiftUI

/// The details column: what the chosen screen is made of. Its steps and the code each tap leads to, the requests
/// and the log on the way to it, and what VoiceOver finds on it.
struct FlowDetails: View {
    let model: PanelModel
    /// The chosen screen, as the step that stands for it in `layout`; nil while none is chosen.
    let node: Int?
    let layout: FlowBoardLayout
    /// The request on show in a sheet, and the one that was looked for and is in no session.
    @State private var opened: NetEntry?
    @State private var missing: Double?

    /// A step done on this screen, by its place in the flow, and what is known of it.
    private typealias Arrival = (index: Int, detail: FlowMap.Detail?)

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                if let node {
                    let stops = (layout.members[node] ?? []).map { (index: $0, detail: model.boardDetail(of: layout.stops[$0])) }
                    let found = model.flowDetails[layout.shot(node).image]
                    if let line = model.boardNameLine(node, in: layout) {
                        // Written into the flow's text as "# screen: …", so it is saved, exported and read by an agent.
                        TextField(
                            "flows.screen_name",
                            text: Binding(
                                get: { Flow.screens(model.flowText)[line] ?? "" },
                                set: { model.flowText = Flow.setScreen(model.flowText, line: line, name: $0) }),
                            prompt: Text(verbatim: model.automaticBoardName(node, in: layout))
                        )
                        .textFieldStyle(.plain).font(.headline).help("flows.screen_name_help")
                    } else {
                        Text(verbatim: model.boardName(node, in: layout)).font(.headline)
                    }
                    if found?.elements.isEmpty != false {
                        Label("flows.no_detail", systemImage: "info.circle").font(.callout).foregroundStyle(.secondary)
                    }
                    steps(stops)
                    requests(stops.flatMap { $0.detail?.calls ?? [] })
                    log(stops.flatMap { $0.detail?.logs ?? [] })
                    if let found { accessibility(found) }
                } else {
                    Label("flows.select_screen", systemImage: "hand.tap").font(.callout).foregroundStyle(.secondary)
                }
                Button("flows.copy_report", systemImage: "doc.on.doc") {
                    let notes = Flow.notes(model.flowText)
                    let text = FlowMap.report(
                        name: model.flowName,
                        stops: layout.stops.indices.map { index in
                            let stop = layout.stops[index]
                            // The name of the screen the board shows this step on, so the report and the board agree.
                            let node = layout.members.first { $0.value.contains(index) }?.key
                            return FlowMap.Stop(
                                title: stop.card.line == nil ? "end of the flow" : layout.shot(index).text,
                                screen: node.flatMap { model.ownBoardName($0, in: layout) },
                                note: notes[stop.card.line ?? Flow.endLine], detail: model.boardDetail(of: stop))
                        })
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(text, forType: .string)
                }
                .buttonStyle(.glass).help("flows.copy_report_help")
            }
            .frame(maxWidth: .infinity, alignment: .leading).padding(14)
        }
        .sheet(item: $opened) { entry in
            // The request as the Network tab shows it, over the flow: closing it leaves the board as it was.
            NetworkView(model: model, single: entry)
                .safeAreaInset(edge: .bottom) {
                    HStack {
                        Spacer()
                        Button("flows.close_request") { opened = nil }.keyboardShortcut(.cancelAction)
                    }
                    .padding(12)
                }
                .frame(minWidth: 760, idealWidth: 900, minHeight: 520, idealHeight: 640)
        }
    }

    /// What is done on this screen: each step, what its tap landed on and the code that runs.
    @ViewBuilder private func steps(_ stops: [Arrival]) -> some View {
        let stepsText = stops.map { stop -> String in
            let touched = stop.detail?.touched
            let label = touched.map { ["label: " + ($0.label.isEmpty ? "(none)" : $0.label)] } ?? []
            let code = touched.map { [$0.identifier, $0.control].filter { !$0.isEmpty } + $0.code } ?? []
            return (["\(stop.index + 1). \(model.boardTitle(stop.index, in: layout))"] + (label + code).map { "   " + $0 })
                .joined(separator: "\n")
        }
        section("flows.steps_here", key: "steps", copy: stepsText.joined(separator: "\n")) {
            ForEach(stops, id: \.index) { stop in
                Text(verbatim: "\(stop.index + 1). \(model.boardTitle(stop.index, in: layout))").font(.callout.weight(.medium))
                if let touched = stop.detail?.touched {
                    Label {
                        Text(verbatim: touched.label.isEmpty ? L("flows.no_label") : "“\(touched.label)”")
                    } icon: {
                        Image(systemName: touched.label.isEmpty ? "exclamationmark.triangle" : "checkmark.circle")
                    }
                    .font(.callout).foregroundStyle(touched.label.isEmpty ? AnyShapeStyle(.orange) : AnyShapeStyle(.primary))
                    ForEach([touched.identifier, touched.control].filter { !$0.isEmpty } + touched.code, id: \.self) { line in
                        Text(verbatim: line).font(.caption.monospaced()).foregroundStyle(.secondary).textSelection(.enabled)
                    }
                }
            }
        }
    }

    /// What was called on the way to this screen. Never a query, a header or a body: those are in the session.
    @ViewBuilder private func requests(_ calls: [FlowMap.Call]) -> some View {
        // Like the flow's report: what was called and how it went, never a query, a header or a body.
        let callsText = calls.map {
            "\($0.status == 0 ? "ERR" : String($0.status))\t\($0.method)\t\($0.host)\($0.path)\t\($0.ms) ms"
        }
        section(String(format: L("flows.calls"), calls.count), key: "calls", copy: callsText.joined(separator: "\n")) {
            ForEach(Array(calls.enumerated()), id: \.offset) { index, call in
                // Opens it in a sheet with its headers and bodies, read from its session (they are not kept here).
                Button {
                    // The session it happened in, if it is not the one on show; a call saved without its
                    // time (an older map) is found by what it called.
                    missing = nil
                    Task.detached {
                        let found = FlowMap.entry(of: call)
                        await MainActor.run {
                            opened = found
                            if found == nil { missing = Double(index) }
                        }
                    }
                } label: {
                    // The same row as the Network tab: status, method and path, then host and time.
                    let color: Color = call.failed ? .red : call.status >= 300 ? .orange : .green
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Text(verbatim: call.status == 0 ? "ERR" : "\(call.status)")
                            .font(.caption.monospaced().weight(.semibold)).padding(.horizontal, 6).padding(.vertical, 2)
                            .foregroundStyle(color).background(color.opacity(0.18), in: Capsule())
                        VStack(alignment: .leading, spacing: 2) {
                            HStack(spacing: 6) {
                                Text(verbatim: call.method).font(.caption.monospaced().weight(.bold)).foregroundStyle(
                                    .secondary)
                                Text(verbatim: call.path).font(.callout).lineLimit(1).truncationMode(.middle)
                            }
                            Text(
                                verbatim: "\(call.host) · \(call.ms) ms"
                                    + (call.mocked == true ? " · \(L("monitor.mocked"))" : "")
                            )
                            .font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                        }
                        Spacer(minLength: 0)
                        Image(systemName: "chevron.right").font(.caption).foregroundStyle(.tertiary)
                    }
                    .padding(.vertical, 3).contentShape(Rectangle())
                }
                .buttonStyle(.plain).help("flows.call_help")
                if missing == Double(index) {
                    Label("flows.call_missing", systemImage: "questionmark.circle").font(.caption).foregroundStyle(.secondary)
                }
            }
        }
    }

    /// What the app wrote on the way to this screen.
    @ViewBuilder private func log(_ logs: [String]) -> some View {
        if !logs.isEmpty {
            section(String(format: L("flows.logs"), logs.count), key: "logs", open: false, copy: logs.joined(separator: "\n")) {
                ForEach(Array(logs.enumerated()), id: \.offset) { _, line in
                    // Stored as "[level] message": the level goes in a chip, as in the Logs tab.
                    let parts = line.split(separator: "] ", maxSplits: 1, omittingEmptySubsequences: false)
                    let level = parts.count == 2 ? String(parts[0].dropFirst()) : ""
                    let color: Color = level == "error" || level == "stderr" ? .red : level == "warn" ? .orange : .secondary
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        Text(verbatim: level.uppercased()).font(.caption2.monospaced().weight(.bold))
                            .padding(.horizontal, 5).padding(.vertical, 1)
                            .foregroundStyle(color).background(color.opacity(0.15), in: Capsule())
                        Text(verbatim: parts.count == 2 ? String(parts[1]) : line).font(.caption.monospaced())
                            .lineLimit(8).textSelection(.enabled)
                    }
                    Divider().opacity(0.4)
                }
            }
        }
    }

    /// What VoiceOver finds on this screen, and what to review.
    @ViewBuilder private func accessibility(_ found: FlowMap.Detail) -> some View {
        let issues = Audit.issues(found.elements)
        let read = found.elements.filter { $0.accessible != false }
        let readText = read.map {
            [$0.label.isEmpty ? "(no label)" : $0.label, $0.identifier, $0.traits ?? ""].joined(separator: "\t")
        }
        section(
            String(format: L("flows.a11y"), read.count, issues.count), key: "a11y", open: false,
            copy: ((issues.isEmpty ? [] : [Audit.text(issues)]) + readText).joined(separator: "\n")
        ) {
            ForEach(issues) { issue in
                Label {
                    Text(verbatim: "\(issue.element): \(L("monitor.audit.\(issue.kind)"))").font(.caption)
                } icon: {
                    Image(systemName: "exclamationmark.triangle")
                }
                .foregroundStyle(.orange)
            }
            ForEach(read) { element in
                VStack(alignment: .leading, spacing: 1) {
                    Text(verbatim: element.label.isEmpty ? L("flows.no_label") : element.label).font(.caption)
                        .foregroundStyle(element.label.isEmpty ? AnyShapeStyle(.orange) : AnyShapeStyle(.primary))
                    Text(
                        verbatim: [element.identifier, element.traits ?? ""].filter { !$0.isEmpty }.joined(separator: " · ")
                    )
                    .font(.caption2.monospaced()).foregroundStyle(.secondary)
                }
                .textSelection(.enabled)
            }
        }
    }

    /// `copy`: the section as plain text, in English like everything copied; empty leaves the button out.
    private func section(
        _ title: String, key: String, open: Bool = true, copy: String = "", @ViewBuilder content: () -> some View
    ) -> some View {
        FlowFold(title: title.hasPrefix("flows.") ? L(title) : title, key: key, open: open, copy: copy, content: content)
    }
}
