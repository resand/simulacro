import AVFoundation
import ServiceManagement
import SwiftUI
import UniformTypeIdentifiers

/// Localized text for the places where SwiftUI does not do it on its own (strings already built).
// swift-format-ignore: AlwaysUseLowerCamelCase
func L(_ key: String) -> String { NSLocalizedString(key, comment: "") }

/// Collapsible section; remembers whether it was left open.
struct Block<Content: View>: View {
    let title: String
    let icon: String
    @AppStorage private var open: Bool
    @ViewBuilder let content: Content

    init(_ title: String, _ icon: String, open: Bool = true, @ViewBuilder content: () -> Content) {
        self.title = title
        self.icon = icon
        _open = AppStorage(wrappedValue: open, "section." + title)
        self.content = content()
    }

    var body: some View {
        DisclosureGroup(isExpanded: $open) {
            VStack(alignment: .leading, spacing: 8) { content }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.top, 6)
        } label: {
            Label(LocalizedStringKey(title), systemImage: icon).font(.callout.weight(.semibold))
                .symbolRenderingMode(.hierarchical)
                // The whole row toggles, not just the arrow: on macOS a disclosure group only reacts to its triangle.
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(.rect)
                .onTapGesture { withAnimation { open.toggle() } }
        }
    }
}

/// Switch with the text on the left and the control against the right edge.
struct RowSwitch: ToggleStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack {
            configuration.label.accessibilityHidden(true)  // the switch says it
            Spacer()
            Toggle(isOn: configuration.$isOn) { configuration.label }.toggleStyle(.switch).labelsHidden()
        }
    }
}

/// Rounds the panel size up. A window only measures whole points: if the content asks for 469.5, the
/// window and the view never agree and keep resizing each other until the stack overflows
/// (crash of 2026-12-16).
struct WholePoints: Layout {
    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let size = subviews.first?.sizeThatFits(proposal) ?? .zero
        return CGSize(width: size.width.rounded(.up), height: size.height.rounded(.up))
    }
    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        subviews.first?.place(at: bounds.origin, proposal: ProposedViewSize(bounds.size))
    }
}

/// The panel: a column of glass cards. The chosen app on top, then the quick actions and, below, one card per
/// thing the settings affect: the simulator, the connected apps and the chosen app.
struct PanelView: View {
    @Bindable var model: PanelModel

    @State private var settingsHeight: CGFloat = 300
    @State private var noticesHeight: CGFloat = 0
    /// Which group of settings shows: `simulator`, `connected` or `app`. One at a time, so the panel stays short.
    /// Around the cards, inside the window: whoever places the panel takes it off to line the glass up.
    static let margin: CGFloat = 6
    @AppStorage("panel.tab") private var tab = "simulator"
    @Namespace private var tabSpace
    @State private var dropping = false
    /// A physical device is the target: only what `devicectl` can do there is shown, instead of controls that fail.
    /// `SIMULACRO_SNAPSHOT_VIEW=device` draws that layout with no device plugged in.
    private var physical: Bool { !model.target.isEmpty || Snapshot.view == "device" }
    /// The tab that shows. "Connected" needs the injected library, which never loads on a device.
    /// The simulator is running without some of its services, as it answers itself.
    private var light: Bool { !physical && model.servicesCheck.map { $0.off > 0 && $0.running == 0 } ?? false }
    private var shown: String { physical && tab == "connected" ? "simulator" : tab }
    @AppStorage("location.speed") private var speed = 1.4
    @AppStorage("launch.language") private var language = ""
    @AppStorage("launch.zone") private var zone = ""
    private var selected: SimApp? { model.apps.first { $0.id == model.app } }
    /// The connected run has the library of before loaded: what was added since does not work until it is relaunched.
    private var outdated: Bool {
        model.connected && model.runningSession.map { Status.outdated(start: $0.start, library: model.libraryDate) } == true
    }
    /// Available height: if the open sections do not fit on screen, the settings card scrolls.
    /// Never less than a little: with a negative height the frame is ignored, and the settings were drawn over the notices.
    private var roomForSettings: CGFloat {
        max(120, (NSScreen.main?.visibleFrame.height ?? 900) - 300 - (hasNotices ? noticesHeight : 0))
    }

