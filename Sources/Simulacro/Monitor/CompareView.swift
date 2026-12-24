import SwiftUI

/// Two runs side by side, as a sheet over the monitor: what changed from the older one to the newer one, most
/// worrying first. Every kind of change has its symbol and its words; colour only repeats them.
struct CompareView: View {
    @Bindable var model: PanelModel
    @State private var copied = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Label("compare.title", systemImage: "arrow.left.arrow.right").font(.headline)
                Spacer()
                if let found = model.comparison {
                    Button("activity.copy_for_agent", systemImage: copied ? "checkmark" : "doc.on.doc") {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(
                            Compare.text(found.result, before: found.before, after: found.after), forType: .string)
                        copied = true
                        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { copied = false }
                    }
                    .help("compare.copy_help")
                }
                Button("flows.close_request") { model.comparing = false }.keyboardShortcut(.cancelAction)
            }
            .padding(14)
            Divider()
            if let found = model.comparison {
                ScrollView { content(found).padding(16).frame(maxWidth: .infinity, alignment: .leading) }
            } else {
                ProgressView("compare.reading").controlSize(.large).frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .frame(width: 620, height: 560)
    }

    @ViewBuilder
    private func content(_ found: PanelModel.Comparison) -> some View {
        let result = found.result
        VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .leading, spacing: 4) {
                run("compare.older", found.before)
                run("compare.newer", found.after)
            }
            ForEach(result.notes, id: \.self) { note in
                Label {
                    Text(verbatim: L("compare.note.\(note)"))
                } icon: {
                    Image(systemName: "info.circle")
                }
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            if !result.notes.contains("same_run") {
                ForEach(Compare.kinds, id: \.self) { kind in
                    let rows = result.changes.filter { $0.kind == kind }
                    if !rows.isEmpty {
                        VStack(alignment: .leading, spacing: 10) {
                            Label {
                                Text(verbatim: "\(L("compare.kind.\(kind)")) (\(rows.count))").font(.subheadline.weight(.semibold))
                            } icon: {
                                Image(systemName: Compare.symbols[kind] ?? "circle").foregroundStyle(Self.tint(kind))
                            }
                            VStack(alignment: .leading, spacing: 10) {
                                ForEach(rows) { row in
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(verbatim: row.endpoint).font(.callout.monospaced()).textSelection(.enabled).lineLimit(2)
                                            .truncationMode(.middle)
                                        Text(verbatim: "\(L("compare.older")): \(Self.side(row.before))").font(.caption).foregroundStyle(
                                            .secondary)
                                        Text(verbatim: "\(L("compare.newer")): \(Self.side(row.after))").font(.caption)
                                            .foregroundStyle(Self.tint(kind))
                                    }
                                }
                            }
                        }
                        .padding(12).frame(maxWidth: .infinity, alignment: .leading)
                        .background(.background.secondary, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                    }
                }
                if !result.screensGone.isEmpty { screens("compare.screens_gone", result.screensGone) }
                if !result.screensNew.isEmpty { screens("compare.screens_new", result.screensNew) }
                let nothing = result.changes.isEmpty && result.screensGone.isEmpty && result.screensNew.isEmpty
                Label(
                    String(format: L(nothing ? "compare.no_difference" : "compare.same"), result.same),
                    systemImage: nothing ? "equal.circle" : "checkmark.circle"
                )
                .font(.callout).foregroundStyle(.secondary)
            }
        }
    }

    private func run(_ name: LocalizedStringKey, _ run: Compare.Run) -> some View {
        HStack(spacing: 6) {
            Text(name).foregroundStyle(.secondary).frame(width: 70, alignment: .leading)
            Text(verbatim: run.title).fontWeight(.medium)
            Text(String(format: L("compare.requests"), run.requests.count)).foregroundStyle(.secondary)
        }
        .font(.callout)
    }

    private func screens(_ title: LocalizedStringKey, _ names: [String]) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Label(title, systemImage: "rectangle.portrait").font(.callout.weight(.medium))
            Text(verbatim: names.joined(separator: ", ")).font(.callout).foregroundStyle(.secondary).textSelection(.enabled)
        }
    }

    /// One run's side of an endpoint, in the interface's language (what is copied stays in English).
    static func side(_ side: Compare.Side?) -> String {
        guard let side else { return L("compare.not_called") }
        let statuses = side.statuses.map { $0 == 0 ? L("compare.no_answer") : "\($0)" }.joined(separator: ", ")
        return String(format: L("compare.side"), statuses, side.ms, side.calls) + (side.mocked > 0 ? " · " + L("activity.note.mocked") : "")
    }

    static func tint(_ kind: String) -> Color {
        switch kind {
        case "failing": .red
        case "fixed", "faster": .green
        case "slower", "status": .orange
        default: .primary
        }
    }
}
