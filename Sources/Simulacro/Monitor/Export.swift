import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// Something a tab can hand over: as text for the clipboard, or as a file.
struct Exported {
    /// The file name to suggest, without its extension.
    let name: String
    var type = UTType.plainText
    /// About how many bytes, when it can be known before writing it.
    var size = 0
    /// Called away from the main thread: a thousand requests with their bodies take a while.
    let contents: @Sendable () throws -> Data
}

extension Exported {
    init(_ name: String, size: Int = 0, text: @escaping @Sendable () -> String) {
        self.init(name: name, size: size) { Data(text().utf8) }
    }
}

/// Copies and saves for every tab of the monitor, so that all of them do it the same way.
@Observable @MainActor final class Exporter {
    /// Text editors and chats choke on more than this pasted at once.
    nonisolated static let mostCopied = 5_000_000
    /// For a moment after copying: the button says it with a checkmark.
    private(set) var copied = false
    /// What was asked to be copied and is too much for the clipboard; the window asks whether to save it instead.
    var tooBig: Exported?

    func copy(_ what: Exported) async {
        guard what.size <= Self.mostCopied else {
            tooBig = what
            return
        }
        switch await Self.write(what) {
        case .failure(let error): NSAlert(error: error).runModal()
        case .success(let data) where data.count > Self.mostCopied:
            tooBig = Exported(name: what.name, type: what.type, size: data.count) { data }
        case .success(let data):
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(String(decoding: data, as: UTF8.self), forType: .string)
            copied = true
            try? await Task.sleep(for: .seconds(1.5))
            copied = false
        }
    }

    /// Asks where, and writes the file.
    func save(_ what: Exported) async {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [what.type]
        panel.nameFieldStringValue = what.name + "." + (what.type.preferredFilenameExtension ?? "txt")
        guard panel.runModal() == .OK, let url = panel.url else { return }
        let failure = await blocking { () -> Error? in
            do { try what.contents().write(to: url, options: .atomic) } catch { return error }
            // Only the user can read it: it can carry the same tokens as the session.
            try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
            return nil
        }
        if let failure { NSAlert(error: failure).runModal() }
    }

    private static func write(_ what: Exported) async -> Result<Data, Error> { await blocking { Result { try what.contents() } } }
}

/// The button to copy or save what a tab shows. In the window's toolbar, in the same place and with the same words in
/// every tab that has something to hand over; a tab adds its own formats under them.
struct ExportMenu<More: View>: View {
    let exporter: Exporter
    let enabled: Bool
    /// Says how much goes, when it is not simply everything on show.
    var title = ""
    var copyName: LocalizedStringKey = "monitor.copy_text"
    /// What the text holds, and what the file does when it is not the same.
    let help: LocalizedStringKey
    var fileHelp: LocalizedStringKey?
    let text: () -> Exported
    var file: (() -> Exported)?
    @ViewBuilder let more: () -> More

    var body: some View {
        Menu("monitor.export", systemImage: exporter.copied ? "checkmark" : "square.and.arrow.up") {
            Section(title) {
                Button(copyName, systemImage: "doc.on.doc") { run(text()) { await exporter.copy($0) } }.help(help)
                Button("monitor.save_text", systemImage: "square.and.arrow.down") { run((file ?? text)()) { await exporter.save($0) } }
                    .help(fileHelp ?? help)
            }
            more()
        }
        .menuIndicator(.hidden).disabled(!enabled).help("monitor.export_help")
    }

    private func run(_ what: Exported, _ work: @escaping (Exported) async -> Void) { Task { await work(what) } }
}

extension ExportMenu where More == EmptyView {
    init(
        exporter: Exporter, enabled: Bool, copyName: LocalizedStringKey = "monitor.copy_text", help: LocalizedStringKey,
        fileHelp: LocalizedStringKey? = nil, text: @escaping () -> Exported, file: (() -> Exported)? = nil
    ) {
        self.init(
            exporter: exporter, enabled: enabled, copyName: copyName, help: help, fileHelp: fileHelp, text: text, file: file
        ) {}
    }
}

extension PanelModel {
    /// "Shop-requests-2026-12-30-101500": of the session on show, since it began; or of the chosen app, as it is `now`.
    func exportName(_ what: String, now: Bool = false) -> String {
        let name = now ? apps.first { $0.id == app }?.name : session?.name
        return "\(name ?? "Simulacro")-\(what)-\(Simctl.stamp(now ? Date() : session?.start ?? Date()))"
    }
}