    var body: some View {
        WholePoints {
            GlassEffectContainer(spacing: 10) {
                VStack(spacing: 10) {
                    header
                    quickActions
                    tabs
                    // The height is measured so the card only scrolls when it does not fit on screen.
                    ScrollView {
                        settings.frame(width: 280).onGeometryChange(for: CGFloat.self) {
                            $0.size.height
                        } action: {
                            settingsHeight = $0
                        }
                    }
                    .scrollIndicators(.never)
                    .frame(height: min(settingsHeight, roomForSettings))
                    // Clipped only while it scrolls: a clip at rest would shave the lit edge of the glass cards.
                    .clipShape(.rect(cornerRadius: settingsHeight > roomForSettings ? 20 : 0))
                    if hasNotices {
                        notices.onGeometryChange(for: CGFloat.self) {
                            $0.size.height
                        } action: {
                            noticesHeight = $0
                        }
                    }
                }
            }
            .toggleStyle(RowSwitch())
            .controlSize(.small)
            .buttonBorderShape(.capsule)
            .textFieldStyle(.roundedBorder)
            .frame(width: 280)
            .padding(Self.margin)  // room for the glow of the glass edge
            // `Drop` decides by type, which Device Hub does not.
            .dropDestination(for: URL.self) { urls, _ in
                model.holdPanel = Date().addingTimeInterval(6)
                model.add(urls.map { $0.isFileURL ? $0.path : $0.absoluteString })
                return true
            } isTargeted: {
                dropping = $0
            }
            .overlay {
                if dropping {
                    RoundedRectangle(cornerRadius: 26).strokeBorder(.tint, style: StrokeStyle(lineWidth: 2, dash: [6, 4])).padding(2)
                        .allowsHitTesting(false)
                }
            }
        }
    }

