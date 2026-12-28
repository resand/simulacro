import Foundation
import Testing

@testable import Simulacro

/// Flows: the text format, recording, running and what an agent may save.
struct FlowTests {
    @Test func flowLinesSplitLikeAShell() {
        #expect(Flow.words(#"tap --label "Sign in""#) == ["tap", "--label", "Sign in"])
        #expect(Flow.words("type 'it''s' --clear") == ["type", "its", "--clear"])
        #expect(Flow.words(#"type "say \"hi\"\n""#) == ["type", #"say "hi"\n"#])
        #expect(Flow.words(#"type """#) == ["type", ""])
        #expect(Flow.words("  swipe \t up  ") == ["swipe", "up"])
        #expect(Flow.words(#"tap --label "Sign in"#) == nil)
    }

    @Test func flowSkipsCommentsAndKeepsLineNumbers() {
        let steps = Flow.steps("# Opens settings\n\ntap a\n   # indented comment\n  wait b  \n")
        #expect(steps == [Flow.Step(line: 3, text: "tap a"), Flow.Step(line: 5, text: "wait b")])
    }

    @Test func flowFillsPlaceholdersAndNamesTheMissingOne() throws {
        let values = Flow.values(
            ["flow", "x", "--set", "USER=ana", "--set", "KEY=a=b"], environment: ["SIMULACRO_VAR_USER": "env", "SIMULACRO_VAR_HOME": "/h"])
        #expect(values["USER"] == "ana")
        #expect(values["KEY"] == "a=b")
        try #expect(Flow.fill(["type", "${USER}@${HOME}"], values: values, line: 1).get() == ["type", "ana@/h"])
        try #expect(Flow.fill(["type", "${open"], values: values, line: 1).get() == ["type", "${open"])
        guard case .failure(let problem) = Flow.fill(["type", "${PASSWORD}"], values: values, line: 7) else {
            Issue.record("filled")
            return
        }
        #expect(problem == .missing(name: "PASSWORD", line: 7))
    }

