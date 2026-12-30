import AppKit
import SwiftUI

/// Activity tab: everything the session knows in the order it happened, under the screen it happened on. The other
/// tabs answer "which requests" or "which logs"; this one answers "what happened, and what came before it".
struct ActivityView: View {
    @Bindable var model: PanelModel
    private var search: String { model.filters.timeline.text }
    private var kinds: Set<String> { model.filters.timeline.kinds }
    private var onlyFailed: Bool { model.filters.timeline.onlyFailed }
    @AppStorage("activity.follow") private var follow = true
    @AppStorage("activity.details") private var details = true
    /// Off: ordinary logs are folded into one line per run, so screens, taps, requests and errors can be followed.
    @AppStorage("activity.all") private var all = false
    @State private var open: Set<UUID> = []
    @State private var collapsed: Set<UUID> = []
    /// A picture of each screen as it appears. Read by the model too (`PanelModel.takesScreenShots`).
    @AppStorage("activity.thumbs") private var thumbs = true
    /// The stretch a flow is being made from. Apart from the selection, which drives the detail.
    @State private var flowFrom: UUID?
    @State private var flowTo: UUID?
    @State private var makingFlow = false
    /// The name of a mark is about to be written: of the one just left, or of the one asked for with a right click.
    @State private var naming = false
    /// Where the new-flow button is in the bar, for its panel to point at it.
    @State private var flowButton = CGRect.zero

    private var groups: [Activity.Group] {
        Activity.groups(model.activity, kinds: kinds, onlyFailed: onlyFailed, search: search)
    }
    private var selected: Activity.Item? { model.activity.first { $0.id == model.activitySelection } }
    private var filtering: Bool { !kinds.isEmpty || onlyFailed }
    /// A match hidden inside "12 logs" would be invisible: nothing is folded while searching or asking for logs.
    private var fold: Bool { !all && search.isEmpty && !onlyFailed && kinds.isDisjoint(with: ["log", "web", "socket"]) }

    var body: some View {
        let groups = groups
        Group {
            if model.activity.isEmpty {
                ConnectHint(model: model, icon: "clock.arrow.circlepath", title: "activity.empty", waiting: L("activity.empty_help"))
            } else if groups.isEmpty {
                ContentUnavailableView {
                    Label("activity.no_match", systemImage: "line.3.horizontal.decrease")
                } description: {
                    Text("monitor.empty.match_help")
                }
            } else {
                let sections = Activity.sections(groups, fold: fold, open: open, collapsed: collapsed, selected: model.activitySelection)
                list(sections, effects: Set(Activity.effects(of: model.activitySelection, in: model.activity).map(\.id)))
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        // A mark left from here is chosen as soon as it arrives, with its name ready to be written.
        .onChange(of: model.activity.last { $0.kind == "mark" }?.id) { _, mark in
            if naming, let mark { model.activitySelection = mark }
        }
        .searchable(text: $model.filters.timeline.text, prompt: "activity.search")
        .safeAreaBar(edge: .top, spacing: 0) { bar(groups) }
        .scrollEdgeEffectStyle(.hard, for: .top)
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                // Not "as text", like the others: it leaves things out on purpose.
                ExportMenu(
                    exporter: model.exporter, enabled: !groups.isEmpty, copyName: "activity.copy_for_agent", help: "activity.copy_help",
                    text: { Exported(model.exportName("activity")) { Activity.text(groups) } })
            }
        }
        // The system's own column: it resizes, folds and carries the window's glass without drawing any here.
        .inspector(isPresented: $details) {
            detail.inspectorColumnWidth(min: 320, ideal: 460, max: 760)
        }
    }

