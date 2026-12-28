import SwiftUI

/// `CHANGELOG.md` as releases and entries: the file stays the only place where changes are written.
enum Changelog {
    struct Release: Identifiable, Equatable {
        /// "0.1.0", or "Unreleased".
        let id: String
        let date: String
        var entries: [Entry] = []
    }
    struct Entry: Identifiable, Equatable {
        let id: Int
        /// The headings it is under: "Added", "Changed" or "Fixed", and the part of Simulacro it is about.
        let kind: String, area: String
        var text: String

        /// "**Title.** The rest": what is in bold at the start, without its full stop.
        var title: String? {
            guard text.hasPrefix("**"), let end = text.dropFirst(2).range(of: "**") else { return nil }
            let title = text[text.index(text.startIndex, offsetBy: 2)..<end.lowerBound]
            return String(title.hasSuffix(".") ? title.dropLast() : title)
        }
        var body: String {
            guard title != nil, let end = text.dropFirst(2).range(of: "**") else { return text }
            return text[end.upperBound...].trimmingCharacters(in: .whitespaces)
        }
    }

    static func parse(_ text: String) -> [Release] {
        var releases: [Release] = []
        var (kind, area, count) = ("", "", 0)
        for line in text.split(whereSeparator: \.isNewline) {
            if line.hasPrefix("## ") {
                let parts = line.dropFirst(3).components(separatedBy: " - ")
                releases.append(
                    Release(id: parts[0].trimmingCharacters(in: CharacterSet(charactersIn: "[] ")), date: parts.dropFirst().joined()))
                (kind, area) = ("", "")
            } else if line.hasPrefix("### ") {
                (kind, area) = (String(line.dropFirst(4)), "")
            } else if line.hasPrefix("#### ") {
                area = String(line.dropFirst(5))
            } else if let release = releases.indices.last {
                if line.hasPrefix("- ") {
                    releases[release].entries.append(Entry(id: count, kind: kind, area: area, text: String(line.dropFirst(2))))
                    count += 1
                } else if line.hasPrefix("  "), let entry = releases[release].entries.indices.last {
                    releases[release].entries[entry].text += " " + line.trimmingCharacters(in: .whitespaces)
                }
            }
        }
        return releases
    }

    /// Only the entries of that kind and area that say those words ("" is any); a release left with none goes too.
    static func filter(_ releases: [Release], kind: String = "", area: String = "", search: String = "") -> [Release] {
        let words = search.trimmingCharacters(in: .whitespaces)
        return releases.compactMap { release in
            var release = release
            release.entries = release.entries.filter {
                (kind.isEmpty || $0.kind == kind) && (area.isEmpty || $0.area == area)
                    && (words.isEmpty || $0.text.localizedStandardContains(words) || $0.area.localizedStandardContains(words))
            }
            return release.entries.isEmpty ? nil : release
        }
    }

    /// The areas of those entries, in the order the file first names them.
    static func areas(_ entries: [Entry]) -> [String] {
        var seen = Set<String>()
        return entries.map(\.area).filter { seen.insert($0).inserted }
    }

    static var bundled: [Release] {
        guard let file = Bundle.main.url(forResource: "CHANGELOG", withExtension: "md"),
            let text = try? String(contentsOf: file, encoding: .utf8)
        else { return [] }
        return parse(text)
    }
}

/// What changed in each version, in a window of its own: the areas on the left, their changes on the right.
struct WhatsNewView: View {
    let all: [Changelog.Release]
    /// Just updated: the versions that are new, and only those until all are asked for.
    @State var fresh: [Changelog.Release] = []
    @State private var kind = ""
    @State private var area: String? = ""
    @State private var search = ""

    static let kinds = [
        (id: "Added", name: "news.added", icon: "sparkles", tint: Color.green),
        (id: "Changed", name: "news.changed", icon: "arrow.triangle.2.circlepath", tint: Color.blue),
        (id: "Fixed", name: "news.fixed", icon: "wrench.adjustable", tint: Color.orange),
    ]
    static let areas = [
        "Flutter": ("news.area.flutter", "bird"), "Activity": ("news.area.activity", "clock.arrow.circlepath"),
        "Memory": ("news.area.memory", "memorychip"),
        "Network": ("news.area.network", "arrow.up.arrow.down"), "Inspector": ("news.area.inspector", "viewfinder"),
        "Data": ("news.area.data", "cylinder.split.1x2"), "Flows": ("news.area.flows", "point.topleft.down.to.point.bottomright.curvepath"),
        "Captures": ("news.area.captures", "camera"), "Simulator": ("news.area.simulator", "iphone"),
        "Connected apps": ("news.area.connected", "bolt.horizontal"), "Panel and windows": ("news.area.windows", "macwindow"),
        "Settings": ("news.area.settings", "gearshape"), "Terminal and agents": ("news.area.terminal", "terminal"),
        "Security": ("news.area.security", "lock.shield"), "Under the hood": ("news.area.inside", "hammer"),
    ]

