import XCTest

@testable import Simulacro

final class ChangelogTests: XCTestCase {
    func testReadsReleasesGroupsAndEntries() {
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
        XCTAssertEqual(releases.map(\.id), ["Unreleased", "0.1.0"])
        XCTAssertEqual(releases.map(\.date), ["", "2026-12-24"])
        let entries = releases.flatMap(\.entries)
        XCTAssertEqual(entries.map(\.kind), ["Added", "Added", "Added", "Fixed"])
        XCTAssertEqual(entries.map(\.area), ["Activity", "Activity", "Flows", ""])  // a release does not inherit the last heading
        XCTAssertEqual(entries.map(\.title), ["Marks have a name", nil, "No more to say", nil])
        XCTAssertEqual(
            entries.map(\.body), ["Two words: `a` and b.", "A long one that goes on in the next line.", "", "`tap` pressed twice."])
        XCTAssertEqual(Changelog.areas(entries), ["Activity", "Flows", ""])
        XCTAssertEqual(Changelog.filter(releases, kind: "Fixed").map(\.id), ["0.1.0"])
        XCTAssertEqual(Changelog.filter(releases, search: " MARKS ").flatMap(\.entries), [entries[0]])
        XCTAssertEqual(Changelog.filter(releases, area: "Flows").flatMap(\.entries), [entries[2]])
        XCTAssertTrue(Changelog.filter(releases, kind: "Added", search: "twice").isEmpty)
    }

    /// The real file: every entry is shown, with a title, under headings the window has a name for.
    @MainActor func testTheRealChangelogIsReadWhole() throws {
        let file = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("../../CHANGELOG.md")
        let text = try String(contentsOf: file, encoding: .utf8)
        let entries = Changelog.parse(text).flatMap(\.entries)
        XCTAssertEqual(entries.count, text.split(separator: "\n").count { $0.hasPrefix("- ") })
        XCTAssertEqual(entries.filter { $0.title == nil || $0.body.isEmpty }.map(\.text), [])
        XCTAssertTrue(Set(entries.map(\.kind)).isSubset(of: WhatsNewView.kinds.map(\.id)))
        XCTAssertTrue(Set(entries.map(\.area)).isSubset(of: WhatsNewView.areas.keys), "\(Set(entries.map(\.area)))")
        for (_, icon) in WhatsNewView.areas.values {
            XCTAssertNotNil(NSImage(systemSymbolName: icon, accessibilityDescription: nil), icon)
        }
    }
}
