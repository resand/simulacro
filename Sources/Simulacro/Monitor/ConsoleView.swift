import AppKit
import SwiftUI

/// What the app prints (print, NSLog, Logger) and the console of its web views.
struct ConsoleView: View {
    @Bindable var model: PanelModel
    private var filter: String { model.filters.logs.text }
    private var origin: String { model.filters.logs.origin }

    /// The lines of a physical device say neither who wrote them nor their level: there is nothing to choose between.
    private var onDevice: Bool { model.session.map { !$0.device.isEmpty } ?? !model.target.isEmpty }

    private var shown: [ConsoleEntry] {
        model.console.filter {
            (onDevice || $0.matches(origin)) && (filter.isEmpty || $0.console.message.localizedCaseInsensitiveContains(filter))
        }
    }

    var body: some View {
        Group {
            if model.console.isEmpty {
                ConnectHint(
                    model: model, icon: "text.alignleft", title: "monitor.no_messages_yet",
                    waiting: L("monitor.what_the_connected_app_prints"))
            } else if shown.isEmpty {
                ContentUnavailableView {
                    Label("monitor.no_messages_match", systemImage: "line.3.horizontal.decrease")
                } description: {
                    Text("monitor.empty.match_help")
                }
            } else {
                ScrollViewReader { proxy in
                    List(shown) { entry in
                        row(entry).id(entry.id)
                            .listRowBackground(entry.id == model.consoleFocus ? Color.accentColor.opacity(0.22) : nil)
                    }
                    .listStyle(.plain)
                    // Like a console: the newest at the bottom and in view, unless a line was asked for.
                    .onChange(of: shown.last?.id) { _, last in
                        if let last, model.consoleFocus == nil { proxy.scrollTo(last, anchor: .bottom) }
                    }
                    // A line asked for from Activity: bring it into view and mark it. Again a moment later: the
                    // first try can find the table still without its rows.
                    .onChange(of: model.consoleFocus, initial: true) { _, focus in
                        guard let focus else {
                            if let last = shown.last?.id { proxy.scrollTo(last, anchor: .bottom) }
                            return
                        }
                        for delay in [0.05, 0.4, 1.0] {
                            DispatchQueue.main.asyncAfter(deadline: .now() + delay) {
                                if model.consoleFocus == focus { proxy.scrollTo(focus, anchor: .center) }
                            }
                        }
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .searchable(text: $model.filters.logs.text, prompt: "monitor.filter_messages")
        .safeAreaBar(edge: .top, spacing: 0) {  // the system blurs what scrolls under it
            // Of a device there is nothing to choose, and an empty capsule would float over the list.
            if !onDevice || model.consoleFocus != nil {
                HStack {
                    if !onDevice {
                        Picker("monitor.origin", selection: $model.filters.logs.origin) {
                            ForEach(ConsoleEntry.origins, id: \.id) { item in
                                Text(verbatim: "\(L(item.key)) \(count(item.id).formatted())").tag(item.id)
                            }
                        }
                        .pickerStyle(.segmented).labelsHidden().fixedSize()
                        .help("monitor.app_what_your_code_prints")
                    }
                    Spacer()
                    if model.consoleFocus != nil {
                        // The way back to a console that follows what arrives.
                        Button("monitor.back_to_latest", systemImage: "arrow.down.to.line") { model.consoleFocus = nil }
                            .help("monitor.back_to_latest_help")
                    }
                }
                .glassBar()
            }
        }
        .scrollEdgeEffectStyle(.hard, for: .top)
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                ExportMenu(
                    exporter: model.exporter, enabled: !model.console.isEmpty, help: "monitor.logs_copy_help",
                    fileHelp: "monitor.saves_the_whole_sessions_log", text: { text }, file: { file })
            }
        }
    }

    private func count(_ origin: String) -> Int { model.console.count { $0.matches(origin) } }

    /// The lines on show. The file has the whole session instead, with the same filter: only the latest are kept here.
    private var text: Exported {
        let lines = shown
        return Exported(model.exportName("logs")) {
            lines.map { "\($0.clock) [\($0.console.level)] \($0.console.message)" }.joined(separator: "\n")
        }
    }
    private var file: Exported {
        guard let session = model.session else { return text }
        let (origin, filter) = (origin, filter)
        return Exported(name: model.exportName("logs-\(origin)")) {
            // The file is plain English whatever the Mac's language, like the command output.
            let header =
                "\(session.name) (\(session.app)) · \(Simctl.stamp(session.start)) · \(ConsoleEntry.originName(origin))"
                + (filter.isEmpty ? "" : " · \"\(filter)\"")
            let lines = try String(contentsOf: session.url, encoding: .utf8)
            return Data((header + "\n\n" + ConsoleEntry.export(session: lines, origin: origin, filter: filter) + "\n").utf8)
        }
    }

    private func row(_ entry: ConsoleEntry) -> some View {
        let level = entry.console.level
        let color: Color = level == "error" ? .red : level == "warn" ? .orange : .secondary
        let source = entry.console.page.isEmpty ? entry.console.origin ?? "" : entry.console.page
        return HStack(alignment: .firstTextBaseline, spacing: 8) {
            if entry.id == model.consoleFocus {  // said with a symbol too, not the tint alone
                Image(systemName: "arrow.right.circle.fill").foregroundStyle(.tint).help("monitor.focused_line")
                    .accessibilityLabel("monitor.focused_line")
            }
            Text(entry.clock).foregroundStyle(.secondary)
            // Where it comes from: your code, a web view or Apple's frameworks.
            Text(L(ConsoleEntry.originKey(entry.kind)).uppercased()).font(.caption2.weight(.semibold))
                .foregroundStyle(entry.kind == "web" ? Color.blue : entry.kind == "app" ? Color.primary : Color.secondary)
                .frame(width: 54, alignment: .leading)
            // "app" is plain stdout: the origin next to it already says so, and repeating it is noise.
            // The column stays so the messages line up, but with nothing in it: an empty capsule read as a control
            // that had lost its label (user screenshot, 2026-12-19).
            Group {
                if level != "app" {
                    Text(level.uppercased()).font(.caption2.monospaced().weight(.bold))
                        .padding(.horizontal, 5).padding(.vertical, 1)
                        .foregroundStyle(color).background(color.opacity(0.15), in: Capsule())
                        .help("monitor.level_help")
                }
            }
            .frame(width: 58, alignment: .leading)
            VStack(alignment: .leading, spacing: 2) {
                Text(entry.console.message).textSelection(.enabled)
                    .foregroundStyle(level == "error" ? Color.red : Color.primary)
                if !source.isEmpty { Text(source).foregroundStyle(.tertiary).lineLimit(1).truncationMode(.middle) }
            }
        }
        .font(.caption.monospaced())
    }
}
