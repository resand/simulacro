import SwiftUI

/// Settings ▸ Tools: what an error code means, and Xcode's caches.
struct ToolsSection: View {
    @State private var code = ""
    @State private var sizes: [URL: Int64] = [:]
    @State private var projects: [URL] = []
    @State private var previews: Int64?
    @State private var note = ""

    private var total: Int64 { sizes.values.reduce(0, +) }
    private static func bytes(_ count: Int64) -> String { ByteCountFormatter.string(fromByteCount: count, countStyle: .file) }

    var body: some View {
        Section {
            TextField("tools.error_code", text: $code, prompt: Text(verbatim: "NSURLErrorDomain -1009"))
                .font(.body.monospaced())
            let meanings = ErrorCodes.explain(code)
            ForEach(meanings, id: \.domain) { meaning in
                LabeledContent {
                    Text(verbatim: meaning.text).textSelection(.enabled)
                } label: {
                    Text(verbatim: "\(meaning.domain) \(meaning.code)").font(.callout.monospaced())
                }
            }
            if meanings.isEmpty, ErrorCodes.parse(code) != nil {
                Text("tools.error_unknown").foregroundStyle(.secondary)
            }
        } header: {
            Text("tools.error_codes")
        } footer: {
            Text("tools.error_codes_note")
        }
        Section {
            LabeledContent("tools.derived_data") {
                HStack {
                    Text(verbatim: sizes.count < projects.count ? L("tools.measuring") : Self.bytes(total)).foregroundStyle(.secondary)
                    Button("tools.trash_all", role: .destructive) { trash(projects, title: "tools.trash_all_title") }
                        .disabled(projects.isEmpty).help("tools.trash_help")
                }
            }
            LabeledContent("tools.previews_cache") {
                HStack {
                    Text(verbatim: previews.map(Self.bytes) ?? L("tools.measuring")).foregroundStyle(.secondary)
                    Button("tools.trash", role: .destructive) { trash([DerivedData.previews], title: "tools.trash_previews_title") }
                        .disabled(previews == 0).help("tools.trash_help")
                }
            }
            if !note.isEmpty { Label(note, systemImage: "exclamationmark.triangle").foregroundStyle(.red) }
        } header: {
            Text("tools.xcode_caches")
        } footer: {
            Text("tools.xcode_caches_note")
        }
        Section("tools.by_project") {
            // Biggest first: that is where the space is.
            ForEach(projects.sorted { (sizes[$0] ?? 0) > (sizes[$1] ?? 0) }, id: \.self) { project in
                LabeledContent {
                    HStack {
                        Text(verbatim: sizes[project].map(Self.bytes) ?? "…").foregroundStyle(.secondary).monospacedDigit()
                        Button("tools.trash", systemImage: "trash", role: .destructive) { trash([project], title: "tools.trash_one_title") }
                            .labelStyle(.iconOnly).buttonStyle(.borderless).help("tools.trash_help")
                    }
                } label: {
                    Text(verbatim: DerivedData.project(project.lastPathComponent)).lineLimit(1).truncationMode(.middle)
                }
            }
        }
        .task { await measure() }
    }

    private func measure() async {
        projects = DerivedData.projects()
        sizes = [:]
        previews = nil
        let list = projects
        // One folder at a time, off the main thread; each size shows as soon as it is known.
        await Task.detached(priority: .utility) {
            let cache = DerivedData.size(of: DerivedData.previews)
            await MainActor.run { previews = cache }
            for project in list {
                if Task.isCancelled { return }
                let size = DerivedData.size(of: project)
                await MainActor.run { sizes[project] = size }
            }
        }
        .value
    }

    private func trash(_ folders: [URL], title: String) {
        guard Confirm.ask(L(title), L("tools.trash_message"), button: L("tools.trash")) else { return }
        note = DerivedData.trash(folders) ?? ""
        Task { await measure() }
    }
}

/// Settings ▸ Builds: how long Xcode builds take, per project.
struct BuildsSection: View {
    @State private var summaries: [BuildStats.Summary]?
    /// The projects whose builds are showing.
    @State private var open: Set<String> = []

    var body: some View {
        Section {
            if let summaries, summaries.isEmpty { Text("builds.none").foregroundStyle(.secondary) }
            if summaries == nil { ProgressView().controlSize(.small) }
            ForEach(summaries ?? []) { summary in
                let isOpen = Binding(
                    get: { open.contains(summary.id) },
                    set: { if $0 { open.insert(summary.id) } else { open.remove(summary.id) } })
                DisclosureGroup(isExpanded: isOpen) {
                    ForEach(summary.builds.prefix(15)) { build in
                        LabeledContent {
                            Text(verbatim: BuildStats.clock(build.seconds)).monospacedDigit()
                        } label: {
                            // State as a symbol and as text, never colour alone.
                            Label {
                                Text(verbatim: build.start.formatted(date: .abbreviated, time: .shortened) + " · " + build.scheme)
                            } icon: {
                                Image(systemName: build.failed ? "xmark.circle" : "checkmark.circle")
                                    .foregroundStyle(build.failed ? Color.red : Color.secondary)
                            }
                            .accessibilityValue(Text(LocalizedStringKey(build.failed ? "builds.failed" : "builds.succeeded")))
                            .help(Text(verbatim: build.title))
                        }
                    }
                } label: {
                    LabeledContent {
                        Text(
                            verbatim: String(
                                format: L("builds.summary"), BuildStats.clock(summary.last?.seconds ?? 0),
                                BuildStats.clock(summary.average),
                                BuildStats.clock(summary.total(since: Date().addingTimeInterval(-7 * 86400))))
                        )
                        .monospacedDigit().foregroundStyle(.secondary)
                    } label: {
                        Text(verbatim: summary.project).lineLimit(1)
                    }
                    // The whole row, not just the arrow: on macOS a disclosure group only reacts to its triangle.
                    .contentShape(.rect)
                    .onTapGesture { withAnimation { isOpen.wrappedValue.toggle() } }
                }
            }
        } header: {
            Text("builds.by_project")
        } footer: {
            Text("builds.note")
        }
        .task {
            summaries = await Task.detached(priority: .utility) { BuildStats.read() }.value
        }
    }
}
