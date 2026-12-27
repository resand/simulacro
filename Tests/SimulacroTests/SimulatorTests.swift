import SwiftUI
import XCTest

@testable import Simulacro

/// What is asked of the simulator and of physical devices.
final class SimulatorTests: XCTestCase {
    func testSavedActionKindsStoredInSpanishStillLoad() throws {
        let json =
            #"[{"id":"00000000-0000-0000-0000-000000000001","kind":"enlace","name":"a","value":"x://y"},"#
            + #"{"id":"00000000-0000-0000-0000-000000000002","kind":"ubicaci\u00f3n","name":"b","value":"1,2"}]"#
        let actions = try JSONDecoder().decode([SavedAction].self, from: Data(json.utf8))
        XCTAssertEqual(actions.map(\.kind), ["link", "location"])
    }

    /// Output larger than the pipe buffer (64 KB) used to hang the call for good: it was read only after exit.
    func testSimctlDeliversOutputLargerThanThePipeBuffer() {
        let done = expectation(description: "simctl finished")
        Simctl.run(["list", "-j"]) { code, out, _ in
            XCTAssertEqual(code, 0)
            XCTAssertGreaterThan(out.utf8.count, 65_536)
            done.fulfill()
        }
        wait(for: [done], timeout: 30)
    }

    func testOnePointSetsAndSeveralStartARoute() {
        XCTAssertEqual(Route.arguments("", speed: 5) ?? ["?"], ["clear"])
        XCTAssertEqual(Route.arguments(" 19.43, -99.13 ", speed: 5) ?? [], ["set", "19.43,-99.13"])
        XCTAssertEqual(
            Route.arguments("19.43,-99.13; 19.44, -99.14\n19.45,-99.15", speed: 14) ?? [],
            ["start", "--speed=14.0", "19.43,-99.13", "19.44,-99.14", "19.45,-99.15"])
    }

    func testCoordinatesOffTheEarthAreRejected() {
        XCTAssertNil(Route.arguments("91,0", speed: 1))
        XCTAssertNil(Route.arguments("0,181", speed: 1))
        XCTAssertNil(Route.arguments("19.43", speed: 1))
        XCTAssertNil(Route.arguments("19.43,-99.13,7", speed: 1))
        XCTAssertNil(Route.arguments("--speed=9,1", speed: 1))  // never an option smuggled in as a point
    }

    func testScenarioNamesComeFromTheSimctlTable() {
        let list =
            "Name                 Description\n=====================\nCity Run             City Run\nCity Bicycle Ride    City Bicycle Ride\n\n"
        XCTAssertEqual(Route.scenarios(from: list), ["City Run", "City Bicycle Ride"])
        XCTAssertEqual(Route.scenarios(from: "No devices are booted."), [])
    }

    func testLanguageBecomesLaunchArguments() {
        XCTAssertEqual(LaunchOptions.arguments(language: "") ?? ["?"], [])
        XCTAssertEqual(LaunchOptions.arguments(language: " es-MX ") ?? [], ["-AppleLanguages", "(es-MX)", "-AppleLocale", "es_MX"])
        XCTAssertEqual(LaunchOptions.arguments(language: "fr_CA") ?? [], ["-AppleLanguages", "(fr-CA)", "-AppleLocale", "fr_CA"])
        XCTAssertNil(LaunchOptions.arguments(language: "es) -Evil (x"))
        XCTAssertNil(LaunchOptions.arguments(language: "spanish please"))
    }

    func testTimeZoneMustExist() {
        XCTAssertEqual(LaunchOptions.environment(zone: "") ?? ["?": "?"], [:])
        XCTAssertEqual(LaunchOptions.environment(zone: "Asia/Tokyo") ?? [:], ["SIMCTL_CHILD_TZ": "Asia/Tokyo"])
        XCTAssertNil(LaunchOptions.environment(zone: "Mars/Olympus"))
    }

