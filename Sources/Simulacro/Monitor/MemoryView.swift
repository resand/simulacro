import SwiftUI

/// What the Memory tab knows: the last reading, the one it is compared with, and the leaks if they were looked for.
struct MemoryState {
    var now: MemoryReading?
    var before: MemoryReading?
    var reading = false
    var searching = false
    var leaks: Memory.Leaks?
    /// A key of what went wrong last.
    var problem: String?
}

extension PanelModel {
    // ponytail: read when asked, not every few seconds: a flow being run would wait for each of these, and Dart collects its garbage at each.
    /// `restart`: what is read now is what the next readings are compared with.
    func loadMemory(restart: Bool = false) async {
        guard connected, !memory.reading else { return }
        let app = app
        memory.reading = true
        let before = restart ? nil : memory.before
        let fresh = await blocking { () -> MemoryReading? in
            guard var fresh = try? Remote.request("objects", seconds: 10).map(MemoryReading.init).get() else { return nil }
            // Of what grew, who holds it.
            let grown = fresh.pid == before?.pid ? Memory.grown(fresh, since: before).map(\.name) : []
            if fresh.dart, !grown.isEmpty,
                let more = try? Remote.request("objects", ["why": grown], seconds: 10).map(MemoryReading.init).get()
            {
                fresh.holders = more.holders
            }
            return fresh
        }
        memory.reading = false
        guard app == self.app else { return await loadMemory() }  // another app was chosen meanwhile
        guard let fresh, fresh.app == app else {
            memory.problem = "memory.no_answer"
            return
        }
        if fresh.pid != memory.now?.pid { memory = MemoryState() }  // relaunched: nothing before counts
        withAnimation(.smooth(duration: 0.25)) {
            memory.problem = nil
            memory.now = fresh
            if restart || memory.before == nil { memory.before = fresh }
        }
        locate(Memory.closed(fresh).map(\.ref))
    }

    /// The last reading, if it is of the app and the run on show: another may have been chosen with this tab hidden.
    var memoryNow: MemoryReading? {
        memory.now.flatMap { $0.app == app && $0.pid == runningSession?.pid ? $0 : nil }
    }

    func searchLeaks() async {
        guard connected, !memory.searching else { return }
        memory.searching = true
        // Read again first: which types are the app's is known by its objects, and what leaked just now has to be there.
        await loadMemory()
        guard let reading = memoryNow, memory.problem == nil else {
            memory.searching = false
            return
        }
        memory.searching = true
        let found = await blocking { Memory.search(reading) }
        // Relaunched meanwhile: the state is another one, and what was found belongs to an app that is gone.
        guard reading.pid == memory.now?.pid else { return }
        withAnimation(.smooth(duration: 0.25)) {
            memory.searching = false
            memory.leaks = found
            memory.problem = found == nil ? "memory.leaks_failed" : nil
        }
    }
}

struct MemoryView: View {
    @Bindable var model: PanelModel
    private var search: String { model.filters.memory }

    var body: some View {
        Group {
            if !model.connected || model.memoryNow == nil {
                ContentUnavailableView {
                    Label("memory.none", systemImage: "memorychip")
                } description: {
                    Text(LocalizedStringKey(model.connected ? model.memory.problem ?? "memory.reading" : "memory.none_help"))
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if let now = model.memoryNow {
                List {
                    summary(now)
                    closed(now)
                    growth(now)
                    if let sanitizer = now.sanitizer {
                        Section("memory.leaks_and_objects") {
                            Label {
                                Text(verbatim: String(format: L("memory.sanitizer"), sanitizer)).fixedSize(
                                    horizontal: false, vertical: true)
                            } icon: {
                                Image(systemName: "eye.slash").foregroundStyle(.orange)
                            }
                        }
                    } else {
                        leaks
                        objects(now)
                    }
                }
                .scrollEdgeEffectStyle(.hard, for: .top)
            }
        }
        .safeAreaBar(edge: .top) {
            HStack(spacing: 12) {
                Button("monitor.refresh", systemImage: "arrow.clockwise") { Task { await model.loadMemory() } }
                Button("memory.find_leaks", systemImage: "drop.triangle") { Task { await model.searchLeaks() } }
                    .disabled(model.memoryNow == nil || model.memoryNow?.sanitizer != nil || model.memory.searching).help(
                        "memory.find_leaks_help")
                Button("memory.compare", systemImage: "flag") { Task { await model.loadMemory(restart: true) } }
                    .disabled(model.memoryNow == nil || model.memory.reading).help("memory.compare_help")
                if model.memory.reading || model.memory.searching { ProgressView().controlSize(.small) }
                if model.memory.searching { Text("memory.searching").font(.callout).foregroundStyle(.secondary) }
                Spacer()
            }
            .disabled(!model.connected)
            .glassBar()
        }
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                ExportMenu(
                    exporter: model.exporter, enabled: model.memoryNow != nil, help: "memory.copy_help",
                    text: {
                        let (now, before, leaks) = (model.memoryNow, model.memory.before, model.memory.leaks)
                        return Exported(model.exportName("memory", now: true)) {
                            now.map { Memory.text($0, since: before, leaks: leaks, objects: true) } ?? ""
                        }
                    })
            }
        }
        .task { await model.loadMemory() }
        .onChange(of: model.runningSession?.url) {
            model.memory = MemoryState()
            Task { await model.loadMemory() }
        }
    }

