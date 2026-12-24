import SwiftUI

/// Writes a flow from a stretch of the activity: from one thing done in the app to another. What it will write is
/// worked out as the two ends are chosen, and said before anything is saved.
struct ActivityFlowView: View {
    @Bindable var model: PanelModel
    /// The two ends, as ids of touches. Either can be gone by the time it is used (the session is read again and its
    /// ids are new): then the whole run is the stretch.
    @Binding var from: UUID?
    @Binding var to: UUID?
    @Binding var shown: Bool
    @State private var name = ""
    @State private var problem = ""
    @State private var preview = false

    var body: some View {
        let touches = model.activity.filter { $0.kind == "touch" }
        let start = touches.first { $0.id == from } ?? touches.first
        let rest = Array(touches.drop { $0.id != start?.id })
        let end = rest.first { $0.id == to } ?? rest.last
        let draft = draft(start, end)
        let blocked = model.activityFlowProblem
        VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                Text("activity.flow.title").font(.headline)
                Text("activity.flow.help").font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            Form {
                TextField("activity.flow.name", text: $name)
                Picker(
                    "activity.flow.from",
                    selection: Binding {
                        start?.id
                    } set: {
                        pick(from: $0, among: touches)
                    }
                ) {
                    ForEach(touches) { Text(verbatim: label($0)).tag(Optional($0.id)) }
                }
                Picker(
                    "activity.flow.to",
                    selection: Binding {
                        end?.id
                    } set: {
                        to = $0
                    }
                ) {
                    ForEach(rest) { Text(verbatim: label($0)).tag(Optional($0.id)) }
                }
            }
            .formStyle(.columns)
            VStack(alignment: .leading, spacing: 5) {
                ForEach(facts(draft), id: \.text) { fact in
                    Label(fact.text, systemImage: fact.symbol).font(.callout).foregroundStyle(fact.warns ? Color.orange : Color.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            DisclosureGroup(isExpanded: $preview) {
                ScrollView {
                    Text(verbatim: draft.text).font(.caption.monospaced()).textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading).padding(8)
                }
                .frame(height: 170).background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 8))
            } label: {
                Text("activity.flow.preview").frame(maxWidth: .infinity, alignment: .leading).contentShape(.rect)
                    .onTapGesture { withAnimation { preview.toggle() } }  // the whole row, not just the arrow
            }
            if let said = blocked ?? (problem.isEmpty ? nil : problem) {
                Label(said, systemImage: "exclamationmark.triangle.fill").font(.callout).foregroundStyle(.red)
                    .fixedSize(horizontal: false, vertical: true)
            }
            HStack {
                Spacer()
                Button("common.cancel") { shown = false }.keyboardShortcut(.cancelAction)
                Button("activity.flow.create") {
                    // "" is the person keeping the unsaved flow that is open: nothing to say, nothing done.
                    if let wrong = model.createFlow(draft, named: name) { problem = wrong } else { shown = false }
                }
                .buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction)
                .disabled(draft.text.isEmpty || blocked != nil || name.trimmingCharacters(in: .whitespaces).isEmpty)
            }
        }
        .padding(16).frame(width: 440)
        .onAppear {
            model.loadFlows()
            name = Flow.freeName(L("flows.start.name"), taken: model.allFlows)
        }
        .onChange(of: name) { problem = "" }
    }

    private func draft(_ start: Activity.Item?, _ end: Activity.Item?) -> Flow.Draft {
        guard let start, let end else { return Flow.Draft() }
        // The file's order is not quite the order of things: a screen is written a moment after it appeared.
        let events = model.events.sorted { $0.time < $1.time }
        let names = Dictionary(model.activity.filter { $0.kind == "screen" }.map { ($0.id, $0.text) }) { first, _ in first }
        return Flow.draft(events, from: start.id, to: end.id, names: names, app: model.session?.app ?? "")
    }

    /// Moving the start past the end takes the end with it.
    private func pick(from id: UUID?, among touches: [Activity.Item]) {
        from = id
        if let start = touches.firstIndex(where: { $0.id == id }), let end = touches.firstIndex(where: { $0.id == to }), end < start {
            to = nil
        }
    }

    private func label(_ item: Activity.Item) -> String {
        let said = ActivityView.title(item)
        return ActivityView.time(item.time) + "  " + (said.count > 60 ? String(said.prefix(59)) + "…" : said)
    }

    /// What the flow will and will not do, each with its symbol; what needs the person's attention says so in words.
    private func facts(_ draft: Flow.Draft) -> [(text: String, symbol: String, warns: Bool)] {
        guard !draft.text.isEmpty else { return [(L("activity.flow.none"), "hand.tap", false)] }
        var facts: [(String, String, Bool)] = [(String(format: L("activity.flow.steps"), draft.steps.count), "list.number", false)]
        if draft.relaunches {
            facts.append((L("activity.flow.relaunches"), "arrow.clockwise", false))
        } else {
            let start = draft.start.isEmpty ? L("activity.flow.starts_here") : String(format: L("activity.flow.starts_at"), draft.start)
            facts.append((start, "mappin.and.ellipse", false))
        }
        if draft.typed > 0 { facts.append((String(format: L("activity.flow.typed"), draft.typed), "keyboard", true)) }
        if draft.sent > 0 { facts.append((String(format: L("activity.flow.sent"), draft.sent), "paperplane", true)) }
        if draft.byPosition > 0 {
            facts.append((String(format: L("activity.flow.by_position"), draft.byPosition), "scope", true))
        }
        facts.append(
            draft.check.isEmpty
                ? (L("activity.flow.no_check"), "questionmark.circle", true)
                : (String(format: L("activity.flow.checks"), draft.check), "checkmark.circle", false))
        return facts
    }
}
