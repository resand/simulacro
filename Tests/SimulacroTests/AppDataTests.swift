import Foundation
import Testing

@testable import Simulacro

/// What is read of an installed app: its bundle, its data, its defaults and its builds.
struct AppDataTests {
    @Test func defaultsValueMustFitItsType() {
        #expect(DefaultsItem.problem(type: "string", text: "") == nil)
        #expect(DefaultsItem.problem(type: "bool", text: "true") == nil)
        #expect(DefaultsItem.problem(type: "bool", text: "yes") == "bool")
        #expect(DefaultsItem.problem(type: "int", text: "7x") == "int")
        #expect(DefaultsItem.problem(type: "real", text: "-1.5") == nil)
        #expect(DefaultsItem.problem(type: "json", text: #"[1, {"a": true}]"#) == nil)
        #expect(DefaultsItem.problem(type: "json", text: "7") == "json")  // a bare number is not a container
        #expect(DefaultsItem.problem(type: "json", text: "[null]") == "null")  // would throw inside the app
        #expect(DefaultsItem.problem(type: "date", text: "x") == "type")
        for id in ["bool", "int", "real", "json", "null", "type"] { #expect(DefaultsItem.problems[id] != nil) }
    }

    @Test func defaultsDumpIsReadAndCutValuesAreReadOnly() throws {
        let json = #"""
            {"id":"1","app":"a.b","suite":"a.b","items":[{"key":"k","type":"json","value":"[\n 1\n]","truncated":false},
            {"key":"big","type":"string","value":"…","truncated":true},{"key":"d","type":"date","value":"2026","truncated":false}]}
            """#
        let dump = try JSONDecoder().decode(DefaultsDump.self, from: Data(json.utf8))
        #expect(dump.items.map(\.editable) == [true, false, false])
        #expect(dump.text.split(separator: "\n").first.map(String.init) == "k\tjson\t[\\n 1\\n]")
    }

    @Test func derivedDataFolderNamesLoseTheirHash() {
        #expect(DerivedData.project("Shop-dkxhqtzlvmcqzrfgkzzgxyabcdef") == "Shop")
        #expect(DerivedData.project("My-App-dkxhqtzlvmcqzrfgkzzgxyabcdef") == "My-App")
        #expect(DerivedData.project("ModuleCache.noindex") == "ModuleCache.noindex")
    }

    /// Sizes and the trash are exercised on a throwaway folder, never on the real DerivedData.
    @Test func foldersAreMeasuredAndListed() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("simulacro-derived-\(UUID().uuidString)")
        let project = root.appendingPathComponent("App-dkxhqtzlvmcqzrfgkzzgxyabcdef")
        try FileManager.default.createDirectory(at: project, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try Data(count: 10_000).write(to: project.appendingPathComponent("blob"))
        try Data().write(to: root.appendingPathComponent("loose-file"))
        // The loose file is not a project.
        #expect(DerivedData.projects(in: root).map(\.lastPathComponent) == [project.lastPathComponent])
        #expect(DerivedData.size(of: project) >= 10_000)
        // Moving to the Trash is not exercised here: it would leave a folder in the real Trash on every run.
        #expect(DerivedData.trash([root.appendingPathComponent("missing")]) == nil)  // nothing there is not an error
    }

    @Test func buildTimesComeFromTheLogManifest() throws {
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
        #expect(builds.map(\.seconds) == [2, 30, 60])
        let summary = BuildStats.Summary(project: "App", builds: builds)
        #expect(summary.average == 45)  // the failed build is left out
        #expect(summary.total(since: Date(timeIntervalSinceReferenceDate: 1500)) == 32)
        #expect(BuildStats.clock(63) == "1m 03s")
        #expect(BuildStats.clock(42.4) == "42s")
        #expect(BuildStats.parse(Data("junk".utf8), project: "App") == [])
    }

    @Test func appInfoReadsABundle() throws {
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
        #expect((info as NSDictionary).write(to: bundle.appendingPathComponent("Info.plist"), atomically: true))
        let groups = AppInfo.read(bundle: bundle)
        // This bundle names no executable: nothing is handed to the tool that reads entitlements (it crashes on a folder).
        #expect(AppInfo.entitlements(of: bundle).isEmpty)
        func value(_ group: String, _ row: String) -> String? {
            groups.first { $0.id == group }?.rows.first { $0.id == row || $0.name == row }?.value
        }
        #expect(value("general", "bundle") == "com.example.shop")
        #expect(value("general", "version") == "2.1")
        #expect(value("general", "devices") == "iPhone, iPad")
        #expect(value("general", "languages") == "1: es")
        #expect(value("build", "sanitizers") == "Thread Sanitizer")
        #expect(value("capabilities", "schemes") == "shop")
        #expect(value("permissions", "NSCameraUsageDescription") == "To scan codes")
        #expect(groups.first { $0.id == "frameworks" }?.rows.first?.name == "Kit.framework")  // the biggest first
        #expect(value("general", "minimum") == nil)  // what the bundle does not say is not shown
        #expect([AppInfo.xcode("2730"), AppInfo.xcode("1641"), AppInfo.xcode("x")] == ["27.3", "16.4.1", "x"])
        #expect(AppInfo.text(groups).contains("  Bundle ID\tcom.example.shop"))
    }

    @Test func appInfoReadsWhatABinaryAndItsManifestsSay() throws {
        let links = AppInfo.linked(
            "x:\n\t@rpath/App.debug.dylib (compatibility version 0)\n\t/System/Library/Frameworks/MapKit.framework/MapKit (c)\n"
                + "\t/usr/lib/swift/libswiftCombine.dylib (c)\n\t/usr/lib/libc++.1.dylib (c)\n")
        #expect(links.frameworks == ["MapKit"])
        #expect(links.swift == ["Combine"])
        let symbols =
            "_$s4Shop4CartV3addyyF\n_$s4Shop4CartVMn\n_$s4Shop4CartVMa\n_$s4Shop4CartVN\n"
            + String(repeating: "_$s9Alamofire7SessionC\n", count: 3)
            + "_$s5Stray1AV\n_$s10Foundation4DataV4ShopE\n_$sSS4ShopE\n_OBJC_CLASS_$_FIRApp\n_main\n"
        #expect(AppInfo.modules(symbols, system: ["Foundation"]).map(\.name) == ["Shop", "Alamofire"])
        #expect(AppInfo.objectiveC(symbols).first?.name == "Firebase")
        let kinds = AppInfo.kinds([("a/x.png", 10), ("y.PNG", 5), ("z", 3)])
        #expect(kinds.map(\.kind) == [".png", "(no extension)"])
        #expect(kinds.first?.count == 2)
        let privacy = AppInfo.privacy([
            "NSPrivacyTracking": false,
            "NSPrivacyAccessedAPITypes": [
                ["NSPrivacyAccessedAPIType": "NSPrivacyAccessedAPICategoryUserDefaults", "NSPrivacyAccessedAPITypeReasons": ["CA92.1"]]
            ],
        ])
        #expect(privacy.first?.2 == "No")
        #expect(privacy.last?.1 == "API: UserDefaults")
        #expect(privacy.last?.2 == "CA92.1")
        let simulator = AppInfo.simulator(
            Data(#"{"devices":{"com.apple.CoreSimulator.SimRuntime.iOS-27-0":[{"state":"Booted","name":"Phone","udid":"U"}]}}"#.utf8))
        #expect(simulator?.rows.map(\.value) == ["Phone", "iOS 27.0", "U"])
        let running = AppInfo.running(
            ["memory": 1_048_576, "started": 100.0, "active": 101.5, "permissions": ["Location": "Denied"]], now: 190)
        #expect(running.first?.rows.first { $0.id == "uptime" }?.value == "1 min 30 s")
        #expect(running.first?.rows.first { $0.id == "launch" }?.value == "1.50 s")
        #expect(running.last?.rows.first?.value == "Denied")
    }

    @Test func appInfoFindsTheTextsALanguageLacks() throws {
        let manager = FileManager.default
        let bundle = manager.temporaryDirectory.appendingPathComponent("simulacro-test-\(UUID().uuidString)/Shop.app")
        defer { try? manager.removeItem(at: bundle.deletingLastPathComponent()) }
        for (language, texts) in [("en", ["a": "A", "b": "B"]), ("es", ["a": "A"])] {
            let folder = bundle.appendingPathComponent("\(language).lproj")
            try manager.createDirectory(at: folder, withIntermediateDirectories: true)
            #expect((texts as NSDictionary).write(to: folder.appendingPathComponent("Localizable.strings"), atomically: true))
        }
        let rows = AppInfo.strings(in: bundle)
        #expect(rows.map(\.1) == ["en", "es"])
        #expect(rows.first?.2 == "2 texts")
        #expect(rows.last?.2 == "1 texts, 1 missing (b)")
    }

    @Test func aLocalDatabaseIsFoundByItsContentAndReadWithoutChangingIt() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("simulacro-db-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder.appendingPathComponent("Library"), withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appendingPathComponent("Library/store.data")  // not a database-looking name on purpose
        let sql = """
            CREATE TABLE "odd ""name" (id INTEGER, note TEXT, raw BLOB);
            INSERT INTO "odd ""name" VALUES (1, 'two\nlines', x'00ff'), (2, NULL, NULL);
            """
        #expect(FlowMap.run("/usr/bin/sqlite3", [file.path, sql]).status == 0)
        try Data("SQLite format 2".utf8).write(to: folder.appendingPathComponent("fake.sqlite"))
        #expect(LocalDB.find(in: folder).map(\.lastPathComponent) == ["store.data"])
        #expect(LocalDB.tables(of: file) == ["odd \"name"])
        let rows = LocalDB.rows(of: "odd \"name", in: file)
        #expect(rows.columns == ["id", "note", "raw"])
        #expect(rows.rows == [["1", "two\nlines", "<2 bytes>"], ["2", "NULL", "NULL"]])
        #expect(rows.total == 2)
        #expect(LocalDB.text(rows) == "id\tnote\traw\n1\ttwo lines\t<2 bytes>\n2\tNULL\tNULL")
        #expect(LocalDB.rows(of: "missing", in: file).columns.isEmpty)
        // Quotes, commas and line breaks inside a text do not split it; an empty text is still a value.
        #expect(
            LocalDB.parse("'a,b','it''s\nhere',X'00ff',NULL,1.5\n''\n") == [["'a,b'", "'it''s\nhere'", "X'00ff'", "NULL", "1.5"], ["''"]])
        #expect(LocalDB.shown("unistr('a\\u000ab\\\\c''d')") == "a\nb\\c'd")
        #expect(LocalDB.shown("x'00'") == "<1 bytes>")
        #expect(LocalDB.shown("'it''s'") == "it's")
        #expect(LocalDB.shown("''") == "")
        #expect(LocalDB.shown("X'00ff'") == "<2 bytes>")
        #expect(LocalDB.shown("NULL") == "NULL")

        // A typed query: columns as named, an error as SQLite says it, and no way to write or to reach outside the file.
        let answer = LocalDB.select("select id as n, upper(note) AS loud from \"odd \"\"name\" where id = 1; -- why", in: file)
        #expect(answer.columns == ["n", "loud"])
        #expect(answer.rows == [["1", "TWO\nLINES"]])
        #expect(!answer.more)
        #expect(LocalDB.select("select nope from nowhere", in: file).error.contains("no such table"))
        #expect(LocalDB.select("select 1 where 0", in: file) == LocalDB.Rows())
        #expect(!LocalDB.select("pragma table_info(\"odd \"\"name\")", in: file).rows.isEmpty)
        let outside = folder.appendingPathComponent("written.txt").path
        for attempt in [
            "insert into \"odd \"\"name\" values (3, 'x', null)", "delete from \"odd \"\"name\"", "drop table \"odd \"\"name\"",
            "select writefile('\(outside)', 'x')", "attach database '\(outside)' as other", "vacuum into '\(outside)'",
            ".shell touch \(outside)", ".output \(outside)", "select 1; .shell touch \(outside)",
        ] {
            #expect(!LocalDB.select(attempt, in: file).error.isEmpty, Comment(rawValue: attempt))
        }
        #expect(!FileManager.default.fileExists(atPath: outside))
        #expect(LocalDB.rows(of: "odd \"name", in: file).total == 2)
        #expect(LocalDB.problem("  ") != nil)
        // Only statements that read are taken at all.
        for query in ["select 1", "  WITH a AS (SELECT 1) SELECT * FROM a", "explain query plan select 1", "PRAGMA table_info(t)"] {
            #expect(LocalDB.isQuery(query), Comment(rawValue: query))
        }
        for other in ["insert into t values (1)", "update t set a = 1", "delete from t", "drop table t", "create table x(a)", "vacuum", ""]
        {
            #expect(!LocalDB.isQuery(other), Comment(rawValue: other))
            #expect(LocalDB.problem(other) != nil, Comment(rawValue: other))
        }
        // More rows than are shown: cut by SQLite, and counted.
        let many = "WITH RECURSIVE n(i) AS (SELECT 1 UNION ALL SELECT i + 1 FROM n WHERE i < 500) SELECT i FROM n"
        let cut = LocalDB.select(many, in: file)
        #expect(cut.rows.count == LocalDB.limit)
        #expect(cut.more)
    }

    @Test func theQueryBuilderWritesTheSQL() {
        #expect(LocalDB.build(table: "t") == "SELECT * FROM \"t\"")
        let conditions = [
            LocalDB.Condition(column: "name", op: "contains", value: "50%_o'k"), LocalDB.Condition(column: "age", op: "ge", value: "18"),
            LocalDB.Condition(column: "", op: "eq", value: "x"), LocalDB.Condition(column: "city", op: "eq", value: ""),  // half filled in
            LocalDB.Condition(column: "gone", op: "null"),
        ]
        #expect(
            LocalDB.build(table: "t", conditions: conditions, order: "age", descending: true)
                == #"SELECT * FROM "t" WHERE "name" LIKE '%50\%\_o''k%' ESCAPE '\' AND "age" >= 18 AND "gone" IS NULL ORDER BY "age" DESC"#)
        #expect(LocalDB.build(table: "t", conditions: Array(conditions.prefix(2)), any: true).components(separatedBy: " OR ").count == 2)
        #expect(LocalDB.literal("1e5") == "'1e5'")  // only plain numbers go bare
        #expect(LocalDB.literal("-3.5") == "-3.5")
        #expect(LocalDB.literal("1; DROP TABLE t") == "'1; DROP TABLE t'")
        #expect(LocalDB.isQuery(LocalDB.build(table: "t", conditions: conditions)))
    }
}
