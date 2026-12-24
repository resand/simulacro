import SwiftUI

/// The columns of the monitor that fold away, in the View menu with the keys Xcode uses for its own: ⌘0 the one on the
/// left, ⌥⌘0 the one on the right. Always enabled: the menu does not follow the tab on show (it kept the state it
/// started with), so the tab is looked at when the key is pressed, and one without that column does nothing.
struct PanelCommands: Commands {
    let model: PanelModel
    @AppStorage("monitor.sidebar") private var sidebar = true
    @AppStorage("activity.details") private var activityDetails = true
    @AppStorage("flows.details") private var flowDetails = false

    /// The tabs with a list on the left.
    static let left: Set<String> = ["requests", "flows"]

    var body: some Commands {
        CommandGroup(replacing: .sidebar) {
            Button("monitor.toggle_sidebar") {
                guard Self.left.contains(model.monitorTab) else { return }
                withAnimation(.smooth(duration: 0.25)) { sidebar.toggle() }
            }
            .keyboardShortcut("0")
            Button("monitor.toggle_details") {
                withAnimation(.smooth(duration: 0.25)) {
                    switch model.monitorTab {
                    case "activity": activityDetails.toggle()
                    case "flows": flowDetails.toggle()
                    default: break
                    }
                }
            }
            .keyboardShortcut("0", modifiers: [.command, .option])
        }
    }

    /// What a button that folds a column says on hover, with its keys.
    static func help(_ key: String, _ keys: String) -> Text { Text(verbatim: "\(L(key)) (\(keys))") }
}
