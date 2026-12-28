import Foundation
import SQLite3
import Testing

@testable import Simulacro

/// What an app keeps on a physical device: reading `devicectl`'s answers and the copy of its data.
struct DeviceDataTests {
    private let files = Data(
        """
        {"result":{"files":[
        {"relativePath":"Documents","resources":{"isDirectory":true},"metadata":{"size":64}},
        {"relativePath":"Documents/a.db","resources":{"isDirectory":false},"metadata":{"size":3000}},
        {"relativePath":"Library/Caches/b","resources":{"isDirectory":false},"metadata":{"size":1000}}]}}
        """.utf8)
    private let failed = Data(
        #"{"error":{"userInfo":{"NSLocalizedDescription":{"string":"The system failed."}}},"info":{"outcome":"failed"}}"#.utf8)

    @Test func listsFilesAndSaysWhyItCouldNot() {
        #expect(
            DeviceData.files(files) == .success([.init(path: "Documents/a.db", size: 3000), .init(path: "Library/Caches/b", size: 1000)]))
        #expect(DeviceData.files(failed) == .failure(.init(message: "The system failed.")))
        #expect(DeviceData.problem(files) == nil)
        guard case .failure = DeviceData.files(Data()) else {
            Issue.record("no answer is not an empty folder")
            return
        }
    }

