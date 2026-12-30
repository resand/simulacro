import AppKit
import Testing

@testable import Simulacro

/// Requests: how they are shown, copied, exported, sent again, mocked and slowed down.
struct NetworkTests {
    @Test func urlParts() throws {
        let entry = try entry()
        #expect(entry.host == "api.example.com")
        #expect(entry.path == "/v1/payments")
        #expect(entry.query.map(\.key) == ["currency", "empty"])
        #expect(entry.query.map(\.value) == ["MXN", ""])
    }

    @Test func failedMeansNoStatusOrHTTPError() throws {
        try #expect(!entry(status: 204).failed)
        try #expect(entry(status: 0).failed)
        try #expect(entry(status: 404).failed)
    }

    @Test func curlQuotesAndDropsWhatCurlComputes() throws {
        let curl = try entry(body: "{\"note\":\"it's\"}", headers: #"{"Accept-Encoding":"br","Content-Length":"15","X-Id":"7"}"#).curl
        #expect(curl.hasPrefix("curl -X POST 'https://api.example.com/v1/payments?currency=MXN&empty'"))
        #expect(curl.contains("-H 'X-Id: 7'"))
        #expect(!curl.contains("Accept-Encoding"))
        #expect(!curl.contains("Content-Length"))
        #expect(curl.contains(#"--data '{"note":"it'\''s"}'"#), Comment(rawValue: curl))
    }

    @Test func curlOmitsBodiesThatCannotBeReplayed() throws {
        try #expect(!entry(body: "<2048 binary bytes>").curl.contains("--data"))
        // Sessions recorded before the English conversion marked a binary body in Spanish.
        try #expect(!entry(body: "<2048 bytes binarios>").curl.contains("--data"))
        try #expect(!entry(body: "abc\n… (300000 bytes)").curl.contains("--data"))
    }

    @Test func prettyUsesTheUsualColonSpacing() {
        let pretty = NetworkView.pretty(#"{"b":"x : y","a":{"n":-1500,"ok":true},"url":"https://a.b/c"}"#)
        #expect(pretty.contains(#""b": "x : y""#), Comment(rawValue: pretty))  // the " : " inside a string is left alone
        #expect(pretty.contains(#""n": -1500"#), Comment(rawValue: pretty))
        #expect(pretty.contains(#""url": "https://a.b/c""#), Comment(rawValue: pretty))  // no escaped slashes
        #expect(pretty.range(of: "\"a\"")!.lowerBound < pretty.range(of: "\"b\"")!.lowerBound)  // sorted keys
    }

    @Test func prettyLeavesNonJSONAlone() {
        #expect(NetworkView.pretty("<html>hello</html>") == "<html>hello</html>")
        #expect(NetworkView.pretty("42") == "42")
        #expect(NetworkView.pretty("") == "")
    }

    @Test func highlightKeepsTheTextIntact() {
        // More than one run means the token pattern compiled and matched: an invalid pattern would leave it uncolored.
        #expect(AttributedString(NetworkView.highlighted(#"{"a": 1, "b": true}"#)).runs.count > 1)
        let text = NetworkView.pretty(#"{"a":[1,true,null,"x"]}"#)
        #expect(NetworkView.highlighted(text).string == text)
    }

    @Test func longBodiesAreColoredToTheEnd() {
        // One string of 300,000 characters, plain (Base64) and with escapes, and something after it.
        for long in [String(repeating: "abcdef/+", count: 40_000), String(repeating: #"abc\"/+"#, count: 40_000)] {
            let text = "{\n  \"a\": \"" + long + "\",\n  \"b\": true\n}"
            let painted = NetworkView.highlighted(text)
            #expect(painted.string == text)
            let color = { (at: Int) in painted.attribute(.foregroundColor, at: at, effectiveRange: nil) as? NSColor }
            #expect(color(200_000) == .systemGreen)
            #expect(color((text as NSString).range(of: "true", options: .backwards).location) == .systemPurple)
            #expect(NetworkView.pretty(#"{"a":""# + long + #"","b":true}"#) == text)
        }
    }

    @Test func scrollLeavesALongBodyOnlyAtItsEdges() {
        let leaves = { (delta: CGFloat, offset: CGFloat) in EdgeScroll.leaves(delta: delta, offset: offset, visible: 500, content: 2_000) }
        #expect(leaves(3, 0))
        #expect(!leaves(-3, 0))
        #expect(leaves(-3, 1_500))
        #expect(!leaves(3, 1_500))
        #expect(!leaves(-3, 700))
    }

    @Test func customConditionsAreDeduplicated() {
        let profiles = [
            NetProfile(name: "Mine", latency: 200, kbps: 0, failures: 0),
            NetProfile(name: "Repeated", latency: 200, kbps: 0, failures: 0),
            NetProfile(name: "Like the built-in one", latency: 0, kbps: 0, failures: 100),
            NetProfile(name: "", latency: 5, kbps: 6, failures: 7),
        ]
        let conditions = PanelModel.conditions(adding: profiles)
        let ids = conditions.map(\.id)
        #expect(Set(ids).count == ids.count)  // unique ids: they are the picker tags
        #expect(ids.count == PanelModel.builtInConditions.count + 2)
        #expect(conditions.last?.name == "5 6 7")  // with no name, its values are shown
    }

    @Test func builtInConditionsMatchWhatTheLibraryParses() {
        // The injected library expects "<latency ms> <KB/s> <% failures>", or empty for the normal network.
        for condition in PanelModel.builtInConditions where !condition.id.isEmpty {
            #expect(condition.id.split(separator: " ").compactMap { Int($0) }.count == 3, Comment(rawValue: condition.name))
        }
    }

    @Test func fullRequestReport() throws {
        let json =
            #"{"app":"a","method":"POST","url":"https://x.dev/api?b=1","time":0,"status":201,"ms":42,"requestHeaders":{"B":"2","A":"1"},"requestBody":"{}","responseHeaders":{},"responseBody":"ok","error":""}"#
        let report = try JSONDecoder().decode(NetEntry.self, from: Data(json.utf8)).report()
        #expect(report.hasPrefix("POST https://x.dev/api?b=1\n"))
        // Plain English whatever the Mac's language: never a localization key.
        #expect(report.contains("\nStatus: 201 · 42 ms · "), Comment(rawValue: report))
        #expect(report.contains("## Request Headers\nA: 1\nB: 2"))  // sorted
        #expect(report.contains("## Request Body\n{}"))
        #expect(!report.contains("## Response Headers"))  // empty sections are left out
        #expect(report.hasSuffix("## Response\nok"))
    }

    @Test func reportOfAFailedRequestSaysSo() throws {
        let json =
            #"{"app":"a","method":"GET","url":"https://x.dev/","time":0,"status":0,"ms":3,"requestHeaders":{},"requestBody":"","responseHeaders":{},"responseBody":"","error":"offline"}"#
        let report = try JSONDecoder().decode(NetEntry.self, from: Data(json.utf8)).report()
        #expect(report.contains("\nStatus: no response · 3 ms · "), Comment(rawValue: report))
        #expect(report.hasSuffix("\nError: offline"), Comment(rawValue: report))
    }

    private static func made(_ method: String, _ url: String, status: Int = 200, body: String = "") throws -> NetEntry {
        let json: [String: Any] = [
            "app": "a", "method": method, "url": url, "time": 0, "status": status, "ms": 1, "requestHeaders": ["A": "1"],
            "requestBody": "", "responseHeaders": [String: String](), "responseBody": body, "error": "",
        ]
        return try JSONDecoder().decode(NetEntry.self, from: JSONSerialization.data(withJSONObject: json))
    }

    @Test func severalRequestsAreReportedOneAfterAnother() throws {
        let entries = [try Self.made("GET", "https://x.dev/a", body: "first"), try Self.made("POST", "https://x.dev/b", body: "second")]
        let text = NetEntry.report(entries) { $0.uppercased() }
        #expect(text.hasPrefix("===== 1 of 2 =====\nGET https://x.dev/a\n"), Comment(rawValue: text))
        #expect(text.contains("## Response\nFIRST\n\n===== 2 of 2 =====\nPOST https://x.dev/b\n"), Comment(rawValue: text))
        #expect(text.hasSuffix("SECOND\n"))
        #expect(entries[0].weight == "https://x.dev/a".count + "first".count + 2)
    }

    @Test func requestFiltersAddUpAndClearKeepsWhatWasChosen() throws {
        let failed = try Self.made("POST", "https://x.dev/Users/1", status: 500)
        let fine = try Self.made("GET", "https://y.dev/users/1")
        var filters = MonitorFilters.Requests()
        #expect([failed, fine].allSatisfy(filters.matches))
        filters.text = "users"
        #expect([failed, fine].allSatisfy(filters.matches))
        filters.onlyErrors = true
        #expect(filters.matches(failed) && !filters.matches(fine))
        filters.host = "y.dev"
        #expect(!filters.matches(failed))
        filters.chosen = [fine.id]
        filters.clear()
        #expect(filters.matches(failed) && filters.chosen == [fine.id])
    }

    /// Only rules that are on and have a pattern reach the library, in order, with the fields it reads.
    @Test func mockRulesFileHoldsOnlyActiveRules() throws {
        var first = MockRule()
        first.pattern = "/users/get-id/*"
        first.status = 404
        first.body = #"{"error":"none"}"#
        var off = first
        off.on = false
        let rules = try #require(JSONSerialization.jsonObject(with: MockRule.file([first, off, MockRule()])) as? [[String: Any]])
        #expect(rules.count == 1)
        #expect(rules[0]["pattern"] as? String == "/users/get-id/*")
        #expect(rules[0]["status"] as? Int == 404)
        #expect(rules[0]["body"] as? String == #"{"error":"none"}"#)
    }

    /// A rule made from a seen request drops the query and never copies a body the log only holds in part.
    @Test func mockRuleFromRequest() throws {
        let line =
            #"{"app":"a","method":"GET","url":"https://api.test/users/get-id/1?page=2","time":0,"status":200,"ms":1,"#
            + #""requestHeaders":{},"requestBody":"","responseHeaders":{"content-type":"text/plain"},"#
            + #""responseBody":"<900000 binary bytes>","error":"","mocked":true}"#
        let entry = try JSONDecoder().decode(NetEntry.self, from: Data(line.utf8))
        let rule = MockRule(from: entry)
        #expect(entry.mocked == true)
        #expect(rule.pattern == "https://api.test/users/get-id/1")
        #expect(rule.method == "GET")
        #expect(rule.body == "")
        #expect(rule.contentType == "text/plain")
    }

    /// Mirrors `SMCMatches` in Network.m: "URL contains", `*` for anything, pieces in order, method when given.
    @Test func mockRuleMatching() {
        var rule = MockRule()
        rule.pattern = "/users/get-id/*/detail"
        #expect(rule.matches(method: "GET", url: "https://api.test/users/get-id/1/detail?x=1"))
        #expect(!rule.matches(method: "GET", url: "https://api.test/detail/users/get-id/1"))
        rule.pattern = "/api/user/info"
        rule.method = "post"
        #expect(rule.matches(method: "POST", url: "https://api.test/api/user/info"))
        #expect(!rule.matches(method: "GET", url: "https://api.test/api/user/info"))
        rule.pattern = ""
        #expect(!rule.matches(method: "POST", url: "https://api.test/"))
    }

    /// Rules saved before a field existed must keep loading, and a broken JSON body must be reported, not sent silently.
    @Test func mockRuleLoadsOlderRulesAndValidatesJSON() throws {
        let saved = #"[{"id":"7B0F0A5C-1C0B-4C59-9F0B-0B8E0B1F2A11","on":true,"method":"GET","pattern":"/a","status":201,"body":"{}"}]"#
        var rule = try #require(JSONDecoder().decode([MockRule].self, from: Data(saved.utf8)).first)
        #expect(rule.status == 201)
        #expect(rule.name == "")
        #expect(rule.contentType == "application/json")
        #expect(rule.jsonError == nil)
        rule.body = #"{"a": 1, "b" }"#
        #expect(rule.jsonError != nil)
        rule.contentType = "text/plain"
        #expect(rule.jsonError == nil)
    }

    @Test func harCarriesRequestResponseAndWhatTheFormatLacks() throws {
        let line = #"""
            {"app":"a","method":"POST","url":"https://x.test/v1/users?id=7","time":1700000000.5,"status":201,"ms":42,
            "requestHeaders":{"Content-Type":"application/json"},"requestBody":"{\"a\":1}",
            "responseHeaders":{"content-type":"text/plain"},"responseBody":"ok","error":"","mocked":true}
            """#
        let entry = try JSONDecoder().decode(NetEntry.self, from: Data(line.utf8))
        let har = try #require(JSONSerialization.jsonObject(with: HAR.export([entry])) as? [String: Any])
        let log = try #require(har["log"] as? [String: Any])
        #expect(log["version"] as? String == "1.2")
        let item = try #require((log["entries"] as? [[String: Any]])?.first)
        #expect(item["startedDateTime"] as? String == "2023-11-14T22:13:20.458Z")  // logged when it ended, 42 ms later
        #expect(item["time"] as? Int == 42)
        #expect(item["_mocked"] as? Bool == true)
        let request = try #require(item["request"] as? [String: Any])
        #expect((request["queryString"] as? [[String: String]])?.first == ["name": "id", "value": "7"])
        #expect((request["postData"] as? [String: String])?["mimeType"] == "application/json")
        let content = try #require((item["response"] as? [String: Any])?["content"] as? [String: Any])
        #expect(content["text"] as? String == "ok")
        #expect(content["mimeType"] as? String == "text/plain")
    }

    /// The log keeps a binary body as a size note: exporting the note as if it were the body would be a lie.
    @Test func harDoesNotPassOffASizeNoteAsTheBody() throws {
        let line = #"""
            {"app":"a","method":"GET","url":"https://x.test/i.png","time":1,"status":200,"ms":1,"requestHeaders":{},"requestBody":"",
            "responseHeaders":{},"responseBody":"<40000 binary bytes>","error":""}
            """#
        let entry = try JSONDecoder().decode(NetEntry.self, from: Data(line.utf8))
        let har = try #require(JSONSerialization.jsonObject(with: HAR.export([entry])) as? [String: Any])
        let item = try #require(((har["log"] as? [String: Any])?["entries"] as? [[String: Any]])?.first)
        let content = try #require((item["response"] as? [String: Any])?["content"] as? [String: Any])
        #expect(content["text"] as? String == "")
        #expect(content["comment"] as? String == "<40000 binary bytes>")
    }

    @Test func errorCodesAreParsedWithOrWithoutADomain() {
        #expect(ErrorCodes.parse("NSURLErrorDomain -1009")?.domain == NSURLErrorDomain)
        #expect(ErrorCodes.parse("Error Domain=NSURLErrorDomain Code=-1009")?.code == -1009)
        #expect(ErrorCodes.parse("errno 13")?.domain == NSPOSIXErrorDomain)
        #expect(ErrorCodes.parse("-1009")?.domain == nil)
        #expect(ErrorCodes.parse("no number here") == nil)
    }

    @Test func errorCodesAreExplainedOnlyWhereTheyMeanSomething() {
        #expect(ErrorCodes.explain("NSURLErrorDomain -1009").map(\.domain) == [NSURLErrorDomain])
        #expect(ErrorCodes.explain("errno 13").first?.text == "Permission denied")
        #expect(ErrorCodes.explain("http 404").map(\.domain) == ["HTTP"])
        #expect(ErrorCodes.explain("-1009").contains { $0.domain == NSURLErrorDomain })
        #expect(ErrorCodes.explain("Made.Up.Domain 7") == [])
        #expect(ErrorCodes.explain("NSCocoaErrorDomain 4").count == 1)
        #expect(ErrorCodes.explain("NSURLErrorDomain 123456") == [])
    }

    @Test func resendPayload() throws {
        let draft = Resend(method: " post ", url: " https://api.test/items?page=2 ", headers: "Accept: */*\nX-Token:  a:b ", body: "{}")
        let payload = try draft.payload.get()
        #expect(payload["method"] as? String == "POST")
        #expect(payload["url"] as? String == "https://api.test/items?page=2")
        #expect(payload["headers"] as? [String: String] == ["Accept": "*/*", "X-Token": "a:b"])  // only the first colon splits
        #expect(payload["body"] as? String == "{}")
    }

    @Test func resendRejectsWhatCannotBeSent() {
        func problem(_ draft: Resend) -> Resend.Problem? {
            if case .failure(let problem) = draft.payload { return problem } else { return nil }
        }
        #expect(problem(Resend(method: "GET", url: "ftp://files.test/a", headers: "", body: "")) == .url)
        #expect(problem(Resend(method: "GET", url: "https://", headers: "", body: "")) == .url)
        #expect(problem(Resend(method: "GET", url: "file:///etc/passwd", headers: "", body: "")) == .url)
        #expect(problem(Resend(method: "GET 1", url: "https://a.test", headers: "", body: "")) == .method)
        #expect(problem(Resend(method: "", url: "https://a.test", headers: "", body: "")) == .method)
        #expect(problem(Resend(method: "GET", url: "https://a.test", headers: "no colon here", body: "")) == .header)
        #expect(problem(Resend(method: "GET", url: "https://a.test", headers: "Bad Name: 1", body: "")) == .header)
        let big = String(repeating: "x", count: Resend.limit)
        #expect(problem(Resend(method: "POST", url: "https://a.test", headers: "", body: big)) == .size)
    }

    @Test func resendStartsFromTheLoggedRequest() throws {
        let json =
            #"{"app":"a","method":"POST","url":"https://a.test/x","time":1,"status":200,"ms":5,"requestHeaders":{"Content-Length":"2","Accept":"*/*"},"requestBody":"{}","responseHeaders":{},"responseBody":"","error":""}"#
        let entry = try JSONDecoder().decode(NetEntry.self, from: Data(json.utf8))
        let draft = Resend(entry)
        #expect(draft.headers == "Accept: */*")  // Content-Length is left for the session to compute
        #expect(draft.body == "{}")
        #expect(draft.method == "POST")
        #expect(!draft.bodyLost)

        // A body the log cut short cannot be sent again as it was: empty, and flagged so nobody sends it unaware.
        let cut = json.replacingOccurrences(of: #""requestBody":"{}""#, with: #""requestBody":"abc\n… (900000 bytes in total)""#)
        let lost = Resend(try JSONDecoder().decode(NetEntry.self, from: Data(cut.utf8)))
        #expect(lost.bodyLost)
        #expect(lost.body == "")
    }

    @Test func networkFindingsCountPerEndpointAndLeaveTheQueryOut() throws {
        func entry(_ method: String, _ url: String, at time: Double, ms: Int = 100, status: Int = 200) throws -> NetEntry {
            let fields: [String: Any] = [
                "app": "a", "method": method, "url": url, "time": time, "status": status, "ms": ms, "requestHeaders": [String: String](),
                "requestBody": "", "responseHeaders": [String: String](), "responseBody": "", "error": status == 0 ? "timed out" : "",
                "errorDomain": status == 0 ? "NSURLErrorDomain" : "", "errorCode": status == 0 ? -1001 : 0,
            ]
            return try JSONDecoder().decode(NetEntry.self, from: JSONSerialization.data(withJSONObject: fields))
        }
        let entries = [
            try entry("GET", "https://x.test/list?token=secret", at: 10),
            try entry("GET", "https://x.test/list?token=other", at: 11),
            try entry("GET", "https://x.test/list", at: 12.5),
            try entry("GET", "https://x.test/list", at: 60),
            try entry("POST", "https://x.test/save", at: 20, ms: 2400, status: 500),
            try entry("GET", "https://x.test/gone", at: 30, status: 0),
        ]
        let found = NetFindings.find(in: entries)
        #expect(found.filter { $0.kind == "failures" }.map(\.endpoint).sorted() == ["GET x.test/gone", "POST x.test/save"])
        #expect(found.filter { $0.kind == "repeated" }.map(\.amount) == ["3 in 5 s"])  // the fourth came a minute later
        #expect(found.filter { $0.kind == "slow" }.map(\.amount) == ["2400 ms"])
        #expect(found.filter { $0.kind == "frequent" }.map(\.count) == [4])
        #expect(!NetFindings.text(entries).contains("secret"))
        #expect(entries[5].failure == "NSURLErrorDomain -1001")
        #expect(entries[0].failure == nil)
        #expect(NetFindings.text([]) == "Network findings: 0 requests, 0 failed\nNothing stands out.")
        // The endpoints as JSON: the names of the query parameters, never their values.
        let listed = String(decoding: NetFindings.endpoints(entries), as: UTF8.self)
        #expect(!listed.contains("secret"))
        let parsed = try #require(JSONSerialization.jsonObject(with: Data(listed.utf8)) as? [String: Any])
        let all = try #require(parsed["endpoints"] as? [[String: Any]])
        #expect(all.map { $0["path"] as? String } == ["/gone", "/list", "/save"])
        #expect(all[1]["query"] as? [String] == ["token"])
        #expect(all[1]["calls"] as? Int == 4)
        #expect(all[2]["statuses"] as? [Int] == [500])
    }

    @Test func anAgentCanOnlyResendToTheHostTheRequestWentTo() {
        #expect(CLI.sameHost("https://API.example.com/v2/users?x=1", "https://api.example.com/v1/users"))
        #expect(!CLI.sameHost("https://evil.example/v1/users", "https://api.example.com/v1/users"))
        #expect(!CLI.sameHost("http://api.example.com/v1", "https://api.example.com/v1"))
        #expect(!CLI.sameHost("https://api.example.com:8443/v1", "https://api.example.com/v1"))
        #expect(!CLI.sameHost("https://api.example.com@evil.example/v1", "https://api.example.com/v1"))
        #expect(!CLI.sameHost("not a url", "https://api.example.com/v1"))
    }

    @Test func aMockRuleFromTheCommand() throws {
        let made = try #require(
            MockRule.new(pattern: " /cart ", options: ["status": "500", "method": "post", "body": "{}"], agent: false).rule)
        #expect(
            [made.pattern, made.method, made.body, made.contentType, made.name] == [
                "/cart", "POST", "{}", "application/json", "From the command",
            ])
        #expect(made.status == 500 && made.on)
        #expect(made.matches(method: "POST", url: "https://x.example/cart?id=1"))
        // From an agent, the name says so: those are the only rules an agent may switch or remove.
        #expect(MockRule.new(pattern: "/cart", options: ["name": "Empty\ncart"], agent: true).rule?.name == "agent: Empty cart")
        #expect(MockRule.new(pattern: "/cart", options: [:], agent: true).rule?.name == "agent: /cart")
        for (pattern, options) in [
            ("", [:]), ("**", [:]), ("/a", ["status": "99"]), ("/a", ["status": "ok"]), ("/a", ["method": "GE T"]), ("/a", ["type": ""]),
        ] {
            #expect(MockRule.new(pattern: pattern, options: options, agent: false).rule == nil, "\(pattern) \(options)")
            #expect(MockRule.new(pattern: pattern, options: options, agent: false).problem != nil)
        }
        #expect(MockRule.new(pattern: "/a", options: ["body": String(repeating: "x", count: 1024 * 1024 + 1)], agent: false).rule == nil)
        // The list never carries a body.
        var secret = made
        secret.body = "token-123"
        #expect(MockRule.list([secret]) == ["1\ton\tPOST\t/cart\t500\tFrom the command"])
    }

    @Test func aMockCanBringHeadersAndTakeItsTime() throws {
        let words = ["mock", "add", "/cart", "--header", "Retry-After: 30", "--header", "X-Url: https://a.test:8080/x", "--delay", "1500"]
        let rule = try #require(MockRule.new(pattern: "/cart", options: CLI.Call(words).options, agent: false).rule)
        let file = try #require(JSONSerialization.jsonObject(with: MockRule.file([rule])) as? [[String: Any]])
        #expect(file[0]["headers"] as? [String: String] == ["Retry-After": "30", "X-Url": "https://a.test:8080/x"])
        #expect(file[0]["delay"] as? Int == 1500)
        // Saved and read back: a field left out of `init(from:)` would be lost here.
        let back = try JSONDecoder().decode([MockRule].self, from: JSONEncoder().encode([rule]))
        #expect(back.map(\.headers) == [rule.headers])
        #expect(back.map(\.delay) == [1500])
        for options in [
            ["delay": "-1"], ["delay": "60001"], ["delay": "soon"], ["header": "no colon"], ["header": "Bad name: 1"], ["header": ": 1"],
        ] {
            #expect(MockRule.new(pattern: "/cart", options: options, agent: false).rule == nil, "\(options)")
        }
        // In the editor a line half written is said, and does not reach the app.
        var editing = MockRule()
        editing.pattern = "/cart"
        editing.headers = "A: 1\n\nhalf"
        #expect(editing.headerProblem == "half")
        let sent = try #require(JSONSerialization.jsonObject(with: MockRule.file([editing])) as? [[String: Any]])
        #expect(sent[0]["headers"] as? [String: String] == ["A": "1"])
        #expect(HTTPHeader.parse("X-Empty:")?.value == "")
    }

    /// Too much for the clipboard is asked about, whether its size was known before writing it or only after. What was in
    /// the clipboard stays: neither gets as far as touching it.
    @Test @MainActor func tooMuchToCopyIsOfferedAsAFile() async throws {
        let exporter = Exporter()
        await exporter.copy(Exported("known", size: Exporter.mostCopied + 1) { "" })
        #expect(exporter.tooBig?.name == "known")
        await exporter.copy(Exported("found") { String(repeating: "x", count: Exporter.mostCopied + 1) })
        #expect(exporter.tooBig?.name == "found")
        #expect(exporter.tooBig?.size == Exporter.mostCopied + 1)
        #expect(!exporter.copied)
    }

    /// The list on the left takes room from the tabs: a window where all the names fit in Logs is too narrow in Network.
    @Test func theTabsSayWhatFitsNextToTheSidebar() {
        #expect(TabNames(width: 1280, sidebar: nil) == .all)
        #expect(TabNames(width: 1280, sidebar: 360) == .chosen)
        #expect(TabNames(width: 1400, sidebar: 360) == .all)
        #expect(TabNames(width: 900, sidebar: nil) == .chosen)
        #expect(TabNames(width: 900, sidebar: 360) == .none)
    }
}
