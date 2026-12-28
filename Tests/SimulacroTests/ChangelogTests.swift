import AppKit
import Testing

@testable import Simulacro

struct ChangelogTests {
    @Test func readsReleasesGroupsAndEntries() {
        let releases = Changelog.parse(
            """
            # Changelog

            Notable changes. A line of the introduction is no entry.

            ## [Unreleased]

            ### Added

            #### Activity

            - **Marks have a name.** Two words: `a` and b.
            - A long one that
              goes on in the next line.

            #### Flows

            - **No more to say.**

            ## [0.1.0] - 2026-12-24

            ### Fixed

            - `tap` pressed twice.
            """)
        #expect(releases.map(\.id) == ["Unreleased", "0.1.0"])
        #expect(releases.map(\.date) == ["", "2026-12-24"])
        let entries = releases.flatMap(\.entries)
        #expect(entries.map(\.kind) == ["Added", "Added", "Added", "Fixed"])
        #expect(entries.map(\.area) == ["Activity", "Activity", "Flows", ""])  // a release does not inherit the last heading
        #expect(entries.map(\.title) == ["Marks have a name", nil, "No more to say", nil])
        #expect(entries.map(\.body) == ["Two words: `a` and b.", "A long one that goes on in the next line.", "", "`tap` pressed twice."])
        #expect(Changelog.areas(entries) == ["Activity", "Flows", ""])
        #expect(Changelog.filter(releases, kind: "Fixed").map(\.id) == ["0.1.0"])
        #expect(Changelog.filter(releases, search: " MARKS ").flatMap(\.entries) == [entries[0]])
        #expect(Changelog.filter(releases, area: "Flows").flatMap(\.entries) == [entries[2]])
        #expect(Changelog.filter(releases, kind: "Added", search: "twice").isEmpty)
    }

    /// The real file: every entry is shown, with a title, under headings the window has a name for.
    @Test @MainActor func theRealChangelogIsReadWhole() throws {
        let file = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("../../CHANGELOG.md")
        let text = try String(contentsOf: file, encoding: .utf8)
        let entries = Changelog.parse(text).flatMap(\.entries)
        #expect(entries.count == text.split(separator: "\n").count { $0.hasPrefix("- ") })
        #expect(entries.filter { $0.title == nil || $0.body.isEmpty }.map(\.text) == [])
        #expect(Set(entries.map(\.kind)).isSubset(of: WhatsNewView.kinds.map(\.id)))
        #expect(Set(entries.map(\.area)).isSubset(of: WhatsNewView.areas.keys), "\(Set(entries.map(\.area)))")
        for (_, icon) in WhatsNewView.areas.values {
            #expect(NSImage(systemSymbolName: icon, accessibilityDescription: nil) != nil, Comment(rawValue: icon))
        }
    }
}