    @Test func infoTellsTheAppByItsFolderAndNotByItsExecutable() {
        let apps = Data(
            """
            {"result":{"apps":[{"bundleIdentifier":"a.b","name":"One","version":"1.2","bundleVersion":"7",
            "url":"file:///private/var/containers/Bundle/Application/AAA/Runner.app/"}]}}
            """.utf8)
        func open(_ paths: String...) -> String? {
            let list = paths.enumerated().map { #"{"executable":"file://\#($1)","processIdentifier":\#($0 + 10)}"# }
            let groups = DeviceData.info(
                "a.b", device: "D", apps: apps, processes: Data(#"{"result":{"runningProcesses":[\#(list.joined(separator: ","))]}}"#.utf8),
                devices: Data(), files: files)
            #expect(groups.first { $0.id == "data" }?.rows.first { $0.id == "files" }?.value == "2")
            return groups.first { $0.id == "running" }?.rows.first?.value
        }
        let other = "/private/var/containers/Bundle/Application/BBB/Runner.app/Runner"
        #expect(open(other, "/var/containers/Bundle/Application/AAA/Runner.app/Runner") == "Yes (pid 11)")
        #expect(open(other) == "No")
        #expect(open("/private/var/containers/Bundle/Application/AAA/Runner.app/PlugIns/W.appex/W") == "No", "a widget is not the app")
    }

    @Test func reportsOfAnAppNewestFirst() {
        let all = [
            "Runner-2026-12-20-101010.ips", "Runner-2026-12-21-231551.ips", "Runner.cpu_resource-2026-12-21-231551.ips",
            "Runner Two-2026-12-21-231551.ips", "JetsamEvent-2026-12-21-231551.ips", "Runner-2026-12-19-101010.000.ips",
        ].map { DeviceData.File(path: $0, size: 1) }
        #expect(DeviceData.reports(all, of: "Runner", limit: 2) == ["Runner-2026-12-21-231551.ips", "Runner-2026-12-20-101010.ips"])
        #expect(DeviceData.reports(all, of: "Runner").count == 3)
    }

    /// The device writes its folder in lower case, and none of the app's own frames were told from the system's.
    @Test func theAppsOwnFramesInAReportOfADevice() throws {
        let report = """
            {"app_name":"Runner"}
            {"pid":1,"bundleInfo":{"CFBundleIdentifier":"a.b"},"threads":[{"triggered":true,"frames":[
            {"imageIndex":0,"symbol":"abort"},{"imageIndex":1,"symbol":"mine"}]}],"usedImages":[
            {"name":"libsystem_c.dylib","path":"/usr/lib/system/libsystem_c.dylib"},
            {"name":"Runner","path":"/private/var/containers/Bundle/Application/AAA/Runner.app/Runner"}]}
            """
        try #expect(#require(Crash.parse(report)).culprits.map(\.symbol) == ["mine"])
    }

    @Test func readsThePreferencesOfACopy() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let preferences = folder.appendingPathComponent("Library/Preferences")
        try FileManager.default.createDirectory(at: preferences, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let values: [String: Any] = [
            "on": true, "count": 1, "rate": 1.5, "name": "x", "list": [1, 2], "when": Date(timeIntervalSince1970: 0),
            "json": Data(#"{"a":1}"#.utf8), "raw": Data([0, 255]), "long": String(repeating: "a", count: 20000),
        ]
        try PropertyListSerialization.data(fromPropertyList: values, format: .binary, options: 0)
            .write(to: preferences.appendingPathComponent("a.b.plist"))
        #expect(DeviceData.stores(in: folder) == ["a.b"])
        let dump = DeviceData.defaults("a.b", suite: "", in: folder)
        let types = Dictionary(uniqueKeysWithValues: dump.items.map { ($0.key, $0.type) })
        #expect(
            types == [
                "on": "bool", "count": "int", "rate": "real", "name": "string", "list": "json", "when": "date", "json": "data",
                "raw": "data", "long": "string",
            ])
        func value(_ key: String) -> String? { dump.items.first { $0.key == key }?.value }
        #expect(value("on") == "true")
        #expect(value("when") == "1970-01-01T00:00:00Z")
        #expect(value("json") == "{\n  \"a\" : 1\n}")
        #expect(value("raw") == "<2 bytes, not text> 00ff")
        #expect(dump.items.first { $0.key == "long" }?.truncated == true)
        #expect(DeviceData.defaults("a.b", suite: "none", in: folder).items.isEmpty)
        #expect(DeviceData.inside(DeviceData.root.appendingPathComponent("UUID/Documents/a.db")) == "Documents/a.db")
    }

    @Test func readsTheLogsOfADevice() throws {
        let text = """
            2026-12-21 23:42:57.029106-0600 TestApp[694:15163] [test] line from Logger
            2026-12-21 23:42:57.030000-0600 My App[694:15163] line from NSLog
            that goes on

            [here]
            2026-12-21 23:42:58.000-0600 TestApp[694:15163] [] none
            """
        let read = DeviceConsole.Message.parse(text)
        #expect(read.map(\.text) == ["line from Logger", "line from NSLog\nthat goes on\n\n[here]", "none"])
        #expect(read.map(\.origin) == ["test", "", ""])
        #expect(abs(read[0].time - 1_797_918_177.029) <= 0.001)
        #expect(DeviceConsole.Message.parse("loose", now: 5) == [.init(time: 5, text: "loose")])
        let line = try #require(read[0].line(app: "a.b"))
        let entry = try JSONDecoder().decode(ConsoleEntry.self, from: line)
        #expect([entry.app, entry.console.message, entry.console.origin, entry.kind] == ["a.b", "line from Logger", "test", "app"])
    }

    /// With TestApp installed on a real device: SIMULACRO_TEST_DEVICE=<identifier> swift test --filter logsOfARealDevice
    @Test(needs("SIMULACRO_TEST_DEVICE", why: "needs a physical device"), .timeLimit(.minutes(1))) @MainActor func logsOfARealDevice()
        async throws
    {
        let device = try #require(ProcessInfo.processInfo.environment["SIMULACRO_TEST_DEVICE"])
        let app = "dev.renes.simulacro.testapp"
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let launch = { (app: String, ended: @escaping @MainActor @Sendable (String?) -> Void) throws -> DeviceConsole in
            var command = try #require(
                Devices.translate(
                    ["launch", "booted", app], device: device,
                    environment: ["SIMCTL_CHILD_OS_ACTIVITY_DT_MODE": "enable", "SIMCTL_CHILD_TESTAPP_NO_PUSH": "1"]))
            command.insert("--console", at: 3)
            return DeviceConsole.start(command, app: app, name: "TestApp", device: device, place: "P", in: folder, blank: {}, ended: ended)
        }
        let (ended, endedNow) = AsyncStream<Void>.makeStream()
        let console = try launch(app) { problem in
            #expect(problem == nil)
            endedNow.yield()
        }
        try await Task.sleep(for: .seconds(4))
        _ = Devices.query(["device", "process", "openURL", "--device", device, "testapp://log"])
        try await Task.sleep(for: .seconds(3))
        let file = try #require(FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil).first)
        let session = try #require(Session(url: file))
        #expect(session.running)
        #expect([session.app, session.device, session.place] == [app, device, "P"])
        let lines = session.read().console
        for text in ["line from print", "line from NSLog", "line from Logger info", "line from Logger error"] {
            #expect(lines.filter { $0.console.message == text }.count == 1, Comment(rawValue: text))
        }
        #expect(
            !(lines.contains { $0.console.message.hasPrefix("Launched application") || $0.console.message.hasPrefix("Waiting for the") }))
        #expect(lines.contains { $0.console.origin == "test" })
        // The clocks may differ a little, but a date read wrong would be off by hours.
        #expect(lines.allSatisfy { abs($0.time - session.start.timeIntervalSince1970) < 60 })
        console.stop()
        for await _ in ended { break }  // stopped
        #expect(!session.refreshed().running)
        let processes = String(decoding: Devices.query(["device", "info", "processes", "--device", device]), as: UTF8.self)
        #expect(processes.contains("TestApp.app"), "no longer listening must not close the app")
        let (refused, refusedNow) = AsyncStream<Void>.makeStream()
        _ = try launch("no.such.app") { problem in
            #expect(!(problem?.isEmpty ?? true))
            refusedNow.yield()
        }
        for await _ in refused { break }  // no such app
        try #expect(FileManager.default.contentsOfDirectory(atPath: folder.path).count == 1, "nothing opened, no session")
    }

