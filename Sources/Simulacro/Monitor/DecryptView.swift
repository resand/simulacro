import SwiftUI

/// A body of a request: as it travelled or, when there is a key for it, as the app wrote it.
struct BodyCard: View {
    let title: String
    let text: String
    let side: Decryptor.Side
    let decrypt: () -> Void
    @AppStorage("network.decrypted") private var clear = true

    var body: some View {
        let shown = NetworkView.pretty(clear && !side.opened.isEmpty ? Decryption.text(side.opened) : text)
        Card(title, copying: shown) {
            if side.opened.isEmpty {
                if side.encrypted || side.token {
                    strip {
                        Label(
                            side.encrypted ? "monitor.decrypt.looks" : "monitor.decrypt.carries",
                            systemImage: side.encrypted ? "lock.fill" : "info.circle"
                        ).foregroundStyle(.secondary)
                    } trailing: {
                        Button("monitor.decrypt.open", systemImage: "key", action: decrypt).help("monitor.decrypt.open_help")
                    }
                }
            } else {
                strip {
                    DecryptedLabel(opened: side.opened, clear: clear)
                } trailing: {
                    HStack(spacing: 8) {
                        Picker("monitor.decrypt.show", selection: $clear) {
                            Text("monitor.decrypt.clear").tag(true)
                            Text("monitor.decrypt.original").tag(false)
                        }
                        .pickerStyle(.segmented).labelsHidden().fixedSize()
                        Button("monitor.decrypt.open", systemImage: "key", action: decrypt)
                            .labelStyle(.iconOnly).help("monitor.decrypt.open_help")
                    }
                }
            }
            if shown.isEmpty { Text("monitor.no_body").foregroundStyle(.secondary) } else { NetworkView.code(shown) }
        }
    }

    /// In a narrow column the controls go under the words.
    private func strip(@ViewBuilder leading: () -> some View, @ViewBuilder trailing: () -> some View) -> some View {
        let leading = leading()
        let trailing = trailing()
        return ViewThatFits(in: .horizontal) {
            HStack(spacing: 8) {
                leading.fixedSize()
                Spacer(minLength: 8)
                trailing.fixedSize()
            }
            VStack(alignment: .leading, spacing: 6) {
                leading
                trailing
            }
        }
        .font(.caption).controlSize(.small)
    }
}

/// What a body was read with, and how sure it is. Never the key.
private struct DecryptedLabel: View {
    let opened: [Decryption.Opened]
    var clear = true  // false: what is under it is the body as it travelled

    var body: some View {
        let sure = opened.allSatisfy(\.sure)
        let state = !clear ? "monitor.decrypt.as_sent" : sure ? "monitor.decrypt.clear" : "monitor.decrypt.probable"
        let names = Array(Set(opened.map(\.name))).sorted().joined(separator: ", ")
        let fields = opened.map(\.field).filter { !$0.isEmpty }.joined(separator: ", ")
        Label {
            Text(
                verbatim: L(state) + " · " + names
                    + (fields.isEmpty ? "" : " · " + fields)
            )
            .lineLimit(2)
        } icon: {
            Image(systemName: !clear ? "lock.fill" : sure ? "lock.open.fill" : "questionmark.circle")
        }
        .foregroundStyle(!clear ? AnyShapeStyle(.secondary) : sure ? AnyShapeStyle(.green) : AnyShapeStyle(.orange))
        .help(L(!clear ? "monitor.decrypt.as_sent_help" : sure ? "monitor.decrypt.sure_help" : "monitor.decrypt.probable_help"))
    }
}

/// Reads the bodies of one request with a pasted key, showing what comes out as it is typed, and keeps it as a rule.
struct DecryptView: View {
    @Bindable var model: PanelModel
    let entry: NetEntry
    @State var rule: DecryptRule
    @State private var key = Snapshot.key ?? ""
    @State private var seen = false
    @State private var sides = Decryptor.Sides()
    @State private var problem = ""
    @AppStorage("network.decrypt_advanced") private var advanced = false
    @Environment(\.dismiss) private var dismiss

