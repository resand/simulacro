import Foundation
import SwiftUI
import Testing

@testable import Simulacro

/// What is asked of the simulator and of physical devices.
struct SimulatorTests {
    @Test func savedActionKindsStoredInSpanishStillLoad() throws {
        let json =
            #"[{"id":"00000000-0000-0000-0000-000000000001","kind":"enlace","name":"a","value":"x://y"},"#
            + #"{"id":"00000000-0000-0000-0000-000000000002","kind":"ubicaci\u00f3n","name":"b","value":"1,2"}]"#
        let actions = try JSONDecoder().decode([SavedAction].self, from: Data(json.utf8))
        #expect(actions.map(\.kind) == ["link", "location"])
    }

    @Test(needs("SIMULACRO_TEST_KEYCHAIN", why: "writes in the keychain"))
    func aSecretTextIsForgottenAndNotShownWhenItsKindChanges() {
        var action = SavedAction(kind: "text", value: "demo01")
        defer { Secret.delete(action.id) }
        #expect(action.turn(into: "secret") == nil)
        #expect(action.choice == "secret" && action.value == SavedAction.hidden && Secret.load(action.id) == "demo01")
        #expect(action.turn(into: "text") == nil)
        #expect(action.choice == "text" && action.value.isEmpty && Secret.load(action.id) == nil)
        action.value = "x://y"
        #expect(action.turn(into: "link") == nil && action.choice == "link" && action.value == "x://y")
    }

    @Test func aSavedTextIsOfferedOnlyWhereItCanBeTyped() throws {
        var text = SavedAction(kind: "text", secret: true)
        #expect(!text.offered(to: "a.b", physical: false))  // nothing typed yet
        text.value = SavedAction.hidden
        #expect(text.offered(to: "a.b", physical: false) && !text.offered(to: "a.b", physical: true))
        text.app = "c.d"
        #expect(text.offered(to: "c.d", physical: false) && !text.offered(to: "a.b", physical: false))
        #expect(SavedAction(kind: "link", value: "x://y").offered(to: "", physical: true))
        let back = try JSONDecoder().decode(SavedAction.self, from: JSONEncoder().encode(text))
        #expect(back.secret && back.app == "c.d" && back.title == SavedAction.hidden)
    }