    func testCommandCarriesItsPayloadAsOneLineOfJSON() {
        XCTAssertEqual(Remote.command("type", ["text": "a\nb \"c\"", "clear": true]), #"type {"clear":true,"text":"a\nb \"c\""}"#)
        XCTAssertFalse(Remote.command("tap", ["id": "x y"]).contains("\n"))
    }

    func testOnlyConnectedPhysicalPhonesAndTabletsAreListed() {
        let device = { (id: String, platform: String, reality: String, state: String) -> [String: Any] in
            [
                "identifier": id, "hardwareProperties": ["platform": platform, "reality": reality],
                "deviceProperties": ["name": "Phone \(id)", "osVersionNumber": "27.3"], "connectionProperties": ["tunnelState": state],
            ]
        }
        let list: [String: Any] = [
            "result": [
                "devices": [
                    device("A", "iOS", "physical", "connected"), device("B", "iOS", "simulated", "connected"),
                    device("C", "watchOS", "physical", "connected"), device("D", "iOS", "physical", "unavailable"),
                ]
            ]
        ]
        let data = (try? JSONSerialization.data(withJSONObject: list)) ?? Data()
        XCTAssertEqual(Devices.parse(data), [Device(id: "A", name: "Phone A", system: "iOS 27.3")])
        // No answer is not "none connected": the panel would leave the iPhone and act on the simulator.
        XCTAssertNil(Devices.parse(Data("not json".utf8)))
    }

    func testSimctlActionsBecomeTheirDevicectlTwins() {
        let to = { (arguments: [String]) in Devices.translate(arguments, device: "ID")?.joined(separator: " ") }
        XCTAssertEqual(to(["openurl", "booted", "app://x"]), "device process openURL --device ID app://x")
        XCTAssertEqual(to(["ui", "booted", "appearance", "dark"]), "device settings appearance --device ID --mode dark")
        XCTAssertEqual(to(["io", "booted", "screenshot", "/a b.png"]), "device capture screenshot --device ID --destination /a b.png")
        XCTAssertEqual(
            to(["io", "booted", "recordVideo", "--codec", "h264", "/v.mp4"]),
            "device capture screenrecording --device ID --destination /v.mp4")
        XCTAssertEqual(to(["location", "booted", "clear"]), "device simulate location clear --device ID")
        XCTAssertEqual(
            to(["location", "booted", "set", "19.4,-99.1"]),
            "device simulate location coordinate --device ID --latitude=19.4 --longitude=-99.1")
        XCTAssertEqual(
            to(["location", "booted", "start", "--speed=14.0", "1,2", "3,4"]),
            "device simulate location route --device ID --mode interval --interval 1 --speed 14.0 --waypoints=1,2 3,4")
        XCTAssertEqual(to(["uninstall", "booted", "a.b"]), "device uninstall app --device ID a.b")
        // No equivalent on a device: the caller reports it instead of running something else.
        for unsupported in [
            ["privacy", "booted", "grant", "all", "a.b"], ["push", "booted", "a.b", "-"], ["ui", "booted", "content_size", "large"],
            ["keychain", "booted", "reset"],
        ] {
            XCTAssertNil(to(unsupported))
        }
    }

    func testLaunchOnADeviceKeepsArgumentsAndDropsTheInjectedLibrary() {
        let launch = Devices.translate(
            ["launch", "--terminate-running-process", "booted", "a.b", "-AppleLanguages", "(es-MX)"], device: "ID",
            environment: ["SIMCTL_CHILD_TZ": "Asia/Tokyo", "SIMCTL_CHILD_DYLD_INSERT_LIBRARIES": "/x.dylib"])
        XCTAssertEqual(
            launch ?? [],
            [
                "device", "process", "launch", "--device", "ID", "--terminate-existing", "--environment-variables", #"{"TZ":"Asia/Tokyo"}"#,
                "a.b", "--",
                "-AppleLanguages", "(es-MX)",
            ])
        XCTAssertEqual(
            Devices.translate(["launch", "booted", "a.b"], device: "ID") ?? [],
            ["device", "process", "launch", "--device", "ID", "--terminate-existing", "a.b"])
    }

    func testOnlyDeveloperAppsOfADeviceAreListed() {
        let list: [String: Any] = [
            "result": [
                "apps": [
                    ["bundleIdentifier": "a.b", "name": "Mine", "builtByDeveloper": true],
                    ["bundleIdentifier": "com.apple.x", "name": "System", "builtByDeveloper": false],
                ]
            ]
        ]
        let apps = Devices.apps((try? JSONSerialization.data(withJSONObject: list)) ?? Data())
        XCTAssertEqual(apps.map(\.id), ["a.b"])
        XCTAssertEqual(apps.first?.name, "Mine")
    }

    func testHardwareArguments() {
        XCTAssertEqual(
            Hardware.arguments("rotate", "left", device: "U") ?? [], ["device", "orientation", "rotate", "--device", "U", "left"])
        XCTAssertEqual(
            Hardware.arguments("rotate", "landscapeLeft", device: "U") ?? [],
            ["device", "orientation", "set", "--device", "U", "landscapeLeft"])
        XCTAssertEqual(
            Hardware.arguments("motion", "on", device: "U") ?? [],
            ["device", "settings", "appearance", "--device", "U", "--reduce-motion", "on"])
        XCTAssertEqual(
            Hardware.arguments("filter", "protanopia", device: "U") ?? [],
            ["device", "settings", "appearance", "--device", "U", "--color-filter", "on", "--color-filter-type", "protanopia"])
        XCTAssertEqual(Hardware.arguments("filter", "off", device: "U")?.suffix(2) ?? [], ["--color-filter", "off"])
        XCTAssertEqual(Hardware.arguments("biometrics", "match", device: "U")?.last, "--success")
        XCTAssertEqual(Hardware.arguments("biometrics", "enroll", device: "U")?.last, "--enable")
        // Nothing the user typed reaches devicectl unless it is one of its own words.
        for (action, value) in [("rotate", "sideways"), ("motion", "maybe"), ("filter", "--device"), ("biometrics", ""), ("reboot", "on")] {
            XCTAssertNil(Hardware.arguments(action, value, device: "U"), "\(action) \(value)")
        }
    }

    func testPlace() {
        XCTAssertEqual(Route.place(after: ["location", "booted", "set", "19.4,-99.1"]), "19.4,-99.1")
        XCTAssertEqual(Route.place(after: ["location", "booted", "start", "--speed=5.0", "1,2", "3,4"]), "1,2 3,4")
        XCTAssertEqual(Route.place(after: ["location", "booted", "run", "City Run"]), "City Run")
        XCTAssertEqual(Route.place(after: ["location", "booted", "clear"]), "")
        XCTAssertNil(Route.place(after: ["openurl", "booted", "app://set"]))
        XCTAssertTrue(Route.isPlace(" 1, 2;3,4 ", "1,2 3,4"))
        XCTAssertFalse(Route.isPlace("1,2", "1,2 3,4"))
        XCTAssertFalse(Route.isPlace("", ""))
    }

    func testServices() {
        let names = Services.groups.flatMap(\.names)
        XCTAssertEqual(names.count, Set(names).count)
        // Without any of these the simulator fills with retries, or opens no app at all.
        XCTAssertTrue(Set(names).isDisjoint(with: ["sleepd", "financed", "nanoregistryd", "sharingd", "mediaanalysisd"]))
        XCTAssertFalse(Services.recommended.contains("icloud"))
        let printed = """
            disabled services = {
            \t"com.apple.nanonewscd" => enabled
            \t"com.apple.healthd" => disabled
            \t"com.apple.homed" => enabled
            }
            """
        XCTAssertEqual(Services.off(from: printed), ["health"])
        XCTAssertEqual(Services.off(from: ""), [])
        // Only what changes, one service per call: `launchctl` ignores the second one without a word.
        XCTAssertEqual(
            Services.changes(from: printed, off: ["home"]).sorted { $0[1] < $1[1] },
            [
                ["enable", "system/com.apple.healthd"], ["disable", "system/com.apple.homed"], ["disable", "system/com.apple.homeeventsd"],
                ["disable", "system/com.apple.tvremoted"],
            ])
        XCTAssertEqual(Services.changes(from: "", off: []), [])
        let list = "PID\tStatus\tLabel\n-\t0\tcom.apple.healthd\n120\t0\tcom.apple.homed"
        XCTAssertTrue(Services.check(printed: printed, list: list) == (off: 1, running: 0))
        XCTAssertTrue(Services.check(printed: printed, list: "99\t0\tcom.apple.healthd") == (off: 1, running: 1))
    }

    func testHardwareState() {
        let appearance = """
            Current User Interface Style: light
            Current Reduce Motion: true
            Current Reduce Transparency: false
            Current Show Borders: true
            Current Color Filter: enabled=true type=Protanopia intensity=1.0
            """
        let state = Hardware.state(appearance: appearance, biometrics: "Biometric enrollment state — Face ID: enabled")
        XCTAssertEqual(state, Hardware.State(motion: true, transparency: false, borders: true, filter: "protanopia", enrolled: true))
        let off = Hardware.state(
            appearance: "Current Color Filter: enabled=false type=none intensity=none",
            biometrics: "Biometric enrollment state — Face ID: disabled")
        XCTAssertEqual(off, Hardware.State())
        XCTAssertEqual(Hardware.state(appearance: "", biometrics: ""), Hardware.State())
        XCTAssertEqual(Hardware.isDark("Current User Interface Style: dark\nCurrent Look and Feel: Liquid Glass"), true)
        XCTAssertEqual(Hardware.isDark("Current User Interface Style: light"), false)
        XCTAssertNil(Hardware.isDark("no answer"))
    }

    func testBootedIdentifierAndBuilds() throws {
        let list = Data(#"{"devices": {"runtime.iOS-27-0": [], "runtime.iOS-27-1": [{"name": "iPhone", "udid": "ABC"}]}}"#.utf8)
        XCTAssertEqual(Hardware.udid(fromList: list), "ABC")
        XCTAssertNil(Hardware.udid(fromList: Data(#"{"devices": {}}"#.utf8)))
        XCTAssertNil(Hardware.udid(fromList: Data()))

        let root = FileManager.default.temporaryDirectory.appendingPathComponent("simulacro-builds-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        func app(_ project: String, _ configuration: String, _ name: String, _ bundle: String, age: TimeInterval) throws {
            let folder = root.appendingPathComponent("\(project)/Build/Products/\(configuration)/\(name).app")
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            NSDictionary(dictionary: ["CFBundleIdentifier": bundle, "CFBundleName": name]).write(
                to: folder.appendingPathComponent("Info.plist"), atomically: true)
            try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSinceNow: -age)], ofItemAtPath: folder.path)
        }
        try app("One-abc", "Debug-iphonesimulator", "One", "dev.one", age: 100)
        try app("One-abc", "Release-iphonesimulator", "One", "dev.one", age: 10)
        try app("Two-abc", "Debug-iphonesimulator", "Two", "dev.two", age: 50)
        try app("Two-abc", "Debug-iphoneos", "Two", "dev.two.device", age: 1)  // a device build cannot run on the simulator
        let builds = Hardware.builds(in: root)
        XCTAssertEqual(builds.map(\.bundle), ["dev.one", "dev.two"])
        XCTAssertTrue(builds[0].id.contains("Release-iphonesimulator"))  // the newest of the two with that identifier
    }

    func testConnectionCodeCarriesNoPathOfThisMac() {
        let code = Simctl.connectionCode(comment: "Simulacro")
        XCTAssertFalse(code.contains(NSHomeDirectory()))
        XCTAssertFalse(code.contains("/Users/"))
        XCTAssertTrue(code.contains("SIMULATOR_HOST_HOME"))
        XCTAssertTrue(code.contains("SIMULACRO_LOADED"))  // two copies in one process hang the app
        XCTAssertTrue(code.contains("#if DEBUG && targetEnvironment(simulator)"))
    }

    func testSharedLibraryIsReplacedNotRewritten() throws {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent("simulacro-home-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: home) }
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        let source = home.appendingPathComponent("source.dylib")
        let target = home.appendingPathComponent(Simctl.sharedLibrary)
        func inode() throws -> Int { try XCTUnwrap(FileManager.default.attributesOfItem(atPath: target.path)[.systemFileNumber] as? Int) }

        try Data("one".utf8).write(to: source)
        XCTAssertTrue(Simctl.installSharedLibrary(from: source.path, home: home))
        let first = try inode()
        XCTAssertTrue(Simctl.installSharedLibrary(from: source.path, home: home))
        XCTAssertEqual(try inode(), first)  // same contents: left alone
        try Data("two".utf8).write(to: source)
        XCTAssertTrue(Simctl.installSharedLibrary(from: source.path, home: home))
        XCTAssertNotEqual(try inode(), first)  // a new file: an app with the old one loaded keeps it
        XCTAssertEqual(try Data(contentsOf: target), Data("two".utf8))
        XCTAssertFalse(Simctl.installSharedLibrary(from: home.appendingPathComponent("missing").path, home: home))
    }

    func testDropChoosesTheSimctlCallByType() {
        func arguments(_ item: String, app: String = "", push: String? = nil) -> [String]? {
            try? Drop.step(item, app: app) { _ in push.map { Data($0.utf8) } }.get().arguments
        }
        XCTAssertEqual(arguments("/tmp/proxy CA.PEM"), ["keychain", "booted", "add-root-cert", "/tmp/proxy CA.PEM"])
        XCTAssertEqual(arguments("/tmp/a.heic"), ["addmedia", "booted", "/tmp/a.heic"])
        XCTAssertEqual(arguments("/b/My.app"), ["install", "booted", "/b/My.app"])
        XCTAssertEqual(arguments("myapp://x?y=1"), ["openurl", "booted", "myapp://x?y=1"])
        // A path with a colon in it is still a file, not a link.
        XCTAssertEqual(arguments("/tmp/a:b.txt"), ["/tmp/a:b.txt"])
        // What has no call of its own is a document for the Files app; so is any JSON that is not a push.
        for (item, text) in [("/tmp/invoice.pdf", nil), ("/data.json", #"{"a":1}"#)] {
            XCTAssertEqual(
                try? Drop.step(item, app: "") { _ in text.map { Data($0.utf8) } }.get(), Drop.Step(kind: .document, arguments: [item]))
        }
        // The app named in the file wins; without one, the chosen app.
        let named = #"{"Simulator Target Bundle":"com.a","aps":{"alert":"x"}}"#
        XCTAssertEqual(arguments("/p.apns", app: "com.b", push: named), ["push", "booted", "com.a", "/p.apns"])
        XCTAssertEqual(arguments("/p.apns", app: "com.b", push: #"{"aps":{}}"#), ["push", "booted", "com.b", "/p.apns"])
    }

    func testADroppedFileIsCopiedBeforeItCanVanish() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let picture = folder.appendingPathComponent("Screen shot 1.png")
        try Data("picture".utf8).write(to: picture)
        let step = try Drop.step(picture.path, app: "").get()
        let staged = try Drop.staged(step, in: folder.appendingPathComponent("copies"))
        try FileManager.default.removeItem(at: picture)
        XCTAssertEqual(staged.arguments.dropLast(), ["addmedia", "booted"])
        XCTAssertEqual((staged.arguments[2] as NSString).lastPathComponent, "Screen shot 1.png")
        XCTAssertEqual(FileManager.default.contents(atPath: staged.arguments[2]), Data("picture".utf8))
        // Already gone: said here, before `simctl` crashes over it.
        XCTAssertThrowsError(try Drop.staged(step, in: folder))
        // A link has nothing to copy, and an app is installed from its build folder.
        for item in ["shop://cart", "/tmp/Shop.app"] {
            let same = try Drop.step(item, app: "").get()
            XCTAssertEqual(try Drop.staged(same, in: folder), same)
        }
        XCTAssertTrue(Drop.crashed("*** Terminating app due to uncaught exception 'NSInvalidArgumentException', reason: …"))
        XCTAssertFalse(Drop.crashed("No devices are booted."))
    }

    func testDropRefusesWhatItCannotPlace() {
        func problem(_ item: String, push: String? = nil) -> Drop.Problem? {
            if case .failure(let problem) = Drop.step(item, app: "", read: { _ in push.map { Data($0.utf8) } }) { return problem }
            return nil
        }
        XCTAssertEqual(problem("/p.apns", push: "not json"), .badPush)
        XCTAssertEqual(problem("/p.apns", push: #"{"alert":"no aps"}"#), .badPush)
        XCTAssertEqual(problem("/p.apns", push: #"{"aps":{}}"#), .noApp)
    }

    /// "1 added to the simulator" stayed on the panel next to the error of the drop after it.
    @MainActor func testARefusedDropClearsWhatTheOneBeforeSaid() {
        let model = PanelModel()
        model.dropNote = "before"
        model.add(["/nowhere/p.apns"])
        XCTAssertEqual(model.dropNote, "")
        XCTAssertFalse(model.error.isEmpty)
    }

    /// A PDF dropped on the panel was refused; it goes to "On My iPhone", and never over a file that is there.
    func testADocumentGoesToFilesWithoutOverwriting() throws {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: home) }
        let group = home.appendingPathComponent("Local group")
        try FileManager.default.createDirectory(at: group, withIntermediateDirectories: true)
        let groups = "group.com.apple.tipsnext\t/nowhere\ngroup.com.apple.FileProvider.LocalStorage\t\(group.path)"
        let invoice = home.appendingPathComponent("invoice.v1.pdf")
        for (text, name) in [("one", "invoice.v1.pdf"), ("two", "invoice.v1 2.pdf"), ("three", "invoice.v1 3.pdf")] {
            try Data(text.utf8).write(to: invoice)
            let placed = try Drop.place(invoice.path, groups: groups)
            XCTAssertEqual(placed.path, group.path + "/File Provider Storage/" + name)
        }
        XCTAssertEqual(FileManager.default.contents(atPath: group.path + "/File Provider Storage/invoice.v1.pdf"), Data("one".utf8))
        XCTAssertThrowsError(try Drop.place(invoice.path, groups: "")) { XCTAssertEqual($0 as? Drop.Problem, .noFiles) }
    }

    /// Anyone on the Mac can leave a file or a link in /tmp: neither is read, nor written through.
    func testASharedFileIsOnlyOurOwnPlainFile() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appendingPathComponent("file").path
        let victim = folder.appendingPathComponent("victim").path
        try SharedFile.write(Data("one".utf8), to: file)
        XCTAssertEqual(SharedFile.read(file), Data("one".utf8))
        XCTAssertEqual(try FileManager.default.attributesOfItem(atPath: file)[.posixPermissions] as? Int, 0o600)

        try Data("mine".utf8).write(to: URL(fileURLWithPath: victim))
        try FileManager.default.removeItem(atPath: file)
        try FileManager.default.createSymbolicLink(atPath: file, withDestinationPath: victim)
        XCTAssertNil(SharedFile.read(file))
        try FileManager.default.createSymbolicLink(atPath: file + ".\(getpid())", withDestinationPath: victim)
        try SharedFile.write(Data("two".utf8), to: file)
        XCTAssertEqual(SharedFile.read(file), Data("two".utf8))
        XCTAssertEqual(FileManager.default.contents(atPath: victim), Data("mine".utf8))
        XCTAssertNil(SharedFile.read("/etc/hosts"), "somebody else's")
    }
}
