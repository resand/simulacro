import XCTest

@testable import Simulacro

/// What is read of an installed app: its bundle, its data, its defaults and its builds.
final class AppDataTests: XCTestCase {
    func testDefaultsValueMustFitItsType() {
        XCTAssertNil(DefaultsItem.problem(type: "string", text: ""))
        XCTAssertNil(DefaultsItem.problem(type: "bool", text: "true"))
        XCTAssertEqual(DefaultsItem.problem(type: "bool", text: "yes"), "bool")
        XCTAssertEqual(DefaultsItem.problem(type: "int", text: "7x"), "int")
        XCTAssertNil(DefaultsItem.problem(type: "real", text: "-1.5"))
        XCTAssertNil(DefaultsItem.problem(type: "json", text: #"[1, {"a": true}]"#))
        XCTAssertEqual(DefaultsItem.problem(type: "json", text: "7"), "json")  // a bare number is not a container
        XCTAssertEqual(DefaultsItem.problem(type: "json", text: "[null]"), "null")  // would throw inside the app
        XCTAssertEqual(DefaultsItem.problem(type: "date", text: "x"), "type")
        for id in ["bool", "int", "real", "json", "null", "type"] { XCTAssertNotNil(DefaultsItem.problems[id]) }
    }

    func testDefaultsDumpIsReadAndCutValuesAreReadOnly() throws {
        let json = #"""
            {"id":"1","app":"a.b","suite":"a.b","items":[{"key":"k","type":"json","value":"[\n 1\n]","truncated":false},
            {"key":"big","type":"string","value":"…","truncated":true},{"key":"d","type":"date","value":"2026","truncated":false}]}
            """#
        let dump = try JSONDecoder().decode(DefaultsDump.self, from: Data(json.utf8))
        XCTAssertEqual(dump.items.map(\.editable), [true, false, false])
        XCTAssertEqual(dump.text.split(separator: "\n").first.map(String.init), "k\tjson\t[\\n 1\\n]")
    }

    func testDerivedDataFolderNamesLoseTheirHash() {
        XCTAssertEqual(DerivedData.project("Shop-dkxhqtzlvmcqzrfgkzzgxyabcdef"), "Shop")
        XCTAssertEqual(DerivedData.project("My-App-dkxhqtzlvmcqzrfgkzzgxyabcdef"), "My-App")
        XCTAssertEqual(DerivedData.project("ModuleCache.noindex"), "ModuleCache.noindex")
    }

    /// Sizes and the trash are exercised on a throwaway folder, never on the real DerivedData.
    func testFoldersAreMeasuredAndListed() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("simulacro-derived-\(UUID().uuidString)")
        let project = root.appendingPathComponent("App-dkxhqtzlvmcqzrfgkzzgxyabcdef")
        try FileManager.default.createDirectory(at: project, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try Data(count: 10_000).write(to: project.appendingPathComponent("blob"))
        try Data().write(to: root.appendingPathComponent("loose-file"))
        // The loose file is not a project.
        XCTAssertEqual(DerivedData.projects(in: root).map(\.lastPathComponent), [project.lastPathComponent])
        XCTAssertGreaterThanOrEqual(DerivedData.size(of: project), 10_000)
        // Moving to the Trash is not exercised here: it would leave a folder in the real Trash on every run.
        XCTAssertNil(DerivedData.trash([root.appendingPathComponent("missing")]))  // nothing there is not an error
    }

    func testBuildTimesComeFromTheLogManifest() throws {
        let log = { (start: Double, stop: Double, status: String) -> [String: Any] in
            [
                "timeStartedRecording": start, "timeStoppedRecording": stop, "schemeIdentifier-schemeName": "dev", "title": "Build",
                "primaryObservable": ["highLevelStatus": status],
            ]
        }
        let plist: [String: Any] = [
            "logs": ["a": log(1000, 1060, "S"), "b": log(2000, 2030, "W"), "c": log(3000, 3002, "E"), "bad": ["x": 1]]
        ]
        let data = try PropertyListSerialization.data(fromPropertyList: plist, format: .binary, options: 0)
        let builds = BuildStats.parse(data, project: "App").sorted { $0.start > $1.start }
        XCTAssertEqual(builds.map(\.seconds), [2, 30, 60])
        let summary = BuildStats.Summary(project: "App", builds: builds)
        XCTAssertEqual(summary.average, 45)  // the failed build is left out
        XCTAssertEqual(summary.total(since: Date(timeIntervalSinceReferenceDate: 1500)), 32)
        XCTAssertEqual(BuildStats.clock(63), "1m 03s")
        XCTAssertEqual(BuildStats.clock(42.4), "42s")
        XCTAssertEqual(BuildStats.parse(Data("junk".utf8), project: "App"), [])
    }

    func testAppInfoReadsABundle() throws {
        let manager = FileManager.default
        let bundle = manager.temporaryDirectory.appendingPathComponent("simulacro-test-\(UUID().uuidString)/Shop.app")
        defer { try? manager.removeItem(at: bundle.deletingLastPathComponent()) }
        try manager.createDirectory(at: bundle.appendingPathComponent("Frameworks/Kit.framework"), withIntermediateDirectories: true)
        try manager.createDirectory(at: bundle.appendingPathComponent("es.lproj"), withIntermediateDirectories: true)
        try Data(count: 3000).write(to: bundle.appendingPathComponent("Frameworks/Kit.framework/Kit"))
        try Data(count: 10).write(to: bundle.appendingPathComponent("Frameworks/libclang_rt.tsan_iossim_dynamic.dylib"))
        let info: [String: Any] = [
            "CFBundleName": "Shop", "CFBundleIdentifier": "com.example.shop", "CFBundleShortVersionString": "2.1", "CFBundleVersion": "7",
            "UIDeviceFamily": [1, 2], "NSCameraUsageDescription": "To scan codes",
            "CFBundleURLTypes": [["CFBundleURLSchemes": ["shop"]]],
        ]
        XCTAssertTrue((info as NSDictionary).write(to: bundle.appendingPathComponent("Info.plist"), atomically: true))
        let groups = AppInfo.read(bundle: bundle)
        // This bundle names no executable: nothing is handed to the tool that reads entitlements (it crashes on a folder).
        XCTAssertTrue(AppInfo.entitlements(of: bundle).isEmpty)
        func value(_ group: String, _ row: String) -> String? {
            groups.first { $0.id == group }?.rows.first { $0.id == row || $0.name == row }?.value
        }
        XCTAssertEqual(value("general", "bundle"), "com.example.shop")
        XCTAssertEqual(value("general", "version"), "2.1")
        XCTAssertEqual(value("general", "devices"), "iPhone, iPad")
        XCTAssertEqual(value("general", "languages"), "1: es")
        XCTAssertEqual(value("build", "sanitizers"), "Thread Sanitizer")
        XCTAssertEqual(value("capabilities", "schemes"), "shop")
        XCTAssertEqual(value("permissions", "NSCameraUsageDescription"), "To scan codes")
        XCTAssertEqual(groups.first { $0.id == "frameworks" }?.rows.first?.name, "Kit.framework")  // the biggest first
        XCTAssertNil(value("general", "minimum"))  // what the bundle does not say is not shown
        XCTAssertEqual([AppInfo.xcode("2730"), AppInfo.xcode("1641"), AppInfo.xcode("x")], ["27.3", "16.4.1", "x"])
        XCTAssertTrue(AppInfo.text(groups).contains("  Bundle ID\tcom.example.shop"))
    }

    func testAppInfoReadsWhatABinaryAndItsManifestsSay() throws {
        let links = AppInfo.linked(
            "x:\n\t@rpath/App.debug.dylib (compatibility version 0)\n\t/System/Library/Frameworks/MapKit.framework/MapKit (c)\n"
                + "\t/usr/lib/swift/libswiftCombine.dylib (c)\n\t/usr/lib/libc++.1.dylib (c)\n")
        XCTAssertEqual(links.frameworks, ["MapKit"])
        XCTAssertEqual(links.swift, ["Combine"])
        let symbols =
            "_$s4Shop4CartV3addyyF\n_$s4Shop4CartVMn\n_$s4Shop4CartVMa\n_$s4Shop4CartVN\n"
            + String(repeating: "_$s9Alamofire7SessionC\n", count: 3)
            + "_$s5Stray1AV\n_$s10Foundation4DataV4ShopE\n_$sSS4ShopE\n_OBJC_CLASS_$_FIRApp\n_main\n"
        XCTAssertEqual(AppInfo.modules(symbols, system: ["Foundation"]).map(\.name), ["Shop", "Alamofire"])
        XCTAssertEqual(AppInfo.objectiveC(symbols).first?.name, "Firebase")
        let kinds = AppInfo.kinds([("a/x.png", 10), ("y.PNG", 5), ("z", 3)])
        XCTAssertEqual(kinds.map(\.kind), [".png", "(no extension)"])
        XCTAssertEqual(kinds.first?.count, 2)
        let privacy = AppInfo.privacy([
            "NSPrivacyTracking": false,
            "NSPrivacyAccessedAPITypes": [
                ["NSPrivacyAccessedAPIType": "NSPrivacyAccessedAPICategoryUserDefaults", "NSPrivacyAccessedAPITypeReasons": ["CA92.1"]]
            ],
        ])
        XCTAssertEqual(privacy.first?.2, "No")
        XCTAssertEqual(privacy.last?.1, "API: UserDefaults")
        XCTAssertEqual(privacy.last?.2, "CA92.1")
        let simulator = AppInfo.simulator(
            Data(#"{"devices":{"com.apple.CoreSimulator.SimRuntime.iOS-27-0":[{"state":"Booted","name":"Phone","udid":"U"}]}}"#.utf8))
        XCTAssertEqual(simulator?.rows.map(\.value), ["Phone", "iOS 27.0", "U"])
        let running = AppInfo.running(
            ["memory": 1_048_576, "started": 100.0, "active": 101.5, "permissions": ["Location": "Denied"]], now: 190)
        XCTAssertEqual(running.first?.rows.first { $0.id == "uptime" }?.value, "1 min 30 s")
        XCTAssertEqual(running.first?.rows.first { $0.id == "launch" }?.value, "1.50 s")
        XCTAssertEqual(running.last?.rows.first?.value, "Denied")
    }

    func testAppInfoFindsTheTextsALanguageLacks() throws {
        let manager = FileManager.default
        let bundle = manager.temporaryDirectory.appendingPathComponent("simulacro-test-\(UUID().uuidString)/Shop.app")
        defer { try? manager.removeItem(at: bundle.deletingLastPathComponent()) }
        for (language, texts) in [("en", ["a": "A", "b": "B"]), ("es", ["a": "A"])] {
            let folder = bundle.appendingPathComponent("\(language).lproj")
            try manager.createDirectory(at: folder, withIntermediateDirectories: true)
            XCTAssertTrue((texts as NSDictionary).write(to: folder.appendingPathComponent("Localizable.strings"), atomically: true))
        }
        let rows = AppInfo.strings(in: bundle)
        XCTAssertEqual(rows.map(\.1), ["en", "es"])
        XCTAssertEqual(rows.first?.2, "2 texts")
        XCTAssertEqual(rows.last?.2, "1 texts, 1 missing (b)")
    }

    func testALocalDatabaseIsFoundByItsContentAndReadWithoutChangingIt() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("simulacro-db-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder.appendingPathComponent("Library"), withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appendingPathComponent("Library/store.data")  // not a database-looking name on purpose
        let sql = """
            CREATE TABLE "odd ""name" (id INTEGER, note TEXT, raw BLOB);
            INSERT INTO "odd ""name" VALUES (1, 'two\nlines', x'00ff'), (2, NULL, NULL);
            """
        XCTAssertEqual(FlowMap.run("/usr/bin/sqlite3", [file.path, sql]).status, 0)
        try Data("SQLite format 2".utf8).write(to: folder.appendingPathComponent("fake.sqlite"))
        XCTAssertEqual(LocalDB.find(in: folder).map(\.lastPathComponent), ["store.data"])
        XCTAssertEqual(LocalDB.tables(of: file), ["odd \"name"])
        let rows = LocalDB.rows(of: "odd \"name", in: file)
        XCTAssertEqual(rows.columns, ["id", "note", "raw"])
        XCTAssertEqual(rows.rows, [["1", "two\nlines", "<2 bytes>"], ["2", "NULL", "NULL"]])
        XCTAssertEqual(rows.total, 2)
        XCTAssertEqual(LocalDB.text(rows), "id\tnote\traw\n1\ttwo lines\t<2 bytes>\n2\tNULL\tNULL")
        XCTAssertTrue(LocalDB.rows(of: "missing", in: file).columns.isEmpty)
        // Quotes, commas and line breaks inside a text do not split it; an empty text is still a value.
        XCTAssertEqual(
            LocalDB.parse("'a,b','it''s\nhere',X'00ff',NULL,1.5\n''\n"), [["'a,b'", "'it''s\nhere'", "X'00ff'", "NULL", "1.5"], ["''"]])
        XCTAssertEqual(LocalDB.shown("unistr('a\\u000ab\\\\c''d')"), "a\nb\\c'd")
        XCTAssertEqual(LocalDB.shown("x'00'"), "<1 bytes>")
        XCTAssertEqual(LocalDB.shown("'it''s'"), "it's")
        XCTAssertEqual(LocalDB.shown("''"), "")
        XCTAssertEqual(LocalDB.shown("X'00ff'"), "<2 bytes>")
        XCTAssertEqual(LocalDB.shown("NULL"), "NULL")

        // A typed query: columns as named, an error as SQLite says it, and no way to write or to reach outside the file.
        let answer = LocalDB.select("select id as n, upper(note) AS loud from \"odd \"\"name\" where id = 1; -- why", in: file)
        XCTAssertEqual(answer.columns, ["n", "loud"])
        XCTAssertEqual(answer.rows, [["1", "TWO\nLINES"]])
        XCTAssertFalse(answer.more)
        XCTAssertTrue(LocalDB.select("select nope from nowhere", in: file).error.contains("no such table"))
        XCTAssertEqual(LocalDB.select("select 1 where 0", in: file), LocalDB.Rows())
        XCTAssertFalse(LocalDB.select("pragma table_info(\"odd \"\"name\")", in: file).rows.isEmpty)
        let outside = folder.appendingPathComponent("written.txt").path
        for attempt in [
            "insert into \"odd \"\"name\" values (3, 'x', null)", "delete from \"odd \"\"name\"", "drop table \"odd \"\"name\"",
            "select writefile('\(outside)', 'x')", "attach database '\(outside)' as other", "vacuum into '\(outside)'",
            ".shell touch \(outside)", ".output \(outside)", "select 1; .shell touch \(outside)",
        ] {
            XCTAssertFalse(LocalDB.select(attempt, in: file).error.isEmpty, attempt)
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: outside))
        XCTAssertEqual(LocalDB.rows(of: "odd \"name", in: file).total, 2)
        XCTAssertNotNil(LocalDB.problem("  "))
        // Only statements that read are taken at all.
        for query in ["select 1", "  WITH a AS (SELECT 1) SELECT * FROM a", "explain query plan select 1", "PRAGMA table_info(t)"] {
            XCTAssertTrue(LocalDB.isQuery(query), query)
        }
        for other in ["insert into t values (1)", "update t set a = 1", "delete from t", "drop table t", "create table x(a)", "vacuum", ""]
        {
            XCTAssertFalse(LocalDB.isQuery(other), other)
            XCTAssertNotNil(LocalDB.problem(other), other)
        }
        // More rows than are shown: cut by SQLite, and counted.
        let many = "WITH RECURSIVE n(i) AS (SELECT 1 UNION ALL SELECT i + 1 FROM n WHERE i < 500) SELECT i FROM n"
        let cut = LocalDB.select(many, in: file)
        XCTAssertEqual(cut.rows.count, LocalDB.limit)
        XCTAssertTrue(cut.more)
    }

    func testTheQueryBuilderWritesTheSQL() {
        XCTAssertEqual(LocalDB.build(table: "t"), "SELECT * FROM \"t\"")
        let conditions = [
            LocalDB.Condition(column: "name", op: "contains", value: "50%_o'k"), LocalDB.Condition(column: "age", op: "ge", value: "18"),
            LocalDB.Condition(column: "", op: "eq", value: "x"), LocalDB.Condition(column: "city", op: "eq", value: ""),  // half filled in
            LocalDB.Condition(column: "gone", op: "null"),
        ]
        XCTAssertEqual(
            LocalDB.build(table: "t", conditions: conditions, order: "age", descending: true),
            #"SELECT * FROM "t" WHERE "name" LIKE '%50\%\_o''k%' ESCAPE '\' AND "age" >= 18 AND "gone" IS NULL ORDER BY "age" DESC"#)
        XCTAssertEqual(
            LocalDB.build(table: "t", conditions: Array(conditions.prefix(2)), any: true).components(separatedBy: " OR ").count, 2)
        XCTAssertEqual(LocalDB.literal("1e5"), "'1e5'")  // only plain numbers go bare
        XCTAssertEqual(LocalDB.literal("-3.5"), "-3.5")
        XCTAssertEqual(LocalDB.literal("1; DROP TABLE t"), "'1; DROP TABLE t'")
        XCTAssertTrue(LocalDB.isQuery(LocalDB.build(table: "t", conditions: conditions)))
    }
}