    /// A flow written by an agent, or by someone else, must not type a token of the environment on a screen.
    @Test func aFlowReadsOnlyTheVariablesLeftForIt() {
        let environment = ["AWS_SECRET": "s", "SIMULACRO_VAR_PASSWORD": "p"]
        #expect(Flow.values(["--set", "USER=ana"], environment: environment) == ["USER": "ana", "PASSWORD": "p"])
        for path in ["/etc/hosts", "../x", ".x", "a.flow"] { #expect(!Flow.isPlain(path), Comment(rawValue: path)) }
        #expect(Flow.isPlain("sign in"))
    }

    @Test func aLongPressAndADoubleTapAreRecorded() throws {
        let json =
            #"[{"do":"tap","id":"a","label":"","hold":1.2},{"do":"tap","id":"","label":"Photo","index":1,"double":true},{"do":"tap","x":4,"y":5,"hold":12}]"#
        let lines = Flow.lines(try JSONDecoder().decode([Flow.Recorded].self, from: Data(json.utf8)))
        #expect(lines.filter { !$0.hasPrefix("#") } == ["tap a --hold 1.2", "tap --label Photo --index 1 --double", "tap 4 5 --hold 10.0"])
        #expect(CLI.target(["tap", "a", "--hold", "1.2"])?.identifier == "a")
        #expect(CLI.target(["tap", "4", "5", "--hold", "0.5"]) == nil)
        #expect(CLI.target(["tap", "--label", "Photo", "--index", "1", "--double"])?.label == "Photo")
    }

    /// `expect`: the request the last step made, not one that was already on its way or that came before.
    @Test func expectLooksAtWhatTheLastStepAsked() {
        let text = [
            #"{"url":"https://x.dev/login","method":"POST","status":200,"time":100,"ms":50,"error":""}"#,
            #"{"url":"https://x.dev/login","method":"OPTIONS","status":204,"time":205,"ms":10,"error":""}"#,
            #"{"url":"https://x.dev/login","method":"POST","status":401,"time":206,"ms":300,"error":""}"#,
            #"{"url":"https://x.dev/slow","method":"GET","status":200,"time":210,"ms":60000,"error":""}"#,
            #"{"url":"https://x.dev/down","method":"GET","status":0,"time":211,"ms":5,"error":"offline"}"#,
        ].joined(separator: "\n")
        #expect(CLI.answer(in: text, url: "/login", method: "post", since: 200)?["status"] as? Int == 401)
        #expect(CLI.answer(in: text, url: "/login", method: "OPTIONS", since: nil)?["status"] as? Int == 204)
        #expect(CLI.answer(in: text, url: "/login", method: nil, since: 207) == nil)
        #expect(CLI.answer(in: text, url: "/slow", method: nil, since: 200) == nil)
        let failed: [String: Any] = ["status": 401, "error": ""]
        #expect(CLI.meets(failed, status: "401"))
        #expect(CLI.meets(failed, status: "4xx"))
        #expect(!CLI.meets(failed, status: nil))
        #expect(!CLI.meets(CLI.answer(in: text, url: "/down", method: nil, since: nil) ?? [:], status: nil))
        #expect(Flow.problem(saving: "tap a\nwait b --gone\nexpect /login --status 200", agent: true) == nil)
    }

    @Test func flowNameOrPath() {
        #expect(Flow.file("login").lastPathComponent == "login.flow")
        #expect(Flow.file("login").path.hasSuffix("Simulacro/Flows/login.flow"))
        #expect(Flow.file("flows/login.flow").relativePath == "flows/login.flow")
        #expect(Flow.file("./login").relativePath == "./login")
    }

    @Test func recordedStepsBecomeFlowLines() throws {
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
        #expect(
            lines == [
                "swipe up 200 600", "tap login.user", #"type "ana \"the\" first\nline" --clear"#, #"tap --label "Sign in" --index 2"#,
                #"type "${PASSWORD}" --clear"#, #"type "${PASSWORD2}" --clear"#,
                "# By position: nothing there has an identifier or a label. Breaks if the layout changes.", "tap 40 90",
            ])
        // What was written reads back as the same words: a recorded flow must run as recorded.
        #expect(Flow.words(lines[2]) == ["type", #"ana "the" first\nline"#, "--clear"])
        #expect(Flow.words(lines[3]) == ["tap", "--label", "Sign in", "--index", "2"])
        #expect(Flow.placeholders(lines.joined(separator: "\n")) == ["PASSWORD", "PASSWORD2"])
        #expect(Flow.quoted("--clear") == #""--clear""#)
        #expect(Flow.quoted("") == #""""#)
    }

