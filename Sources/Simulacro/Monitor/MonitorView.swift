import AVFoundation
import ServiceManagement
import SwiftUI
import UniformTypeIdentifiers

/// The monitor window. It uses the system's pieces (toolbar, sidebar, search), which in macOS 26
/// are already glass, instead of drawing glass by hand.
struct MonitorView: View {
    @Bindable var model: PanelModel
    @Namespace private var tabSpace
    /// The list on the left of Network and Flows, and the details column on the right of Flows.
    @AppStorage("monitor.sidebar") private var sidebar = true
    @AppStorage("flows.details") private var flowDetails = false
    /// Whether the names of all the tabs fit. If they do not, the toolbar takes the tabs away: only the chosen one keeps its name.
    @State private var wide = true
    static let tabs: [(id: String, name: String, symbol: String)] = [
        ("activity", "activity.title", "clock.arrow.circlepath"), ("requests", "common.requests", "arrow.up.arrow.down"),
        ("logs", "common.logs", "text.alignleft"),
        ("screen", "common.screen", "viewfinder"), ("data", "common.data", "cylinder.split.1x2"),
        ("flows", "flows.title", "point.topleft.down.to.point.bottomright.curvepath"), ("memory", "memory.title", "memorychip"),
        ("info", "appinfo.title", "info.circle"),  // what the app is, not what it does: always the last
    ]