    init(model: PanelModel, entry: NetEntry) {
        self.model = model
        self.entry = entry
        _rule = State(initialValue: DecryptRule(app: entry.app))
    }

    private var app: String { model.apps.first { $0.id == entry.app }?.name ?? entry.app }
    private var native: Bool { model.apps.first { $0.id == entry.app }?.kind != .flutter }
    private var found: Bool { !(sides.request.opened + sides.response.opened).isEmpty }
    private var automatic: Binding<Bool> {
        Binding(
            get: { model.decryptor.apps.contains(entry.app) },
            set: { on in
                model.decryptor.apps.removeAll { $0 == entry.app }
                if on { model.decryptor.apps.append(entry.app) }
            })
    }

    var body: some View {
        Form {
            Section {
                Toggle(isOn: automatic) {
                    Text(verbatim: String(format: L("monitor.decrypt.automatic"), app))
                    Text(LocalizedStringKey(native ? "monitor.decrypt.automatic_help" : "monitor.decrypt.automatic_flutter"))
                }
                if automatic.wrappedValue {
                    let count = model.decryptor.seen.count
                    Label {
                        Text(verbatim: count == 0 ? L("monitor.decrypt.none_seen") : String(format: L("monitor.decrypt.seen"), count))
                    } icon: {
                        Image(systemName: count == 0 ? "hourglass" : "checkmark.circle")
                    }
                    .foregroundStyle(.secondary)
                    if count == 0 {
                        Button("panel.relaunch_connected", systemImage: "bolt") { model.relaunch() }
                            .disabled(model.app != entry.app).help("monitor.empty.relaunch_help")
                    }
                }
            }
            Section {
                HStack {
                    Group {
                        if seen {
                            TextField("monitor.decrypt.key", text: $key, prompt: Text("monitor.decrypt.key_prompt"), axis: .vertical)
                                .lineLimit(1...4)
                        } else {
                            SecureField("monitor.decrypt.key", text: $key, prompt: Text("monitor.decrypt.key_prompt"))
                        }
                    }
                    Button(
                        LocalizedStringKey(seen ? "monitor.decrypt.hide" : "monitor.decrypt.reveal"),
                        systemImage: seen ? "eye.slash" : "eye"
                    ) {
                        seen.toggle()
                    }
                    .labelStyle(.iconOnly).buttonStyle(.borderless)
                    .help(LocalizedStringKey(seen ? "monitor.decrypt.hide" : "monitor.decrypt.reveal"))
                }
                DisclosureGroup(isExpanded: $advanced) {
                    TextField("monitor.decrypt.pattern", text: $rule.pattern, prompt: Text("monitor.decrypt.pattern_prompt"))
                    TextField("monitor.decrypt.field", text: $rule.field, prompt: Text("monitor.decrypt.found_out"))
                    Picker("monitor.decrypt.scheme", selection: $rule.scheme) {
                        Text("monitor.decrypt.found_out").tag(Decryption.Scheme?.none)
                        ForEach(Decryption.Scheme.allCases, id: \.self) { Text(verbatim: $0.name).tag(Optional($0)) }
                    }
                    Picker("monitor.decrypt.pieces", selection: $rule.order) {
                        Text("monitor.decrypt.found_out").tag(Decryption.Order?.none)
                        ForEach(Decryption.Order.allCases, id: \.self) { order in
                            Text(verbatim: L("monitor.decrypt.order.\(order.rawValue)")).tag(Optional(order))
                        }
                    }
                    TextField("monitor.decrypt.iv", text: $rule.iv, prompt: Text("monitor.decrypt.iv_prompt"))
                } label: {
                    Text("monitor.decrypt.advanced").frame(maxWidth: .infinity, alignment: .leading)
                        .contentShape(.rect).onTapGesture { advanced.toggle() }
                }
            } header: {
                Text("monitor.decrypt.by_hand")
            } footer: {
                Text("monitor.decrypt.by_hand_help")
            }
            if !key.isEmpty {
                Section("monitor.decrypt.result") {
                    result("monitor.request_body", entry.requestBody, sides.request)
                    result("monitor.response", entry.responseBody, sides.response)
                }
            }
            if !problem.isEmpty { Label(problem, systemImage: "exclamationmark.triangle").foregroundStyle(.orange) }
        }
        .formStyle(.grouped)
        .frame(minWidth: 580, minHeight: 520)
        .task(id: key + "\n" + String(describing: rule)) {
            guard !key.isEmpty else {
                sides = .init()
                return
            }
            try? await Task.sleep(for: .milliseconds(250))  // while it is being typed
            guard !Task.isCancelled else { return }
            let read = await Decryptor.open(entry, [(.init(pasted: key), rule.hints)])
            if !Task.isCancelled { sides = read }
        }
        .toolbar {
            ToolbarItem(placement: .cancellationAction) { Button("common.close") { dismiss() } }
            ToolbarItem(placement: .confirmationAction) {
                Button("monitor.decrypt.save") {
                    problem = model.decryptor.add(rule, key: key) ?? ""
                    if problem.isEmpty { dismiss() }
                }
                .disabled(!found).help("monitor.decrypt.save_help")
            }
        }
    }