    @ViewBuilder private func summary(_ now: MemoryReading) -> some View {
        let change = now.memory - (model.memory.before?.memory ?? now.memory)
        LabeledContent("memory.in_use") {
            HStack(spacing: 8) {
                if abs(change) >= 100_000 {
                    Label(Memory.bytes(abs(change)), systemImage: change > 0 ? "arrow.up" : "arrow.down").foregroundStyle(.secondary)
                }
                Text(verbatim: Memory.bytes(now.memory)).font(.title3.monospacedDigit().weight(.semibold))
            }
        }
        .alignmentGuide(.listRowSeparatorLeading) { _ in 0 }
        if let stack = now.stack {
            let change = stack - (model.memory.before?.stack ?? stack)
            LabeledContent("memory.stack") {
                HStack(spacing: 8) {
                    if change != 0 {
                        Label("\(abs(change))", systemImage: change > 0 ? "arrow.up" : "arrow.down").foregroundStyle(
                            change > 0 ? AnyShapeStyle(.orange) : AnyShapeStyle(.secondary)
                        ).accessibilityLabel(Text(verbatim: "\(change)"))
                    }
                    Text(verbatim: "\(stack)").monospacedDigit()
                }
            }
            .alignmentGuide(.listRowSeparatorLeading) { _ in 0 }
            .help("memory.stack_help")
        }
        if let problem = model.memory.problem {
            Label(LocalizedStringKey(problem), systemImage: "exclamationmark.triangle").foregroundStyle(.secondary)
        }
        if now.dart || now.objects.keys.contains(where: { $0.hasPrefix("Runner.") }) {
            Label(LocalizedStringKey(now.dart ? "memory.flutter_dart" : "memory.flutter"), systemImage: "bird").font(
                .callout
            ).foregroundStyle(.secondary)
        }
    }

