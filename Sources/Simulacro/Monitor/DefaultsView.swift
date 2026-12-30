import SwiftUI

extension PanelModel {
    /// Reads the defaults from inside the connected app. `suite` empty = the app's own.
    func loadDefaults(suite: String) {
        guard target.isEmpty else {
            guard let folder = deviceFolder else { return }
            defaults = DeviceData.defaults(app, suite: suite, in: folder)
            defaultsSuite = suite
            return
        }
        DispatchQueue.global().async {
            let result = Remote.defaults(suite: suite)
            DispatchQueue.main.async {
                switch result {
                case .success(let dump):
                    self.defaults = dump
                    self.defaultsSuite = suite
                    self.defaultsNote = ""
                case .failure(let failure):
                    self.defaultsNote = failure.silent ? L(ScreenInfo.noAnswer) : failure.message
                }
            }
        }
    }

    /// Copies again what the chosen app keeps on the physical device; the rows are read from the copy.
    func copyDeviceData() {
        let app = app
        let target = target
        let subject = subject
        guard !app.isEmpty, !target.isEmpty, !deviceCopying else { return }
        deviceCopying = true
        defaultsNote = ""
        DispatchQueue.global().async {
            let result = DeviceData.copy(app, device: target)
            DispatchQueue.main.async {
                guard subject == self.subject else {
                    // Another app was chosen meanwhile: this one's data does not stay behind.
                    if case .success(let folder) = result { try? FileManager.default.removeItem(at: folder) }
                    return
                }
                self.deviceCopying = false
                switch result {
                case .success(let folder):
                    let old = self.deviceFolder
                    self.deviceFolder = folder
                    self.deviceCopies += 1
                    if let old { try? FileManager.default.removeItem(at: old) }
                case .failure(let failure): self.defaultsNote = failure.message
                }
            }
        }
    }

    func forgetDeviceData() {
        if let deviceFolder { try? FileManager.default.removeItem(at: deviceFolder) }
        deviceFolder = nil
        deviceCopying = false
        deviceCrashes = []
        if !target.isEmpty { defaults = nil }
        defaultsNote = ""
    }

    /// Writes (or, with type "remove", deletes) one key in the running app and reads everything again. Where the rows on
    /// show came from, which is not always what the picker says: the last read may have failed. The app is named so that
    /// another one, brought to the front meanwhile, refuses.
    func writeDefault(key: String, type: String, value: String) {
        guard target.isEmpty, let app = defaults?.app else { return }  // on a device there is only a copy to read
        let suite = defaultsSuite
        DispatchQueue.global().async {
            // Only the failure crosses to the main thread: the answer itself is loose JSON, which is not `Sendable`.
            var failed: Remote.Failure?
            if case .failure(let failure) = Remote.request(
                "defaults-set", ["suite": suite, "key": key, "type": type, "value": value, "app": app])
            {
                failed = failure
            }
            let failure = failed
            DispatchQueue.main.async {
                if let failure {
                    self.defaultsNote = failure.silent ? L(ScreenInfo.noAnswer) : failure.message
                } else {
                    self.loadDefaults(suite: suite)
                }
            }
        }
    }
}

/// The user defaults of the connected app, read and written from inside it: the app sees a change at once,
/// with no relaunch. A snapshot: ask again with Refresh.
struct DefaultsView: View {
    @Bindable var model: PanelModel
    private var filter: String { model.filters.data }
    @State private var suite = ""  // "" = the app's own; otherwise one of its app groups, or "db:" + a database's path
    @State private var draft: Draft?
    /// The SQLite files in the chosen app's data folder; one of them can be the store shown ("db:" + its path).
    @State private var databases: [URL] = []
    @State private var reload = 0
    /// The stores of the copy of a physical device's app.
    @State private var stores: [String] = []
    private var physical: Bool { !model.target.isEmpty }
    private var database: URL? { suite.hasPrefix("db:") ? URL(fileURLWithPath: String(suite.dropFirst(3))) : nil }

    struct Draft: Identifiable {
        let id = UUID()
        var key = "", type = "string", value = ""
        var isNew = true
    }

    private var groups: [String] {
        physical ? stores.filter { $0 != model.app } : model.apps.first { $0.id == (model.defaults?.app ?? model.app) }?.groups ?? []
    }
    private var items: [DefaultsItem] {
        (model.defaults?.items ?? []).filter {
            filter.isEmpty || $0.key.localizedCaseInsensitiveContains(filter) || $0.value.localizedCaseInsensitiveContains(filter)
        }
    }