    @ViewBuilder private func result(_ title: LocalizedStringKey, _ text: String, _ side: Decryptor.Side) -> some View {
        if !side.opened.isEmpty {
            LabeledContent(title) {
                VStack(alignment: .trailing, spacing: 2) {
                    DecryptedLabel(opened: side.opened)
                    if let how = side.opened.first?.key, !how.isEmpty {
                        Text(verbatim: String(format: L("monitor.decrypt.key_as"), how)).font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
            // ponytail: the beginning is enough to tell; the whole body is in the monitor.
            Text(verbatim: String(NetworkView.pretty(Decryption.text(side.opened)).prefix(600)))
                .font(.caption.monospaced()).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
        } else if side.encrypted || side.token {
            LabeledContent(title) { Label("monitor.decrypt.not_this_key", systemImage: "lock.fill").foregroundStyle(.secondary) }
        } else {
            LabeledContent(title) {
                Text(LocalizedStringKey(text.isEmpty ? "monitor.no_body" : "monitor.decrypt.not_encrypted")).foregroundStyle(.secondary)
            }
        }
    }
}

/// Settings ▸ Network ▸ encrypted bodies: the apps whose keys are looked for, and the rules with a pasted one.
struct DecryptSection: View {
    @Bindable var model: PanelModel

    var body: some View {
        @Bindable var decryptor = model.decryptor
        Section {
            if decryptor.apps.isEmpty, decryptor.rules.isEmpty { Text("settings.decrypt_empty").foregroundStyle(.secondary) }
            ForEach(decryptor.apps, id: \.self) { app in
                HStack {
                    Label {
                        Text(verbatim: name(app))
                        Text("settings.decrypt_automatic")
                    } icon: {
                        Image(systemName: "bolt")
                    }
                    Spacer()
                    Button("settings.decrypt_stop", systemImage: "xmark.circle") { decryptor.apps.removeAll { $0 == app } }
                        .labelStyle(.iconOnly).buttonStyle(.borderless).help("settings.decrypt_stop")
                }
            }
            ForEach($decryptor.rules) { $rule in
                HStack {
                    Toggle("settings.mock_on", isOn: $rule.on).labelsHidden().help("settings.mock_on")
                    VStack(alignment: .leading, spacing: 2) {
                        Text(verbatim: name(rule.app))
                        Text(
                            verbatim: [rule.pattern, rule.field, rule.scheme?.name ?? L("monitor.decrypt.found_out")].filter { !$0.isEmpty }
                                .joined(separator: " · ")
                        )
                        .font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button("settings.delete", systemImage: "trash", role: .destructive) {
                        let chosen = rule  // read before the change: `rule` is a binding into the array being changed
                        if Confirm.delete(name(chosen.app)) { decryptor.remove(chosen) }
                    }
                    .labelStyle(.iconOnly).help("settings.delete")
                }
            }
        } header: {
            Text("settings.decrypt")
        } footer: {
            Text("settings.decrypt_footer")
        }
    }

    private func name(_ app: String) -> String { model.apps.first { $0.id == app }?.name ?? app }
}
