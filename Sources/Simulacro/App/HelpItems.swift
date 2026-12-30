import SwiftUI

/// What changed, and the way to the project on GitHub: in the menu bar's menu and in Help. The links only open the
/// browser, and carry nothing about this Mac or its apps.
struct HelpItems: View {
    let model: PanelModel
    private static let project = "https://github.com/resand/simulacro"

    var body: some View {
        Button("news.menu", systemImage: "sparkles") { model.showNews() }
        Button("menu.report", systemImage: "exclamationmark.bubble") { open("/issues/new/choose") }
        Button("menu.star", systemImage: "star") { open("") }
    }

    private func open(_ page: String) {
        if let url = URL(string: Self.project + page) { NSWorkspace.shared.open(url) }
    }
}
