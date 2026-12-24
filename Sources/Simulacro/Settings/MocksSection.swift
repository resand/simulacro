import SwiftUI

/// Settings ▸ Network ▸ mocked responses: the rules, one line each, and the one being edited unfolded.
struct MocksSection: View {
    @Bindable var model: PanelModel

    var body: some View {
        Section {
            if let app = model.apps.first(where: { $0.id == model.app }), !app.kind.takesMocks {
                Label {
                    Text(verbatim: String(format: L("settings.mocks_flutter"), app.name))
                } icon: {
                    Image(systemName: "info.circle")
                }
                .foregroundStyle(.secondary)
            }
            if model.mocks.isEmpty { Text("settings.mocks_empty").foregroundStyle(.secondary) }
            ForEach($model.mocks) { $rule in
                let open = model.editingMock == rule.id
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        Toggle("settings.mock_on", isOn: $rule.on).labelsHidden().help("settings.mock_on")
                        TextField("settings.name", text: $rule.name, prompt: Text("settings.mock_name_prompt")).labelsHidden()
                        if rule.jsonError != nil {
                            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                                .help("settings.mock_json_invalid").accessibilityLabel(Text("settings.mock_json_invalid"))
                        }
                        Button("settings.mock_duplicate", systemImage: "plus.square.on.square") {
                            var copy = rule
                            copy.id = UUID()
                            copy.on = false  // two rules for one request: only the first would answer
                            // Read before the change: `rule` is a binding into the array being changed.
                            let after = (model.mocks.firstIndex { $0.id == rule.id } ?? 0) + 1
                            model.mocks.insert(copy, at: after)
                            model.editingMock = copy.id
                        }
                        .labelStyle(.iconOnly).help("settings.mock_duplicate")
                        Button("settings.delete", systemImage: "trash", role: .destructive) {
                            let id = rule.id  // read before the change: `rule` is a binding into the array being changed
                            guard rule.pattern.isEmpty && rule.body.isEmpty || Confirm.delete(rule.name.isEmpty ? rule.pattern : rule.name)
                            else { return }
                            model.mocks.removeAll { $0.id == id }
                        }
                        .labelStyle(.iconOnly).help("settings.delete")
                        Button(
                            LocalizedStringKey(open ? "settings.mock_fold" : "settings.mock_edit"),
                            systemImage: open ? "chevron.up" : "chevron.down"
                        ) {
                            model.editingMock = open ? nil : rule.id
                        }
                        .labelStyle(.iconOnly).help(LocalizedStringKey(open ? "settings.mock_fold" : "settings.mock_edit"))
                    }
                    HStack {
                        Picker("settings.mock_method", selection: $rule.method) {
                            Text("settings.mock_any_method").tag("")
                            ForEach(["GET", "POST", "PUT", "PATCH", "DELETE"], id: \.self) { Text(verbatim: $0).tag($0) }
                        }
                        .labelsHidden().fixedSize().help("settings.mock_method_help")
                        TextField("settings.mock_pattern", text: $rule.pattern, prompt: Text(verbatim: "/users/get-id/*"))
                            .labelsHidden().font(.body.monospaced()).help("settings.mock_pattern_help")
                        TextField(
                            "settings.mock_status",
                            value: Binding(get: { rule.status }, set: { rule.status = min(max($0, 100), 599) }),
                            format: .number.grouping(.never)
                        )
                        .labelsHidden().font(.body.monospaced()).frame(width: 52).help("settings.mock_status_help")
                    }
                    if open {
                        HStack(alignment: .bottom, spacing: 14) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text("settings.mock_content_type").font(.caption).foregroundStyle(.secondary)
                                TextField("settings.mock_content_type", text: $rule.contentType).labelsHidden()
                            }
                            SettingsView.number("settings.delay_ms", $rule.delay, MockRule.delays).help("settings.mock_delay_help")
                        }
                        VStack(alignment: .leading, spacing: 2) {
                            Text("settings.mock_headers").font(.caption).foregroundStyle(.secondary)
                            TextEditor(text: $rule.headers).font(.callout.monospaced()).frame(height: 54)
                                .scrollContentBackground(.hidden).padding(6)
                                .background(.background.secondary, in: .rect(cornerRadius: 10))
                                .accessibilityLabel(Text("settings.mock_headers")).help("settings.mock_headers_help")
                            if let line = rule.headerProblem {
                                Label(String(format: L("settings.mock_header_problem"), line), systemImage: "exclamationmark.triangle.fill")
                                    .font(.caption).foregroundStyle(.orange)
                            }
                        }
                        TextEditor(text: $rule.body).font(.callout.monospaced()).frame(minHeight: 160, maxHeight: 320)
                            .scrollContentBackground(.hidden).padding(8)
                            .background(.background.secondary, in: .rect(cornerRadius: 10))
                            .accessibilityLabel(Text("settings.mock_body"))
                        HStack {
                            if let problem = rule.jsonError {
                                Label(
                                    String(format: L("settings.mock_json_problem"), problem), systemImage: "exclamationmark.triangle.fill"
                                )
                                .foregroundStyle(.orange)
                            } else if !rule.body.isEmpty, rule.contentType.lowercased().contains("json") {
                                Label("settings.mock_json_valid", systemImage: "checkmark.circle.fill").foregroundStyle(.green)
                            }
                            Spacer()
                            Button("settings.mock_format") { rule.body = NetworkView.pretty(rule.body) }
                                .disabled(rule.jsonError != nil || rule.body.isEmpty)
                        }
                        .font(.caption)
                    }
                }
                .padding(.vertical, 4)
            }
        } header: {
            HStack {
                Text("settings.mocks")
                Spacer()
                Button("settings.add", systemImage: "plus") { model.mocks.insert(MockRule(), at: 0) }
            }
        } footer: {
            Text("settings.mocks_footer")
        }
    }
}