    /// The three groups of settings, named by what they act on. One glass capsule; inside it the chosen one is a
    /// flat tinted pill that slides (glass on glass is unreadable), and it is also bold, so colour is not the only cue.
    private var tabs: some View {
        HStack(spacing: 2) {
            ForEach(physical ? ["simulator", "app"] : ["simulator", "connected", "app"], id: \.self) { id in
                let chosen = shown == id
                let name = physical && id == "simulator" ? "device" : id
                Button {
                    withAnimation(.snappy(duration: 0.25)) { tab = id }
                } label: {
                    HStack(spacing: 4) {
                        if id == "app", let icon = selected?.icon {
                            Image(nsImage: icon).resizable().frame(width: 15, height: 15).clipShape(.rect(cornerRadius: 4))
                                .accessibilityHidden(true)
                        } else {
                            Image(
                                systemName: name == "device"
                                    ? "iphone.gen3" : id == "simulator" ? "iphone" : id == "connected" ? "bolt.horizontal" : "app"
                            )
                            .accessibilityHidden(true)
                        }
                        Text(verbatim: L("panel.tab.\(name)")).lineLimit(1)
                    }
                    .font(.subheadline.weight(chosen ? .semibold : .regular))
                    .foregroundStyle(chosen ? .primary : .secondary)
                    // Each as wide as its own name needs, the spare room shared out: equal thirds cut the longest one short.
                    .fixedSize().frame(maxWidth: .infinity).padding(.vertical, 7)
                    .background {
                        if chosen { Capsule().fill(.tint.opacity(0.28)).matchedGeometryEffect(id: "tab", in: tabSpace) }
                    }
                    .contentShape(.capsule)
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(chosen ? .isSelected : [])
                .help(Text(verbatim: L("panel.tab.\(name)_help")))
            }
        }
        .padding(4)
        .glassEffect(.regular, in: .capsule)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("panel.tabs")
    }

    // MARK: Chosen app

    private var header: some View {
        VStack(spacing: 8) {
            chosen
            if !model.devices.isEmpty {
                Divider()
                // Where the actions go, always in sight: the window in front may be the iPhone's while the panel acts on
                // the simulator, and the panel cannot tell (the window's name needs permission to record the screen).
                Picker("panel.target", selection: $model.target) {
                    Text("panel.target_simulator").tag("")
                    ForEach(model.devices) { Text(verbatim: "\($0.name) · \($0.system)").tag($0.id) }
                }
                .pickerStyle(.menu).font(.caption).help("panel.target_help")
            }
        }
        .padding(10)
        .glassEffect(.regular, in: .rect(cornerRadius: 20))
    }

    private var chosen: some View {
        HStack(spacing: 10) {
            Menu {
                ForEach(model.apps) { app in
                    Button {
                        model.app = app.id
                    } label: {
                        Label {
                            Text(app.name)
                        } icon: {
                            Image(nsImage: app.menuIcon)
                        }
                    }
                }
            } label: {
                HStack(spacing: 10) {
                    Image(nsImage: selected?.icon ?? SimApp.placeholder)
                        .resizable().frame(width: 38, height: 38)
                        .clipShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
                        .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: 4) {
                            Text(selected?.name ?? L("panel.no_app")).font(.headline).lineLimit(1)
                            Image(systemName: "chevron.up.chevron.down").font(.caption2).foregroundStyle(.secondary)
                        }
                        Text(model.device.isEmpty ? L("panel.no_booted_simulator") : model.device)
                            .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                        // State as text, not only as colour.
                        if physical {
                            EmptyView()  // the library never loads there: nothing to be connected
                        } else if outdated {
                            Label("panel.older_library", systemImage: "exclamationmark.arrow.triangle.2.circlepath")
                                .font(.caption2.weight(.medium)).foregroundStyle(.orange).help("panel.older_library_help")
                        } else {
                            Label(
                                model.connected ? "common.connected" : "panel.not_connected",
                                systemImage: model.connected ? "checkmark.circle.fill" : "circle.dashed"
                            )
                            .font(.caption2.weight(.medium)).foregroundStyle(model.connected ? Color.green : Color.secondary)
                        }
                        // A line of its own: beside the name, the system or the state, it cut them short.
                        if let badge = selected?.kind.badge {
                            Text(verbatim: badge).font(.caption2).foregroundStyle(.secondary).help("panel.flutter_help")
                        }
                        if light { Text("panel.services").font(.caption2).foregroundStyle(.secondary) }
                    }
                }
                .contentShape(Rectangle())
            }
            .menuStyle(.button).buttonStyle(.plain)
            .help("panel.choose_the_app_the_panel")
            .accessibilityLabel("panel.chosen_app")
            .accessibilityValue(
                Text(
                    verbatim: [
                        selected?.name ?? L("panel.no_app"), model.device.isEmpty ? L("panel.no_booted_simulator") : model.device,
                        physical ? nil : L(outdated ? "panel.older_library" : model.connected ? "common.connected" : "panel.not_connected"),
                        selected?.kind.badge,
                    ].compactMap { $0 }.joined(separator: ", ")))
            Spacer(minLength: 0)
            if !physical {
                Menu {
                    Button("panel.relaunch_connected", systemImage: "bolt") { model.relaunch() }
                    if model.connected {
                        Button("panel.relaunch_unconnected", systemImage: "bolt.slash") { model.relaunch(connected: false) }
                    }
                    Button("common.copy_connection_code", systemImage: "doc.on.doc") { model.copyConnectionCode() }
                    Divider()
                    Text("panel.connected_camera_network_and_logs")
                    Text("panel.paste_the_code_into_your")
                } label: {
                    Image(systemName: model.connected ? "bolt.fill" : "bolt.slash")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(model.connected ? Color.green : Color.primary)
                        .frame(width: 32, height: 32)
                        .background(.quaternary, in: Circle())
                }
                .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden)
                .help("panel.app_connection_relaunch_it_connected")
                .accessibilityLabel("common.connection")
            }
            let gear = Image(systemName: "gearshape").font(.system(size: 13, weight: .semibold))
                .frame(width: 32, height: 32).background(.quaternary, in: Circle())
            if let pending = model.updater.pending {
                // The dot says there is something; the menu, what.
                Menu {
                    Button(String(format: L("update.to"), pending.version), systemImage: "arrow.down.circle") { model.showPendingUpdate() }
                    Button("menu.settings", systemImage: "gearshape") { model.showSettings() }
                } label: {
                    gear.overlay(alignment: .topTrailing) { Circle().fill(.tint).frame(width: 9, height: 9) }
                }
                .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden)
                .help(String(format: L("update.available"), pending.version))
                .accessibilityLabel(Text(verbatim: L("panel.settings") + ". " + String(format: L("update.available"), pending.version)))
            } else {
                Button {
                    model.showSettings()
                } label: {
                    gear
                }
                .buttonStyle(.plain).help("panel.open_settings_saved_actions_network").accessibilityLabel("panel.settings")
            }
        }
    }

    // MARK: Quick actions

    private var quickActions: some View {
        VStack(spacing: 6) {
            HStack(alignment: .top, spacing: 0) {
                quick("panel.shot", help: "panel.screenshot_to_the_desktop", "camera") { model.screenshot() }
                Spacer(minLength: 0)
                if model.recording != nil {
                    quick("panel.stop", help: "common.stop_recording", "stop.fill", tint: .red) { model.toggleRecording() }
                } else {
                    quick("panel.video", help: "panel.record_a_video_of_the", "record.circle") { model.toggleRecording() }
                }
                Spacer(minLength: 0)
                quick("GIF", help: "panel.record_and_save_as_a", "photo.stack") { model.toggleRecording(gif: true) }
                    .disabled(model.recording != nil)  // it would end the video, and as a video
                Spacer(minLength: 0)
                quick(
                    model.dark ? "panel.dark" : "panel.light",
                    help: model.dark ? "panel.switch_to_light_mode" : "panel.switch_to_dark_mode",
                    "circle.lefthalf.filled", tint: model.dark ? .indigo : nil
                ) { model.setDark(!model.dark) }
                Spacer(minLength: 0)
                quick("panel.monitor", help: "panel.network_requests_and_app_logs", "arrow.up.arrow.down") { model.showNetwork() }
            }
            if model.recording != nil {
                Label("panel.recording_click_the_red_button", systemImage: "record.circle").font(.caption).foregroundStyle(.red)
            } else if !model.busy.isEmpty {
                Text(model.busy).font(.caption).foregroundStyle(.secondary)
            } else if let saved = model.saved {
                HStack(spacing: 6) {
                    Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
                    Text(saved.lastPathComponent).lineLimit(1).truncationMode(.middle)
                    Spacer(minLength: 0)
                    if saved.pathExtension == "mp4" {
                        Button("panel.trim") { model.showTrim(saved) }.buttonStyle(.link).help("panel.trim_help")
                    }
                    Button("panel.show") { NSWorkspace.shared.activateFileViewerSelecting([saved]) }.buttonStyle(.link)
                }
                .font(.caption)
                .padding(.top, 2)
                .contentShape(.rect)
                .draggable(saved)  // straight into a chat, a ticket or Finder
                .help("panel.drag_capture_help")
            }
        }
        .padding(.horizontal, 14).padding(.vertical, 10)
        .frame(maxWidth: .infinity)
        .glassEffect(.regular, in: .rect(cornerRadius: 20))
    }

    /// Round button with its name below: the icon alone was not clear.
    private func quick(
        _ title: LocalizedStringKey, help: LocalizedStringKey, _ symbol: String, tint: Color? = nil,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            VStack(spacing: 4) {
                Image(systemName: symbol).font(.system(size: 15, weight: .medium)).frame(width: 38, height: 38)
                    // Flat fill: the row already sits on its glass card, and glass on glass is unreadable.
                    .background(tint.map { AnyShapeStyle($0) } ?? AnyShapeStyle(.quaternary), in: Circle())
                Text(title).font(.caption2.weight(.medium)).lineLimit(1).fixedSize()
            }
            .frame(width: 46)
            .contentShape(Rectangle())  // the name responds to the click too
        }
        .buttonStyle(.plain)
        .help(help)
        .accessibilityLabel(help)
    }

    // MARK: Settings

    /// Where the simulator is, by its saved name if it has one, and the way to take it off.
    @ViewBuilder private var place: some View {
        if !physical, !model.place.isEmpty {
            let saved = model.actions.first { $0.kind == "location" && !$0.name.isEmpty && Route.isPlace($0.value, model.place) }
            HStack(spacing: 6) {
                Image(systemName: "location.fill").foregroundStyle(.green).accessibilityHidden(true)
                Text(verbatim: String(format: L("panel.place"), saved?.name ?? model.place)).lineLimit(1).truncationMode(.middle)
                Spacer(minLength: 0)
                Button("panel.stop_route", systemImage: "xmark.circle.fill") { model.act("location", "booted", "clear") }
                    .labelStyle(.iconOnly).buttonStyle(.plain).foregroundStyle(.secondary).help("panel.stop_route")
            }
            .font(.caption)
        }
    }

    private var settings: some View {
        let actions = model.actions.filter { $0.offered(to: model.app, physical: physical) }
        return VStack(spacing: 10) {
            if physical {
                card {
                    Label("panel.device_note", systemImage: "iphone.gen3").font(.caption).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            if !actions.isEmpty {
                card {
                    group("common.saved_actions")
                    ForEach(actions) { action in
                        let active = action.kind == "location" && !physical && Route.isPlace(action.value, model.place)
                        Button {
                            model.run(action)
                        } label: {
                            // Verbatim text: it is the user's and may contain % or underscores.
                            Label {
                                Text(verbatim: action.title).lineLimit(1)
                            } icon: {
                                Image(systemName: active ? "checkmark.circle.fill" : action.symbol).foregroundStyle(
                                    active ? .green : .primary)
                            }
                            .frame(maxWidth: .infinity)
                        }
                        .help(Text(verbatim: action.value))
                        .accessibilityAddTraits(active ? .isSelected : [])
                        .contextMenu {
                            if action.kind == "text" {
                                Button("panel.text.copy", systemImage: "doc.on.doc") { model.enter(action, copying: true) }
                            }
                        }
                    }
                    if actions.contains(where: { $0.kind == "location" }) { place }
                }
            }
            if shown == "simulator" {
                card {
                    if !physical {
                        Block("panel.appearance", "textformat.size") {
                            Toggle(
                                "panel.increase_contrast",
                                isOn: Binding(
                                    get: { model.contrast },
                                    set: { model.act("ui", "booted", "increase_contrast", $0 ? "enabled" : "disabled") }))
                            let index = PanelModel.textSizes.firstIndex(of: model.textSize) ?? 3
                            HStack {
                                Text("panel.text_size")
                                Spacer()
                                Text(verbatim: PanelModel.textSizeNames[index]).monospaced().foregroundStyle(.secondary)
                            }
                            Slider(
                                value: Binding(
                                    get: { Double(index) },
                                    set: {
                                        let size = PanelModel.textSizes[Int($0)]
                                        guard size != model.textSize else { return }
                                        model.textSize = size
                                        model.act("ui", "booted", "content_size", size)
                                    }), in: 0...Double(PanelModel.textSizes.count - 1), step: 1
                            )
                            .accessibilityLabel("panel.text_size")
                            .accessibilityValue(PanelModel.textSizeNames[index])
                            HStack {
                                Text("panel.status_bar")
                                Spacer()
                                ControlGroup {
                                    Button("9:41") {
                                        model.act(
                                            "status_bar", "booted", "override", "--time", "9:41", "--batteryState", "charged",
                                            "--batteryLevel", "100", "--wifiBars", "3", "--cellularBars", "4")
                                    }
                                    .help("panel.clean_bar_for_screenshots_9")
                                    Button("panel.real") { model.act("status_bar", "booted", "clear") }
                                        .help("panel.back_to_the_real_status")
                                }
                                .fixedSize()
                            }
                        }
                        Block("panel.accessibility", "accessibility", open: false) {
                            let state = model.hardwareState
                            Toggle(
                                "panel.reduce_motion",
                                isOn: Binding(get: { state.motion }, set: { model.hardware("motion", $0 ? "on" : "off") }))
                            Toggle(
                                "panel.reduce_transparency",
                                isOn: Binding(get: { state.transparency }, set: { model.hardware("transparency", $0 ? "on" : "off") }))
                            Toggle(
                                "panel.button_borders",
                                isOn: Binding(get: { state.borders }, set: { model.hardware("borders", $0 ? "on" : "off") })
                            )
                            Picker("panel.color_filter", selection: Binding(get: { state.filter }, set: { model.hardware("filter", $0) })) {
                                Text("panel.filter.off").tag("off")
                                ForEach(Hardware.filters, id: \.self) { Text(verbatim: L("panel.filter.\($0)")).tag($0) }
                            }
                            .help("panel.color_filter_help")
                        }
                        Block("panel.device", "iphone.gen3", open: false) {
                            HStack {
                                Text("panel.rotate")
                                Spacer()
                                ControlGroup {
                                    Button("panel.rotate_left", systemImage: "rotate.left") { model.hardware("rotate", "left") }.help(
                                        "panel.rotate_left")
                                    Button("panel.rotate_right", systemImage: "rotate.right") { model.hardware("rotate", "right") }.help(
                                        "panel.rotate_right")
                                }
                                .labelStyle(.iconOnly).fixedSize()
                            }
                            Toggle(
                                "panel.biometrics_enrolled",
                                isOn: Binding(
                                    get: { model.hardwareState.enrolled }, set: { model.hardware("biometrics", $0 ? "enroll" : "unenroll") }
                                )
                            )
                            .help("panel.biometrics_help")
                            HStack {
                                Text("panel.biometrics")
                                Spacer()
                                ControlGroup {
                                    Button("panel.biometrics_match") { model.hardware("biometrics", "match") }
                                    Button("panel.biometrics_fail") { model.hardware("biometrics", "fail") }
                                }
                                .fixedSize().disabled(!model.hardwareState.enrolled)
                            }
                        }
                    }
                    Block("panel.links_location", "location", open: physical) {
                        field("common.myapp_path", text: $model.url, button: "panel.open", help: "panel.open_the_link_in_the") {
                            model.act("openurl", "booted", model.url)
                        }
                        HStack {
                            PlaceFields(text: $model.coordinates) { model.setLocation(model.coordinates, speed: speed) }
                            Button("panel.set") { model.setLocation(model.coordinates, speed: speed) }
                                .help("panel.set_the_location_empty_clears")
                        }
                        place
                        Text("panel.speed").font(.caption).foregroundStyle(.secondary)
                        HStack {
                            Picker("panel.speed", selection: $speed) {
                                ForEach(Route.speeds, id: \.id) { Text(LocalizedStringKey($0.key)).tag($0.metersPerSecond) }
                            }
                            .pickerStyle(.segmented).labelsHidden().help("panel.speed_help")
                            if !physical {
                                Menu("panel.routes") {
                                    ForEach(model.scenarios, id: \.self) { name in
                                        Button(name) { model.act("location", "booted", "run", name) }
                                    }
                                    Divider()
                                    Button("panel.stop_route") { model.act("location", "booted", "clear") }
                                }
                                .fixedSize().help("panel.routes_help")
                            }
                        }
                    }
                    wide("panel.compare_design", "square.on.square.dashed") { model.showDesign() }
                        .help("panel.compare_design_help")
                    if !physical {
                        Block("panel.services", "leaf", open: false) {
                            Text("panel.services_about").font(.caption).foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                            if let check = model.servicesCheck, check.off > 0 {
                                Label {
                                    Text(
                                        verbatim: check.running == 0
                                            ? String(format: L("panel.services_on"), check.off)
                                            : String(format: L("panel.services_pending"), check.running))
                                } icon: {
                                    Image(systemName: check.running == 0 ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                                        .foregroundStyle(check.running == 0 ? .green : .orange)
                                }
                                .font(.caption).fixedSize(horizontal: false, vertical: true)
                            }
                            let off = model.servicesDraft ?? model.servicesOff
                            ForEach(Services.groups) { group in
                                Toggle(
                                    isOn: Binding(
                                        get: { !off.contains(group.id) },
                                        set: { model.servicesDraft = $0 ? off.subtracting([group.id]) : off.union([group.id]) })
                                ) {
                                    Label {
                                        Text(verbatim: L("panel.services.\(group.id)"))
                                    } icon: {
                                        Image(systemName: group.icon).frame(width: 18)  // the names line up
                                    }
                                }
                            }
                            HStack {
                                wide("panel.services_light", "leaf") { model.servicesDraft = Services.recommended }
                                    .help("panel.services_light_help")
                                wide("panel.services_all", "checkmark.circle") { model.servicesDraft = [] }
                            }
                            wide("panel.services_apply", "arrow.triangle.2.circlepath") { model.applyServices(off: off) }
                                .disabled((off == model.servicesOff && !model.servicesFailed) || !model.busy.isEmpty)
                        }
                        Block("panel.maintenance", "wrench.and.screwdriver", open: false) {
                            wide("panel.reset_keychain", "key.slash") { model.resetKeychain() }
                                .help("panel.reset_keychain_help")
                            HStack {
                                wide("panel.restart", "arrow.triangle.2.circlepath") { model.shutdown(restart: true) }
                                wide("panel.shutdown", "power") { model.shutdown(restart: false) }
                            }
                        }
                    }
                }
            }
            if shown == "connected" {
                // Three short groups by what they do to the app, each under its heading: one run of controls read as cramped.
                card {
                    if !model.sessions.contains(where: { $0.running && $0.device.isEmpty }) {
                        Label("panel.live_off", systemImage: "bolt.slash").font(.caption).foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                        wide("panel.relaunch_connected", "bolt") { model.relaunch() }
                        Divider()
                    }
                    group("panel.live_receives")
                    row("panel.camera", "video") {
                        Picker("panel.camera", selection: $model.camera) {
                            Text("panel.test_image_with_qr").tag("")
                            ForEach(model.cameras, id: \.id) { Text($0.name).tag($0.id) }
                        }
                    }
                    .help("panel.what_connected_apps_see_as")
                    row("common.network", "network") {
                        Picker("common.network", selection: $model.condition) {
                            ForEach(model.conditions, id: \.id) { Text(verbatim: $0.name).tag($0.id) }
                        }
                    }
                    .help("panel.applies_instantly_to_connected_apps")
                    Divider()
                    group("panel.live_shows")
                    Toggle("panel.slow_animations", isOn: $model.slow)
                        .help("panel.connected_apps_animations_run_five")
                    Toggle("panel.show_touches", isOn: $model.showTouches)
                        .help("panel.show_touches_help")
                    Divider()
                    group("panel.live_send")
                    // Three buttons side by side; separate rather than in a `ControlGroup` because they are not variants of one action.
                    HStack(spacing: 8) {
                        wide("panel.shake", "waveform") { model.shake() }
                            .help("panel.sends_the_shake_gesture_to")
                        wide("panel.memory", "exclamationmark.triangle") { model.memoryWarning() }
                            .help("panel.sends_a_low_memory_warning")
                        wide("common.screen", "viewfinder") {
                            model.monitorTab = "screen"
                            model.showNetwork()
                            model.inspect()
                        }
                        .help("panel.shows_which_controller_or_view")
                    }
                    .lineLimit(1)
                }
            }
            if shown != "simulator", shown != "connected" {
                card {
                    group(selected?.name ?? L("panel.no_app"))
                    if !physical {
                        Block("panel.permissions", "lock.shield", open: false) {
                            Picker("panel.permission", selection: $model.service) {
                                ForEach(PanelModel.services, id: \.id) { Text(LocalizedStringKey($0.name)).tag($0.id) }
                            }
                            .labelsHidden().frame(maxWidth: .infinity)
                            ControlGroup {
                                Button("panel.allow") { model.setPermission("grant") }
                                    .help("panel.grants_the_permission_without_the")
                                Button("panel.deny") { model.setPermission("revoke") }
                                    .help("panel.leaves_it_denied_as_if")
                                Button("panel.reset") { model.setPermission("reset") }
                                    .help("panel.clears_the_decision_the_app")
                            }
                            if !model.permissionNote.isEmpty {
                                Label {
                                    Text(verbatim: model.permissionNote)
                                } icon: {
                                    Image(systemName: "checkmark.circle")
                                }
                                .font(.caption).foregroundStyle(.secondary)
                            }
                            if model.permissionClosed {
                                Text("panel.permission_closed").font(.caption).foregroundStyle(.secondary)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                        }
                        Block("Push", "bell.badge", open: false) {
                            TextEditor(text: $model.push)
                                .font(.caption.monospaced())
                                .scrollContentBackground(.hidden)
                                .padding(4)
                                .frame(height: 64)
                                .background(.quaternary, in: RoundedRectangle(cornerRadius: 8))
                                .accessibilityLabel("common.push_payload_as_json")
                            wide("panel.send_push", "paperplane") { model.actOnApp({ ["push", "booted", $0, "-"] }, stdin: model.push) }
                        }
                    }
                    Block("panel.launch", "arrow.clockwise", open: physical) {
                        TextField("panel.language", text: $language, prompt: Text(verbatim: "es-MX")).help("panel.language_help")
                        TextField("panel.time_zone", text: $zone, prompt: Text(verbatim: "America/Mexico_City")).help(
                            "panel.time_zone_help")
                        wide("panel.relaunch", "arrow.clockwise") { model.relaunch(language: language, zone: zone) }
                            .help(physical ? "panel.relaunch_device_help" : "panel.relaunch_help")
                        HStack(spacing: 6) {
                            if !physical { wide("panel.terminate", "xmark.circle") { model.terminate() }.help("panel.terminate_help") }
                            wide("panel.uninstall", "trash") { model.uninstall() }.help("panel.uninstall_help")
                        }
                        .lineLimit(1)
                    }
                    if !physical { wide("panel.open_data_folder", "folder") { model.openDataFolder() } }
                }
            }
        }
    }

    private var hasNotices: Bool { dropping || !model.dropNote.isEmpty || !model.setupProblems.isEmpty || !model.error.isEmpty }

    /// What the panel has to say, whatever the tab. Outside the scroll of the settings: at its end, with every section
    /// open, an error was cut in half or out of sight.
    private var notices: some View {
        VStack(spacing: 10) {
            if dropping || !model.dropNote.isEmpty {
                card {
                    Label {
                        Text(verbatim: dropping ? L("panel.drop.hint") : model.dropNote)
                    } icon: {
                        Image(systemName: dropping ? "square.and.arrow.down" : "checkmark.circle")
                    }
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
            }
            // What was found wrong with this copy when it opened; the gear's General section says the same.
            if !model.setupProblems.isEmpty {
                card {
                    ForEach(model.setupNotes, id: \.self) { note in
                        Label(note, systemImage: "exclamationmark.triangle.fill").font(.caption).foregroundStyle(.orange)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
            if !model.error.isEmpty {
                card {
                    HStack(alignment: .top) {
                        Label(model.error, systemImage: "exclamationmark.triangle.fill").font(.caption).foregroundStyle(.red)
                            .lineLimit(10).fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                        Button {
                            model.error = ""
                        } label: {
                            Image(systemName: "xmark").font(.caption).padding(4).contentShape(.rect)
                        }
                        .buttonStyle(.plain).foregroundStyle(.secondary)
                        .help("crash.dismiss").accessibilityLabel("crash.dismiss")
                    }
                }
            }
        }
    }

    /// One glass card per group. Inside it the controls stay flat: glass on glass is unreadable.
    func card<Content: View>(@ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 12) { content() }
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .glassEffect(.regular, in: .rect(cornerRadius: 20))
    }

    /// Group heading: what the controls below affect.
    func group(_ title: String) -> some View {
        Text(LocalizedStringKey(title)).textCase(.uppercase).font(.caption2.weight(.semibold)).foregroundStyle(.secondary)
            .accessibilityAddTraits(.isHeader)
    }

    /// One-line setting: icon and name on the left, picker on the right.
    private func row<Control: View>(_ title: String, _ symbol: String, @ViewBuilder control: () -> Control) -> some View {
        HStack {
            Label(LocalizedStringKey(title), systemImage: symbol).font(.callout.weight(.semibold)).symbolRenderingMode(.hierarchical)
                .fixedSize()
            // The picker takes the remaining width and truncates its text if it does not fit; with a fixed size it overflowed the card.
            control().labelsHidden().frame(maxWidth: .infinity, alignment: .trailing)
        }
    }

    /// Full-width button, so the buttons do not each end up a different size.
    func wide(_ title: LocalizedStringKey, _ symbol: String, action: @escaping () -> Void) -> some View {
        // Each as wide as its own name needs, the spare room shared out: equal thirds cut the longest name short.
        Button(action: action) { Label(title, systemImage: symbol).lineLimit(1).fixedSize().frame(maxWidth: .infinity) }
    }

    private func field(
        _ prompt: LocalizedStringKey, text: Binding<String>, button: LocalizedStringKey, help: LocalizedStringKey,
        action: @escaping () -> Void
    ) -> some View {
        HStack {
            TextField(prompt, text: text).onSubmit(action).accessibilityLabel(help)
            Button(button, action: action).help(help)
        }
    }
}