    private func list(_ sections: [Activity.Section], effects: Set<UUID>) -> some View {
        let last = sections.last?.rows.last?.id
        return ScrollViewReader { proxy in
            List(selection: $model.activitySelection) {
                // Sessions written before the library noted screens and taps have requests and logs only.
                if model.events.isEmpty {
                    Label("activity.older_library", systemImage: "bolt").font(.callout).foregroundStyle(.secondary)
                        .listRowSeparator(.hidden).selectionDisabled()
                }
                ForEach(sections) { section in
                    Section {
                        ForEach(section.rows) { row in
                            // One stack for every kind of row: with the `switch` on its own the list cannot tell that each is
                            // a single view, and it counts all the ones before it for each. A thousand held the window for 3 s.
                            HStack(spacing: 0) {
                                switch row {
                                case .item(let item): self.row(item, effect: effects.contains(item.id))
                                case .logs(let items, let isOpen): folded(items, open: isOpen)
                                case .swipes(let items, let isOpen): swipes(items, open: isOpen)
                                case .gap(_, let seconds): gap(seconds)
                                }
                            }
                            // Here and not inside: the stack does not hand these on to the list.
                            .listRowBackground(row.item.map { effects.contains($0.id) } == true ? Color.accentColor.opacity(0.10) : nil)
                            .listRowSeparator(row.isGap ? .hidden : .automatic)
                            .tag(row.item?.id ?? Activity.beforeID).selectionDisabled(row.item == nil)
                            .contextMenu { if let item = row.item { menu(for: item) } }
                        }
                    } header: {
                        header(section.group, effect: section.group.screen.map { effects.contains($0.id) } ?? false)
                    }
                }
            }
            .listStyle(.inset)
            // Like a console: the newest in view, unless the reader went back to look at something. Also when the tab
            // opens on a run that already has its rows (`initial`), and again a moment later: rows that have just arrived
            // are not in the table yet, and the first try scrolls to nothing. The last *row*: the last item may be folded.
            .onChange(of: last, initial: true) { _, last in
                guard follow, let last else { return }
                proxy.scrollTo(last, anchor: .bottom)
                for delay in [0.3, 1.0] {
                    DispatchQueue.main.asyncAfter(deadline: .now() + delay) { if follow { proxy.scrollTo(last, anchor: .bottom) } }
                }
            }
        }
    }

