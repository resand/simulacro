import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// What the app prints (print, NSLog, Logger) and the console of its web views.
struct ConsoleView: View {
    @Bindable var model: PanelModel
    @State private var filter = ""
    @State private var origin = "appweb"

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
                    // A line asked for from Activity: make sure it is among the ones shown, bring it into view and
                    // mark it. Again a moment later: the first try can find the table still without its rows.
                    .onChange(of: model.consoleFocus, initial: true) { _, focus in
                        guard let focus else {
                            if let last = shown.last?.id { proxy.scrollTo(last, anchor: .bottom) }
                            return
                        }
                        filter = ""
                        if model.console.first(where: { $0.id == focus })?.matches(origin) == false { origin = "all" }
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
        .searchable(text: $filter, prompt: "monitor.filter_messages")
        .safeAreaBar(edge: .top, spacing: 0) {  // the system blurs what scrolls under it
            HStack {
                if !onDevice {
                    Picker("monitor.origin", selection: $origin) {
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
                Button("monitor.export", systemImage: "square.and.arrow.up") { export() }
                    .disabled(model.session == nil)
                    .help("monitor.saves_the_whole_sessions_log")
                Button("monitor.copy_all", systemImage: "doc.on.doc") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(
                        shown.map { "\($0.clock) [\($0.console.level)] \($0.console.message)" }.joined(separator: "\n"), forType: .string)
                }
            }
            .glassBar()
        }
        .scrollEdgeEffectStyle(.hard, for: .top)
    }

    private func count(_ origin: String) -> Int { model.console.count { $0.matches(origin) } }

    /// Saves the session log to a file with the filter being shown.
    private func export() {
        guard let session = model.session else { return }
        let text: String
        do { text = try String(contentsOf: session.url, encoding: .utf8) } catch {
            NSAlert(error: error).runModal()  // e.g. the session file was deleted from Finder meanwhile
            return
        }
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.log]
        panel.nameFieldStringValue = "\(session.name)-\(Simctl.stamp(session.start))-\(origin).log"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        // The file is plain English whatever the Mac's language, like the command output.
        let header =
            "\(session.name) (\(session.app)) · \(Simctl.stamp(session.start)) · \(ConsoleEntry.originName(origin))"
            + (filter.isEmpty ? "" : " · \"\(filter)\"")
        do {
            try (header + "\n\n" + ConsoleEntry.export(session: text, origin: origin, filter: filter) + "\n").write(
                to: url, atomically: true, encoding: .utf8)
        } catch { NSAlert(error: error).runModal() }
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