    /// Regression: a recording of a real app ended in `wait Toolbar`, a bar UIKit names on every screen.
    @Test func finalCheckSkipsBareContainers() throws {
        let json = #"""
            [{"type":"UIToolbar","identifier":"Toolbar","label":"","value":"","frame":"0,0 1×1","traits":"","accessible":false},
             {"type":"Button","identifier":"orders.list","label":"Orders","value":"","frame":"0,0 1×1","traits":"button","accessible":true}]
            """#
        let elements = try JSONDecoder().decode([ScreenInfo.Element].self, from: Data(json.utf8))
        #expect(Flow.check(elements) == "wait orders.list")
        #expect(Flow.check([elements[0]]) == nil)
    }

    @Test func flowScreenshotPath() throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("simulacro-test-shot.png")
        try Data().write(to: file)
        defer { try? FileManager.default.removeItem(at: file) }
        #expect(Flow.screenshot(in: "> 1\ttap x\nFlow stopped at line 1: tap x\n\(Flow.screenshotPrefix)\(file.path)\n")?.path == file.path)
        #expect(Flow.screenshot(in: "\(Flow.screenshotPrefix)/nowhere/gone.png") == nil)
        #expect(Flow.screenshot(in: "> 1\ttap x") == nil)
    }

    @Test func notesAreTheCommentsAboveAStep() {
        let text = "# first\ntap a\n\n# loose\n\n# two\n# lines\ntap b\ntap c\n"
        #expect(Flow.notes(text) == [2: "first", 8: "two\nlines"])
        // Replace, add and remove; the rest of the file is untouched.
        #expect(Flow.setNote(text, line: 8, note: "one") == "# first\ntap a\n\n# loose\n\n# one\ntap b\ntap c\n")
        #expect(Flow.setNote(text, line: 9, note: "new") == "# first\ntap a\n\n# loose\n\n# two\n# lines\ntap b\n# new\ntap c\n")
        #expect(Flow.setNote(text, line: 2, note: "") == "tap a\n\n# loose\n\n# two\n# lines\ntap b\ntap c\n")
        #expect(Flow.setNote(text, line: 99, note: "x") == text)
        // A space typed at the end survives the round trip, or a second word could never be typed.
        #expect(Flow.notes(Flow.setNote("tap a", line: 1, note: "hello "))[2] == "hello ")
    }

    @Test func aScreenNameLivesInTheFlowTextApartFromTheNote() {
        let text = "# screen: Sign in\n# Type the test user\ntap login.email\n\n#Screen:  Home \ntap menu\ntap other"
        #expect(Flow.screens(text) == [3: "Sign in", 6: " Home "])  // as typed; trimmed where it is shown
        #expect(FlowMap.screenName(written: Flow.screens(text)[6], detail: nil) == "Home")
        // Typing a name a key at a time must not eat the space between two words.
        #expect(Flow.screens(Flow.setScreen("tap a", line: 1, name: "Sign "))[2] == "Sign ")
        // A name set from the field replaces the one there, never adds a second.
        #expect(Flow.setScreen(Flow.setScreen("tap a", line: 1, name: "A"), line: 2, name: "B") == "# screen: B\ntap a")
        // A name must touch its step: after a blank line it is nobody's.
        #expect(Flow.screens("# screen: Lost\n\ntap a") == [:])
        #expect(Flow.notes(text) == [3: "Type the test user"])
        // Changing the note keeps the name; changing the name keeps the note.
        let noted = Flow.setNote(text, line: 3, note: "Another")
        #expect(Flow.screens(noted)[3] == "Sign in")
        #expect(Flow.notes(noted)[3] == "Another")
        let renamed = Flow.setScreen(text, line: 3, name: "Login\ntap evil")
        #expect(Flow.screens(renamed)[3] == "Login tap evil")
        #expect(Flow.notes(renamed)[3] == "Type the test user")
        #expect(Flow.steps(renamed).map(\.text) == ["tap login.email", "tap menu", "tap other"])
        #expect(
            Flow.setScreen(text, line: 6, name: "") == "# screen: Sign in\n# Type the test user\ntap login.email\n\ntap menu\ntap other")
        #expect(Flow.setScreen("tap a", line: 1, name: "First") == "# screen: First\ntap a")
        #expect(Flow.setScreen("tap a", line: 9, name: "x") == "tap a")
    }

    @Test func oneRuleNamesAScreenAndAnAgentSavesOnlyWhatARecordingWould() throws {
        let heading = FlowMap.Detail(elements: [
            .init(type: "UILabel", identifier: "", label: "Trips", value: "", frame: "0,0 100×30", traits: "header", accessible: true)
        ])
        #expect(FlowMap.screenName(written: "My trips", detail: heading) == "My trips")  // as written, never replaced
        #expect(FlowMap.screenName(written: nil, detail: heading) == "Trips")
        #expect(FlowMap.screenName(written: "", detail: heading) == "Trips")
        #expect(FlowMap.screenName(written: nil, detail: nil) == nil)

        // The screen a flow ends on is named after its last step.
        let text = "# screen: Menu\ntap trips\n# screen: Trips list\n"
        #expect(Flow.screens(text) == [2: "Menu", Flow.endLine: "Trips list"])
        #expect(Flow.setScreen(text, line: Flow.endLine, name: "Done") == "# screen: Menu\ntap trips\n# screen: Done")
        #expect(Flow.setScreen("tap a\n", line: Flow.endLine, name: "") == "tap a")
        #expect(Flow.setScreen("", line: Flow.endLine, name: "x") == "")

        #expect(Flow.problem(saving: text, agent: true) == nil)
        #expect(Flow.problem(saving: "relaunch\ntap a\ntype \"${PASSWORD}\"\nswipe up\nwait b", agent: true) == nil)
        #expect(Flow.problem(saving: "# only a comment", agent: false) != nil)
        #expect(Flow.problem(saving: "tap \"unclosed", agent: false) != nil)
        #expect(Flow.problem(saving: "mcp", agent: false) != nil)
        // What an agent may not do itself, it may not leave in a flow for the person to run either.
        for line in ["add evil.pem", "resend 1 --url https://example.org", "flow other", "defaults set a bool true", "open app://x"] {
            #expect(Flow.problem(saving: "tap a\n" + line, agent: true) != nil, Comment(rawValue: line))
            #expect(Flow.problem(saving: "tap a\n" + line, agent: false) == nil, Comment(rawValue: line))
        }
        #expect(Flow.problem(saving: String(repeating: "tap a\n", count: 60_000), agent: false) != nil)

        // A flow never run with the map still reports its steps, names and notes.
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("simulacro-\(UUID().uuidString).flow")
        let stops = FlowMap.stops(text: "# screen: Menu\n# Opens the list\ntap trips\n", flow: file)
        #expect(stops == [FlowMap.Stop(title: "tap trips", screen: "Menu", note: "Opens the list", detail: nil)])

        // A name written above one step of a screen names that screen on all of its steps; a screen with no name
        // and no heading is numbered in the order the flow first reaches it.
        #expect(
            FlowMap.names(screenOf: [0, 0, 2, 3, 0], written: [nil, "Sign in ", nil, nil, nil], details: [nil, nil, heading, nil, nil]) == [
                "Sign in", "Sign in", "Trips", "Screen 3", "Sign in",
            ])
        #expect(CLI.help.contains("# screen: <name>"))
    }

    @Test func aFlowBelongsToTheAppItNames() {
        let own = Flow.tagged("tap Menu\n", app: "com.example.shop")
        #expect(own == "# app: com.example.shop\n\ntap Menu\n")
        #expect(Flow.app(own) == "com.example.shop")
        #expect(Flow.tagged(own, app: "com.example.other") == own)  // named once, kept
        #expect(Flow.tagged("# only a comment\n", app: "com.example.shop") == "# only a comment\n")
        #expect(Flow.notes(own)[3] == nil)  // the app line is not the first step's note
        #expect(Flow.belongs(own, to: "com.example.shop"))
        #expect(!Flow.belongs(own, to: "com.example.other"))
        #expect(Flow.belongs("tap Menu\n", to: "com.example.other"))  // names no app: shown everywhere
        #expect(Flow.belongs(own, to: ""))
    }

    @Test func aRunHoldsBetweenStepsWhenToldTo() {
        #expect(Flow.brief("tap --label Menú") == "tap Menú")
        #expect(Flow.brief("tap --label \"" + String(repeating: "a", count: 200) + "\"").count == 48)
        #expect(!Flow.holds(nil, before: 1))
        #expect(Flow.holds("pause\n", before: 3))
        #expect(!Flow.holds("step", before: 3))
        #expect(!Flow.holds("until 3", before: 3))  // step 3 itself still runs
        #expect(Flow.holds("until 3", before: 4))
        #expect(!Flow.holds("until x", before: 4))
        #expect(Flow.paused("> 1\ttap a\n" + Flow.pausedNote + "2\n"))
        #expect(!Flow.paused("> 1\ttap a\n" + Flow.pausedNote + "2\n> 2\ttap b\n"))
        #expect(Flow.paused(Flow.pausedNote + "1\n"))
        #expect(!Flow.paused("> 1\ttap a\n"))
    }

    @Test func aRunThatBeganOnAnotherScreenSaysSo() {
        #expect(Flow.startedElsewhere("> 3\ttap --label Menu\nTimed out\nFlow stopped at line 3: tap\n" + Flow.elsewhereNote))
        #expect(!Flow.startedElsewhere("> 9\ttap x\nTimed out: that element did not appear.\nFlow stopped at line 9: tap x"))
        #expect(CLI.help.contains("--restart"))
    }

    @Test func aRunsDurationReadsAsTimeNotAsALongNumberOfSeconds() {
        #expect(FlowRunBar.duration(8.44) == "8.4 s")
        #expect(FlowRunBar.duration(59.96) == "1 min 00 s")
        #expect(FlowRunBar.duration(125.2) == "2 min 05 s")
        #expect(FlowRunBar.duration(3725) == "1 h 02 min 05 s")
    }

    @Test func flowVariantsBecomeSimulatorSettings() {
        #expect(Flow.variant("Dark") == ["appearance", "dark"])
        #expect(Flow.variant("xl") == ["content_size", "extra-large"])
        #expect(Flow.variant("AX3") == ["content_size", "accessibility-extra-large"])
        #expect(Flow.variant("large") == ["content_size", "large"])
        #expect(Flow.variant("unsupported") == nil)
        #expect(Flow.variant("") == nil)
    }

    /// The return key is a step of its own: a form sent with it was recorded as if nothing had sent it.
    @Test func theReturnKeyIsAStep() throws {
        let json = #"[{"do":"tap","id":"search"},{"do":"type","text":"shoes","secret":false},{"do":"return"}]"#
        let lines = Flow.lines(try JSONDecoder().decode([Flow.Recorded].self, from: Data(json.utf8)))
        #expect(lines == ["tap search", "type shoes --clear", #"type "\n""#])
        #expect(Flow.words(lines[2]) == ["type", "\\n"], "what `type` reads as the return key")

        let session = """
            {"app":"a","time":1,"event":{"kind":"tap","title":"Search","id":"search","x":1,"y":2}}
            {"app":"a","time":2,"event":{"kind":"typing","title":"Search","id":"search","secure":false}}
            {"app":"a","time":3,"event":{"kind":"return","title":"Search","id":"search","secure":false}}
            """
        let events = try session.split(separator: "\n").map { try JSONDecoder().decode(EventEntry.self, from: Data($0.utf8)) }
        let draft = Flow.draft(events, from: events[0].id, to: events[2].id)
        #expect(draft.steps.map(\.line) == ["tap search", #"type "${TEXT}" --clear"#, #"type "\n""#])
        let items = Activity.items(requests: [], console: [], events: events, crash: nil)
        #expect(items.map(Activity.plain).last == "Pressed Return in search")
    }

    /// The variants of a flow run on the app it names, whichever app ran last.
    @Test func variantsAskForTheAppOfTheFlow() {
        #expect(CLI.variantsApp(options: ["app": "a.b"], text: "# app: c.d\n\ntap x\n") == "a.b")
        #expect(CLI.variantsApp(options: [:], text: "# app: c.d\n\ntap x\n") == "c.d")
    }

    @Test func aFlowIsNeverReplacedUnseen() {
        #expect(!Flow.replaces(nil, with: "tap a", seen: nil))  // a free name
        #expect(!Flow.replaces("tap a", with: "tap b", seen: "tap a"))  // the open one, as it was opened
        #expect(Flow.replaces("tap c", with: "tap b", seen: "tap a"))  // changed by an agent meanwhile
        #expect(Flow.replaces("tap c", with: "tap b", seen: nil))  // another flow with that name
        #expect(!Flow.replaces("tap b", with: "tap b", seen: nil))
        #expect(Flow.cleanName(" Trip.flow ") == "Trip")
        for name in ["", "  ", ".flow", "a/b", ".x"] { #expect(Flow.cleanName(name) == nil, Comment(rawValue: name)) }
    }

    /// The app crashed, or was relaunched, while recording: its list starts again, and what was noted before stays.
    @Test func aRecordingSurvivesTheAppStartingAgain() {
        let step = { (id: String) in Flow.Recorded(do: "tap", id: id) }
        let (a, b, c) = (step("a"), step("b"), step("c"))
        #expect(Flow.kept(before: [], last: [a], now: [a, b]) == [])
        #expect(Flow.kept(before: [], last: [a, b], now: []) == [a, b])
        #expect(Flow.kept(before: [a, b], last: [], now: [c]) == [a, b])
    }

    @Test func aTapIsReadWithItsNewOptions() throws {
        #expect(CLI.target(["tap", "--double", "photo"])?.identifier == "photo")
        #expect(CLI.target(["tap", "photo", "--hold", "2"])?.identifier == "photo")
        #expect(CLI.target(["tap", "100", "200", "--hold", "0.8"]) == nil)
        #expect(CLI.Call(["tap", "100", "200", "--hold", "0.8"]).positional == ["100", "200"], "where it lands, for the map")
        #expect(CLI.pressing(hold: 2, double: true) > 4 && CLI.pressing(hold: 2, double: false) == 2)
        #expect(CLI.pressing(hold: nil, double: false) == 0)
    }

    @Test func whatOnlyLooksIsNotTheLastStep() {
        #expect(CLI.acting.isSuperset(of: ["tap", "type", "swipe", "relaunch", "open"]))
        #expect(CLI.acting.isDisjoint(with: ["wait", "expect", "flow", "screenshot", "screen", "audit", "inspect", "logs"]))
    }
}
