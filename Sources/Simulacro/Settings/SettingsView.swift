import AVFoundation
import ServiceManagement
import SwiftUI
import UniformTypeIdentifiers

/// Settings window: what is configured once, outside the panel.
struct SettingsView: View {
    @Bindable var model: PanelModel
    @State private var loginError = ""
    @State private var atLogin = SMAppService.mainApp.status == .enabled
    @State private var commandInstalled = CommandLink.installed
    @State private var commandError = ""
    @State private var guideError = ""
    /// Raised by each change to the links, so the rows look at the folders again.
    @State private var guideChanges = 0
    @AppStorage("panel.side") private var side = "auto"
    @AppStorage("panel.hidden") private var panelHidden = false
    @AppStorage("shortcuts.enabled") private var shortcuts = true
    @State private var shortcutsActive = Hotkeys.active
    @AppStorage("captures.folder") private var folder = ""
    @AppStorage("captures.copy") private var copyShots = true
    @AppStorage("captures.bezel") private var bezel = false
    @AppStorage("captures.background") private var background = "none"
    @AppStorage("captures.ratio") private var ratio = "original"
    @AppStorage("captures.background_color") private var backColor = "#5B8DEF"
    @AppStorage("captures.background_fade") private var backFade = ""
    @AppStorage("captures.background_image") private var backImage = ""
    @AppStorage("gif.fps") private var gifFPS = 10.0
    @AppStorage("gif.width") private var gifWidth = 480.0
    @AppStorage("sessions.max") private var keepSessions = 100
    @AppStorage("log.system") private var systemLogs = "all"

    /// Stable id, title key and symbol of each section.
    private static let sections = [
        ("general", "settings.general", "gearshape"), ("actions", "common.saved_actions", "bolt"),
        ("network", "common.network", "network"), ("captures", "settings.captures", "camera"),
        ("logs", "common.logs", "text.alignleft"), ("connection", "common.connection", "link"),
        ("agents", "settings.agents", "terminal"),
        ("tools", "tools.title", "wrench.and.screwdriver"), ("builds", "builds.title", "hammer"),
        ("about", "about.title", "info.circle"),
    ]

    var body: some View {
        NavigationSplitView {
            List(Self.sections, id: \.0, selection: $model.settingsSection) { id, title, symbol in
                Label(LocalizedStringKey(title), systemImage: symbol).tag(id)
            }
            .navigationSplitViewColumnWidth(190)
        } detail: {
            NoticeBar(model: model)
            Form {
                switch model.settingsSection {
                case "actions": actions
                case "network": network
                case "captures": captures
                case "logs": logs
                case "connection": connection
                case "agents": agents
                case "tools": ToolsSection()
                case "builds": BuildsSection()
                case "about": AboutSection(model: model)
                default: general
                }
            }
            .formStyle(.grouped)
            .navigationTitle(LocalizedStringKey(Self.sections.first { $0.0 == model.settingsSection }?.1 ?? "settings.general"))
        }
        .frame(minWidth: 720, minHeight: 460)
    }

