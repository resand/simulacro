import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// Foldable card of the detail; remembers whether it was left open (per name, not per request).
struct Card<Content: View>: View {
    let name: String
    let count: Int?
    let value: String
    @AppStorage private var open: Bool
    @ViewBuilder let content: Content

    init(_ name: String, count: Int? = nil, open: Bool = true, copying value: String, @ViewBuilder content: () -> Content) {
        self.name = name
        self.count = count
        self.value = value
        _open = AppStorage(wrappedValue: open, "network.open.\(name)")
        self.content = content()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 6) {
                Button {
                    open.toggle()
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "chevron.right").font(.caption.weight(.semibold)).rotationEffect(.degrees(open ? 90 : 0))
                            .foregroundStyle(.secondary)
                        Text(LocalizedStringKey(name)).font(.subheadline.weight(.semibold))
                        if let count { Text("\(count)").font(.caption.monospacedDigit()).foregroundStyle(.secondary) }
                        Spacer()
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                if !value.isEmpty {
                    Button("monitor.copy", systemImage: "doc.on.doc") {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(value, forType: .string)
                    }
                    .buttonStyle(.borderless).controlSize(.small)
                }
            }
            if open { content }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.background.secondary, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
    }
}

/// What the panel says, said here too: with the monitor or Settings in front the panel is hidden, and an action that
/// failed looked like one that did nothing.
struct NoticeBar: View {
    @Bindable var model: PanelModel

    var body: some View {
        if !model.error.isEmpty || !model.dropNote.isEmpty {
            HStack(alignment: .firstTextBaseline) {
                let failed = !model.error.isEmpty
                Label(failed ? model.error : model.dropNote, systemImage: failed ? "exclamationmark.triangle.fill" : "checkmark.circle")
                    .foregroundStyle(failed ? AnyShapeStyle(.red) : AnyShapeStyle(.secondary))
                    .lineLimit(6).fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
                Spacer(minLength: 0)
                if failed {
                    Button("crash.dismiss", systemImage: "xmark") { model.error = "" }
                        .labelStyle(.iconOnly).buttonStyle(.borderless).help("crash.dismiss")
                }
            }
            .font(.callout).padding(.horizontal, 16).padding(.vertical, 8)
            .background(.background.secondary)
        }
    }
}

/// What a tab shows while it has nothing: why, and the one thing to do about it. Network, Logs, Inspector and
/// Data are all fed by the connected app, so the first question is always whether there is one.
struct ConnectHint: View {
    @Bindable var model: PanelModel
    let icon: String
    let title: LocalizedStringKey
    /// What to say once the app is connected and there is still nothing.
    let waiting: String
    /// Something this tab can still do without a connected app, said under the reason.
    var also = ""
    var refresh: (() -> Void)?

    @MainActor static func state(_ model: PanelModel) -> String {
        state(app: model.app, physical: !model.target.isEmpty, connected: model.runningSession != nil)
    }

    nonisolated static func state(app: String, physical: Bool, connected: Bool) -> String {
        app.isEmpty ? "no_app" : connected ? "waiting" : physical ? "device" : "not_connected"
    }

    var body: some View {
        let state = Self.state(model)
        ContentUnavailableView {
            Label {
                // A key put together at run time is not translated by `Text` itself.
                if state == "waiting" { Text(title) } else { Text(verbatim: L("monitor.empty.\(state)")) }
            } icon: {
                Image(systemName: state == "waiting" ? icon : "bolt.slash")
            }
        } description: {
            Text(verbatim: state == "waiting" ? waiting : L("monitor.empty.\(state)_help") + (also.isEmpty ? "" : "\n" + also))
        } actions: {
            if state == "not_connected" {
                Button("panel.relaunch_connected", systemImage: "bolt") { model.relaunch() }
                    .buttonStyle(.glassProminent).help("monitor.empty.relaunch_help")
            } else if state == "device" {
                Button("panel.relaunch", systemImage: "arrow.clockwise") { model.relaunch() }
                    .buttonStyle(.glassProminent).help("panel.relaunch_device_help")
            } else if state == "waiting", let refresh {
                Button("monitor.refresh", systemImage: "arrow.clockwise", action: refresh).buttonStyle(.glass)
            }
        }
    }
}

extension Dictionary where Key == String, Value == String {
    /// HTTP headers are case-insensitive.
    func value(_ header: String) -> String? { first { $0.key.caseInsensitiveCompare(header) == .orderedSame }?.value }
}

extension View {
    /// The control bar of a monitor tab: one floating glass capsule over the content, with plain controls inside
    /// (glass on glass does not read). Used with `safeAreaBar`, so what scrolls under it is blurred by the system.
    ///
    /// When the bar does not fit its column (a narrow window, a wide detail next to it), its buttons keep their symbol
    /// and lose their name, and nothing wraps: squeezed, a label broke into one letter per line and the capsule grew
    /// into a blob over the list (user screenshot, 2026-12-19).
    func glassBar() -> some View {
        ViewThatFits(in: .horizontal) {
            self
            labelStyle(.iconOnly)
        }
        .glassCapsule()
    }

    /// The capsule alone, for a bar that has its own ways of getting narrower.
    func glassCapsule() -> some View {
        lineLimit(1)
            .buttonStyle(.borderless)
            .padding(.horizontal, 14).padding(.vertical, 7)
            .glassEffect(.regular, in: .capsule)
            .padding(.horizontal, 10).padding(.vertical, 8)
    }
}