    var body: some View {
        VStack(spacing: 0) {
            // Activity has the crash as its last row, with this same card as its detail.
            if let crash = model.crash, let url = model.session?.url, !model.crashHidden.contains(url), model.monitorTab != "activity" {
                // Above every tab: the app is gone, and that explains whatever the tab below shows or no longer shows.
                CrashCard(crash: crash, place: model.crashPlace) { _ = model.crashHidden.insert(url) }
                    .transition(.move(edge: .top).combined(with: .opacity))
            }
            NoticeBar(model: model)
            Group {
                switch model.monitorTab {
                case "activity": ActivityView(model: model)
                case "logs": ConsoleView(model: model)
                case "screen": ScreenView(model: model)
                case "data": DefaultsView(model: model)
                case "flows": FlowsView(model: model)
                case "info": AppInfoView(model: model)
                case "memory": MemoryView(model: model)
                default: NetworkView(model: model)
                }
            }
        }
        .animation(.smooth(duration: 0.3), value: model.crash)
        .sheet(isPresented: $model.comparing) { CompareView(model: model) }
        .toolbar {
            ToolbarItem(placement: .navigation) {
                // As in Xcode: the list on the left folds away to leave the room to what is being looked at.
                if PanelCommands.left.contains(model.monitorTab) {
                    Button("monitor.toggle_sidebar", systemImage: "sidebar.left") {
                        withAnimation(.smooth(duration: 0.25)) { sidebar.toggle() }
                    }
                    .help(PanelCommands.help("monitor.toggle_sidebar", "⌘0"))
                }
            }
            ToolbarItem(placement: .navigation) {
                Menu {
                    Picker("monitor.session", selection: $model.pinned) {
                        Text("monitor.follow_the_latest_session").tag(URL?.none)
                        Divider()
                        ForEach(model.sessions) { Text($0.title).tag(URL?.some($0.url)) }
                    }
                    .pickerStyle(.inline)
                    Divider()
                    // The other runs of the same app, newest first: what changed between that one and this one.
                    let others = model.sessions.filter { $0.app == model.session?.app && $0.url != model.session?.url }
                    Menu("monitor.compare_with", systemImage: "arrow.left.arrow.right") {
                        ForEach(others.prefix(20)) { other in Button(other.title) { model.compare(with: other) } }
                    }
                    .disabled(others.isEmpty)
                    Button("monitor.show_file_in_finder", systemImage: "folder") {
                        if let url = model.session?.url { NSWorkspace.shared.activateFileViewerSelecting([url]) }
                    }
                    Button("monitor.delete_this_session", systemImage: "trash") {
                        if let session = model.session { model.askToDelete([session]) }
                    }
                    Button("monitor.delete_all_saved_sessions", systemImage: "trash.slash") { model.askToDelete(model.sessions) }
                } label: {
                    // Only the name: with the times the toolbar did not fit and the tabs went to the overflow menu. The times are in the menu.
                    Label(
                        model.session?.name ?? model.apps.first { $0.id == model.app }?.name ?? L("monitor.no_sessions"),
                        systemImage: model.session == nil
                            ? "bolt.slash"
                            : model.session?.running == true
                                ? "dot.radiowaves.left.and.right" : model.crash != nil ? "exclamationmark.octagon" : "clock"
                    )
                    .labelStyle(.titleAndIcon)
                }
                .help("monitor.each_run_of_a_connected")
            }
            ToolbarItem(placement: .principal) {
                // Our own tabs, not a segmented picker: the system's draws the name alone, never an icon beside it.
                // The toolbar already puts its glass behind the item; the chosen tab is a plain pill that slides.
                HStack(spacing: 2) {
                    ForEach(Self.tabs.filter { model.monitorTabs.contains($0.id) }, id: \.id) { tab in
                        let chosen = model.monitorTab == tab.id
                        Button {
                            withAnimation(.snappy(duration: 0.25)) { model.monitorTab = tab.id }
                        } label: {
                            Group {
                                if wide || chosen {
                                    Label(LocalizedStringKey(tab.name), systemImage: tab.symbol).labelStyle(.titleAndIcon)
                                } else {
                                    Label(LocalizedStringKey(tab.name), systemImage: tab.symbol).labelStyle(.iconOnly)
                                }
                            }
                            .lineLimit(1).fixedSize()
                            .font(.subheadline.weight(chosen ? .semibold : .regular))
                            .foregroundStyle(chosen ? .primary : .secondary)
                            .padding(.horizontal, wide ? 11 : 8).padding(.vertical, 6)
                            .background {
                                if chosen { Capsule().fill(.tint.opacity(0.28)).matchedGeometryEffect(id: "tab", in: tabSpace) }
                            }
                            .contentShape(.capsule)
                        }
                        .buttonStyle(.plain).accessibilityAddTraits(chosen ? .isSelected : []).help(LocalizedStringKey(tab.name))
                        // ⌘1 to ⌘8, in the order they are in; each keeps its own when others are hidden.
                        .keyboardShortcut(KeyEquivalent(Character("\((Self.tabs.firstIndex { $0.id == tab.id } ?? 0) + 1)")))
                    }
                }
                .padding(.horizontal, 3)
                .accessibilityElement(children: .contain).accessibilityLabel("common.view")
            }
            ToolbarItemGroup(placement: .primaryAction) {
                if model.monitorTab == "flows" {
                    Button("monitor.toggle_details", systemImage: "sidebar.right") {
                        withAnimation(.smooth(duration: 0.25)) { flowDetails.toggle() }
                    }
                    .help(PanelCommands.help("monitor.toggle_details", "⌥⌘0"))
                }
                if model.target.isEmpty {
                    Menu {
                        Picker("monitor.simulated_network", selection: $model.condition) {
                            ForEach(model.conditions, id: \.id) { Text(verbatim: $0.name).tag($0.id) }
                        }
                        .pickerStyle(.inline)
                    } label: {
                        Label("monitor.simulated_network", systemImage: model.condition.isEmpty ? "wifi" : "wifi.exclamationmark")
                    }
                    .help("monitor.simulated_network_for_connected_apps")
                }
                // It only empties those two lists, so it only exists there: a greyed-out trash on Flows read as "delete this flow".
                if ["requests", "logs", "activity"].contains(model.monitorTab) {
                    Button("monitor.clear", systemImage: "trash") { model.clearView() }
                        .help("monitor.clears_requests_and_logs_from")
                }
            }
        }
        // Measured with eight tabs, a session with a long name and every button: 1,220 with names, 900 without.
        .onGeometryChange(for: Bool.self) {
            $0.size.width >= 1260
        } action: {
            wide = $0
        }
        .frame(minWidth: 900, minHeight: 480)
    }
}