    @ViewBuilder private func closed(_ now: MemoryReading) -> some View {
        Section {
            let closed = Memory.closed(now)
            if now.partial { Label("memory.partial", systemImage: "eye.slash").foregroundStyle(.secondary) }
            if closed.isEmpty, !now.partial {
                Label(LocalizedStringKey(now.dart ? "memory.closed_none_dart" : "memory.closed_none"), systemImage: "checkmark.circle")
                    .foregroundStyle(.secondary)
            }
            ForEach(closed) { screen in
                HStack(alignment: .firstTextBaseline) {
                    Image(systemName: "rectangle.portrait.slash").foregroundStyle(.orange).accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(verbatim: screen.name + (screen.count > 1 ? " ×\(screen.count)" : "")).font(.body.monospaced()).textSelection(
                            .enabled)
                        if screen.ago >= 0 {
                            Text(verbatim: String(format: L("memory.closed_ago"), FlowRunBar.duration(screen.ago))).font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        if !screen.kept.isEmpty {
                            Text(verbatim: String(format: L("memory.held_by"), screen.kept.joined(separator: " ← "))).font(.caption)
                                .foregroundStyle(.secondary).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    Spacer()
                    if let place = model.sources[screen.ref] {
                        Button(CodeRef.fileLabel(place.file, line: place.line)) { Source.open(place) }
                            .buttonStyle(.link).font(.callout).help("activity.open_code_help")
                    }
                }
            }
        } header: {
            Text(LocalizedStringKey(now.dart ? "memory.closed_dart" : "memory.closed"))
        } footer: {
            Text(LocalizedStringKey(now.dart ? "memory.closed_help_dart" : "memory.closed_help")).font(.caption).foregroundStyle(.secondary)
        }
    }

    @ViewBuilder private func growth(_ now: MemoryReading) -> some View {
        let grown = Memory.grown(now, since: model.memory.before)
        if !grown.isEmpty {
            Section {
                ForEach(grown, id: \.grownID) { row in
                    let holder = now.holders[row.name]
                    HStack(alignment: .firstTextBaseline) {
                        Image(systemName: "chart.line.uptrend.xyaxis").foregroundStyle(.orange).accessibilityHidden(true)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(verbatim: row.name).font(.body.monospaced()).textSelection(.enabled)
                            if let kept = holder?.kept, !kept.isEmpty {
                                Text(verbatim: String(format: L("memory.held_by"), kept.joined(separator: " ← "))).font(.caption)
                                    .foregroundStyle(.secondary).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                            }
                        }
                        Spacer()
                        if let file = holder?.file, let line = holder?.line {
                            let place = Source.Location(file: file, line: line)
                            Button(CodeRef.fileLabel(file, line: line)) { Source.open(place) }
                                .buttonStyle(.link).font(.callout).help("activity.open_code_help")
                        }
                        Text(verbatim: "+\(row.change)").monospacedDigit().foregroundStyle(.orange)
                        Text(verbatim: "\(row.count)").monospacedDigit().frame(minWidth: 50, alignment: .trailing)
                    }
                }
            } header: {
                Text("memory.growth")
            } footer: {
                Text("memory.growth_help").font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    @ViewBuilder private var leaks: some View {
        if let leaks = model.memory.leaks {
            Section {
                let own = leaks.found.filter(\.own)
                let others = leaks.found.filter { !$0.own }
                if own.isEmpty { Label("memory.leaks_none", systemImage: "checkmark.circle").foregroundStyle(.secondary) }
                ForEach(own) { LeakRow(leak: $0) }
                if !others.isEmpty || leaks.unnamed > 0 {
                    Text(verbatim: String(format: L("memory.leaks_system"), others.count, leaks.unnamed)).font(.callout)
                        .foregroundStyle(.secondary).help(others.map(\.name).joined(separator: "\n"))
                }
            } header: {
                Text("memory.leaks")
            } footer: {
                Text("memory.leaks_help").font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    @ViewBuilder private func objects(_ now: MemoryReading) -> some View {
        Section {
            TextField("memory.filter", text: $model.filters.memory).textFieldStyle(.roundedBorder)
            let rows = Memory.rows(now, since: model.memory.before).filter {
                search.isEmpty || $0.name.localizedCaseInsensitiveContains(search)
            }
            ForEach(rows) { row in
                HStack {
                    Text(verbatim: row.name).font(.callout.monospaced()).lineLimit(1).truncationMode(.middle).help(row.name)
                        .textSelection(.enabled)
                    Spacer()
                    if row.change != 0 {
                        Label("\(abs(row.change))", systemImage: row.change > 0 ? "arrow.up" : "arrow.down")
                            .foregroundStyle(row.change > 0 ? AnyShapeStyle(.orange) : AnyShapeStyle(.secondary))
                            .accessibilityLabel(Text(verbatim: "\(row.change)"))
                    }
                    Text(verbatim: "\(row.count)").monospacedDigit().frame(minWidth: 50, alignment: .trailing)
                    Text(verbatim: Memory.bytes(row.bytes)).monospacedDigit().foregroundStyle(.secondary).frame(
                        minWidth: 80, alignment: .trailing)
                }
                .alignmentGuide(.listRowSeparatorLeading) { _ in 0 }  // or it starts at the arrow
                .accessibilityElement(children: .combine)
            }
        } header: {
            Text("memory.objects")
        } footer: {
            Text("memory.objects_help").font(.caption).foregroundStyle(.secondary)
        }
    }
}

private struct LeakRow: View {
    let leak: Memory.Leak
    @State private var open = false

    var body: some View {
        DisclosureGroup(isExpanded: $open) {
            Text(verbatim: leak.tree).font(.caption.monospaced()).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
        } label: {
            HStack {
                Image(systemName: leak.cycle ? "arrow.triangle.2.circlepath" : "drop.triangle").foregroundStyle(.orange)
                    .accessibilityHidden(true)
                Text(verbatim: leak.name + " ×\(leak.count)").font(.body.monospaced())
                if leak.cycle { Text("memory.leak_cycle").font(.callout).foregroundStyle(.secondary) }
                Spacer()
                Text(verbatim: leak.size).foregroundStyle(.secondary)
            }
            .contentShape(.rect).onTapGesture { withAnimation(.smooth(duration: 0.2)) { open.toggle() } }
        }
    }
}
