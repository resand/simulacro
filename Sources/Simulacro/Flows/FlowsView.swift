import SwiftUI
import UniformTypeIdentifiers

/// Flows: the taps and typing that lead to a screen, kept as a text file and run again with one press.
/// The list of saved ones on the left; on the right the flow itself, which is plain text and is edited as such.
struct FlowsView: View {
    @Bindable var model: PanelModel
    /// Values for the `${NAME}` placeholders of this run. Never saved: that is the point of a placeholder.
    @State private var values: [String: String] = [:]
    /// "screens" (the flow as a board of screenshots) or "text" (the file itself).
    @AppStorage("flows.view") private var mode = "screens"
    @AppStorage("monitor.sidebar") private var sidebar = true
    /// Chose to type the steps: the empty editor shows instead of the choices.
    @State private var writing = false

    var body: some View {
        // Same skeleton as the Requests tab: the system's glass sidebar, and the list actions in a glass capsule under it.
        NavigationSplitView(columnVisibility: Binding(get: { sidebar ? .all : .detailOnly }, set: { sidebar = $0 != .detailOnly })) {
            List(
                selection: Binding(
                    get: { model.flowName as String? },
                    set: {
                        model.openFlow($0 ?? "")
                        if $0 == nil { writing = false }
                    })
            ) {
                ForEach(model.flows, id: \.self) { name in
                    Label(name, systemImage: "point.topleft.down.to.point.bottomright.curvepath").tag(name)
                        .contextMenu { Button("flows.delete", systemImage: "trash", role: .destructive) { model.deleteFlow(name) } }
                }
            }
            // The Delete key, while the list has the focus (not while typing in the editor).
            .onDeleteCommand { if !model.recordingFlow, model.flows.contains(model.flowName) { model.deleteFlow() } }
            .measuresSidebar(model)
            .scrollEdgeEffectStyle(.hard, for: .bottom)
            .safeAreaBar(edge: .bottom, spacing: 0) {
                // Always in sight under the list: new and delete were hidden in a menu and nobody found them.
                if model.allFlows.count > model.flows.count {
                    Text(String(format: L("flows.other_apps"), model.allFlows.count - model.flows.count))
                        .font(.caption).foregroundStyle(.secondary).padding(.bottom, 4)
                }
                HStack {
                    Button("flows.new", systemImage: "plus") {
                        model.openFlow("")
                        writing = false
                    }
                    Spacer()
                    Button("flows.import", systemImage: "tray.and.arrow.down") { model.importFlow() }
                        .labelStyle(.iconOnly).help("flows.import_help")
                    Button("flows.delete", systemImage: "trash", role: .destructive) { model.deleteFlow() }
                        .labelStyle(.iconOnly).help("flows.delete_help").disabled(!model.flows.contains(model.flowName))
                }
                .disabled(model.recordingFlow).glassBar()
            }
            .overlay {
                if model.flows.isEmpty { Text("flows.none").font(.callout).foregroundStyle(.secondary).padding() }
            }
            .navigationSplitViewColumnWidth(min: 180, ideal: 220, max: 320)
        } detail: {
            editor.frame(minWidth: 380, maxWidth: .infinity, maxHeight: .infinity)
        }
        .onAppear { model.loadFlows() }
        .disabled(model.flowFinishing)  // a moment, while what was recorded is kept
    }