    /// The screen that opens a group: its name, where it is declared, how much happened on it and when it appeared.
    private func header(_ group: Activity.Group, effect: Bool) -> some View {
        let folded = collapsed.contains(group.id)
        return HStack(spacing: 8) {
            Button("activity.fold_screen", systemImage: folded ? "chevron.right" : "chevron.down") {
                withAnimation(.smooth(duration: 0.2)) { if folded { collapsed.remove(group.id) } else { collapsed.insert(group.id) } }
            }
            .labelStyle(.iconOnly).buttonStyle(.borderless).frame(width: 14).help("activity.fold_screen")
            .accessibilityLabel("activity.fold_screen")
            if let screen = group.screen {
                // The name is how a screen is chosen: its detail says where it is declared and what it sits in.
                Button {
                    model.activitySelection = screen.id
                } label: {
                    HStack(spacing: 8) {
                        if thumbs, let shot = model.screenShots[screen.time] {
                            // What the screen looked like when it appeared. Chosen = a thicker border, not a colour alone.
                            let chosen = model.activitySelection == screen.id
                            Image(decorative: shot.thumb, scale: 1).resizable().aspectRatio(contentMode: .fit).frame(height: 52)
                                .clipShape(RoundedRectangle(cornerRadius: 4))
                                .overlay(
                                    RoundedRectangle(cornerRadius: 4)
                                        .strokeBorder(chosen ? AnyShapeStyle(.tint) : AnyShapeStyle(.separator), lineWidth: chosen ? 2 : 1)
                                )
                                .accessibilityLabel("activity.shot")
                        } else {
                            Image(systemName: model.activitySelection == screen.id ? "rectangle.portrait.fill" : "rectangle.portrait")
                                .foregroundStyle(.tint)
                        }
                        Text(verbatim: Self.title(screen)).font(.headline).foregroundStyle(.primary).lineLimit(1)
                    }
                }
                .buttonStyle(.plain).help("activity.screen_help").accessibilityAddTraits(.isHeader)
                if effect { cameAfter }
                // The app's view or view controller behind the screen, and its file once found.
                if let ref = Activity.code(screen).first(where: { model.sources[$0] != nil }), let place = model.sources[ref] {
                    let type = ref.name.split(separator: ".").last.map(String.init) ?? ""
                    let file = CodeRef.fileLabel(place.file, line: place.line)
                    Button(type == Self.title(screen) ? file : "\(type) · \(file)", systemImage: "chevron.left.forwardslash.chevron.right")
                    {
                        Source.open(place)
                    }
                    .buttonStyle(.borderless).font(.caption).help("activity.open_code_help")
                } else if !screen.detail.isEmpty {
                    Text(verbatim: screen.detail).font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                }
            } else {
                Image(systemName: "hourglass").foregroundStyle(.tint)
                Text("activity.before_first_screen").font(.headline).foregroundStyle(.primary).accessibilityAddTraits(.isHeader)
            }
            Spacer()
            // How much happened here, whatever the filter shows: a number next to the symbol of its kind.
            ForEach(["touch", "request", "log"], id: \.self) { kind in
                if let count = group.counts[kind], count > 0 {
                    Label(count.formatted(), systemImage: Activity.symbol(kind)).font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary).help(L("activity.kind.\(kind)"))
                        .accessibilityLabel(Text(verbatim: "\(count) \(L("activity.kind.\(kind)"))"))
                }
            }
            if let failed = group.counts["failed"], failed > 0 {
                Label(String(format: L("activity.failed_count"), failed), systemImage: "exclamationmark.triangle.fill")
                    .font(.caption).foregroundStyle(.red)
            }
            // About how long it took to be ready. Said with a symbol and its words on hover and for VoiceOver.
            if let ready = group.timing.ready {
                Label("≈ " + FlowRunBar.duration(ready), systemImage: "timer").font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary).help("activity.ready_help")
                    .accessibilityLabel(Text(verbatim: String(format: L("activity.ready_spoken"), FlowRunBar.duration(ready))))
            }
            if let screen = group.screen {
                Text(verbatim: Self.time(screen.time)).font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                // How long it was showing, once another screen took its place.
                if let stay = group.timing.stay {
                    Text(verbatim: FlowRunBar.duration(stay)).font(.caption.monospacedDigit()).foregroundStyle(.tertiary)
                        .help("activity.stay_help")
                        .accessibilityLabel(Text(verbatim: String(format: L("activity.stayed"), FlowRunBar.duration(stay))))
                }
            }
        }
        .padding(.vertical, 3)
    }

    /// Marks what followed the tap that is selected. A symbol with its words, not a colour alone.
    private var cameAfter: some View {
        Image(systemName: "arrow.turn.down.right").font(.caption.weight(.bold)).foregroundStyle(.tint)
            .help("activity.effect_help").accessibilityLabel("activity.effect_help")
    }

    private func row(_ item: Activity.Item, effect: Bool) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 9) {
            Text(verbatim: Self.time(item.time)).font(.caption.monospacedDigit()).foregroundStyle(.secondary)
            // The kind is said by a symbol with its name for VoiceOver and on hover, and the words of the row itself.
            Image(systemName: item.failed && item.kind != "crash" ? "exclamationmark.triangle.fill" : Activity.symbol(item.kind))
                .modifier(RowTint(color: item.failed ? .red : Self.tint(item.kind))).frame(width: 18)
                .help(L("activity.kind.\(item.kind)")).accessibilityLabel(Text(verbatim: L("activity.kind.\(item.kind)")))
            VStack(alignment: .leading, spacing: 1) {
                Text(verbatim: Self.title(item)).lineLimit(item.lines.isEmpty ? 2 : 5).fontWeight(
                    item.kind == "crash" ? .semibold : .regular
                )
                .font(
                    ["log", "socket"].contains(item.kind) || (item.kind == "web" && !Activity.isRequest(item))
                        ? .callout.monospaced() : .callout)
                if item.kind != "log", case let said = Self.detail(item), !said.isEmpty {
                    Text(verbatim: said).font(.caption).foregroundStyle(item.failed ? Color.red : Color.secondary).lineLimit(1)
                }
            }
            if effect {
                Spacer(minLength: 4)
                cameAfter
            }
        }
        .padding(.vertical, 1)
    }

    /// A run of ordinary logs as one line: how many, and the last one as a hint of what they say.
    private func folded(_ items: [Activity.Item], open isOpen: Bool) -> some View {
        Button {
            guard let first = items.first?.id else { return }
            if isOpen { open.remove(first) } else { open.insert(first) }
        } label: {
            HStack(alignment: .firstTextBaseline, spacing: 9) {
                Text(verbatim: Self.time(items.first?.time ?? 0)).font(.caption.monospacedDigit()).foregroundStyle(.tertiary)
                Image(systemName: isOpen ? "chevron.down" : "chevron.right").font(.caption.weight(.semibold)).frame(width: 18)
                Text(String(format: L("activity.logs_folded"), items.count)).font(.callout.weight(.medium))
                if !isOpen {
                    Text(verbatim: Activity.preview(items)).font(.caption.monospaced()).lineLimit(1).foregroundStyle(.tertiary)
                }
                Spacer(minLength: 0)
            }
            .foregroundStyle(.secondary).contentShape(Rectangle())
        }
        .buttonStyle(.plain).help("activity.logs_folded_help")
    }

    /// Swipes the same way, one after another, as one line: scrolling a list is one thing done, not five.
    private func swipes(_ items: [Activity.Item], open isOpen: Bool) -> some View {
        Button {
            guard let first = items.first?.id else { return }
            if isOpen { open.remove(first) } else { open.insert(first) }
        } label: {
            HStack(alignment: .firstTextBaseline, spacing: 9) {
                Text(verbatim: Self.time(items.first?.time ?? 0)).font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                Image(systemName: Activity.symbol("touch")).foregroundStyle(Self.tint("touch")).frame(width: 18)
                    .accessibilityLabel(Text(verbatim: L("activity.kind.touch")))
                Text(verbatim: (items.first.map(Self.title) ?? "") + " ×\(items.count)").font(.callout)
                Image(systemName: isOpen ? "chevron.down" : "chevron.right").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                Spacer(minLength: 0)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain).help("activity.swipes_help")
    }

    /// A stretch with nothing in it: what usually separates two things the person did.
    private func gap(_ seconds: Double) -> some View {
        HStack(spacing: 10) {
            VStack { Divider() }
            Label(String(format: L("activity.gap"), FlowRunBar.duration(seconds)), systemImage: "pause.circle")
                .font(.caption).foregroundStyle(.secondary).fixedSize()
            VStack { Divider() }
        }
        .padding(.vertical, 2)
    }

    /// Whole when it fits; then without the count and the words of the filter; and only then with icons alone.
    /// (Inside `glassBar()` the middle one was never used: that one goes to icons as soon as the whole does not fit.)
    private func bar(_ groups: [Activity.Group]) -> some View {
        ViewThatFits(in: .horizontal) {
            bar(groups, compact: false)
            bar(groups, compact: true)
            bar(groups, compact: false).labelStyle(.iconOnly)
            bar(groups, compact: true).labelStyle(.iconOnly)
        }
        .glassCapsule()
        // On the bar, not on its button: the button is made again when the bar changes shape, and what was being
        // typed in the panel would go with it.
        .coordinateSpace(.named("activityBar"))
        .popover(isPresented: $makingFlow, attachmentAnchor: .rect(.rect(flowButton)), arrowEdge: .bottom) {
            ActivityFlowView(model: model, from: $flowFrom, to: $flowTo, shown: $makingFlow)
        }
    }

    private func bar(_ groups: [Activity.Group], compact: Bool) -> some View {
        HStack(spacing: 12) {
            Menu {
                ForEach(Activity.kinds, id: \.id) { kind in
                    let count = model.activity.count { $0.kind == kind.id }
                    Toggle(isOn: binding(kind.id)) {
                        Label("\(L("activity.kind.\(kind.id)")) (\(count.formatted()))", systemImage: kind.symbol)
                    }
                    .disabled(count == 0)
                }
                Divider()
                Toggle("activity.only_failed", systemImage: "exclamationmark.triangle", isOn: $model.filters.timeline.onlyFailed)
                Divider()
                Toggle("activity.thumbs", systemImage: "photo", isOn: $thumbs)
            } label: {
                Label(
                    "monitor.filters",
                    systemImage: filtering ? "line.3.horizontal.decrease.circle.fill" : "line.3.horizontal.decrease.circle")
            }
            .fixedSize().help("activity.filters_help")
            if filtering {
                // What is applied, in words, and the way out next to it.
                if !compact { Text(verbatim: summary).font(.callout).foregroundStyle(.secondary).fixedSize() }
                Button("monitor.clear_filters", systemImage: "xmark.circle.fill") {
                    model.filters.timeline.kinds = []
                    model.filters.timeline.onlyFailed = false
                }
                .labelStyle(.iconOnly).help("monitor.clear_filters").accessibilityLabel("monitor.clear_filters")
            }
            Spacer(minLength: 0)
            if !compact {
                Text(String(format: L("activity.count"), groups.reduce(0) { $0 + $1.items.count }.formatted()))
                    .font(.callout.monospacedDigit()).foregroundStyle(.secondary).fixedSize()
            }
            Picker("activity.level", selection: $all) {
                Text("activity.level.important").tag(false)
                Text("activity.level.all").tag(true)
            }
            .pickerStyle(.segmented).labelsHidden().fixedSize().help("activity.level_help")
            Toggle("activity.follow", systemImage: follow ? "arrow.down.to.line.circle.fill" : "arrow.down.to.line.circle", isOn: $follow)
                .toggleStyle(.button).labelStyle(.iconOnly).help("activity.follow_help").accessibilityLabel("activity.follow")
            Button("menu.mark", systemImage: "bookmark") { if model.mark() { naming = details } }
                .labelStyle(.iconOnly).help(markable ? "activity.mark.help" : "activity.mark.no_app").accessibilityLabel("menu.mark")
                .disabled(!markable)
            // From what was done to something that can be done again: a flow out of the taps of this run.
            Button("activity.flow.button", systemImage: "point.topleft.down.to.point.bottomright.curvepath") { makeFlow() }
                .help(model.activity.contains { $0.kind == "touch" } ? "activity.flow.button_help" : "activity.flow.none")
                .disabled(!model.activity.contains { $0.kind == "touch" })
                .onGeometryChange(for: CGRect.self) {
                    $0.frame(in: .named("activityBar"))
                } action: {
                    flowButton = $0
                }
            Toggle("monitor.toggle_details", systemImage: "sidebar.right", isOn: $details.animation(.smooth(duration: 0.25)))
                .toggleStyle(.button).labelStyle(.iconOnly).help(PanelCommands.help("monitor.toggle_details", "⌥⌘0")).accessibilityLabel(
                    "monitor.toggle_details")
        }
    }

    /// What a right click offers: a flow cut at a touch, or at a mark (which stands for the touches next to it), and
    /// what came after a mark as text.
    @ViewBuilder
    private func menu(for item: Activity.Item, inList: Bool = true) -> some View {
        if item.kind == "touch" {
            Button("activity.flow.from_here", systemImage: "arrow.right.to.line") { makeFlow(from: item.id) }
            Button("activity.flow.to_here", systemImage: "arrow.left.to.line") { makeFlow(to: item.id) }
        }
        if item.kind == "mark" {
            let near = Activity.touches(around: item.id, in: model.activity)
            if inList {
                Button("activity.mark.rename", systemImage: "pencil") {
                    details = true
                    model.activitySelection = item.id
                    naming = true
                }
            }
            Button("activity.mark.copy", systemImage: "doc.on.doc") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(
                    Activity.text(Activity.groups(Activity.stretch(model.activity, from: item.id)), cut: true), forType: .string)
            }
            Button("activity.flow.from_here", systemImage: "arrow.right.to.line") { makeFlow(from: near.after) }.disabled(near.after == nil)
            Button("activity.flow.to_here", systemImage: "arrow.left.to.line") { makeFlow(to: near.before) }.disabled(near.before == nil)
        }
    }

    /// Opens the new-flow panel. With no end given, the stretch starts at the touch that is selected, if one is, and
    /// runs to the last thing done.
    /// A mark is left in the running session of the chosen app: only with that one on show.
    private var markable: Bool { model.session?.running == true && model.session?.app == model.app }

    private func makeFlow(from: UUID? = nil, to: UUID? = nil) {
        // With nothing said: from the touch that is selected, or from the last mark that has something after it.
        let marked = model.activity.last { $0.kind == "mark" }.flatMap { Activity.touches(around: $0.id, in: model.activity).after }
        flowFrom = from ?? (to == nil ? (selected?.kind == "touch" ? selected?.id : marked) : nil)
        flowTo = to
        makingFlow = true
    }

    private var summary: String {
        (Activity.kinds.filter { kinds.contains($0.id) }.map { L("activity.kind.\($0.id)") }
            + (onlyFailed ? [L("activity.only_failed")] : []))
            .joined(separator: " · ")
    }

    private func binding(_ kind: String) -> Binding<Bool> {
        Binding {
            kinds.contains(kind)
        } set: { on in
            if on { model.filters.timeline.kinds.insert(kind) } else { model.filters.timeline.kinds.remove(kind) }
        }
    }

    // MARK: Detail

    @ViewBuilder private var detail: some View {
        if let item = selected {
            if let request = model.requests.first(where: { $0.id == item.id }) {
                // The same detail the Network tab shows: bodies, headers, mock, resend, copy.
                NetworkView(model: model, single: request)
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 14) {
                        HStack(alignment: .firstTextBaseline, spacing: 10) {
                            Image(systemName: Activity.symbol(item.kind)).font(.title2)
                                .foregroundStyle(item.failed ? Color.red : Self.tint(item.kind))
                            VStack(alignment: .leading, spacing: 2) {
                                Text(verbatim: L("activity.kind.\(item.kind)")).font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                                Text(verbatim: Self.time(item.time) + since(item)).font(.caption.monospacedDigit()).foregroundStyle(
                                    .secondary)
                            }
                            Spacer()
                            Button("activity.copy", systemImage: "doc.on.doc") {
                                NSPasteboard.general.clearContents()
                                NSPasteboard.general.setString(full(item), forType: .string)
                            }
                            .labelStyle(.iconOnly).buttonStyle(.borderless).help("activity.copy").accessibilityLabel("activity.copy")
                        }
                        if item.kind == "crash", let crash = model.crash {
                            CrashCard(crash: crash, place: model.crashPlace, open: true)
                        } else {
                            if item.kind == "screen" {
                                Text(verbatim: Self.title(item)).font(.title3).textSelection(.enabled)
                                if thumbs, let shot = model.screenShots[item.time], let image = NSImage(data: shot.png) {
                                    Image(nsImage: image).resizable().aspectRatio(contentMode: .fit).frame(maxHeight: 380)
                                        .clipShape(RoundedRectangle(cornerRadius: 12))
                                        .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(.separator))
                                        .accessibilityLabel("activity.shot").frame(maxWidth: .infinity)
                                    Text("activity.shot_help").font(.caption).foregroundStyle(.tertiary)
                                }
                                if !item.detail.isEmpty {
                                    Text(verbatim: item.detail).font(.caption.monospaced()).foregroundStyle(.secondary).textSelection(
                                        .enabled)
                                }
                                timing(Activity.timings(model.activity)[item.id] ?? Activity.Timing())
                                code("activity.declared_in", Activity.code(item))
                                code("activity.inside", Activity.code(item, front: false))
                                if Activity.code(item).isEmpty {
                                    Text("activity.no_own_type").font(.callout).foregroundStyle(.secondary)
                                }
                            } else {
                                let logged = ["log", "socket", "web"].contains(item.kind) && !Activity.isRequest(item)
                                if logged { context(around(item).before) }
                                if item.kind == "mark", let session = model.session {
                                    MarkName(name: item.text, writing: $naming) {
                                        Activity.rename(item, to: $0, app: session.app, in: session.url, running: session.running)
                                    }
                                    .id(item.id)
                                }
                                Text(verbatim: full(item)).textSelection(.enabled)
                                    .font(logged ? .callout.monospaced() : .title3)
                                    .foregroundStyle(item.failed ? Color.red : Color.primary)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                if logged { context(around(item).after) }
                                if item.kind == "hang" {
                                    code("activity.froze_code", item.refs)
                                    Text("activity.froze_help").font(.caption).foregroundStyle(.tertiary)
                                }
                                if case let said = Self.detail(item, point: true), !said.isEmpty {
                                    Text(verbatim: said).font(.callout).foregroundStyle(.secondary).textSelection(.enabled)
                                }
                                if logged {
                                    HStack(spacing: 6) {
                                        if item.what != "app" { chip(item.what.uppercased()) }
                                        if item.lines.count > 0 { chip(String(format: L("activity.lines"), item.lines.count + 1)) }
                                    }
                                    // The line itself, chosen and in view among the ones around it.
                                    Button("activity.open_logs", systemImage: "text.alignleft") {
                                        // Neither the text nor the origin left in Logs may hide the line asked for.
                                        model.filters.logs.text = ""
                                        let line = model.console.first { $0.id == item.id }
                                        if line?.matches(model.filters.logs.origin) == false { model.filters.logs.origin = "all" }
                                        model.consoleFocus = item.id
                                        model.monitorTab = "logs"
                                    }
                                    .buttonStyle(.glass).help("activity.open_logs_help")
                                } else {
                                    Text(verbatim: L("activity.about.\(item.kind)")).font(.callout).foregroundStyle(.secondary)
                                }
                                // What a right click offers, in sight.
                                if ["touch", "mark"].contains(item.kind) {
                                    VStack(alignment: .leading, spacing: 8) { menu(for: item, inList: false) }.buttonStyle(.glass)
                                }
                                let effects = Activity.effects(of: item.id, in: model.activity)
                                if !effects.isEmpty {
                                    Divider()
                                    Text("activity.what_followed").font(.headline)
                                    ForEach(effects) { effect in
                                        Button {
                                            model.activitySelection = effect.id
                                        } label: {
                                            row(effect, effect: false).frame(maxWidth: .infinity, alignment: .leading).contentShape(
                                                Rectangle())
                                        }
                                        .buttonStyle(.plain)
                                    }
                                    Text("activity.what_followed_help").font(.caption).foregroundStyle(.secondary)
                                }
                            }
                        }
                    }
                    .padding(16)
                }
            }
        } else {
            ContentUnavailableView {
                Label("activity.pick", systemImage: "cursorarrow.click")
            } description: {
                Text("activity.pick_help")
            }
        }
    }

    /// A log in full, with the pieces that were joined to it: the row cuts it, the session keeps it.
    private func full(_ item: Activity.Item) -> String {
        let ids = Set([item.id] + item.lines)
        let text = model.console.filter { ids.contains($0.id) }.map { $0.console.message.trimmingCharacters(in: .newlines) }
            .joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
        return text.isEmpty ? Self.title(item) : text
    }

    /// The three lines the app printed before a log and the three after it.
    private func around(_ item: Activity.Item) -> (before: [ConsoleEntry], after: [ConsoleEntry]) {
        let lines = model.console.filter { $0.kind != "system" }
        guard let first = lines.firstIndex(where: { $0.id == item.id }) else { return ([], []) }
        let next = min(lines.count, first + item.lines.count + 1)
        return (Array(lines[max(0, first - 3)..<first]), Array(lines[next..<min(lines.count, next + 3)]))
    }

    @ViewBuilder private func context(_ lines: [ConsoleEntry]) -> some View {
        if !lines.isEmpty {
            VStack(alignment: .leading, spacing: 2) {
                ForEach(lines) { line in
                    Text(verbatim: line.console.message.trimmingCharacters(in: .whitespacesAndNewlines)).lineLimit(2)
                }
            }
            .font(.caption.monospaced()).foregroundStyle(.tertiary).frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    /// How long a screen took and lasted, in words. Each line says what it was measured from: they are read off the
    /// order of things, not measured inside the app.
    @ViewBuilder private func timing(_ timing: Activity.Timing) -> some View {
        let lines = [
            timing.opened.map { String(format: L("activity.opened_after"), FlowRunBar.duration($0)) },
            timing.ready.map {
                String(format: L(timing.opened == nil ? "activity.ready_after_shown" : "activity.ready_after_tap"), FlowRunBar.duration($0))
            },
            timing.stay.map { String(format: L("activity.stayed"), FlowRunBar.duration($0)) },
        ].compactMap { $0 }
        if !lines.isEmpty {
            VStack(alignment: .leading, spacing: 3) {
                ForEach(lines, id: \.self) { Label($0, systemImage: "timer").font(.callout).foregroundStyle(.secondary) }
            }
            if timing.ready != nil { Text("activity.ready_help").font(.caption).foregroundStyle(.tertiary) }
        }
    }

    private func chip(_ text: String) -> some View {
        Text(verbatim: text).font(.caption2.weight(.semibold)).padding(.horizontal, 6).padding(.vertical, 2)
            .background(.quaternary, in: Capsule())
    }

    /// The types of a screen with the file of each one that was found.
    @ViewBuilder private func code(_ title: LocalizedStringKey, _ refs: [CodeRef]) -> some View {
        if !refs.isEmpty {
            Text(title).font(.caption.weight(.semibold)).foregroundStyle(.secondary)
            ForEach(refs, id: \.self) { ref in
                HStack(alignment: .firstTextBaseline) {
                    Text(verbatim: ref.short).font(.callout.monospaced()).lineLimit(1).truncationMode(.middle).help(ref.name)
                    Spacer()
                    if let place = model.sources[ref] {
                        Button(CodeRef.fileLabel(place.file, line: place.line)) { Source.open(place) }
                            .buttonStyle(.link).font(.callout).help("activity.open_code_help")
                    }
                }
            }
        }
    }

    /// " · 46 min 36 s after launch", when the session's start is known.
    private func since(_ item: Activity.Item) -> String {
        guard let start = model.session?.start.timeIntervalSince1970, item.time >= start else { return "" }
        return " · " + String(format: L("activity.after_launch"), FlowRunBar.duration(item.time - start))
    }

    // MARK: Words

    /// What a row says, in the reader's language. `Activity.plain` is the same in fixed English.
    static func title(_ item: Activity.Item) -> String {
        switch item.what {
        case "typing" where item.text.isEmpty: L("activity.typing_any")
        case "tap" where item.text.isEmpty: L("activity.tap_digit")
        case "return" where item.text.isEmpty: L("activity.return_any")
        case "screen" where item.text.isEmpty: L("activity.untitled_screen")
        case "hang" where item.text.isEmpty: String(format: L("activity.froze"), FlowRunBar.duration(item.took))
        case "hang": String(format: L("activity.froze_in"), FlowRunBar.duration(item.took), item.text)
        case "tap" where Activity.isPoint(item): String(format: L("activity.tap_point"), item.text)
        case "tap", "typing", "return", "crash", "action": String(format: L("activity.did.\(item.what)"), item.text)
        case "mark": String(format: L("activity.mark.title"), item.number) + (item.text.isEmpty ? "" : ": \(item.text)")
        case "swipe": L("activity.swipe.\(["up", "down", "left", "right"].contains(item.text) ? item.text : "up")")
        case "launch", "active", "inactive", "background", "foreground", "memory", "terminate": L("activity.did.\(item.what)")
        default: Activity.isRequest(item) ? "\(item.what) \(item.text)" : item.text
        }
    }

    static func detail(_ item: Activity.Item, point: Bool = false) -> String {
        Activity.detail(item, point: point) { L("activity.note.\($0)") }
    }

    static func time(_ time: Double) -> String { String(Activity.clock(time).dropLast(2)) }  // tenths are enough in a row

    static func tint(_ kind: String) -> Color {
        switch kind {
        case "touch": .purple
        case "request", "web": .blue
        case "socket": .teal
        case "action", "mark", "hang": .orange
        case "life": .green
        case "crash": .red
        default: .secondary
        }
    }
}

/// The colour of a row's symbol, or the text's own on the row that is chosen: orange on the yellow of a selection
/// could not be made out.
private struct RowTint: ViewModifier {
    @Environment(\.backgroundProminence) private var prominence
    let color: Color

    func body(content: Content) -> some View {
        content.foregroundStyle(prominence == .increased ? AnyShapeStyle(.primary) : AnyShapeStyle(color))
    }
}

/// The name of a mark, kept on Return or on leaving the field.
private struct MarkName: View {
    let name: String
    @Binding var writing: Bool
    let save: (String) -> Void
    @State private var text = ""
    @FocusState private var focused: Bool

    var body: some View {
        TextField("activity.mark.name", text: $text, prompt: Text("activity.mark.name_prompt"))
            .textFieldStyle(.roundedBorder).focused($focused).onSubmit { focused = false }
            .onAppear { text = name }
            .onChange(of: focused) { if !focused { save(text) } }
            .onDisappear { if focused { save(text) } }
            .onChange(of: writing, initial: true) {
                guard writing else { return }
                // On the next turn: a field that has just appeared does not take the keyboard yet.
                DispatchQueue.main.async {
                    focused = true
                    writing = false
                }
            }
    }
}
