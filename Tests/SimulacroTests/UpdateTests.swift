import Foundation
import Testing

@testable import Simulacro

struct UpdateTests {
    private func answer(
        tag: String = "v0.3.0", name: String = "Simulacro-0.3.0.zip", from: String = Update.files + "v0.3.0/Simulacro-0.3.0.zip",
        digest: String? = "sha256:AB12"
    ) throws -> Data {
        var asset: [String: Any] = ["name": name, "size": 5_560_325, "browser_download_url": from]
        asset["digest"] = digest
        return try JSONSerialization.data(withJSONObject: ["tag_name": tag, "body": "- One", "assets": [asset]])
    }

    @Test func readsTheLatestReleaseOfGitHub() throws {
        let release = try #require(Update.Release(answer()))
        #expect(release.version == "0.3.0" && release.size == 5_560_325 && release.digest == "ab12" && release.notes == "- One")
    }

    /// The file has to be the one of that version, in the releases of Simulacro, with something to check it against.
    @Test func aReleaseThatIsNotWhatItShouldBeIsNone() throws {
        #expect(try Update.Release(answer(tag: "nightly")) == nil)
        #expect(try Update.Release(answer(name: "Other.zip")) == nil)
        #expect(try Update.Release(answer(from: "https://example.com/Simulacro-0.3.0.zip")) == nil)
        #expect(try Update.Release(answer(from: "http://github.com/resand/simulacro/releases/download/v0.3.0/Simulacro-0.3.0.zip")) == nil)
        #expect(try Update.Release(answer(digest: nil)) == nil)
        #expect(Update.Release(Data("<html>".utf8)) == nil)
    }

    @Test func versionsAreComparedByTheirNumbers() {
        #expect(Update.newer("0.10.0", than: "0.9.1") && Update.newer("1.0", than: "0.99.99"))
        #expect(!Update.newer("0.2.0", than: "0.2.0") && !Update.newer("0.2", than: "0.2.0") && !Update.newer("0.1.9", than: "0.2.0"))
        #expect(
            !Update.newer("Unreleased", than: "0.2.0") && !Update.newer("0.3.0-beta", than: "0.2.0") && !Update.newer("0.3.0", than: "?"))
    }

    @Test func theNewsAreThoseSinceTheLastVersionOnce() {
        let all = ["Unreleased", "0.4.0", "0.3.0", "0.2.0", "0.1.0"].map { Changelog.Release(id: $0, date: "") }
        func news(_ last: String?, first: Bool = false) -> [String] {
            Update.news(all, last: last, current: "0.4.0", firstTime: first).map(\.id)
        }
        #expect(news("0.2.0") == ["0.4.0", "0.3.0"], "a version was skipped: its changes are new too")
        #expect(news("0.4.0").isEmpty, "once")
        #expect(news(nil) == ["0.4.0"], "from 0.2.0 or earlier, which did not write it down")
        #expect(news(nil, first: true).isEmpty, "the first time there is nothing to compare with")
        #expect(news("0.5.0").isEmpty, "back to an older one")
    }

    /// Built here and signed by nobody: what is downloaded has to pass the same check.
    @Test func onlyAnAppSignedByItsDeveloperTakesThePlace() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let app = try fakeApp(in: folder, version: "0.3.0", system: "26.0")
        let system = OperatingSystemVersion(majorVersion: 26, minorVersion: 1, patchVersion: 0)
        func problem(_ release: String, current: String, system: OperatingSystemVersion, rule: String) -> String? {
            Update.problem(with: app, release: release, current: current, system: system, rule: rule)?.key
        }
        #expect(problem("0.3.0", current: "0.2.0", system: system, rule: Update.ours) == "update.not_ours")
        let anyone = #"identifier "dev.renes.updatetest""#
        #expect(problem("0.3.0", current: "0.2.0", system: system, rule: anyone) == nil)
        #expect(problem("0.4.0", current: "0.2.0", system: system, rule: anyone) == "update.not_ours", "it is not the version announced")
        #expect(problem("0.3.0", current: "0.3.0", system: system, rule: anyone) == "update.not_ours", "it is not newer")
        let old = OperatingSystemVersion(majorVersion: 25, minorVersion: 9, patchVersion: 0)
        #expect(problem("0.3.0", current: "0.2.0", system: old, rule: anyone) == "update.needs_macos")
        try Data("changed".utf8).write(to: app.appendingPathComponent("Contents/Resources/file"))
        #expect(problem("0.3.0", current: "0.2.0", system: system, rule: anyone) == "update.not_ours", "changed after it was signed")
    }

    @Test func ifItCannotBeReplacedItStaysAsItWas() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let place = folder.appendingPathComponent("My Simulacro.app")
        try FileManager.default.createDirectory(at: place, withIntermediateDirectories: true)
        try Data("old".utf8).write(to: place.appendingPathComponent("file"))
        #expect(throws: Update.Problem.self) { try Update.replace(place, with: folder.appendingPathComponent("missing/Simulacro.app")) }
        #expect(try String(contentsOf: place.appendingPathComponent("file"), encoding: .utf8) == "old")
        #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path) == ["My Simulacro.app"])
    }

    @Test @MainActor func aCopyBuiltByHandIsNeverReplaced() {
        let updater = Updater()
        updater.release = Update.Release(version: "9.9.9", notes: "", size: 1)
        (updater.step, updater.official) = (.available, false)
        updater.install(
            mayQuit: {
                Issue.record("it went on")
                return false
            }, reopen: { _ in })
        #expect(updater.step == .available)
    }

    @Test @MainActor func lookingWhenItOpensSpeaksOnlyOfANewerVersion() async {
        let updater = Updater()
        let same = await updater.look(than: "0.6.0") { Update.Release(version: "0.6.0", notes: "", size: 1) }
        #expect(same == nil && updater.pending == nil && updater.release == nil)
        let offline = await updater.look(than: "0.6.0") { throw Update.Problem(key: "update.no_internet") }
        #expect(offline == nil && updater.step == .checking)  // not a failure to show
        let found = await updater.look(than: "0.5.0") { Update.Release(version: "0.6.0", notes: "", size: 1) }
        #expect(found?.version == "0.6.0" && updater.pending == found && updater.step == .available)
        // Left for later, and shown again from the mark.
        (updater.release, updater.step) = (nil, .checking)
        updater.offer()
        #expect(updater.release == found && updater.step == .available)
    }

    private func fakeApp(in folder: URL, version: String, system: String) throws -> URL {
        let contents = folder.appendingPathComponent("Simulacro.app/Contents")
        for name in ["MacOS", "Resources"] {
            try FileManager.default.createDirectory(at: contents.appendingPathComponent(name), withIntermediateDirectories: true)
        }
        try FileManager.default.copyItem(atPath: "/usr/bin/true", toPath: contents.appendingPathComponent("MacOS/Simulacro").path)
        try Data("original".utf8).write(to: contents.appendingPathComponent("Resources/file"))
        let info: NSDictionary = [
            "CFBundleIdentifier": "dev.renes.updatetest", "CFBundleExecutable": "Simulacro", "CFBundlePackageType": "APPL",
            "CFBundleShortVersionString": version, "LSMinimumSystemVersion": system,
        ]
        try info.write(to: contents.appendingPathComponent("Info.plist"))
        let app = contents.deletingLastPathComponent()
        #expect(FlowMap.run("/usr/bin/codesign", ["-s", "-", "--force", app.path]).status == 0)
        return app
    }
}
