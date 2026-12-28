import XCTest

@testable import Simulacro

/// Flows: the text format, recording, running and what an agent may save.
final class FlowTests: XCTestCase {
    func testFlowLinesSplitLikeAShell() {
        XCTAssertEqual(Flow.words(#"tap --label "Sign in""#), ["tap", "--label", "Sign in"])
        XCTAssertEqual(Flow.words("type 'it''s' --clear"), ["type", "its", "--clear"])
        XCTAssertEqual(Flow.words(#"type "say \"hi\"\n""#), ["type", #"say "hi"\n"#])
        XCTAssertEqual(Flow.words(#"type """#), ["type", ""])
        XCTAssertEqual(Flow.words("  swipe \t up  "), ["swipe", "up"])
        XCTAssertNil(Flow.words(#"tap --label "Sign in"#))
    }

    func testFlowSkipsCommentsAndKeepsLineNumbers() {
        let steps = Flow.steps("# Opens settings\n\ntap a\n   # indented comment\n  wait b  \n")
        XCTAssertEqual(steps, [Flow.Step(line: 3, text: "tap a"), Flow.Step(line: 5, text: "wait b")])
    }

    func testFlowFillsPlaceholdersAndNamesTheMissingOne() {
        let values = Flow.values(
            ["flow", "x", "--set", "USER=ana", "--set", "KEY=a=b"], environment: ["SIMULACRO_VAR_USER": "env", "SIMULACRO_VAR_HOME": "/h"])
        XCTAssertEqual(values["USER"], "ana")
        XCTAssertEqual(values["KEY"], "a=b")
        XCTAssertEqual(try Flow.fill(["type", "${USER}@${HOME}"], values: values, line: 1).get(), ["type", "ana@/h"])
        XCTAssertEqual(try Flow.fill(["type", "${open"], values: values, line: 1).get(), ["type", "${open"])
        guard case .failure(let problem) = Flow.fill(["type", "${PASSWORD}"], values: values, line: 7) else { return XCTFail("filled") }
        XCTAssertEqual(problem, .missing(name: "PASSWORD", line: 7))
    }

    /// A flow written by an agent, or by someone else, must not type a token of the environment on a screen.
    func testAFlowReadsOnlyTheVariablesLeftForIt() {
        let environment = ["AWS_SECRET": "s", "SIMULACRO_VAR_PASSWORD": "p"]
        XCTAssertEqual(Flow.values(["--set", "USER=ana"], environment: environment), ["USER": "ana", "PASSWORD": "p"])
        for path in ["/etc/hosts", "../x", ".x", "a.flow"] { XCTAssertFalse(Flow.isPlain(path), path) }
        XCTAssertTrue(Flow.isPlain("sign in"))
    }

    func testALongPressAndADoubleTapAreRecorded() throws {
        let json =
            #"[{"do":"tap","id":"a","label":"","hold":1.2},{"do":"tap","id":"","label":"Photo","index":1,"double":true},{"do":"tap","x":4,"y":5,"hold":0.5}]"#
        let lines = Flow.lines(try JSONDecoder().decode([Flow.Recorded].self, from: Data(json.utf8)))
        XCTAssertEqual(
            lines.filter { !$0.hasPrefix("#") }, ["tap a --hold 1.2", "tap --label Photo --index 1 --double", "tap 4 5 --hold 0.5"])
        XCTAssertEqual(CLI.target(["tap", "a", "--hold", "1.2"])?.identifier, "a")
        XCTAssertNil(CLI.target(["tap", "4", "5", "--hold", "0.5"]))
        XCTAssertEqual(CLI.target(["tap", "--label", "Photo", "--index", "1", "--double"])?.label, "Photo")
    }

    /// `expect`: the request the last step made, not one that was already on its way or that came before.
    func testExpectLooksAtWhatTheLastStepAsked() {
        let text = [
            #"{"url":"https://x.dev/login","method":"POST","status":200,"time":100,"ms":50,"error":""}"#,
            #"{"url":"https://x.dev/login","method":"OPTIONS","status":204,"time":205,"ms":10,"error":""}"#,
            #"{"url":"https://x.dev/login","method":"POST","status":401,"time":206,"ms":300,"error":""}"#,
            #"{"url":"https://x.dev/slow","method":"GET","status":200,"time":210,"ms":60000,"error":""}"#,
            #"{"url":"https://x.dev/down","method":"GET","status":0,"time":211,"ms":5,"error":"offline"}"#,
        ].joined(separator: "\n")
        XCTAssertEqual(CLI.answer(in: text, url: "/login", method: "post", since: 200)?["status"] as? Int, 401)
        XCTAssertEqual(CLI.answer(in: text, url: "/login", method: "OPTIONS", since: nil)?["status"] as? Int, 204)
        XCTAssertNil(CLI.answer(in: text, url: "/login", method: nil, since: 207))
        XCTAssertNil(CLI.answer(in: text, url: "/slow", method: nil, since: 200))
        let failed: [String: Any] = ["status": 401, "error": ""]
        XCTAssertTrue(CLI.meets(failed, status: "401"))
        XCTAssertTrue(CLI.meets(failed, status: "4xx"))
        XCTAssertFalse(CLI.meets(failed, status: nil))
        XCTAssertFalse(CLI.meets(CLI.answer(in: text, url: "/down", method: nil, since: nil) ?? [:], status: nil))
        XCTAssertNil(Flow.problem(saving: "tap a\nwait b --gone\nexpect /login --status 200", agent: true))
    }

    func testFlowNameOrPath() {
        XCTAssertEqual(Flow.file("login").lastPathComponent, "login.flow")
        XCTAssertTrue(Flow.file("login").path.hasSuffix("Simulacro/Flows/login.flow"))
        XCTAssertEqual(Flow.file("flows/login.flow").relativePath, "flows/login.flow")
        XCTAssertEqual(Flow.file("./login").relativePath, "./login")
    }

    func testRecordedStepsBecomeFlowLines() throws {
        let json = #"""
            [{"do":"swipe","direction":"up","x":200,"y":600},
             {"do":"tap","id":"login.user","label":"User","index":0,"x":1,"y":2},
             {"do":"type","text":"ana \"the\" first\nline","secret":false},
             {"do":"tap","id":"","label":"Sign in","index":2,"x":1,"y":2},
             {"do":"type","text":"","secret":true},
             {"do":"type","text":"","secret":true},
             {"do":"tap","id":"","label":"","x":40.4,"y":90}]
            """#
        let steps = try JSONDecoder().decode([Flow.Recorded].self, from: Data(json.utf8))
        let lines = Flow.lines(steps)
        XCTAssertEqual(
            lines,
            [
                "swipe up 200 600", "tap login.user", #"type "ana \"the\" first\nline" --clear"#, #"tap --label "Sign in" --index 2"#,
                #"type "${PASSWORD}" --clear"#, #"type "${PASSWORD2}" --clear"#,
                "# By position: nothing there has an identifier or a label. Breaks if the layout changes.", "tap 40 90",
            ])
        // What was written reads back as the same words: a recorded flow must run as recorded.
        XCTAssertEqual(Flow.words(lines[2]), ["type", #"ana "the" first\nline"#, "--clear"])
        XCTAssertEqual(Flow.words(lines[3]), ["tap", "--label", "Sign in", "--index", "2"])
        XCTAssertEqual(Flow.placeholders(lines.joined(separator: "\n")), ["PASSWORD", "PASSWORD2"])
        XCTAssertEqual(Flow.quoted("--clear"), #""--clear""#)
        XCTAssertEqual(Flow.quoted(""), #""""#)
    }

    /// Regression: a recording of a real app ended in `wait Toolbar`, a bar UIKit names on every screen.
    func testFinalCheckSkipsBareContainers() throws {
        let json = #"""
            [{"type":"UIToolbar","identifier":"Toolbar","label":"","value":"","frame":"0,0 1×1","traits":"","accessible":false},
             {"type":"Button","identifier":"orders.list","label":"Orders","value":"","frame":"0,0 1×1","traits":"button","accessible":true}]
            """#
        let elements = try JSONDecoder().decode([ScreenInfo.Element].self, from: Data(json.utf8))
        XCTAssertEqual(Flow.check(elements), "wait orders.list")
        XCTAssertNil(Flow.check([elements[0]]))
    }

    func testFlowScreenshotPath() throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("simulacro-test-shot.png")
        try Data().write(to: file)
        defer { try? FileManager.default.removeItem(at: file) }
        XCTAssertEqual(
            Flow.screenshot(in: "> 1\ttap x\nFlow stopped at line 1: tap x\n\(Flow.screenshotPrefix)\(file.path)\n")?.path, file.path)
        XCTAssertNil(Flow.screenshot(in: "\(Flow.screenshotPrefix)/nowhere/gone.png"))
        XCTAssertNil(Flow.screenshot(in: "> 1\ttap x"))
    }

    func testNotesAreTheCommentsAboveAStep() {
        let text = "# first\ntap a\n\n# loose\n\n# two\n# lines\ntap b\ntap c\n"
        XCTAssertEqual(Flow.notes(text), [2: "first", 8: "two\nlines"])
        // Replace, add and remove; the rest of the file is untouched.
        XCTAssertEqual(Flow.setNote(text, line: 8, note: "one"), "# first\ntap a\n\n# loose\n\n# one\ntap b\ntap c\n")
        XCTAssertEqual(Flow.setNote(text, line: 9, note: "new"), "# first\ntap a\n\n# loose\n\n# two\n# lines\ntap b\n# new\ntap c\n")
        XCTAssertEqual(Flow.setNote(text, line: 2, note: ""), "tap a\n\n# loose\n\n# two\n# lines\ntap b\ntap c\n")
        XCTAssertEqual(Flow.setNote(text, line: 99, note: "x"), text)
        // A space typed at the end survives the round trip, or a second word could never be typed.
        XCTAssertEqual(Flow.notes(Flow.setNote("tap a", line: 1, note: "hello "))[2], "hello ")
    }

    func testAScreenNameLivesInTheFlowTextApartFromTheNote() {
        let text = "# screen: Sign in\n# Type the test user\ntap login.email\n\n#Screen:  Home \ntap menu\ntap other"
        XCTAssertEqual(Flow.screens(text), [3: "Sign in", 6: " Home "])  // as typed; trimmed where it is shown
        XCTAssertEqual(FlowMap.screenName(written: Flow.screens(text)[6], detail: nil), "Home")
        // Typing a name a key at a time must not eat the space between two words.
        XCTAssertEqual(Flow.screens(Flow.setScreen("tap a", line: 1, name: "Sign "))[2], "Sign ")
        // A name set from the field replaces the one there, never adds a second.
        XCTAssertEqual(Flow.setScreen(Flow.setScreen("tap a", line: 1, name: "A"), line: 2, name: "B"), "# screen: B\ntap a")
        // A name must touch its step: after a blank line it is nobody's.
        XCTAssertEqual(Flow.screens("# screen: Lost\n\ntap a"), [:])
        XCTAssertEqual(Flow.notes(text), [3: "Type the test user"])
        // Changing the note keeps the name; changing the name keeps the note.
        let noted = Flow.setNote(text, line: 3, note: "Another")
        XCTAssertEqual(Flow.screens(noted)[3], "Sign in")
        XCTAssertEqual(Flow.notes(noted)[3], "Another")
        let renamed = Flow.setScreen(text, line: 3, name: "Login\ntap evil")
        XCTAssertEqual(Flow.screens(renamed)[3], "Login tap evil")
        XCTAssertEqual(Flow.notes(renamed)[3], "Type the test user")
        XCTAssertEqual(Flow.steps(renamed).map(\.text), ["tap login.email", "tap menu", "tap other"])
        XCTAssertEqual(
            Flow.setScreen(text, line: 6, name: ""), "# screen: Sign in\n# Type the test user\ntap login.email\n\ntap menu\ntap other")
        XCTAssertEqual(Flow.setScreen("tap a", line: 1, name: "First"), "# screen: First\ntap a")
        XCTAssertEqual(Flow.setScreen("tap a", line: 9, name: "x"), "tap a")
    }

    func testOneRuleNamesAScreenAndAnAgentSavesOnlyWhatARecordingWould() throws {
        let heading = FlowMap.Detail(elements: [
            .init(type: "UILabel", identifier: "", label: "Trips", value: "", frame: "0,0 100×30", traits: "header", accessible: true)
        ])
        XCTAssertEqual(FlowMap.screenName(written: "My trips", detail: heading), "My trips")  // as written, never replaced
        XCTAssertEqual(FlowMap.screenName(written: nil, detail: heading), "Trips")
        XCTAssertEqual(FlowMap.screenName(written: "", detail: heading), "Trips")
        XCTAssertNil(FlowMap.screenName(written: nil, detail: nil))

        // The screen a flow ends on is named after its last step.
        let text = "# screen: Menu\ntap trips\n# screen: Trips list\n"
        XCTAssertEqual(Flow.screens(text), [2: "Menu", Flow.endLine: "Trips list"])
        XCTAssertEqual(Flow.setScreen(text, line: Flow.endLine, name: "Done"), "# screen: Menu\ntap trips\n# screen: Done")
        XCTAssertEqual(Flow.setScreen("tap a\n", line: Flow.endLine, name: ""), "tap a")
        XCTAssertEqual(Flow.setScreen("", line: Flow.endLine, name: "x"), "")

        XCTAssertNil(Flow.problem(saving: text, agent: true))
        XCTAssertNil(Flow.problem(saving: "relaunch\ntap a\ntype \"${PASSWORD}\"\nswipe up\nwait b", agent: true))
        XCTAssertNotNil(Flow.problem(saving: "# only a comment", agent: false))
        XCTAssertNotNil(Flow.problem(saving: "tap \"unclosed", agent: false))
        XCTAssertNotNil(Flow.problem(saving: "mcp", agent: false))
        // What an agent may not do itself, it may not leave in a flow for the person to run either.
        for line in ["add evil.pem", "resend 1 --url https://example.org", "flow other", "defaults set a bool true", "open app://x"] {
            XCTAssertNotNil(Flow.problem(saving: "tap a\n" + line, agent: true), line)
            XCTAssertNil(Flow.problem(saving: "tap a\n" + line, agent: false), line)
        }
        XCTAssertNotNil(Flow.problem(saving: String(repeating: "tap a\n", count: 60_000), agent: false))

        // A flow never run with the map still reports its steps, names and notes.
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("simulacro-\(UUID().uuidString).flow")
        let stops = FlowMap.stops(text: "# screen: Menu\n# Opens the list\ntap trips\n", flow: file)
        XCTAssertEqual(stops, [FlowMap.Stop(title: "tap trips", screen: "Menu", note: "Opens the list", detail: nil)])

        // A name written above one step of a screen names that screen on all of its steps; a screen with no name
        // and no heading is numbered in the order the flow first reaches it.
        XCTAssertEqual(
            FlowMap.names(screenOf: [0, 0, 2, 3, 0], written: [nil, "Sign in ", nil, nil, nil], details: [nil, nil, heading, nil, nil]),
            ["Sign in", "Sign in", "Trips", "Screen 3", "Sign in"])
        XCTAssertTrue(CLI.help.contains("# screen: <name>"))
    }

    func testAFlowBelongsToTheAppItNames() {
        let own = Flow.tagged("tap Menu\n", app: "com.example.shop")
        XCTAssertEqual(own, "# app: com.example.shop\n\ntap Menu\n")
        XCTAssertEqual(Flow.app(own), "com.example.shop")
        XCTAssertEqual(Flow.tagged(own, app: "com.example.other"), own)  // named once, kept
        XCTAssertEqual(Flow.tagged("# only a comment\n", app: "com.example.shop"), "# only a comment\n")
        XCTAssertNil(Flow.notes(own)[3])  // the app line is not the first step's note
        XCTAssertTrue(Flow.belongs(own, to: "com.example.shop"))
        XCTAssertFalse(Flow.belongs(own, to: "com.example.other"))
        XCTAssertTrue(Flow.belongs("tap Menu\n", to: "com.example.other"))  // names no app: shown everywhere
        XCTAssertTrue(Flow.belongs(own, to: ""))
    }

    func testARunHoldsBetweenStepsWhenToldTo() {
        XCTAssertEqual(Flow.brief("tap --label Menú"), "tap Menú")
        XCTAssertEqual(Flow.brief("tap --label \"" + String(repeating: "a", count: 200) + "\"").count, 48)
        XCTAssertFalse(Flow.holds(nil, before: 1))
        XCTAssertTrue(Flow.holds("pause\n", before: 3))
        XCTAssertFalse(Flow.holds("step", before: 3))
        XCTAssertFalse(Flow.holds("until 3", before: 3))  // step 3 itself still runs
        XCTAssertTrue(Flow.holds("until 3", before: 4))
        XCTAssertFalse(Flow.holds("until x", before: 4))
        XCTAssertTrue(Flow.paused("> 1\ttap a\n" + Flow.pausedNote + "2\n"))
        XCTAssertFalse(Flow.paused("> 1\ttap a\n" + Flow.pausedNote + "2\n> 2\ttap b\n"))
        XCTAssertTrue(Flow.paused(Flow.pausedNote + "1\n"))
        XCTAssertFalse(Flow.paused("> 1\ttap a\n"))
    }

    func testARunThatBeganOnAnotherScreenSaysSo() {
        XCTAssertTrue(Flow.startedElsewhere("> 3\ttap --label Menu\nTimed out\nFlow stopped at line 3: tap\n" + Flow.elsewhereNote))
        XCTAssertFalse(Flow.startedElsewhere("> 9\ttap x\nTimed out: that element did not appear.\nFlow stopped at line 9: tap x"))
        XCTAssertTrue(CLI.help.contains("--restart"))
    }

    func testARunsDurationReadsAsTimeNotAsALongNumberOfSeconds() {
        XCTAssertEqual(FlowRunBar.duration(8.44), "8.4 s")
        XCTAssertEqual(FlowRunBar.duration(59.96), "1 min 00 s")
        XCTAssertEqual(FlowRunBar.duration(125.2), "2 min 05 s")
        XCTAssertEqual(FlowRunBar.duration(3725), "1 h 02 min 05 s")
    }

    func testFlowVariantsBecomeSimulatorSettings() {
        XCTAssertEqual(Flow.variant("Dark"), ["appearance", "dark"])
        XCTAssertEqual(Flow.variant("xl"), ["content_size", "extra-large"])
        XCTAssertEqual(Flow.variant("AX3"), ["content_size", "accessibility-extra-large"])
        XCTAssertEqual(Flow.variant("large"), ["content_size", "large"])
        XCTAssertNil(Flow.variant("unsupported"))
        XCTAssertNil(Flow.variant(""))
    }

    /// The return key is a step of its own: a form sent with it was recorded as if nothing had sent it.
    func testTheReturnKeyIsAStep() throws {
        let json = #"[{"do":"tap","id":"search"},{"do":"type","text":"shoes","secret":false},{"do":"return"}]"#
        let lines = Flow.lines(try JSONDecoder().decode([Flow.Recorded].self, from: Data(json.utf8)))
        XCTAssertEqual(lines, ["tap search", "type shoes --clear", #"type "\n""#])
        XCTAssertEqual(Flow.words(lines[2]), ["type", "\\n"], "what `type` reads as the return key")

        let session = """
            {"app":"a","time":1,"event":{"kind":"tap","title":"Search","id":"search","x":1,"y":2}}
            {"app":"a","time":2,"event":{"kind":"typing","title":"Search","id":"search","secure":false}}
            {"app":"a","time":3,"event":{"kind":"return","title":"Search","id":"search","secure":false}}
            """
        let events = try session.split(separator: "\n").map { try JSONDecoder().decode(EventEntry.self, from: Data($0.utf8)) }
        let draft = Flow.draft(events, from: events[0].id, to: events[2].id)
        XCTAssertEqual(draft.steps.map(\.line), ["tap search", #"type "${TEXT}" --clear"#, #"type "\n""#])
        let items = Activity.items(requests: [], console: [], events: events, crash: nil)
        XCTAssertEqual(items.map(Activity.plain).last, "Pressed Return in search")
    }

    /// The variants of a flow run on the app it names, whichever app ran last.
    func testVariantsAskForTheAppOfTheFlow() {
        XCTAssertEqual(CLI.variantsApp(options: ["app": "a.b"], text: "# app: c.d\n\ntap x\n"), "a.b")
        XCTAssertEqual(CLI.variantsApp(options: [:], text: "# app: c.d\n\ntap x\n"), "c.d")
    }

    func testAFlowIsNeverReplacedUnseen() {
        XCTAssertFalse(Flow.replaces(nil, with: "tap a", seen: nil))  // a free name
        XCTAssertFalse(Flow.replaces("tap a", with: "tap b", seen: "tap a"))  // the open one, as it was opened
        XCTAssertTrue(Flow.replaces("tap c", with: "tap b", seen: "tap a"))  // changed by an agent meanwhile
        XCTAssertTrue(Flow.replaces("tap c", with: "tap b", seen: nil))  // another flow with that name
        XCTAssertFalse(Flow.replaces("tap b", with: "tap b", seen: nil))
        XCTAssertEqual(Flow.cleanName(" Trip.flow "), "Trip")
        for name in ["", "  ", ".flow", "a/b", ".x"] { XCTAssertNil(Flow.cleanName(name), name) }
    }

    /// The app crashed, or was relaunched, while recording: its list starts again, and what was noted before stays.
    func testARecordingSurvivesTheAppStartingAgain() {
        let step = { (id: String) in Flow.Recorded(do: "tap", id: id) }
        let (a, b, c) = (step("a"), step("b"), step("c"))
        XCTAssertEqual(Flow.kept(before: [], last: [a], now: [a, b]), [])
        XCTAssertEqual(Flow.kept(before: [], last: [a, b], now: []), [a, b])
        XCTAssertEqual(Flow.kept(before: [a, b], last: [], now: [c]), [a, b])
    }
}
