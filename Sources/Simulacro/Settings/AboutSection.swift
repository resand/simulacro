import SwiftUI

/// Settings ▸ About: which Simulacro this is, what changed in it and under what terms.
struct AboutSection: View {
    let model: PanelModel
    /// "" · "working" · "done": reading how everything is takes a moment.
    @State private var copying = ""
    @AppStorage("update.auto") private var looks = true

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
                    if let pending = model.updater.pending {
                        Button(String(format: L("update.to"), pending.version)) { model.showPendingUpdate() }
                    } else {
                        Button("update.menu") { model.checkForUpdates() }
                    }
                }
            }
            Toggle("update.auto_title", isOn: $looks).help("update.auto_help")
            if let built = Version.built {
                LabeledContent("about.built") { Text(built, format: .dateTime.day().month().year().hour().minute()) }
            }
        }
        Section {
            LabeledContent("about.log") {
                Button("about.show_log") { NSWorkspace.shared.activateFileViewerSelecting([Log.file]) }
            }
            LabeledContent("about.for_a_report") {
                if copying == "working" { ProgressView().controlSize(.small) }
                Button(
                    LocalizedStringKey(copying == "done" ? "about.copied" : "about.copy_diagnosis"),
                    systemImage: copying == "done" ? "checkmark" : "doc.on.doc"
                ) { copy() }
                .disabled(copying == "working")
            }
        } footer: {
            Text("about.log_footer")
        }
        Section {
            LabeledContent("about.changes") { Button("about.see") { model.showNews() } }
            document("about.license", "LICENSE")
        } footer: {
            Text("about.local")
        }
    }

    /// Which Simulacro this is, how everything is (as `simulacro status` says it) and the end of the log.
    private func copy() {
        copying = "working"
        Task {
            let checks = await blocking { Status.all(open: true).map(Status.line) }
            let text = ([Version.report, ""] + checks + ["", Log.tail()]).joined(separator: "\n")
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(text, forType: .string)
            copying = "done"
            try? await Task.sleep(for: .seconds(3))
            if copying == "done" { copying = "" }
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