    private var editor: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                TextField("flows.name", text: $model.flowName).textFieldStyle(.roundedBorder).frame(maxWidth: 220)
                    .disabled(model.recordingFlow)
                Picker("flows.view", selection: $mode) {
                    Label("flows.view.screens", systemImage: "rectangle.on.rectangle").tag("screens")
                    Label("flows.view.text", systemImage: "text.alignleft").tag("text")
                }
                .pickerStyle(.segmented).labelsHidden().fixedSize().help("flows.view_help")
                Spacer()
                Button {
                    record()
                } label: {
                    Label(
                        LocalizedStringKey(model.recordingFlow ? "flows.stop" : "flows.record"),
                        systemImage: model.recordingFlow ? "stop.circle.fill" : "record.circle")
                }
                .tint(model.recordingFlow ? .red : nil)
                .help(Text(verbatim: L(recordable ? "flows.record_help" : "monitor.empty.\(ConnectHint.state(model))_help")))
                // Nothing would be noted: the steps come from the connected app.
                .disabled(!recordable)
                // Run, and under the arrow the slower ways: one step at a time, or up to a step and hold there.
                Menu {
                    Button("flows.run_stepwise", systemImage: "forward.frame") { model.runFlow(values: values, control: "pause") }
                    Section("flows.run_until") {
                        ForEach(Array(Flow.steps(model.flowText).enumerated()), id: \.offset) { index, step in
                            Button {
                                model.runFlow(values: values, control: "until \(index + 1)")
                            } label: {
                                Text(verbatim: "\(index + 1). \(Flow.brief(step.text))")
                            }
                        }
                    }
                } label: {
                    Label("flows.run", systemImage: "play.fill")
                } primaryAction: {
                    model.runFlow(values: values)
                }
                .fixedSize()
                .disabled(model.recordingFlow || model.flowRunning || model.flowText.isEmpty)
                .help("flows.run_help")
                Button("flows.save", systemImage: "square.and.arrow.down") { model.saveFlow() }
                    .keyboardShortcut("s")
                    .disabled(model.recordingFlow || model.flowText.isEmpty)
                Button("flows.export", systemImage: "square.and.arrow.up") { model.exportFlow() }
                    .labelStyle(.iconOnly).help("flows.export_help").disabled(model.recordingFlow || model.flowText.isEmpty)
                Button("flows.show_in_finder", systemImage: "folder") {
                    NSWorkspace.shared.activateFileViewerSelecting([Flow.file(model.flowName)])
                }
                .labelStyle(.iconOnly).help("flows.show_in_finder").disabled(!model.flows.contains(model.flowName))
            }
            .buttonStyle(.glass)
            if model.recordingFlow {
                Label("flows.recording_note", systemImage: "hand.tap").font(.callout).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            } else if model.flowText.isEmpty, writing {
                Text("flows.hint").font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            let steps = Flow.steps(model.flowText)
            let cards = FlowMap.cards(steps, model.flowMap?.shots ?? [])
            // While recording the text is what grows, so the text is what shows.
            if model.flowText.isEmpty, !writing, !model.recordingFlow {
                start
            } else if mode == "screens", !cards.isEmpty, !model.recordingFlow {
                FlowBoard(model: model, cards: cards)
                let missing = steps.count - cards.count { $0.line != nil }
                if missing > 0 {
                    Label(String(format: L("flows.missing_shots"), missing), systemImage: "info.circle")
                        .font(.callout).foregroundStyle(.secondary)
                }
            } else {
                if mode == "screens", !model.recordingFlow, !steps.isEmpty {
                    Label("flows.no_shots", systemImage: "info.circle").font(.callout).foregroundStyle(.secondary)
                }
                TextEditor(text: $model.flowText)
                    .font(.body.monospaced())
                    .scrollContentBackground(.hidden)
                    .padding(6)
                    .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 10))
                    .disabled(model.recordingFlow)
                    .accessibilityLabel("flows.steps")
            }
            let names = Flow.placeholders(model.flowText)
            if !names.isEmpty {
                Grid(alignment: .leading, verticalSpacing: 6) {
                    ForEach(names, id: \.self) { name in
                        GridRow {
                            Text(verbatim: name).font(.callout.monospaced())
                            let value = Binding(get: { values[name] ?? "" }, set: { values[name] = $0 })
                            // Hidden as typed when the name says it is a secret; it is never written to the flow either way.
                            if name.localizedCaseInsensitiveContains("PASS") || name.localizedCaseInsensitiveContains("SECRET") {
                                SecureField("flows.value", text: value).textFieldStyle(.roundedBorder)
                            } else {
                                TextField("flows.value", text: value).textFieldStyle(.roundedBorder)
                            }
                        }
                    }
                }
                .help("flows.values_help")
            }
            FlowRunBar(model: model, values: values)
        }
        .padding(14)
    }

    private var recordable: Bool { model.recordingFlow || ConnectHint.state(model) == "waiting" }

    private func record() {
        // A recording is only kept under a name: give it one if the field is empty.
        if !model.recordingFlow, model.flowName.trimmingCharacters(in: .whitespaces).isEmpty {
            model.flowName = Flow.freeName(L("flows.start.name"), taken: model.allFlows)
        }
        model.toggleFlowRecording()
    }

    /// Nothing open and nothing typed: what a flow is and the three ways to get one, instead of an empty box.
    private var start: some View {
        ContentUnavailableView {
            Label(
                LocalizedStringKey(model.flows.isEmpty ? "flows.start.first" : "flows.start.pick"),
                systemImage: "point.topleft.down.to.point.bottomright.curvepath")
        } description: {
            let state = ConnectHint.state(model)
            Text(verbatim: L("flows.start.help") + (state == "waiting" ? "" : "\n" + L("monitor.empty.\(state)_help")))
        } actions: {
            // Recording and running both need the app connected: that comes first when it is not.
            if ConnectHint.state(model) == "not_connected" {
                Button("panel.relaunch_connected", systemImage: "bolt") { model.relaunch() }
                    .buttonStyle(.glassProminent).help("monitor.empty.relaunch_help")
            } else {
                Button("flows.start.record", systemImage: "record.circle") { record() }
                    .buttonStyle(.glassProminent).help("flows.record_help").disabled(ConnectHint.state(model) != "waiting")
            }
            HStack {
                Button("flows.start.write", systemImage: "text.cursor") { writing = true }.help("flows.start.write_help")
                Button("flows.import", systemImage: "tray.and.arrow.down") { model.importFlow() }.help("flows.import_help")
            }
            .buttonStyle(.glass)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