    @Test func aClosedSimulatorIsNoticedFromItsFile() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        try FileManager.default.createDirectory(at: folder.appendingPathComponent("A"), withIntermediateDirectories: true)
        for (state, on) in [(3, true), (1, false), (4, false)] {
            let data = try PropertyListSerialization.data(fromPropertyList: ["state": state], format: .xml, options: 0)
            try data.write(to: folder.appendingPathComponent("A/device.plist"))
            #expect(Simctl.isBooted("A", in: folder) == on)
        }
        #expect(!Simctl.isBooted("deleted", in: folder))
    }

    /// Output larger than the pipe buffer (64 KB) used to hang the call for good: it was read only after exit.
    @Test(.timeLimit(.minutes(1))) func simctlDeliversOutputLargerThanThePipeBuffer() async {
        let (code, out) = await withCheckedContinuation { done in
            Simctl.run(["list", "-j"]) { code, out, _ in done.resume(returning: (code, out)) }
        }
        #expect(code == 0)
        #expect(out.utf8.count > 65_536)
    }

    @Test func onePointSetsAndSeveralStartARoute() {
        #expect(Route.arguments("", speed: 5) ?? ["?"] == ["clear"])
        #expect(Route.arguments(" 19.43, -99.13 ", speed: 5) ?? [] == ["set", "19.43,-99.13"])
        #expect(
            Route.arguments("19.43,-99.13; 19.44, -99.14\n19.45,-99.15", speed: 14) ?? [] == [
                "start", "--speed=14.0", "19.43,-99.13", "19.44,-99.14", "19.45,-99.15",
            ])
    }

    @Test func aPointIsTypedInTwoFields() {
        #expect(Route.fields("19.43, -99.13") == .init(latitude: "19.43", longitude: "-99.13"))
        #expect(Route.fields("") == .init())
        #expect(Route.fields("hola") == .init(latitude: "hola"))
        #expect(Route.fields("1,2 3,4") == nil)  // a route
        #expect(Route.typed("1", in: \.latitude, of: "") == "1,")
        #expect(Route.typed("-99.1", in: \.longitude, of: "19.4,-99.") == "19.4,-99.1")
        #expect(Route.typed("", in: \.longitude, of: ",5") == "")  // both empty: clears
        // A decimal comma typed keeps the other field as it was; a pasted pair fills both, and a pasted route is one.
        #expect(Route.typed("19,", in: \.latitude, of: "19,-99.13") == "19.,-99.13")
        #expect(Route.typed("19.43, -99.13", in: \.longitude, of: "") == "19.43, -99.13")
        #expect(Route.typed("1,2 3,4", in: \.latitude, of: "") == "1,2 3,4")
    }

    @Test func coordinatesOffTheEarthAreRejected() {
        #expect(Route.arguments("91,0", speed: 1) == nil)
        #expect(Route.arguments("0,181", speed: 1) == nil)
        #expect(Route.arguments("19.43", speed: 1) == nil)
        #expect(Route.arguments("19.43,-99.13,7", speed: 1) == nil)
        #expect(Route.arguments("--speed=9,1", speed: 1) == nil)  // never an option smuggled in as a point
    }

    @Test func scenarioNamesComeFromTheSimctlTable() {
        let list =
            "Name                 Description\n=====================\nCity Run             City Run\nCity Bicycle Ride    City Bicycle Ride\n\n"
        #expect(Route.scenarios(from: list) == ["City Run", "City Bicycle Ride"])
        #expect(Route.scenarios(from: "No devices are booted.") == [])
    }

    @Test func languageBecomesLaunchArguments() {
        #expect(LaunchOptions.arguments(language: "") ?? ["?"] == [])
        #expect(LaunchOptions.arguments(language: " es-MX ") ?? [] == ["-AppleLanguages", "(es-MX)", "-AppleLocale", "es_MX"])
        #expect(LaunchOptions.arguments(language: "fr_CA") ?? [] == ["-AppleLanguages", "(fr-CA)", "-AppleLocale", "fr_CA"])
        #expect(LaunchOptions.arguments(language: "es) -Evil (x") == nil)
        #expect(LaunchOptions.arguments(language: "spanish please") == nil)
    }

    @Test func timeZoneMustExist() {
        #expect(LaunchOptions.environment(zone: "") ?? ["?": "?"] == [:])
        #expect(LaunchOptions.environment(zone: "Asia/Tokyo") ?? [:] == ["SIMCTL_CHILD_TZ": "Asia/Tokyo"])
        #expect(LaunchOptions.environment(zone: "Mars/Olympus") == nil)
    }

    @Test func commandCarriesItsPayloadAsOneLineOfJSON() {
        #expect(Remote.command("type", ["text": "a\nb \"c\"", "clear": true]) == #"type {"clear":true,"text":"a\nb \"c\""}"#)
        #expect(!Remote.command("tap", ["id": "x y"]).contains("\n"))
    }

    @Test func onlyConnectedPhysicalPhonesAndTabletsAreListed() {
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
        #expect(Devices.parse(data) == [Device(id: "A", name: "Phone A", system: "iOS 27.3")])
        // No answer is not "none connected": the panel would leave the iPhone and act on the simulator.
        #expect(Devices.parse(Data("not json".utf8)) == nil)
    }

    @Test func simctlActionsBecomeTheirDevicectlTwins() {
        let to = { (arguments: [String]) in Devices.translate(arguments, device: "ID")?.joined(separator: " ") }
        #expect(to(["openurl", "booted", "app://x"]) == "device process openURL --device ID app://x")
        #expect(to(["ui", "booted", "appearance", "dark"]) == "device settings appearance --device ID --mode dark")
        #expect(to(["io", "booted", "screenshot", "/a b.png"]) == "device capture screenshot --device ID --destination /a b.png")
        #expect(
            to(["io", "booted", "recordVideo", "--codec", "h264", "/v.mp4"])
                == "device capture screenrecording --device ID --destination /v.mp4")
        #expect(to(["location", "booted", "clear"]) == "device simulate location clear --device ID")
        #expect(
            to(["location", "booted", "set", "19.4,-99.1"])
                == "device simulate location coordinate --device ID --latitude=19.4 --longitude=-99.1")
        #expect(
            to(["location", "booted", "start", "--speed=14.0", "1,2", "3,4"])
                == "device simulate location route --device ID --mode interval --interval 1 --speed 14.0 --waypoints=1,2 3,4")
        #expect(to(["uninstall", "booted", "a.b"]) == "device uninstall app --device ID a.b")
        // No equivalent on a device: the caller reports it instead of running something else.
        for unsupported in [
            ["privacy", "booted", "grant", "all", "a.b"], ["push", "booted", "a.b", "-"], ["ui", "booted", "content_size", "large"],
            ["keychain", "booted", "reset"],
        ] {
            #expect(to(unsupported) == nil)
        }
    }

    @Test func launchOnADeviceKeepsArgumentsAndDropsTheInjectedLibrary() {
        let launch = Devices.translate(
            ["launch", "--terminate-running-process", "booted", "a.b", "-AppleLanguages", "(es-MX)"], device: "ID",
            environment: ["SIMCTL_CHILD_TZ": "Asia/Tokyo", "SIMCTL_CHILD_DYLD_INSERT_LIBRARIES": "/x.dylib"])
        #expect(
            launch ?? [] == [
                "device", "process", "launch", "--device", "ID", "--terminate-existing", "--environment-variables", #"{"TZ":"Asia/Tokyo"}"#,
                "a.b", "--",
                "-AppleLanguages", "(es-MX)",
            ])
        #expect(
            Devices.translate(["launch", "booted", "a.b"], device: "ID") ?? [] == [
                "device", "process", "launch", "--device", "ID", "--terminate-existing", "a.b",
            ])
    }

    @Test func onlyDeveloperAppsOfADeviceAreListed() {
        let list: [String: Any] = [
            "result": [
                "apps": [
                    ["bundleIdentifier": "a.b", "name": "Mine", "builtByDeveloper": true],
                    ["bundleIdentifier": "com.apple.x", "name": "System", "builtByDeveloper": false],
                ]
            ]
        ]
        let apps = Devices.apps((try? JSONSerialization.data(withJSONObject: list)) ?? Data())
        #expect(apps.map(\.id) == ["a.b"])
        #expect(apps.first?.name == "Mine")
    }

    @Test func hardwareArguments() {
        #expect(Hardware.arguments("rotate", "left", device: "U") ?? [] == ["device", "orientation", "rotate", "--device", "U", "left"])
        #expect(
            Hardware.arguments("rotate", "landscapeLeft", device: "U") ?? [] == [
                "device", "orientation", "set", "--device", "U", "landscapeLeft",
            ])
        #expect(
            Hardware.arguments("motion", "on", device: "U") ?? [] == [
                "device", "settings", "appearance", "--device", "U", "--reduce-motion", "on",
            ])
        #expect(
            Hardware.arguments("filter", "protanopia", device: "U") ?? [] == [
                "device", "settings", "appearance", "--device", "U", "--color-filter", "on", "--color-filter-type", "protanopia",
            ])
        #expect(Hardware.arguments("filter", "off", device: "U")?.suffix(2) ?? [] == ["--color-filter", "off"])
        #expect(Hardware.arguments("biometrics", "match", device: "U")?.last == "--success")
        #expect(Hardware.arguments("biometrics", "enroll", device: "U")?.last == "--enable")
        // Nothing the user typed reaches devicectl unless it is one of its own words.
        for (action, value) in [("rotate", "sideways"), ("motion", "maybe"), ("filter", "--device"), ("biometrics", ""), ("reboot", "on")] {
            #expect(Hardware.arguments(action, value, device: "U") == nil, "\(action) \(value)")
        }
    }

    @Test func place() {
        #expect(Route.place(after: ["location", "booted", "set", "19.4,-99.1"]) == "19.4,-99.1")
        #expect(Route.place(after: ["location", "booted", "start", "--speed=5.0", "1,2", "3,4"]) == "1,2 3,4")
        #expect(Route.place(after: ["location", "booted", "run", "City Run"]) == "City Run")
        #expect(Route.place(after: ["location", "booted", "clear"]) == "")
        #expect(Route.place(after: ["openurl", "booted", "app://set"]) == nil)
        #expect(Route.isPlace(" 1, 2;3,4 ", "1,2 3,4"))
        #expect(!Route.isPlace("1,2", "1,2 3,4"))
        #expect(!Route.isPlace("", ""))
    }

    @Test func services() {
        let names = Services.groups.flatMap(\.names)
        #expect(names.count == Set(names).count)
        // Without any of these the simulator fills with retries, or opens no app at all.
        #expect(Set(names).isDisjoint(with: ["sleepd", "financed", "nanoregistryd", "sharingd", "mediaanalysisd"]))
        #expect(!Services.recommended.contains("icloud"))
        let printed = """
            disabled services = {
            \t"com.apple.nanonewscd" => enabled
            \t"com.apple.healthd" => disabled
            \t"com.apple.homed" => enabled
            }
            """
        #expect(Services.off(from: printed) == ["health"])
        #expect(Services.off(from: "") == [])
        // Only what changes, one service per call: `launchctl` ignores the second one without a word.
        #expect(
            Services.changes(from: printed, off: ["home"]).sorted { $0[1] < $1[1] } == [
                ["enable", "system/com.apple.healthd"], ["disable", "system/com.apple.homed"], ["disable", "system/com.apple.homeeventsd"],
                ["disable", "system/com.apple.tvremoted"],
            ])
        #expect(Services.changes(from: "", off: []) == [])
        let list = "PID\tStatus\tLabel\n-\t0\tcom.apple.healthd\n120\t0\tcom.apple.homed"
        #expect(Services.check(printed: printed, list: list) == (off: 1, running: 0))
        #expect(Services.check(printed: printed, list: "99\t0\tcom.apple.healthd") == (off: 1, running: 1))
    }

    @Test func hardwareState() {
        let appearance = """
            Current User Interface Style: light
            Current Reduce Motion: true
            Current Reduce Transparency: false
            Current Show Borders: true
            Current Color Filter: enabled=true type=Protanopia intensity=1.0
            """
        let state = Hardware.state(appearance: appearance, biometrics: "Biometric enrollment state — Face ID: enabled")
        #expect(state == Hardware.State(motion: true, transparency: false, borders: true, filter: "protanopia", enrolled: true))
        let off = Hardware.state(
            appearance: "Current Color Filter: enabled=false type=none intensity=none",
            biometrics: "Biometric enrollment state — Face ID: disabled")
        #expect(off == Hardware.State())
        #expect(Hardware.state(appearance: "", biometrics: "") == Hardware.State())
        #expect(Hardware.isDark("Current User Interface Style: dark\nCurrent Look and Feel: Liquid Glass") == true)
        #expect(Hardware.isDark("Current User Interface Style: light") == false)
        #expect(Hardware.isDark("no answer") == nil)
    }

    @Test func bootedIdentifierAndBuilds() throws {
        let list = Data(#"{"devices": {"runtime.iOS-27-0": [], "runtime.iOS-27-1": [{"name": "iPhone", "udid": "ABC"}]}}"#.utf8)
        #expect(Hardware.udid(fromList: list) == "ABC")
        #expect(Hardware.udid(fromList: Data(#"{"devices": {}}"#.utf8)) == nil)
        #expect(Hardware.udid(fromList: Data()) == nil)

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
        #expect(builds.map(\.bundle) == ["dev.one", "dev.two"])
        #expect(builds[0].id.contains("Release-iphonesimulator"))  // the newest of the two with that identifier
    }

    @Test func connectionCodeCarriesNoPathOfThisMac() {
        let code = Simctl.connectionCode(comment: "Simulacro")
        #expect(!code.contains(NSHomeDirectory()))
        #expect(!code.contains("/Users/"))
        #expect(code.contains("SIMULATOR_HOST_HOME"))
        #expect(code.contains("SIMULACRO_LOADED"))  // two copies in one process hang the app
        #expect(code.contains("#if DEBUG && targetEnvironment(simulator)"))
    }

    @Test func sharedLibraryIsReplacedNotRewritten() throws {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent("simulacro-home-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: home) }
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        let source = home.appendingPathComponent("source.dylib")
        let target = home.appendingPathComponent(Simctl.sharedLibrary)
        func inode() throws -> Int { try #require(FileManager.default.attributesOfItem(atPath: target.path)[.systemFileNumber] as? Int) }

        try Data("one".utf8).write(to: source)
        #expect(Simctl.installSharedLibrary(from: source.path, home: home))
        let first = try inode()
        #expect(Simctl.installSharedLibrary(from: source.path, home: home))
        try #expect(inode() == first)  // same contents: left alone
        try Data("two".utf8).write(to: source)
        #expect(Simctl.installSharedLibrary(from: source.path, home: home))
        try #expect(inode() != first)  // a new file: an app with the old one loaded keeps it
        try #expect(Data(contentsOf: target) == Data("two".utf8))
        #expect(!Simctl.installSharedLibrary(from: home.appendingPathComponent("missing").path, home: home))
    }

    @Test func dropChoosesTheSimctlCallByType() {
        func arguments(_ item: String, app: String = "", push: String? = nil) -> [String]? {
            try? Drop.step(item, app: app) { _ in push.map { Data($0.utf8) } }.get().arguments
        }
        #expect(arguments("/tmp/proxy CA.PEM") == ["keychain", "booted", "add-root-cert", "/tmp/proxy CA.PEM"])
        #expect(arguments("/tmp/a.heic") == ["addmedia", "booted", "/tmp/a.heic"])
        #expect(arguments("/b/My.app") == ["install", "booted", "/b/My.app"])
        #expect(arguments("myapp://x?y=1") == ["openurl", "booted", "myapp://x?y=1"])
        // A path with a colon in it is still a file, not a link.
        #expect(arguments("/tmp/a:b.txt") == ["/tmp/a:b.txt"])
        // What has no call of its own is a document for the Files app; so is any JSON that is not a push.
        for (item, text) in [("/tmp/invoice.pdf", nil), ("/data.json", #"{"a":1}"#)] {
            #expect(
                (try? Drop.step(item, app: "") { _ in text.map { Data($0.utf8) } }.get()) == Drop.Step(kind: .document, arguments: [item]))
        }
        // The app named in the file wins; without one, the chosen app.
        let named = #"{"Simulator Target Bundle":"com.a","aps":{"alert":"x"}}"#
        #expect(arguments("/p.apns", app: "com.b", push: named) == ["push", "booted", "com.a", "/p.apns"])
        #expect(arguments("/p.apns", app: "com.b", push: #"{"aps":{}}"#) == ["push", "booted", "com.b", "/p.apns"])
    }

    @Test func aDroppedFileIsCopiedBeforeItCanVanish() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let picture = folder.appendingPathComponent("Screen shot 1.png")
        try Data("picture".utf8).write(to: picture)
        let step = try Drop.step(picture.path, app: "").get()
        let staged = try Drop.staged(step, in: folder.appendingPathComponent("copies"))
        try FileManager.default.removeItem(at: picture)
        #expect(staged.arguments.dropLast() == ["addmedia", "booted"])
        #expect((staged.arguments[2] as NSString).lastPathComponent == "Screen shot 1.png")
        #expect(FileManager.default.contents(atPath: staged.arguments[2]) == Data("picture".utf8))
        // Already gone: said here, before `simctl` crashes over it.
        #expect(throws: (any Error).self) { try Drop.staged(step, in: folder) }
        // A link has nothing to copy, and an app is installed from its build folder.
        for item in ["shop://cart", "/tmp/Shop.app"] {
            let same = try Drop.step(item, app: "").get()
            try #expect(Drop.staged(same, in: folder) == same)
        }
        #expect(Drop.crashed("*** Terminating app due to uncaught exception 'NSInvalidArgumentException', reason: …"))
        #expect(!Drop.crashed("No devices are booted."))
    }

    @Test func dropRefusesWhatItCannotPlace() {
        func problem(_ item: String, push: String? = nil) -> Drop.Problem? {
            if case .failure(let problem) = Drop.step(item, app: "", read: { _ in push.map { Data($0.utf8) } }) { return problem }
            return nil
        }
        #expect(problem("/p.apns", push: "not json") == .badPush)
        #expect(problem("/p.apns", push: #"{"alert":"no aps"}"#) == .badPush)
        #expect(problem("/p.apns", push: #"{"aps":{}}"#) == .noApp)
    }

    /// "1 added to the simulator" stayed on the panel next to the error of the drop after it.
    @Test @MainActor func aRefusedDropClearsWhatTheOneBeforeSaid() {
        let model = PanelModel()
        model.dropNote = "before"
        model.add(["/nowhere/p.apns"])
        #expect(model.dropNote == "")
        #expect(!model.error.isEmpty)
    }

    /// A PDF dropped on the panel was refused; it goes to "On My iPhone", and never over a file that is there.
    @Test func aDocumentGoesToFilesWithoutOverwriting() throws {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: home) }
        let group = home.appendingPathComponent("Local group")
        try FileManager.default.createDirectory(at: group, withIntermediateDirectories: true)
        let groups = "group.com.apple.tipsnext\t/nowhere\ngroup.com.apple.FileProvider.LocalStorage\t\(group.path)"
        let invoice = home.appendingPathComponent("invoice.v1.pdf")
        for (text, name) in [("one", "invoice.v1.pdf"), ("two", "invoice.v1 2.pdf"), ("three", "invoice.v1 3.pdf")] {
            try Data(text.utf8).write(to: invoice)
            let placed = try Drop.place(invoice.path, groups: groups)
            #expect(placed.path == group.path + "/File Provider Storage/" + name)
        }
        #expect(FileManager.default.contents(atPath: group.path + "/File Provider Storage/invoice.v1.pdf") == Data("one".utf8))
        #expect(throws: Drop.Problem.noFiles) { try Drop.place(invoice.path, groups: "") }
    }

    /// Anyone on the Mac can leave a file or a link in /tmp: neither is read, nor written through.
    @Test func aSharedFileIsOnlyOurOwnPlainFile() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appendingPathComponent("file").path
        let victim = folder.appendingPathComponent("victim").path
        try SharedFile.write(Data("one".utf8), to: file)
        #expect(SharedFile.read(file) == Data("one".utf8))
        try #expect(FileManager.default.attributesOfItem(atPath: file)[.posixPermissions] as? Int == 0o600)

        try Data("mine".utf8).write(to: URL(fileURLWithPath: victim))
        try FileManager.default.removeItem(atPath: file)
        try FileManager.default.createSymbolicLink(atPath: file, withDestinationPath: victim)
        #expect(SharedFile.read(file) == nil)
        try FileManager.default.createSymbolicLink(atPath: file + ".\(getpid())", withDestinationPath: victim)
        try SharedFile.write(Data("two".utf8), to: file)
        #expect(SharedFile.read(file) == Data("two".utf8))
        #expect(FileManager.default.contents(atPath: victim) == Data("mine".utf8))
        #expect(SharedFile.read("/etc/hosts") == nil, "somebody else's")
    }
}
