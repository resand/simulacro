import SwiftUI

/// Settings ▸ About: which Simulacro this is, what changed in it and under what terms.
struct AboutSection: View {
    let model: PanelModel

    var body: some View {
        Section {
            HStack(spacing: 14) {
                Image(nsImage: NSApp.applicationIconImage).resizable().frame(width: 56, height: 56).accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text(verbatim: "Simulacro").font(.title2.weight(.semibold))
                    Text("about.what").foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        Section {
            LabeledContent("about.version") {
                HStack {
                    Text(verbatim: Version.number).textSelection(.enabled)
                    Button("update.menu") { model.checkForUpdates() }
                }
            }
            if let built = Version.built {
                LabeledContent("about.built") { Text(built, format: .dateTime.day().month().year().hour().minute()) }
            }
            LabeledContent(L("about.for_a_report")) {
                Button("about.copy", systemImage: "doc.on.doc") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(Version.report, forType: .string)
                }
                .labelStyle(.iconOnly).help("about.copy")
            }
        }
        Section {
            LabeledContent("about.changes") { Button("about.see") { model.showNews() } }
            document("about.license", "LICENSE")
        } footer: {
            Text("about.local")
        }
    }

    /// A text that travels inside the app, opened with whatever the Mac opens it with.
    @ViewBuilder private func document(_ title: LocalizedStringKey, _ name: String) -> some View {
        if let file = Bundle.main.url(forResource: name, withExtension: nil) {
            LabeledContent(title) {
                Button("about.open") {
                    // A copy: one saved by accident inside the app would break its signature. Named as text because the
                    // license has no extension, and with none the Mac does not know what opens it.
                    let copy = FileManager.default.temporaryDirectory.appendingPathComponent("Simulacro \(name).txt")
                    try? FileManager.default.removeItem(at: copy)  // the one from the last time, if any
                    guard (try? FileManager.default.copyItem(at: file, to: copy)) != nil else { return NSSound.beep() }
                    NSWorkspace.shared.open(copy)
                }
            }
        }
    }
}