    /// SIMULACRO_TEST_FLUTTER=<bundle id of a Flutter app in debug>, with the device as above.
    @Test(needs("SIMULACRO_TEST_DEVICE", "SIMULACRO_TEST_FLUTTER", why: "needs a physical device"), .timeLimit(.minutes(1)))
    @MainActor func tellsAFlutterAppInDebugThatStaysBlank() async throws {
        let environment = ProcessInfo.processInfo.environment
        let device = try #require(environment["SIMULACRO_TEST_DEVICE"])
        let app = try #require(environment["SIMULACRO_TEST_FLUTTER"])
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        var command = try #require(Devices.translate(["launch", "booted", app], device: device))
        command.insert("--console", at: 3)
        let (blank, blankNow) = AsyncStream<Void>.makeStream()
        let console = DeviceConsole.start(
            command, app: app, name: "", device: device, place: "", in: folder, blank: { blankNow.yield() }, ended: { _ in })
        for await _ in blank { break }  // says so
        console.stop()
    }

    /// The whole error of an app whose signature had expired filled the panel, over its buttons.
    @Test func anErrorOfTheDeviceInALineOrTwo() {
        let long = """
            ERROR: The application failed to launch. (com.apple.dt.CoreDeviceError error 10002 (0x2712))
                   BundleIdentifier = a.b
                   ----------------------------------------
                       The request to open "a.b" failed. (FBSOpenApplicationServiceErrorDomain error 1 (0x01))
                       NSLocalizedFailureReason = The request was denied.
                       ----------------------------------------
                           NSLocalizedFailureReason = WHY
                           BSErrorCodeDescription = Security
            """
        #expect(PanelModel.problem(1, long) == "The application failed to launch.\nWHY")
        let expired = long.replacingOccurrences(of: "WHY", with: "Unable to launch a.b because it has an invalid code signature")
        #expect(PanelModel.problem(1, expired) == L("panel.device_untrusted"))
        #expect(PanelModel.problem(1, "ERROR: No.") == "No.")
        #expect(PanelModel.problem(1, "An error of simctl\nin two lines") == "An error of simctl\nin two lines")
    }

    @Test @MainActor func onlyTheTabsThatWorkOnADevice() {
        let tabs = PanelModel.monitorTabs
        #expect(tabs(false, false, false) == MonitorView.tabs.map(\.id))
        #expect(tabs(true, false, false) == ["logs", "data", "info"])
        #expect(tabs(false, false, false).last == "info" && MonitorView.tabs.last?.id == "info", "always the last")
        #expect(tabs(true, true, false) == ["activity", "requests", "logs", "data", "info"])
        #expect(tabs(true, false, true).contains("flows"), "a flow being recorded can still be stopped")
    }

    /// Two questions at once to a database copied while its app had it open: one in five said "database is locked".
    @Test func asksACopiedDatabaseSeveralThingsAtOnce() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let live = folder.appendingPathComponent("live.db").path
        var database: OpaquePointer?
        #expect(sqlite3_open(live, &database) == SQLITE_OK)
        defer { sqlite3_close(database) }
        let fill = """
            PRAGMA journal_mode=WAL; CREATE TABLE t(a);
            INSERT INTO t WITH RECURSIVE n(i) AS (SELECT 1 UNION ALL SELECT i + 1 FROM n WHERE i < 20000) SELECT i FROM n;
            """
        #expect(sqlite3_exec(database, fill, nil, nil, nil) == SQLITE_OK)
        for round in 0..<12 {
            let copy = folder.appendingPathComponent("copy\(round).db")
            for part in ["", "-wal"] { try FileManager.default.copyItem(atPath: live + part, toPath: copy.path + part) }
            DispatchQueue.concurrentPerform(iterations: 4) { _ in
                let answer = LocalDB.select("SELECT count(*) FROM t", in: copy)
                #expect(answer.rows == [["20000"]], Comment(rawValue: answer.error))
            }
        }
    }
}
