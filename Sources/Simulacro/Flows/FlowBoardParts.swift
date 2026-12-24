import SwiftUI

/// What VoiceOver reads on a screen, outlined over its screenshot. Solid where it has something to say, dashed
/// where it does not or something else needs review: the stroke tells them apart, not only the colour.
struct FlowOutlines: View {
    let found: FlowMap.Detail
    let screen: CGSize
    let scale: CGFloat

    var body: some View {
        let flagged = Set(Audit.issues(found.elements).map(\.frame))
        let shown = found.elements.filter { element in
            // A container the size of the screen says nothing and would cover the rest.
            guard element.accessible != false, let rect = Audit.rect(element.frame) else { return false }
            return rect.width * rect.height < screen.width * screen.height * 0.8
        }
        return ZStack(alignment: .topLeading) {
            ForEach(shown) { element in
                let rect = Audit.rect(element.frame) ?? .zero
                let bad = element.label.isEmpty || flagged.contains(element.frame)
                Rectangle()
                    .strokeBorder(bad ? Color.red : Color.green, style: StrokeStyle(lineWidth: 1.5, dash: bad ? [4, 3] : []))
                    .background((bad ? Color.red : Color.green).opacity(0.08))
                    .frame(width: max(rect.width * scale, 2), height: max(rect.height * scale, 2))
                    .offset(x: rect.minX * scale, y: rect.minY * scale)
                    .help(
                        Text(
                            verbatim: [
                                element.label.isEmpty ? L("flows.no_label") : element.label, element.identifier, element.traits ?? "",
                            ]
                            .filter { !$0.isEmpty }.joined(separator: "\n")))
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }
}

/// A loose note: a paper-coloured slip with a strip to grab it by, anywhere on the board.
struct FlowSticky: View {
    let model: PanelModel
    let note: FlowMap.Sticky
    let zoom: Double
    /// The board's drag in course: the slip moves with it before its place is saved.
    @Binding var drag: (image: String, by: CGSize)?

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Image(systemName: "line.3.horizontal").frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
                    .gesture(
                        DragGesture(minimumDistance: 1, coordinateSpace: .global)
                            .onChanged { drag = ("note:" + note.id, $0.translation) }
                            .onEnded { value in
                                drag = nil
                                let place = CGPoint(
                                    x: max(note.x * zoom + value.translation.width, 0), y: max(note.y * zoom + value.translation.height, 0))
                                model.setSticky(note.id) { ($0.x, $0.y) = (place.x / zoom, place.y / zoom) }
                            }
                    )
                    .help("flows.sticky_drag").accessibilityHidden(true)
                Button("flows.sticky_remove", systemImage: "xmark") { model.setSticky(note.id, nil) }
                    .labelStyle(.iconOnly).buttonStyle(.borderless).help("flows.sticky_remove")
            }
            .font(.caption).opacity(0.6)
            TextField(
                "flows.sticky",
                text: Binding(get: { note.text }, set: { text in model.setSticky(note.id, undoable: false) { $0.text = text } }),
                axis: .vertical
            )
            .textFieldStyle(.plain).font(.callout).lineLimit(2...12)
            .onKeyPress(.return, phases: .down, action: noteNewLine)
        }
        .padding(8).frame(width: 190)
        // Paper stays paper in light and dark: the ink is fixed too, so the text never fades into it.
        .foregroundStyle(.black).tint(.black)
        .background(Color(red: 1, green: 0.9, blue: 0.5), in: RoundedRectangle(cornerRadius: 6))
        .environment(\.colorScheme, .light)
        .shadow(color: .black.opacity(0.3), radius: 5, y: 2)
    }
}

/// Shift-Return in a note is a new line where the cursor is (plain Return ends the note, as in any field).
@MainActor func noteNewLine(_ press: KeyPress) -> KeyPress.Result {
    guard press.modifiers.contains(.shift), let editor = NSApp.keyWindow?.firstResponder as? NSTextView else { return .ignored }
    editor.insertNewlineIgnoringFieldEditor(nil)
    return .handled
}

/// One section of the details column: a plain card whose title row folds it, and that remembers how it was left.
struct FlowFold<Content: View>: View {
    let title: String
    let copy: String
    @AppStorage private var open: Bool
    @State private var copied = false
    @ViewBuilder let content: Content

    init(title: String, key: String, open: Bool, copy: String, @ViewBuilder content: () -> Content) {
        self.title = title
        self.copy = copy
        _open = AppStorage(wrappedValue: open, "flows.open.\(key)")
        self.content = content()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Button {
                    withAnimation(.smooth(duration: 0.2)) { open.toggle() }
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "chevron.right").font(.caption.weight(.semibold)).rotationEffect(.degrees(open ? 90 : 0))
                            .foregroundStyle(.secondary)
                        Text(verbatim: title).font(.subheadline.weight(.semibold))
                        Spacer(minLength: 0)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                if !copy.isEmpty {
                    // The tick says it was copied: the clipboard gives no sign of its own.
                    Button("flows.copy_section", systemImage: copied ? "checkmark" : "doc.on.doc") {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(copy, forType: .string)
                        copied = true
                        Task {
                            try? await Task.sleep(for: .seconds(1.5))
                            copied = false
                        }
                    }
                    .labelStyle(.iconOnly).buttonStyle(.borderless).contentTransition(.symbolEffect(.replace))
                    .help("flows.copy_section_help")
                }
            }
            if open { VStack(alignment: .leading, spacing: 6) { content }.transition(.opacity) }
        }
        .padding(10).frame(maxWidth: .infinity, alignment: .leading)
        .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 10))
    }
}