    @ViewBuilder private var general: some View {
        // Until an app has been connected once: what to do first, in order.
        if model.sessions.isEmpty {
            Section {
                Label("welcome.hub", systemImage: "1.circle")
                Label("welcome.panel", systemImage: "2.circle")
                Label("welcome.connect", systemImage: "3.circle")
                Button("menu.open_device_hub", systemImage: "iphone") { model.openDeviceHub() }
            } header: {
                Text("welcome.title")
            }
        }
        // What was found wrong with this copy, looked at again each time this opens.
        if !model.setupProblems.isEmpty {
            Section {
                ForEach(model.setupNotes, id: \.self) { note in
                    Label(note, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if model.setupProblems.contains("login_approval") {
                    Button("setup.open_login_items") { SMAppService.openSystemSettingsLoginItems() }
                }
            } header: {
                Text("setup.title")
            }
        }
        Section {
            Picker("settings.language", selection: Binding(get: { SimulacroApp.language }, set: { SimulacroApp.setLanguage($0, model) })) {
                Text("settings.system_default").tag("")
                Text(verbatim: "Español").tag("es")
                Text(verbatim: "English").tag("en")
            }
            Toggle(
                "settings.open_at_login",
                isOn: Binding(
                    get: { atLogin },
                    set: { on in
                        do {
                            if on { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
                            loginError = ""
                        } catch {
                            loginError = error.localizedDescription
                            Log.failed("Open at login could not be changed", error)
                        }
                        atLogin = SMAppService.mainApp.status == .enabled
                        model.checkSetup()
                    })
            )
            // From a temporary folder macOS would remember a path that is gone by the next login.
            .disabled(CommandLink.temporary() && !atLogin)
            if !loginError.isEmpty { Text(loginError).font(.caption).foregroundStyle(.red) }
        } footer: {
            VStack(alignment: .leading, spacing: 4) {
                if CommandLink.temporary(), !atLogin { Text("setup.login_until_moved") }
                Text("settings.simulacro_reopens_when_you_change")
            }
        }
        command
        Section("settings.panel") {
            Picker("settings.side_of_the_simulator", selection: $side) {
                Text("settings.automatic").tag("auto")
                Text("settings.right").tag("right")
                Text("settings.left").tag("left")
            }
            Toggle("settings.hide_panel", isOn: $panelHidden)
        }
        Section {
            Toggle("settings.shortcuts", isOn: $shortcuts).onChange(of: shortcuts) { shortcutsActive = Hotkeys.apply() }
            if shortcuts, shortcutsActive < Hotkeys.all.count {
                Label(
                    String(format: L("settings.shortcuts_taken"), Hotkeys.all.count - shortcutsActive),
                    systemImage: "exclamationmark.triangle"
                )
                .foregroundStyle(.orange)
            }
            ForEach(Hotkeys.all, id: \.id) { key in
                LabeledContent(LocalizedStringKey(key.name)) { Text(verbatim: "⌃⌥⌘" + key.letter).monospaced().foregroundStyle(.secondary) }
            }
        } footer: {
            Text("settings.shortcuts_footer")
        }
    }

    @ViewBuilder private var actions: some View {
        Section {
            if model.actions.isEmpty {
                Text("settings.none_yet_add_named_links")
                    .foregroundStyle(.secondary)
            }
            ForEach($model.actions) { $action in
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        Picker(
                            "settings.kind",
                            selection: Binding(get: { action.choice }, set: { [id = action.id] in model.turn(id, into: $0) })
                        ) {
                            Label("settings.link", systemImage: "link").tag("link")
                            Label("common.location", systemImage: "mappin.and.ellipse").tag("location")
                            Label("Push", systemImage: "bell.badge").tag("push")
                            Label("settings.text", systemImage: "character.cursor.ibeam").tag("text")
                            Label("settings.text.secret", systemImage: "key").tag("secret")
                        }
                        .labelsHidden().fixedSize().help("settings.kind")
                        TextField("settings.name", text: $action.name, prompt: Text("settings.button_name"))
                            .labelsHidden()
                        Button("settings.delete", systemImage: "trash", role: .destructive) {
                            let id = action.id  // read before the change: `action` is a binding into the array being changed
                            guard action.value.isEmpty || Confirm.delete(action.title) else { return }
                            if action.secret { Secret.delete(id) }
                            model.actions.removeAll { $0.id == id }
                        }
                        .labelStyle(.iconOnly).help("settings.delete")
                    }
                    if action.kind == "text" {
                        // nothing typed goes from one to the other
                        SavedTextRow(model: model, id: action.id, action: $action).id(action.secret)
                    } else if action.kind == "push" {
                        TextEditor(text: $action.value).font(.callout.monospaced()).frame(height: 70)
                            .accessibilityLabel("common.push_payload_as_json")
                    } else if action.kind == "location" {
                        PlaceFields(text: $action.value).font(.callout.monospaced())
                        if Route.points(action.value)?.isEmpty ?? true {
                            Text("place.hint").font(.caption).foregroundStyle(.secondary)
                        }
                    } else {
                        TextField("settings.value", text: $action.value, prompt: Text("common.myapp_path"))
                            .labelsHidden().font(.callout.monospaced())
                    }
                }
                .padding(.vertical, 4)
            }
        } header: {
            HStack {
                Text("common.saved_actions")
                Spacer()
                Menu("settings.add", systemImage: "plus") {
                    Button("settings.link", systemImage: "link") { model.actions.append(SavedAction(kind: "link")) }
                    Button("common.location", systemImage: "mappin.and.ellipse") { model.actions.append(SavedAction(kind: "location")) }
                    Button("Push", systemImage: "bell.badge") {
                        model.actions.append(SavedAction(kind: "push", value: #"{"aps": {"alert": "Hello"}}"#))
                    }
                    Button("settings.text", systemImage: "character.cursor.ibeam") { model.actions.append(SavedAction(kind: "text")) }
                    Button("settings.text.secret", systemImage: "key") { model.actions.append(SavedAction(kind: "text", secret: true)) }
                }
                .fixedSize()
            }
        } footer: {
            Text("settings.links_and_locations_act_on")
        }
    }

    @ViewBuilder private var network: some View {
        Section {
            ForEach(PanelModel.builtInConditions.dropFirst(), id: \.id) { condition in
                LabeledContent(LocalizedStringKey(condition.name)) { Text(describe(condition.id)).foregroundStyle(.secondary) }
            }
        } header: {
            Text("settings.built_in")
        }
        Section {
            if model.profiles.isEmpty {
                Text("settings.create_your_own_conditions_theyll").foregroundStyle(.secondary)
            }
            ForEach($model.profiles) { $profile in
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        TextField("settings.name", text: $profile.name, prompt: Text("settings.name")).labelsHidden()
                        Button("settings.delete", systemImage: "trash", role: .destructive) {
                            let id = profile.id  // read before the change: `profile` is a binding into the array being changed
                            guard profile.name.isEmpty || Confirm.delete(profile.name) else { return }
                            model.profiles.removeAll { $0.id == id }
                        }
                        .labelStyle(.iconOnly).help("settings.delete")
                    }
                    HStack(spacing: 14) {
                        Self.number("settings.delay_ms", $profile.latency, 0...60000)
                        Self.number("settings.download_kb_s_0_unlimited", $profile.kbps, 0...100000)
                        Self.number("settings.failures", $profile.failures, 0...100)
                    }
                }
                .padding(.vertical, 4)
            }
        } header: {
            HStack {
                Text("settings.custom")
                Spacer()
                Button("settings.add", systemImage: "plus") { model.profiles.append(NetProfile(name: L("settings.my_network"))) }
            }
        } footer: {
            Text("settings.only_affects_connected_apps_and")
        }
        MocksSection(model: model)
        DecryptSection(model: model)
    }

    /// A whole number with its title above, held within its range.
    static func number(_ title: LocalizedStringKey, _ value: Binding<Int>, _ range: ClosedRange<Int>) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title).font(.caption).foregroundStyle(.secondary)
            TextField(
                title,
                value: Binding(get: { value.wrappedValue }, set: { value.wrappedValue = min(max($0, range.lowerBound), range.upperBound) }),
                format: .number.grouping(.never)
            )
            .labelsHidden().frame(width: 90)
        }
    }

    private func describe(_ id: String) -> String {
        let parts = id.split(separator: " ").compactMap { Int($0) }
        guard parts.count == 3 else { return "" }
        if parts[2] >= 100 { return L("settings.every_request_fails") }
        return [
            parts[0] > 0 ? "\(parts[0]) ms" : nil, parts[1] > 0 ? "\(parts[1]) KB/s" : nil,
            parts[2] > 0 ? String(format: L("settings.d_failures"), parts[2]) : nil,
        ].compactMap { $0 }.joined(separator: " · ")
    }

    /// A colour well over a preference kept as "#RRGGBB" (sRGB), which is what the backdrop is drawn from.
    private static func color(_ hex: Binding<String>) -> Binding<Color> {
        Binding(
            get: {
                let rgb = Frame.rgb(hex.wrappedValue) ?? [0.5, 0.5, 0.5]
                return Color(.sRGB, red: rgb[0], green: rgb[1], blue: rgb[2])
            },
            set: { color in
                guard let converted = NSColor(color).usingColorSpace(.sRGB) else { return }
                hex.wrappedValue = Frame.hex([converted.redComponent, converted.greenComponent, converted.blueComponent])
            })
    }

    @ViewBuilder private var captures: some View {
        Section("settings.destination") {
            LabeledContent("settings.folder") {
                HStack {
                    Text(Prefs.folder.path(percentEncoded: false)).lineLimit(1).truncationMode(.head).foregroundStyle(.secondary)
                    Button("settings.choose") {
                        let panel = NSOpenPanel()
                        panel.canChooseDirectories = true
                        panel.canChooseFiles = false
                        panel.canCreateDirectories = true
                        if panel.runModal() == .OK, let url = panel.url { folder = url.path }
                    }
                    if !folder.isEmpty { Button("settings.desktop") { folder = "" } }
                }
            }
            Toggle("settings.copy_screenshots_to_the_clipboard", isOn: $copyShots)
        }
        Section {
            Toggle("settings.device_frame", isOn: $bezel)
            Picker("settings.background", selection: $background) {
                ForEach(Frame.backgrounds, id: \.id) { Text(verbatim: L("settings.background.\($0.id)")).tag($0.id) }
            }
            if background == "custom" {
                ColorPicker("settings.background_color", selection: Self.color($backColor), supportsOpacity: false)
                Toggle(
                    "settings.background_gradient",
                    isOn: Binding(get: { !backFade.isEmpty }, set: { backFade = $0 ? backColor : "" }))
                if !backFade.isEmpty {
                    ColorPicker("settings.background_fade", selection: Self.color($backFade), supportsOpacity: false)
                }
            }
            if background == "image" {
                LabeledContent("settings.background_image") {
                    HStack {
                        Text(verbatim: backImage.isEmpty ? L("settings.background_no_image") : (backImage as NSString).lastPathComponent)
                            .foregroundStyle(FileManager.default.fileExists(atPath: backImage) ? .secondary : Color.orange)
                            .lineLimit(1).truncationMode(.middle).help(Text(verbatim: backImage))
                        Button("settings.choose") {
                            let panel = NSOpenPanel()
                            panel.allowedContentTypes = [.image]
                            if panel.runModal() == .OK, let url = panel.url { backImage = url.path }
                        }
                    }
                }
                if !backImage.isEmpty, !FileManager.default.fileExists(atPath: backImage) {
                    Label("settings.background_image_missing", systemImage: "exclamationmark.triangle").font(.caption).foregroundStyle(
                        .orange)
                }
            }
            Picker("settings.proportion", selection: $ratio) {
                Text("settings.proportion_original").tag("original")
                ForEach(Frame.ratios.dropFirst(), id: \.id) { Text(verbatim: $0.id).tag($0.id) }
            }
        } header: {
            Text("settings.screenshot_look")
        } footer: {
            Text("settings.screenshot_look_note")
        }
        Section("GIF") {
            Picker("settings.frames_per_second", selection: $gifFPS) {
                ForEach([5.0, 10, 15, 20, 30], id: \.self) { Text(verbatim: "\(Int($0))").tag($0) }
            }
            Picker("settings.width", selection: $gifWidth) {
                ForEach([320.0, 480, 640, 800], id: \.self) { Text(verbatim: "\(Int($0)) px").tag($0) }
            }
        }
    }

    @ViewBuilder private var logs: some View {
        Section {
            Picker("settings.messages_from_apple_frameworks", selection: $systemLogs) {
                Text("settings.save_all").tag("all")
                Text("common.errors_only").tag("errors")
                Text("settings.dont_save").tag("none")
            }
            .onChange(of: systemLogs) { Prefs.writeSystemLogMode() }
        } footer: {
            Text("settings.theyre_thousands_of_lines_per")
        }
        Section {
            Picker("settings.sessions_to_keep", selection: $keepSessions) {
                ForEach([20, 50, 100, 300], id: \.self) { Text(verbatim: "\($0)").tag($0) }
            }
            LabeledContent("settings.saved_now") { Text(verbatim: "\(model.sessions.count)") }
            Button("settings.show_folder_in_finder") { NSWorkspace.shared.open(PanelModel.sessionsFolder) }
            Button("settings.delete_all_sessions", role: .destructive) { model.askToDelete(model.sessions) }
        } footer: {
            Text("settings.session_files_include_your_requests")
        }
    }

    /// Shown where the app's own path would be handed out while macOS runs it from a temporary folder.
    private var moveFirst: some View {
        Label(L("setup.temporary"), systemImage: "exclamationmark.triangle.fill")
            .foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
    }

    /// The terminal command. In General for people, and in Agents because the guide there is of no use without it.
    @ViewBuilder private var command: some View {
        Section {
            LabeledContent {
                Button(LocalizedStringKey(commandInstalled ? "settings.command_reinstall" : "settings.command_install")) {
                    commandError = CommandLink.install() ?? ""
                    commandInstalled = CommandLink.installed
                    model.checkSetup()
                }
                .disabled(CommandLink.temporary())
            } label: {
                Text(verbatim: CommandLink.path)
                Label(
                    LocalizedStringKey(commandInstalled ? "settings.command_installed" : "settings.command_missing"),
                    systemImage: commandInstalled ? "checkmark.circle" : "circle.dashed")
            }
            if !commandError.isEmpty { Text(commandError).font(.caption).foregroundStyle(.red) }
        } header: {
            Text("settings.command")
        } footer: {
            VStack(alignment: .leading, spacing: 4) {
                if CommandLink.temporary() { Text("setup.off_until_moved") }
                Text("settings.command_footer")
            }
        }
    }

    /// The guide for the command, one link per folder agents read.
    @ViewBuilder private var guide: some View {
        Section {
            ForEach(AgentGuide.places, id: \.folder) { place in
                let state = AgentGuide.state(in: place.folder, source: AgentGuide.source)
                LabeledContent {
                    if state == .installed {
                        Button("settings.guide_remove") { guide(place.folder, install: false) }
                    } else {
                        Button(LocalizedStringKey(state == .other ? "settings.guide_update" : "settings.command_install")) {
                            guide(place.folder, install: true)
                        }
                        .disabled(state == .taken || CommandLink.temporary() || AgentGuide.source == nil)
                    }
                } label: {
                    Text(verbatim: place.readers)
                    Text(verbatim: place.folder).font(.caption.monospaced())
                    Label(
                        L("settings.guide_state.\(state.rawValue)"),
                        systemImage: ["installed": "checkmark.circle", "missing": "circle.dashed"][state.rawValue]
                            ?? "exclamationmark.triangle")
                }
            }
            if !guideError.isEmpty { Text(guideError).font(.caption).foregroundStyle(.red) }
        } header: {
            Text("settings.guide")
        } footer: {
            VStack(alignment: .leading, spacing: 4) {
                if CommandLink.temporary() { Text("setup.off_until_moved") }
                Text("settings.guide_footer")
            }
        }
    }

    private func guide(_ folder: String, install: Bool) {
        guideError = ""
        guideChanges += 1
        do {
            if install, let source = AgentGuide.source {
                try AgentGuide.install(in: folder, source: source)
            } else {
                try AgentGuide.remove(from: folder, source: AgentGuide.source)
            }
        } catch is AgentGuide.Taken { guideError = L("settings.guide_state.taken") } catch { guideError = error.localizedDescription }
    }

    /// How to give an agent on this Mac the `simulacro` command as an MCP server: one line to paste per agent.
    @ViewBuilder private var agents: some View {
        Section {
            Text("settings.agents_intro")
        } footer: {
            Text("settings.agents_local")
        }
        command
        guide.id(guideChanges)
        Section {
            // From a temporary folder the path below would be dead by the next launch: say so instead of offering it.
            // A link that runs another copy still works from a terminal, so `simulacro` is the one path to give then.
            let named = commandInstalled || (CommandLink.temporary() && CommandLink.usable)
            let dead = CommandLink.temporary() && !named
            if dead { moveFirst }
            ForEach(dead ? [] : MCP.setup(binary: named ? "simulacro" : CommandLink.target), id: \.name) { agent in
                LabeledContent {
                    Button("settings.agents_copy", systemImage: "doc.on.doc") {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(agent.text, forType: .string)
                    }
                    .labelStyle(.iconOnly).help("settings.agents_copy")
                } label: {
                    Text(verbatim: agent.name)
                    if !agent.place.isEmpty { Text(verbatim: String(format: L("settings.agents_in_file"), agent.place)) }
                    Text(verbatim: agent.text).font(.caption.monospaced()).textSelection(.enabled)
                }
            }
        } header: {
            Text("settings.agents_register")
        } footer: {
            Text("settings.agents_warning")
        }
    }

    @ViewBuilder private var connection: some View {
        Section {
            Text("settings.a_connected_app_has_simulacros")
            LabeledContent("settings.without_touching_your_code") { Text("settings.bolt_button_relaunch_connected_lasts") }
            LabeledContent("settings.from_xcode") { Text("settings.paste_the_connection_code_once") }
            Button("common.copy_connection_code", systemImage: "doc.on.doc") { model.copyConnectionCode() }
        } footer: {
            Text("settings.the_code_contains_a_path")
        }
    }
}