    private var releases: [Changelog.Release] { fresh.isEmpty ? all : fresh }

    var body: some View {
        // The areas stay put while searching: only their counts change.
        let matching = Changelog.filter(releases, kind: kind, search: search).flatMap(\.entries)
        let shown = Changelog.filter(releases, kind: kind, area: area ?? "", search: search)
        NavigationSplitView {
            List(selection: $area) {
                Label("news.all", systemImage: "square.grid.2x2").badge(matching.count).tag("")
                Section("news.areas") {
                    ForEach(Changelog.areas(releases.flatMap(\.entries)), id: \.self) { area in
                        ReleaseChanges.label(area).badge(matching.count { $0.area == area }).tag(area)
                    }
                }
            }
            .navigationSplitViewColumnWidth(min: 190, ideal: 220, max: 300)
        } detail: {
            List {
                if !fresh.isEmpty {
                    LabeledContent {
                        Button("news.see_all") { fresh = [] }
                    } label: {
                        Label(String(format: L("news.updated"), Version.short), systemImage: "checkmark.circle.fill")
                    }
                    .padding(.vertical, 4)
                }
                ForEach(shown) { release in
                    title(release).listRowSeparator(.hidden)
                    ReleaseChanges(release: release)
                }
            }
            .overlay { if shown.isEmpty { ContentUnavailableView.search(text: search) } }
            .searchable(text: $search, prompt: "news.search")
            .toolbar {
                ToolbarItem(placement: .principal) {
                    Picker("news.show", selection: $kind) {
                        Text("news.all").tag("")
                        ForEach(Self.kinds, id: \.id) { Text(LocalizedStringKey($0.name)).tag($0.id) }
                    }
                    .pickerStyle(.segmented)
                }
            }
        }
        .frame(minWidth: 780, minHeight: 400)
    }

    private func title(_ release: Changelog.Release) -> some View {
        let coming = release.id == "Unreleased"
        return VStack(alignment: .leading, spacing: 2) {
            Text(verbatim: coming ? L("news.unreleased") : String(format: L("news.version"), release.id)).font(.title2.weight(.semibold))
            Text(verbatim: coming ? String(format: L("news.unreleased_help"), Version.number) : release.date).foregroundStyle(.secondary)
        }
        .padding(.vertical, 6).accessibilityElement(children: .combine).accessibilityAddTraits(.isHeader)
    }
}

/// The changes of one release, area by area.
struct ReleaseChanges: View {
    let release: Changelog.Release

    var body: some View {
        ForEach(Changelog.areas(release.entries), id: \.self) { area in
            Section {
                ForEach(release.entries.filter { $0.area == area }) { row($0) }
            } header: {
                Self.label(area).font(.headline)
            }
        }
    }

    /// An area the table does not know keeps the name it has in the file.
    static func label(_ area: String) -> some View {
        let known = WhatsNewView.areas[area]
        return Label {
            Text(verbatim: known.map { L($0.0) } ?? area)
        } icon: {
            Image(systemName: known?.1 ?? "circle")
        }
    }

    private func row(_ entry: Changelog.Entry) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            if let kind = WhatsNewView.kinds.first(where: { $0.id == entry.kind }) {
                Image(systemName: kind.icon).foregroundStyle(kind.tint).frame(width: 18)
                    .help(LocalizedStringKey(kind.name)).accessibilityLabel(Text(LocalizedStringKey(kind.name)))
            }
            VStack(alignment: .leading, spacing: 3) {
                if let title = entry.title { Text(Self.markdown(title)).fontWeight(.semibold) }
                Text(Self.markdown(entry.body)).font(.callout)
                    .foregroundStyle(entry.title == nil ? .primary : .secondary)
            }
            .fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
        }
        .padding(.vertical, 5)
    }

    /// The file is Markdown: its `code` is drawn as code.
    private static func markdown(_ text: String) -> AttributedString {
        (try? AttributedString(markdown: text)) ?? AttributedString(text)
    }
}