    var body: some View {
        Group {
            if let database {
                // A new identity per file and per Refresh: nothing of the last one stays on screen while this one loads.
                DatabaseView(model: model, file: database, filter: filter).id("\(database.path)#\(reload)")
            } else if physical, !model.app.isEmpty, model.defaults == nil, model.defaultsNote.isEmpty {
                VStack(spacing: 12) {
                    ProgressView().controlSize(.large)
                    Text("data.device_copying").font(.title3).foregroundStyle(.secondary)
                }
            } else if physical, model.defaults?.items.isEmpty != false {
                ContentUnavailableView {
                    Label(model.defaults == nil ? "data.device_failed" : "data.device_empty", systemImage: "tray")
                } description: {
                    Text(
                        verbatim: model.app.isEmpty
                            ? L("monitor.empty.no_app") : model.defaults == nil ? model.defaultsNote : L("data.device_empty_help"))
                }
            } else if model.defaults != nil {
                // No section header: a sticky one left a toolbar-high gap above the first row.
                List(items) { row($0) }
            } else {
                ConnectHint(
                    model: model, icon: "tray", title: "data.no_data",
                    waiting: model.defaultsNote.isEmpty ? L("data.press_refresh") : model.defaultsNote,
                    // The databases are read from the Mac: no need to restart the app to look at them.
                    also: databases.isEmpty ? "" : L("data.databases_without_app")
                ) { model.loadDefaults(suite: suite) }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .searchable(text: $model.filters.data, prompt: "data.filter")
        .safeAreaBar(edge: .top, spacing: 0) {
            HStack {
                Button("monitor.refresh", systemImage: "arrow.clockwise") {
                    if physical {
                        model.copyDeviceData()
                    } else if database != nil {
                        reload += 1
                    } else {
                        model.loadDefaults(suite: suite)
                    }
                }
                .help(physical ? "data.device_refresh_help" : "data.refresh_help").disabled(model.deviceCopying)
                if physical, model.deviceCopying { ProgressView().controlSize(.small) }
                Picker("data.store", selection: $suite) {
                    Text("data.standard").tag("")
                    ForEach(groups, id: \.self) { Text(verbatim: $0).tag($0) }
                    if !databases.isEmpty {
                        Section("data.databases") {
                            ForEach(databases, id: \.self) { file in
                                // With its folder: the system's own stores (WebKit, caches) are told from the app's by it.
                                Text(verbatim: file.pathComponents.suffix(2).joined(separator: "/")).tag("db:" + file.path)
                            }
                        }
                    }
                }
                .fixedSize().help("data.store_help")
                if database == nil, !physical {
                    Button("data.add", systemImage: "plus") { draft = Draft() }
                        .help("data.add_help").disabled(model.defaults == nil)
                }
                if !model.defaultsNote.isEmpty, model.defaults != nil {
                    Text(model.defaultsNote).font(.caption).foregroundStyle(.orange).lineLimit(1)
                }
                Spacer()
                if physical {
                    Text("data.device_copy").font(.caption).foregroundStyle(.secondary).help("data.device_copy_help")
                } else if database != nil {
                    Text("data.db_read_only").font(.caption).foregroundStyle(.secondary)
                }
                if database == nil, let dump = model.defaults {
                    Text(verbatim: String(format: L("data.keys_count"), items.count, dump.suite))
                        .font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                }
            }
            .glassBar()
        }
        .scrollEdgeEffectStyle(.hard, for: .top)
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                // A database puts its own: what is copied of it is the answer to its query.
                if database == nil {
                    ExportMenu(
                        exporter: model.exporter, enabled: model.defaults != nil, help: "data.copy_help",
                        text: {
                            let dump = model.defaults
                            return Exported(model.exportName("data", now: true)) { dump?.text ?? "" }
                        })
                }
            }
        }
        .onChange(of: suite) {
            guard database == nil else { return }
            model.defaults = nil  // rows of the other store must not stay under this one's name
            model.loadDefaults(suite: suite)
        }
        .onAppear { if database == nil { model.loadDefaults(suite: suite) } }
        // The databases are files on this Mac: they are listed for the chosen app whether or not it is connected.
        .task(id: "\(model.subject) \(model.deviceCopies)") {
            let app = model.app
            if physical {
                let folder = model.deviceFolder
                guard let folder else {
                    (suite, stores, databases) = ("", [], [])
                    return model.copyDeviceData()
                }
                let chosen = database.map { DeviceData.inside($0) }
                stores = DeviceData.stores(in: folder)
                databases = await Task.detached { LocalDB.find(in: folder) }.value
                // The same database in the new copy, or the app's own store if it is no longer there.
                if let chosen {
                    suite = databases.first { DeviceData.inside($0) == chosen }.map { "db:" + $0.path } ?? ""
                } else {
                    model.loadDefaults(suite: suite)
                }
                return
            }
            stores = []
            if database != nil { suite = "" }
            databases = await Task.detached { LocalDB.dataFolder(of: app).map { LocalDB.find(in: $0) } ?? [] }.value
        }
        .sheet(item: $draft) { editor($0) }
    }

