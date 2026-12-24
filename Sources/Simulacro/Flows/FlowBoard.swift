import SwiftUI

/// The flow as a board: the screens it goes through, large, each with a ring where a step tapped it and a line
/// from there to the screen that tap led to. A screen the flow comes back to is one card, so going back and forth
/// reads as lines between two screens, not as a row of copies. Screens start in a row and can be dragged
/// anywhere; the lines follow, and go around a screen that is in the way. Under each one, its steps as written,
/// each with a note, which is the comment above that step in the text.
struct FlowBoard: View {
    @Bindable var model: PanelModel
    let cards: [FlowMap.Card]
    @AppStorage("flows.zoom") private var zoom = 1.0
    /// The screen being dragged on the board, and how far.
    @State private var drag: (image: String, by: CGSize)?
    /// The screen moved last: where two overlap, it is the one on top.
    @State private var front: String?
    /// A screen the flow comes back to is one card; off, every step has its own.
    @AppStorage("flows.distinct") private var distinct = true
    /// Outlines of the accessibility elements over each screenshot.
    @AppStorage("flows.marks") private var marks = false
    /// The details column, and the screen it is about.
    @AppStorage("flows.details") private var details = false
    /// Width of the details column: its edge is dragged, and double-clicked to go back.
    @AppStorage("flows.details_width") private var detailsWidth = 340.0
    @State private var detailsStart: Double?
    /// How far the board is scrolled: a new note lands in the corner in view.
    @State private var scrolled = CGPoint.zero
    /// Dragging the empty board moves it, as a canvas does: where the board was when the drag began.
    @State private var position = ScrollPosition()
    @State private var panStart: CGPoint?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.undoManager) private var undoManager

    var body: some View {
        let layout = FlowBoardLayout(
            cards, signatures: model.flowSignatures, pictures: model.flowImages.mapValues(\.size), distinct: distinct, zoom: zoom,
            drag: drag)
        let stickies = model.flowMap?.stickies ?? []
        func spot(_ note: FlowMap.Sticky) -> CGPoint {
            let by = drag?.image == "note:" + note.id ? drag?.by ?? .zero : .zero
            return CGPoint(x: max(note.x * zoom + by.width, 0), y: max(note.y * zoom + by.height, 0))
        }
        let most = layout.members.values.map(\.count).max() ?? 1
        let extent = CGSize(
            width: max(layout.nodes.map { layout.screen($0).maxX }.max() ?? 0, (stickies.map { spot($0).x }.max() ?? 0) + 200),
            height: max(
                (layout.nodes.map { layout.screen($0).maxY }.max() ?? 0) + 60 + CGFloat(most) * 70,
                (stickies.map { spot($0).y }.max() ?? 0) + 160))
        let chosen = layout.nodes.first { layout.shot($0).image == model.flowSelected }
        // While the flow runs, the stop its current step belongs to: the board follows it.
        let running =
            model.flowRunning
            ? FlowMap.runningStop(step: model.flowStep, steps: Flow.steps(model.flowText), lines: layout.stops.map(\.card.line)) : nil
        let now = running.map { layout.screen(layout.screenOf[$0]) }
        return HStack(spacing: 0) {
            ScrollView([.horizontal, .vertical]) {
                ZStack(alignment: .topLeading) {
                    ForEach(layout.nodes, id: \.self) { node in card(node, in: layout) }
                    ForEach(stickies) { note in
                        FlowSticky(model: model, note: note, zoom: zoom, drag: $drag).offset(x: spot(note).x, y: spot(note).y).zIndex(3)
                    }
                    ForEach(layout.edges, id: \.step) { edge in
                        let line = layout.line(edge.step, lane: edge.lane)
                        line.path
                            .stroke(
                                .tint,
                                style: StrokeStyle(lineWidth: 1.5, lineCap: .round, lineJoin: .round, dash: line.tapped ? [] : [4, 4])
                            )
                            .allowsHitTesting(false).accessibilityHidden(true).zIndex(2)
                    }
                    if let running, let now {
                        // "Here": a frame around the screen the step is on, with a word (not colour alone), that glides
                        // from screen to screen, and a ripple where that step taps.
                        RoundedRectangle(cornerRadius: 14 * zoom + 5).strokeBorder(.tint, lineWidth: 3)
                            .shadow(color: Color.accentColor.opacity(0.7), radius: 10)
                            .overlay(alignment: .top) {
                                Label("flows.running_here", systemImage: "play.fill").font(.caption.weight(.bold)).foregroundStyle(.white)
                                    .padding(.horizontal, 9).padding(.vertical, 4).background(.tint, in: Capsule())
                                    .fixedSize().offset(y: -13)
                            }
                            .frame(width: now.width + 10, height: now.height + 10).position(x: now.midX, y: now.midY)
                            .allowsHitTesting(false).zIndex(3)
                            .accessibilityElement().accessibilityLabel("flows.running_here")
                            .accessibilityValue(Text(verbatim: model.flowStepText))
                        if let point = layout.touch(running), !reduceMotion {
                            Circle().strokeBorder(.tint, lineWidth: 2).frame(width: 20, height: 20)
                                .phaseAnimator([false, true]) { ring, grown in
                                    ring.scaleEffect(grown ? 2.6 : 1).opacity(grown ? 0 : 0.9)
                                } animation: { _ in
                                    .easeOut(duration: 1.1)
                                }
                                .position(point).allowsHitTesting(false).accessibilityHidden(true).zIndex(2)
                        }
                    }
                    // Where each step tapped, with the step's number: the same number as in the list under the screen.
                    ForEach(layout.stops.indices, id: \.self) { index in
                        if let point = layout.touch(index) {
                            Text(verbatim: "\(index + 1)").font(.caption2.weight(.bold)).monospacedDigit().foregroundStyle(.white)
                                .frame(width: 20, height: 20).background(Circle().fill(.tint)).overlay(
                                    Circle().strokeBorder(.white, lineWidth: 1.5)
                                )
                                .shadow(color: .black.opacity(0.4), radius: 2).position(point)
                                .allowsHitTesting(false).accessibilityHidden(true).zIndex(2)
                        }
                    }
                }
                // Room to spare past the last screen and note, so there is always somewhere to drag one to.
                .frame(width: extent.width + 900, height: extent.height + 600, alignment: .topLeading)
                .animation(reduceMotion ? nil : .smooth(duration: 0.45), value: running)
                .padding(28)
                .background {
                    Color.clear.contentShape(Rectangle()).pointerStyle(.grabIdle)
                        .gesture(
                            DragGesture(minimumDistance: 2, coordinateSpace: .global)
                                .onChanged { value in
                                    let start = panStart ?? scrolled
                                    panStart = start
                                    position.scrollTo(
                                        point: CGPoint(
                                            x: max(start.x - value.translation.width, 0), y: max(start.y - value.translation.height, 0)))
                                }
                                .onEnded { _ in panStart = nil }
                        )
                        .accessibilityHidden(true)
                }
            }
            .scrollPosition($position)
            // The board brings the running step's screen into view; between steps it stays wherever it is dragged.
            .onChange(of: running) {
                guard let now, panStart == nil else { return }
                let target = CGPoint(x: max(now.minX - 90, 0), y: max(now.minY - 110, 0))
                if reduceMotion {
                    position.scrollTo(point: target)
                } else {
                    withAnimation(.smooth(duration: 0.5)) { position.scrollTo(point: target) }
                }
            }
            // `@Sendable`: tied to no thread, so it is safe wherever SwiftUI reads the scroll geometry from.
            .onScrollGeometryChange(for: CGPoint.self) { @Sendable geometry in
                geometry.contentOffset
            } action: { _, offset in
                scrolled = offset
            }
            .gesture(MagnifyGesture().onEnded { zoom = min(max(zoom * $0.magnification, 0.4), 2) })
            .overlay(alignment: .bottomTrailing) { controls(layout, stickies: stickies.count) }
            if details {
                // ponytail: fixed bounds, not measured against the window; measure it if a narrow window hides the board.
                Divider().overlay {
                    Color.clear.frame(width: 11).contentShape(Rectangle())
                        .pointerStyle(.columnResize)
                        .gesture(
                            DragGesture(minimumDistance: 1, coordinateSpace: .global)
                                .onChanged { value in
                                    let start = detailsStart ?? detailsWidth
                                    detailsStart = start
                                    detailsWidth = min(max(start - value.translation.width, 260), 760)
                                }
                                .onEnded { _ in detailsStart = nil }
                        )
                        .onTapGesture(count: 2) { detailsWidth = 340 }
                        .help("monitor.resize_columns")
                        .accessibilityElement().accessibilityLabel("monitor.resize_columns")
                        .accessibilityAdjustableAction { detailsWidth = min(max(detailsWidth + ($0 == .increment ? 40 : -40), 260), 760) }
                }
                FlowDetails(model: model, node: chosen, layout: layout).frame(width: min(max(detailsWidth, 260), 760))
            }
        }
        .background(.quaternary.opacity(0.3), in: RoundedRectangle(cornerRadius: 10))
        .clipShape(RoundedRectangle(cornerRadius: 10))
        .accessibilityLabel("flows.map")
    }

    /// One screen: its name, its screenshot (grab it to move it, click it for its details) and its steps.
    private func card(_ node: Int, in layout: FlowBoardLayout) -> some View {
        let image = layout.shot(node).image
        let width = layout.widths[node]
        let notes = Flow.notes(model.flowText)
        let found = model.flowDetails[image]
        let arrived = (layout.members[node] ?? []).compactMap { model.boardDetail(of: layout.stops[$0]) }
        let calls = arrived.flatMap(\.calls).count
        let issues = found.map { Audit.issues($0.elements).count } ?? 0
        return VStack(alignment: .leading, spacing: 8) {
            VStack(alignment: .leading, spacing: 8) {
                Text(verbatim: model.boardName(node, in: layout)).font(.callout.weight(.semibold)).lineLimit(1).truncationMode(.tail)
                    .frame(width: width, height: FlowBoardLayout.header - 8, alignment: .bottomLeading)
                Group {
                    if let picture = model.flowImages[image] {
                        Image(nsImage: picture).resizable()
                    } else {
                        Rectangle().fill(.quaternary)
                    }
                }
                .frame(width: width, height: layout.height)
                .overlay {
                    if marks, let found, layout.sizes[node].width > 0 {
                        FlowOutlines(found: found, screen: layout.sizes[node], scale: width / layout.sizes[node].width)
                    }
                }
                .clipShape(RoundedRectangle(cornerRadius: 14 * zoom))
                .overlay(
                    RoundedRectangle(cornerRadius: 14 * zoom)
                        .strokeBorder(
                            model.flowSelected == image && details ? AnyShapeStyle(.tint) : AnyShapeStyle(.quaternary),
                            lineWidth: model.flowSelected == image && details ? 2 : 1)
                )
                .shadow(color: .black.opacity(drag?.image == image ? 0.5 : 0.25), radius: 8, y: 3)
                .accessibilityLabel(Text(verbatim: model.boardName(node, in: layout)))
            }
            .contentShape(Rectangle())
            .onTapGesture {
                model.flowSelected = image
                details = true
            }
            .gesture(
                DragGesture(minimumDistance: 3, coordinateSpace: .global)
                    .onChanged { drag = (image, $0.translation) }
                    .onEnded { value in
                        drag = nil
                        front = image
                        let place = layout.origin(node, moved: value.translation)
                        model.placeShot(image, x: place.x / zoom, y: place.y / zoom)
                    }
            )
            .help("flows.drag_help")
            ForEach(layout.members[node] ?? [], id: \.self) { index in
                let line = layout.stops[index].card.line
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    if let line {
                        Text(verbatim: "\(index + 1)").font(.caption.weight(.bold)).monospacedDigit()
                            .padding(.horizontal, 6).padding(.vertical, 1).background(.tint.opacity(0.25), in: .capsule)
                            .help(Text(verbatim: String(format: L("flows.line"), line)))
                    }
                    // A button, so the details can be reached from the keyboard and with VoiceOver: the picture takes only clicks.
                    Button {
                        model.flowSelected = image
                        details = true
                    } label: {
                        Text(verbatim: model.boardTitle(index, in: layout)).font(.callout).lineLimit(1).truncationMode(.middle)
                    }
                    .buttonStyle(.plain).help(Text(verbatim: layout.shot(index).text))
                }
                if let line {
                    TextField(
                        "flows.note",
                        text: Binding(
                            get: { notes[line] ?? "" },
                            set: { model.flowText = Flow.setNote(model.flowText, line: line, note: $0) }),
                        axis: .vertical
                    )
                    .textFieldStyle(.plain).font(.callout).lineLimit(1...5)
                    .onKeyPress(.return, phases: .down, action: noteNewLine)
                    .padding(8).background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 8))
                    .help("flows.note_help")
                }
            }
            if calls + issues > 0 {
                Label(String(format: L("flows.summary"), calls, issues), systemImage: "info.circle")
                    .font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
        }
        .frame(width: width, alignment: .leading)
        .offset(x: layout.origin(node).x, y: layout.origin(node).y + FlowBoardLayout.lift)
        .zIndex(drag?.image == image ? 1 : front == image ? 0.5 : 0)
    }

    /// The board's own controls, in a glass capsule over its corner.
    private func controls(_ layout: FlowBoardLayout, stickies: Int) -> some View {
        HStack(spacing: 10) {
            Toggle("flows.distinct", systemImage: distinct ? "rectangle.fill.on.rectangle.fill" : "rectangle.on.rectangle", isOn: $distinct)
                .help("flows.distinct_help")
            Toggle("flows.marks", systemImage: marks ? "accessibility.fill" : "accessibility", isOn: $marks).help("flows.marks_help")
            Toggle("flows.details", systemImage: details ? "info.circle.fill" : "info.circle", isOn: $details).help("flows.details_help")
            Divider().frame(height: 14)
            if layout.nodes.contains(where: { layout.shot($0).px != nil }) {
                Button("flows.tidy", systemImage: "rectangle.split.3x1") { model.placeShot(nil) }.help("flows.tidy_help")
            }
            Button("flows.sticky_add", systemImage: "note.text.badge.plus") {
                let count = Double(stickies % 6) * 16  // not exactly on top of the last one
                model.setSticky(
                    UUID().uuidString, { _ in },
                    at: CGPoint(x: (max(scrolled.x, 0) + 30) / zoom + count, y: (max(scrolled.y, 0) + 30) / zoom + count))
            }
            .help("flows.sticky_add")
            Divider().frame(height: 14)
            // The window's own undo stack, so ⌘Z and ⇧⌘Z work as anywhere on the Mac; the buttons are for the pointer.
            Button("flows.undo", systemImage: "arrow.uturn.backward") { undoManager?.undo() }
                .keyboardShortcut("z").help("flows.undo")
            Button("flows.redo", systemImage: "arrow.uturn.forward") { undoManager?.redo() }
                .keyboardShortcut("z", modifiers: [.command, .shift]).help("flows.redo")
            Divider().frame(height: 14)
            Button("flows.zoom_out", systemImage: "minus") { zoom = max(zoom - 0.15, 0.4) }.help("flows.zoom_out")
            Text(verbatim: "\(Int((zoom * 100).rounded())) %").font(.caption).monospacedDigit().frame(width: 44)
            Button("flows.zoom_in", systemImage: "plus") { zoom = min(zoom + 0.15, 2) }.help("flows.zoom_in")
        }
        .labelStyle(.iconOnly).toggleStyle(.button).buttonStyle(.borderless).padding(.horizontal, 12).padding(.vertical, 6)
        .glassEffect(.regular, in: .capsule).padding(12)
        .task(id: undoManager.map(ObjectIdentifier.init)) { model.boardUndo = undoManager }
    }
}