/// The crash that ended the session being viewed: what happened, where in the app's code, and the stack on demand.
/// A plain tinted card, not glass: it is content. The state is said with an icon and words, never the colour alone.
struct CrashCard: View {
    let crash: Crash
    let place: Source.Location?
    /// Nil where the card is the thing being looked at (the detail of Activity), not a notice over something else.
    var dismiss: (() -> Void)?
    @State private var open: Bool
    @State private var copied = false

    init(crash: Crash, place: Source.Location?, open: Bool = false, dismiss: (() -> Void)? = nil) {
        self.crash = crash
        self.place = place
        self.dismiss = dismiss
        _open = State(initialValue: open)
    }

    var body: some View {
        // In a narrow column the buttons go under the words instead of squeezing them.
        let layout =
            dismiss == nil
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 8)) : AnyLayout(HStackLayout(alignment: .firstTextBaseline, spacing: 8))
        VStack(alignment: .leading, spacing: 8) {
            layout {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Image(systemName: "exclamationmark.octagon.fill").foregroundStyle(.red)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(
                            String(
                                format: L("crash.title"),
                                crash.at.formatted(
                                    date: Calendar.current.isDateInToday(crash.at) ? .omitted : .abbreviated, time: .standard))
                        ).font(.headline)
                        Text(verbatim: crash.headline).textSelection(.enabled).lineLimit(open ? nil : 2)
                        Text(verbatim: crash.detail.isEmpty ? crash.kind : "\(crash.kind) · \(crash.detail)")
                            .font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
                    }
                    Spacer(minLength: 12)
                }
                HStack(spacing: 8) {
                    if let place {
                        Button {
                            Source.open(place)
                        } label: {
                            Label(
                                "\((place.file as NSString).lastPathComponent):\(place.line)",
                                systemImage: "chevron.left.forwardslash.chevron.right")
                        }
                        .help("crash.open_code")
                    }
                    Button(open ? "crash.hide_stack" : "crash.show_stack", systemImage: open ? "chevron.up" : "chevron.down") {
                        withAnimation(.smooth(duration: 0.25)) { open.toggle() }
                    }
                    .help("crash.stack_help")
                    Button("crash.copy", systemImage: copied ? "checkmark" : "doc.on.doc") {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(crash.text(location: place), forType: .string)
                        copied = true
                        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { copied = false }
                    }
                    .labelStyle(.iconOnly).help("crash.copy_help").accessibilityLabel("crash.copy")
                    if let report = crash.report {
                        Button("crash.show_report", systemImage: "folder") { NSWorkspace.shared.activateFileViewerSelecting([report]) }
                            .labelStyle(.iconOnly).help("crash.show_report").accessibilityLabel("crash.show_report")
                    }
                    if let dismiss {
                        Button("crash.dismiss", systemImage: "xmark", action: dismiss)
                            .labelStyle(.iconOnly).help("crash.dismiss").accessibilityLabel("crash.dismiss")
                    }
                }
            }
            if open {
                ScrollView {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(crash.thrown ? "crash.exception_stack" : "crash.thread_stack").font(.caption).foregroundStyle(.secondary)
                        ForEach(Array(crash.frames.prefix(Crash.shown).enumerated()), id: \.offset) { _, frame in
                            HStack(alignment: .firstTextBaseline, spacing: 8) {
                                Text(verbatim: frame.image).foregroundStyle(.secondary).frame(width: 170, alignment: .leading).lineLimit(1)
                                // The app's own frames in bold: weight, not colour, tells them from the system's.
                                Text(verbatim: frame.symbol).fontWeight(frame.own ? .semibold : .regular).lineLimit(1).truncationMode(
                                    .middle)
                            }
                            .font(.caption.monospaced()).help(frame.symbol)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading).textSelection(.enabled)
                }
                .frame(maxHeight: dismiss == nil ? 420 : 220)
            }
        }
        .buttonStyle(.borderless)
        .padding(12)
        .background(.red.opacity(0.1), in: .rect(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(.red.opacity(0.35)))
        .padding(.horizontal, dismiss == nil ? 0 : 12).padding(.top, dismiss == nil ? 0 : 8).padding(.bottom, dismiss == nil ? 0 : 4)
        .accessibilityElement(children: .contain)
    }
}

/// Copies a text when pressed and says so with a tick. What it shows, if anything, is part of the button.
struct CopyButton<Shown: View>: View {
    let text: String
    let help: LocalizedStringKey
    @ViewBuilder let shown: Shown
    @State private var copied = false

    var body: some View {
        Button {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(text, forType: .string)
            AccessibilityNotification.Announcement(L("monitor.copied")).post()
            copied = true
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { copied = false }
        } label: {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                shown
                Image(systemName: copied ? "checkmark" : "doc.on.doc").font(.caption)
                    .foregroundStyle(copied ? AnyShapeStyle(.green) : AnyShapeStyle(.secondary)).frame(width: 14)
            }
            .contentShape(.rect)
        }
        .buttonStyle(.plain).help(help).accessibilityLabel(Text(help)).accessibilityValue(Text(verbatim: text))
    }
}