    private func row(_ item: DefaultsItem) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Text(verbatim: item.key).font(.callout.monospaced())
                .frame(width: 280, alignment: .leading).lineLimit(1).truncationMode(.middle).textSelection(.enabled)
                .help(Text(verbatim: item.key))
            Text(verbatim: item.type).font(.caption2.weight(.semibold)).padding(.horizontal, 5).background(.quaternary, in: .capsule)
            if item.type == "bool", !physical {
                // A switch is the whole editor a boolean needs.
                Toggle(
                    "data.value",
                    isOn: Binding(
                        get: { item.value == "true" },
                        set: { model.writeDefault(key: item.key, type: "bool", value: $0 ? "true" : "false") })
                )
                .labelsHidden().toggleStyle(.switch).controlSize(.mini)
                Spacer(minLength: 0)
            } else {
                Text(verbatim: item.value.replacingOccurrences(of: "\n", with: " "))
                    .lineLimit(1).frame(maxWidth: .infinity, alignment: .leading).textSelection(.enabled)
            }
            if physical {
                EmptyView()
            } else if item.editable, item.type != "bool" {
                Button("data.edit", systemImage: "pencil") {
                    draft = Draft(key: item.key, type: item.type, value: item.value, isNew: false)
                }
                .labelStyle(.iconOnly).buttonStyle(.borderless).help("data.edit_help")
            } else if !item.editable {
                Image(systemName: "lock").foregroundStyle(.tertiary).help("data.read_only").accessibilityLabel("data.read_only")
            }
            if !physical {
                Button("data.remove", systemImage: "trash", role: .destructive) {
                    // There is no undo: the value is gone from the running app.
                    if Confirm.ask(String(format: L("data.remove_title"), item.key), L("data.remove_message"), button: L("data.remove")) {
                        model.writeDefault(key: item.key, type: "remove", value: "")
                    }
                }
                .labelStyle(.iconOnly).buttonStyle(.borderless).help("data.remove_help")
            }
        }
    }

    private func editor(_ initial: Draft) -> some View {
        DefaultsEditor(draft: initial) { saved in
            model.writeDefault(key: saved.key, type: saved.type, value: saved.value)
        }
    }
}

/// Sheet to add a key or change its value. Nothing is sent until the value fits the type.
private struct DefaultsEditor: View {
    @State var draft: DefaultsView.Draft
    let save: (DefaultsView.Draft) -> Void
    @Environment(\.dismiss) private var dismiss

    private var problem: String? {
        draft.key.trimmingCharacters(in: .whitespaces).isEmpty ? "key" : DefaultsItem.problem(type: draft.type, text: draft.value)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(draft.isNew ? "data.add_title" : "data.edit_title").font(.headline)
            TextField("data.key", text: $draft.key).disabled(!draft.isNew).font(.body.monospaced())
            Picker("data.type", selection: $draft.type) {
                ForEach(DefaultsItem.writable, id: \.self) { Text(verbatim: $0).tag($0) }
            }
            .pickerStyle(.segmented)
            TextEditor(text: $draft.value)
                .font(.body.monospaced())
                .scrollContentBackground(.hidden)
                .padding(6)
                .frame(minHeight: 140)
                .background(.quaternary, in: RoundedRectangle(cornerRadius: 8))
                .accessibilityLabel("data.value")
            if let problem {
                Label(L("data.problem.\(problem)"), systemImage: "exclamationmark.triangle").font(.caption).foregroundStyle(.orange)
            }
            HStack {
                Spacer()
                Button("common.cancel", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
                Button("data.save") {
                    save(draft)
                    dismiss()
                }
                .keyboardShortcut(.defaultAction).disabled(problem != nil)
            }
        }
        .padding(20)
        .frame(width: 460)
    }
}
