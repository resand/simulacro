import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// What is on the connected app's screen right now: controllers or SwiftUI view, and the accessibility
/// elements with their identifier. It is a snapshot: ask again with Refresh.
struct ScreenView: View {
    @Bindable var model: PanelModel
    private var filter: String { model.filters.screen.text }
    private var onlyIdentified: Bool { model.filters.screen.onlyIdentified }
    /// The right column as a picture of the screen with its elements outlined, instead of as a list.
    @AppStorage("screen.visual") private var visual = false
    @State private var picked: ScreenInfo.Element.ID?
    /// Width of the left column: the bar between the two is dragged, and double-clicked to go back.
    @AppStorage("screen.split") private var split = 460.0
    @State private var splitStart: Double?
    @State private var total: CGFloat = 1100
    private var leftWidth: CGFloat { min(max(split, 250), max(total - 300, 250)) }

    private var elements: [ScreenInfo.Element] {
        (model.screen?.elements ?? []).filter {
            (!onlyIdentified || !$0.identifier.isEmpty)
                && (filter.isEmpty || $0.identifier.localizedCaseInsensitiveContains(filter)
                    || $0.label.localizedCaseInsensitiveContains(filter))
        }
    }

    var body: some View {
        Group {
            if model.screen != nil || model.touch != nil {
                // Two columns: what the screen is made of (and what was touched) on the left, its elements on the right.
                // An HStack with our own bar to drag, not HSplitView: that one hid the first rows under the top bar.
                HStack(spacing: 0) {
                    List {
                        if let touch = model.touch { touched(touch) }
                        if let screen = model.screen {
                            heading { Text("monitor.controllers_outermost_first") }
                            Section {
                                ForEach(screen.controllers) { controller in
                                    // Same drawing as the view hierarchy: arrow and indent per level, short name, the full one on hover.
                                    HStack(spacing: 6) {
                                        if controller.depth > 0 {
                                            Image(systemName: "arrow.turn.down.right").font(.caption2).foregroundStyle(.tertiary)
                                                .padding(.leading, CGFloat(controller.depth - 1) * 14).accessibilityHidden(true)
                                        }
                                        Text(
                                            verbatim: controller.view
                                                ?? CodeRef(name: controller.name, own: false, image: nil, base: nil, address: nil).short
                                        )
                                        .font(.callout.monospaced().weight(.semibold))
                                        .foregroundStyle(
                                            controller.view != nil || !controller.name.hasPrefix("SwiftUI.") ? .primary : .secondary)
                                        if controller.view != nil {
                                            Text(verbatim: "SwiftUI").font(.caption2.weight(.semibold)).foregroundStyle(.blue)
                                        }
                                        if !controller.title.isEmpty { Text(verbatim: "“\(controller.title)”").foregroundStyle(.secondary) }
                                        Text(verbatim: L("monitor.how.\(controller.how)")).font(.caption2).padding(.horizontal, 5)
                                            .background(
                                                .quaternary, in: .capsule)
                                    }
                                    .lineLimit(1).truncationMode(.middle).textSelection(.enabled)
                                    .listRowSeparator(.hidden)
                                    .help(Text(verbatim: controller.name))
                                }
                            }
                            let issues = Audit.issues(screen.elements) + model.contrastIssues
                            heading { Text(verbatim: String(format: L("monitor.audit_count"), issues.count)).help("monitor.audit_help") }
                            Section {
                                if issues.isEmpty {
                                    Label("monitor.audit_clean", systemImage: "checkmark.circle").foregroundStyle(.secondary)
                                }
                                ForEach(issues) { issue in
                                    HStack(alignment: .firstTextBaseline, spacing: 10) {
                                        Image(systemName: "exclamationmark.triangle").foregroundStyle(.orange).accessibilityHidden(true)
                                        Text(verbatim: issue.element).font(.callout.monospaced())
                                            .frame(width: 140, alignment: .leading).lineLimit(1).truncationMode(.middle).textSelection(
                                                .enabled)
                                        Text(
                                            verbatim: L("monitor.audit.\(issue.kind)")
                                                + (issue.measure.isEmpty ? "" : " · " + issue.measure)
                                        ).lineLimit(1).frame(
                                            maxWidth: .infinity, alignment: .leading)
                                        Text(verbatim: issue.frame).font(.caption.monospaced()).foregroundStyle(.secondary)
                                    }
                                }
                            }
                        }
                    }
                    .frame(width: leftWidth)
                    // The line stays one point wide; what is grabbed is a wider clear strip over it.
                    Divider().overlay {
                        Color.clear.frame(width: 11).contentShape(Rectangle())
                            .pointerStyle(.columnResize)
                            .gesture(
                                DragGesture(minimumDistance: 1, coordinateSpace: .global)
                                    .onChanged { value in
                                        let start = splitStart ?? Double(leftWidth)
                                        splitStart = start
                                        split = min(max(start + value.translation.width, 250), max(Double(total) - 300, 250))
                                    }
                                    .onEnded { _ in splitStart = nil }
                            )
                            .onTapGesture(count: 2) { split = 460 }
                            .help("monitor.resize_columns")
                            .accessibilityElement().accessibilityLabel("monitor.resize_columns")
                            .accessibilityAdjustableAction { split = Double(leftWidth) + ($0 == .increment ? 40 : -40) }
                    }
                    .zIndex(1)
                    if visual, let shot = model.screenShot, let screen = model.screen {
                        picture(shot, of: screen).frame(minWidth: 300, maxWidth: .infinity)
                    } else {
                        List {
                            if model.screen != nil {
                                heading { Text(verbatim: String(format: L("monitor.accessibility_elements_count"), elements.count)) }
                                Section {
                                    ForEach(elements) { element in
                                        HStack(alignment: .firstTextBaseline, spacing: 10) {
                                            Text(verbatim: element.identifier.isEmpty ? "—" : element.identifier).font(
                                                .callout.monospaced()
                                            )
                                            .foregroundStyle(element.identifier.isEmpty ? .tertiary : .primary)
                                            .frame(width: 220, alignment: .leading).lineLimit(1).truncationMode(.middle).textSelection(
                                                .enabled)
                                            Text(verbatim: element.value.isEmpty ? element.label : "\(element.label) = \(element.value)")
                                                .lineLimit(1).frame(maxWidth: .infinity, alignment: .leading)
                                            Text(verbatim: element.frame).font(.caption.monospaced()).foregroundStyle(.secondary)
                                            if !element.identifier.isEmpty {
                                                Button("monitor.copy_identifier", systemImage: "doc.on.doc") { copy(element.identifier) }
                                                    .labelStyle(.iconOnly).buttonStyle(.borderless)
                                                    .help("monitor.copy_identifier")
                                            }
                                        }
                                        // A click shows its code on the left: no need for the mode that holds touches back.
                                        .contentShape(.rect)
                                        .onTapGesture {
                                            picked = element.id
                                            if let rect = Audit.rect(element.frame) { model.inspectPoint(rect.midX, rect.midY) }
                                        }
                                        .listRowBackground(element.id == picked ? Color.accentColor.opacity(0.2) : nil)
                                        .help("monitor.click_element_help")
                                        .accessibilityAddTraits(.isButton)
                                    }
                                }
                            }
                        }
                        .frame(minWidth: 300, maxWidth: .infinity)
                    }
                }
                .onGeometryChange(for: CGFloat.self) {
                    $0.size.width
                } action: {
                    total = $0
                }
                // What is on show is of the screen before: said, and not clickable, until the new one is here.
                .opacity(model.readingAnother ? 0.25 : 1)
                .allowsHitTesting(!model.readingAnother)
                .overlay { if model.readingAnother { reading.transition(.opacity) } }
            } else if model.readings > 0 {
                reading
            } else {
                ConnectHint(
                    model: model, icon: "rectangle.dashed", title: "monitor.no_screen_data",
                    waiting: model.screenNote.isEmpty ? L("monitor.press_refresh_with_the_connected") : model.screenNote
                ) { model.inspect() }
            }
        }
        .animation(.smooth(duration: 0.2), value: model.readingAnother)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .searchable(text: $model.filters.screen.text, prompt: "monitor.filter_by_identifier_or_label")
        .safeAreaBar(edge: .top, spacing: 0) {  // the system blurs what scrolls under it
            HStack {
                Button("monitor.refresh", systemImage: "arrow.clockwise") { model.refreshInspector() }
                    .help("monitor.asks_the_app_again_what")
                // Always in its place, so the buttons after it do not move each time.
                ProgressView().controlSize(.small).opacity(model.readings > 0 ? 1 : 0)
                    .help("monitor.reading_screen").accessibilityLabel(Text("monitor.reading_screen"))
                    .accessibilityHidden(model.readings == 0)
                // Inside the glass bar a button toggle has no border: the icon, not only the tint, says it is on.
                Toggle(
                    "monitor.inspect_on_tap", systemImage: model.inspecting ? "checkmark.circle.fill" : "hand.tap", isOn: $model.inspecting
                )
                .toggleStyle(.button)
                .help("monitor.while_on_what_you_tap")
                Toggle("monitor.visual", systemImage: visual ? "rectangle.dashed.badge.record" : "rectangle.dashed", isOn: $visual)
                    .toggleStyle(.button).help("monitor.visual_help")
                Toggle("monitor.only_with_identifier", isOn: $model.filters.screen.onlyIdentified)
                if !model.screenNote.isEmpty, model.screen != nil {
                    Text(model.screenNote).font(.caption).foregroundStyle(.orange).lineLimit(1)
                }
                Spacer()
                if let screen = model.screen {
                    Text(Date(timeIntervalSince1970: screen.time).formatted(date: .omitted, time: .standard)).foregroundStyle(.secondary)
                }
            }
            .glassBar()
        }
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                ExportMenu(
                    exporter: model.exporter, enabled: model.screen != nil, help: "monitor.screen_copy_help",
                    text: {
                        let screen = model.screen
                        return Exported(model.exportName("screen", now: true)) { screen?.text ?? "" }
                    })
            }
        }
        .scrollEdgeEffectStyle(.hard, for: .top)
        // The reading follows the app: moving to another screen refreshes it without pressing Refresh. At once when the
        // app says it changed screens, and every second and a half for what changes within one.
        .onChange(of: model.events.last { $0.event.kind == "screen" }?.time) { model.inspectIfChanged() }
        .task {
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(1.5))
                if model.monitorWindow?.isVisible == true { model.inspectIfChanged() }  // closed, the view goes on living
            }
        }
    }

    private var reading: some View {
        VStack(spacing: 12) {
            ProgressView().controlSize(.large)
            Text("monitor.reading_screen").font(.title3).foregroundStyle(.secondary)
        }
        .padding(24).background(.background, in: .rect(cornerRadius: 16))
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    /// The screen as a picture with what VoiceOver reads outlined: solid green where there is a label, dashed red
    /// where one is missing or something needs a look. Clicking picks the smallest element under the pointer.
    private func picture(_ shot: CGImage, of screen: ScreenInfo) -> some View {
        let issues = Audit.issues(screen.elements) + model.contrastIssues
        let flagged = Dictionary(grouping: issues, by: \.frame)
        let read = elements.filter { $0.accessible != false }.compactMap { element in Audit.rect(element.frame).map { (element, $0) } }
        let widest = screen.elements.compactMap { Audit.rect($0.frame)?.maxX }.max() ?? 1
        // Points across the screen: the screenshot is in pixels, two or three to a point.
        let points = Double(shot.width) / min(3, max(1, (Double(shot.width) / max(widest, 1)).rounded()))
        let chosen = read.first { $0.0.id == picked }?.0
        return VStack(spacing: 10) {
            GeometryReader { space in
                let scale = min(space.size.width / points, space.size.height / (points * Double(shot.height) / Double(shot.width)))
                let size = CGSize(width: points * scale, height: points * scale * Double(shot.height) / Double(shot.width))
                ZStack(alignment: .topLeading) {
                    Image(decorative: shot, scale: 1).resizable().frame(width: size.width, height: size.height)
                    ForEach(read, id: \.0.id) { element, rect in
                        let bad = element.label.isEmpty || flagged[element.frame] != nil
                        let on = element.id == picked
                        Rectangle()
                            .strokeBorder(
                                bad ? Color.red : Color.green, style: StrokeStyle(lineWidth: on ? 3 : 1.5, dash: bad ? [4, 3] : [])
                            )
                            .background(on ? Color.accentColor.opacity(0.25) : .clear)
                            .frame(width: max(rect.width * scale, 2), height: max(rect.height * scale, 2))
                            .offset(x: rect.minX * scale, y: rect.minY * scale)
                    }
                }
                .frame(width: size.width, height: size.height)
                .clipShape(RoundedRectangle(cornerRadius: 12))
                .contentShape(Rectangle())
                .onTapGesture { place in
                    let point = CGPoint(x: place.x / scale, y: place.y / scale)
                    let hit = read.filter { $0.1.contains(point) }.min { $0.1.width * $0.1.height < $1.1.width * $1.1.height }
                    picked = hit?.0.id
                    // Its code too, on the left: the same as tapping it with "Inspect on tap", without the mode.
                    if let hit { model.inspectPoint(hit.1.midX, hit.1.midY) }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .accessibilityLabel("monitor.visual")
            }
            // What was clicked: how VoiceOver reads it and what there is to fix.
            VStack(alignment: .leading, spacing: 4) {
                if let chosen {
                    Text(verbatim: chosen.label.isEmpty ? L("flows.no_label") : chosen.label).font(.headline)
                        .foregroundStyle(chosen.label.isEmpty ? AnyShapeStyle(.red) : AnyShapeStyle(.primary))
                    Text(verbatim: [chosen.identifier, chosen.traits ?? "", chosen.frame].filter { !$0.isEmpty }.joined(separator: " · "))
                        .font(.caption.monospaced()).foregroundStyle(.secondary).textSelection(.enabled)
                    ForEach(flagged[chosen.frame] ?? []) { issue in
                        Label {
                            Text(verbatim: L("monitor.audit.\(issue.kind)") + (issue.measure.isEmpty ? "" : " (\(issue.measure))"))
                        } icon: {
                            Image(systemName: "exclamationmark.triangle")
                        }
                        .font(.callout).foregroundStyle(.orange)
                    }
                } else {
                    Text(verbatim: String(format: L("monitor.visual_summary"), read.count, issues.count)).font(.callout)
                    Text("monitor.visual_hint").font(.caption).foregroundStyle(.secondary)
                }
            }
            .padding(10).frame(maxWidth: .infinity, minHeight: 64, alignment: .topLeading)
            .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 10))
        }
        .padding(14).padding(.top, 44)
    }

    /// The last thing touched with "Inspect on Tap" on.
    @AppStorage("section.monitor.view_hierarchy") private var treeOpen = true

    @ViewBuilder private func touched(_ touch: TouchInfo) -> some View {
        let whole = model.touchWhole
        heading {
            HStack {
                Text(
                    verbatim: whole
                        ? L("monitor.this_screen_code")
                        : String(format: L(model.touchClicked ? "monitor.what_you_picked" : "monitor.what_you_touched"), touch.point)
                )
                .help("monitor.this_screen_code_help")
                Spacer()
                Button("monitor.copy", systemImage: "doc.on.doc") { copy(touch.text({ model.sources[$0] }, mentions: model.mentions)) }
                    .buttonStyle(.borderless)
            }
        }
        Section {
            if !whole {
                LabeledContent("monitor.element") {
                    Text(
                        verbatim: [touch.identifier, touch.label, touch.control].compactMap { $0 }.filter { !$0.isEmpty }.joined(
                            separator: " · ")
                    )
                    .textSelection(.enabled)
                }
            }
            // First, because in SwiftUI it is the closest thing to "the code of what I tapped".
            ForEach(Array(model.mentions.enumerated()), id: \.offset) { _, mention in
                HStack(alignment: .firstTextBaseline) {
                    Text("inspect.mention").foregroundStyle(.secondary).frame(width: 110, alignment: .leading)
                    Text(verbatim: mention.via).font(.callout.monospaced()).lineLimit(1).truncationMode(.middle)
                    Spacer()
                    Button {
                        Source.open(mention.location)
                    } label: {
                        Label {
                            Text(verbatim: CodeRef.fileLabel(mention.location.file, line: mention.location.line))
                        } icon: {
                            Image(systemName: "arrow.up.forward.square")
                        }
                    }
                    .buttonStyle(.link)
                    .help(Text(verbatim: L("monitor.open_in_xcode") + ": " + mention.location.file))
                }
                .help("inspect.mention_help")
            }
            // For the screen as a whole: what it is made of, not what happens to sit at its middle.
            let references = touch.references.filter { !whole || ($0.what != "inspect.action" && $0.what != "inspect.gesture") }
            ForEach(Array(references.enumerated()), id: \.offset) { _, item in
                HStack(alignment: .firstTextBaseline) {
                    Text(LocalizedStringKey(item.what)).foregroundStyle(.secondary).frame(width: 110, alignment: .leading)
                    Text(verbatim: item.title).font(.callout.monospaced()).lineLimit(1).truncationMode(.middle).textSelection(.enabled)
                    Spacer()
                    if let location = model.sources[item.ref] {
                        Button {
                            Source.open(location)
                        } label: {
                            Label {
                                Text(verbatim: CodeRef.fileLabel(location.file, line: location.line))
                            } icon: {
                                Image(systemName: "arrow.up.forward.square")
                            }
                        }
                        .buttonStyle(.link)
                        .help(Text(verbatim: L("monitor.open_in_xcode") + ": " + location.file))
                    } else if !model.searched.contains(item.ref) {
                        ProgressView().controlSize(.small).help("monitor.locating").accessibilityLabel(Text("monitor.locating"))
                    }
                }
            }
            if whole {
                Text("monitor.click_for_more").font(.caption).foregroundStyle(.secondary)
            } else if touch.actions.isEmpty {
                Text("monitor.no_actions_with_a_method")
                    .font(.caption).foregroundStyle(.secondary)
            }
            let refs = touch.references.map(\.ref)
            if !refs.allSatisfy(model.searched.contains) {
                Label("monitor.locating", systemImage: "magnifyingglass").font(.caption).foregroundStyle(.secondary)
            } else if !refs.isEmpty, !refs.contains(where: { model.sources[$0] != nil }) {
                // Said only once the search is over: while it runs, "no file" would be a wrong answer.
                Text("monitor.the_file_only_shows_if").font(.caption).foregroundStyle(.secondary)
            }
            // The views under the middle of the screen say nothing about the screen: only for what was picked.
            if !whole {
                DisclosureGroup(isExpanded: $treeOpen) {
                    // Tree from the window down to what was touched: one indent level per view, short name and the full one on hover.
                    let tree = Array(touch.path.reversed().enumerated())
                    ForEach(tree, id: \.offset) { depth, ref in
                        let mine = ref.ownTypes
                        HStack(spacing: 6) {
                            if depth > 0 {
                                Image(systemName: "arrow.turn.down.right").font(.caption2).foregroundStyle(.tertiary)
                                    .padding(.leading, CGFloat(depth - 1) * 14).accessibilityHidden(true)
                            }
                            Text(verbatim: ref.short).font(.callout.monospaced())
                                .fontWeight(mine.isEmpty ? .regular : .semibold)
                                .foregroundStyle(mine.isEmpty ? .secondary : .primary)
                            if !ref.own, !mine.isEmpty {
                                Text(verbatim: mine.joined(separator: ", ")).font(.caption).foregroundStyle(.tint)
                            }
                            if depth == tree.count - 1 {
                                Text("monitor.touched").font(.caption2).padding(.horizontal, 5).background(.quaternary, in: .capsule)
                            }
                        }
                        .lineLimit(1).truncationMode(.middle).textSelection(.enabled)
                        .listRowSeparator(.hidden)
                        .help(Text(verbatim: ref.name))
                        .accessibilityElement(children: .combine)
                        .accessibilityLabel(Text(verbatim: L("monitor.level") + " \(depth + 1): " + ref.short))
                    }
                } label: {
                    Text("monitor.view_hierarchy").frame(maxWidth: .infinity, alignment: .leading).contentShape(.rect)
                        .onTapGesture { withAnimation { treeOpen.toggle() } }  // the whole row, not just the arrow
                }
            }
        }
    }

    /// A section title as an ordinary row: a real header sticks under the top bar and left a toolbar-high gap below it.
    private func heading<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        content().font(.caption.weight(.semibold)).foregroundStyle(.secondary).listRowSeparator(.hidden).padding(.top, 6)
            .accessibilityAddTraits(.isHeader)
    }

    private func copy(_ text: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }
}
