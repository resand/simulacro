import SwiftUI

/// Looking for a new version: what it brings and one button, which turns into its progress. Closing the window does not
/// stop a download: the menu says that it goes on.
struct UpdateView: View {
    let model: PanelModel
    private var updater: Updater { model.updater }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 14) {
                Image(nsImage: NSApp.applicationIconImage).resizable().frame(width: 56, height: 56).accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text(verbatim: title).font(.title2.weight(.semibold))
                    Text(verbatim: String(format: L("update.yours"), Version.short)).foregroundStyle(.secondary)
                }
                Spacer()
            }
            .padding(20).accessibilityElement(children: .combine)
            Divider()
            middle.frame(maxWidth: .infinity, maxHeight: .infinity)
            Divider()
            footer.padding(16).frame(maxWidth: .infinity, minHeight: 64)
        }
        .frame(minWidth: 520, minHeight: 420)
        .background(.windowBackground)
    }

    private var title: String {
        guard let release = updater.release, updater.step != .current else { return "Simulacro" }
        return String(format: L("update.available"), release.version)
    }

    @ViewBuilder private var middle: some View {
        if updater.step == .checking {
            ProgressView("update.checking")
        } else if updater.step == .current {
            ContentUnavailableView {
                Label("update.current", systemImage: "checkmark.circle")
            } description: {
                Text("update.current_help")
            } actions: {
                Button("news.menu") { model.showNews() }
            }
        } else if let release = updater.release {
            // The notes are written as the changelog is, and read the same way.
            let changes = Changelog.parse("## [\(release.version)]\n" + release.notes).first
            List { if let changes { ReleaseChanges(release: changes) } }
        } else if case .failed(let problem) = updater.step {
            ContentUnavailableView("update.failed", systemImage: "wifi.exclamationmark", description: Text(verbatim: problem.text))
        }
    }

    @ViewBuilder private var footer: some View {
        switch updater.step {
        case .checking: Color.clear.frame(height: 1)
        case .current:
            HStack {
                Spacer()
                Button("update.again") { updater.check() }
            }
        case .available:
            HStack(spacing: 12) {
                Text(updater.official ? "update.how" : "update.built_by_hand").font(.callout).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer()
                Button("update.later") { model.updateWindow?.close() }.keyboardShortcut(.cancelAction)
                if updater.official {
                    Button("update.install") { model.installUpdate() }.buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction)
                } else {
                    pageButton
                }
            }
        case .downloading(let bytes):
            let size = updater.release?.size ?? 1
            HStack(spacing: 12) {
                ProgressView(value: Double(min(bytes, size)), total: Double(size)) {
                    Text("update.downloading")
                } currentValueLabel: {
                    Text(verbatim: String(format: L("update.of"), Self.size(bytes), Self.size(size))).monospacedDigit()
                }
                Button("common.cancel") { updater.cancel() }.keyboardShortcut(.cancelAction)
            }
        case .verifying: ProgressView { Text("update.verifying") }.progressViewStyle(.linear)
        case .installing: ProgressView { Text("update.installing") }.progressViewStyle(.linear)
        case .failed(let problem):
            HStack(spacing: 12) {
                if updater.release != nil {
                    Label(problem.text, systemImage: "exclamationmark.triangle").font(.callout)
                        .fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
                }
                Spacer()
                pageButton
                Button("update.retry") { if updater.release == nil { updater.check() } else { model.installUpdate() } }
                    .keyboardShortcut(.defaultAction)
            }
        }
    }

    private var pageButton: some View { Button("update.page") { NSWorkspace.shared.open(Update.page) } }

    private static func size(_ bytes: Int64) -> String { ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file) }
}
