import XCTest

@testable import Simulacro

/// Requests: how they are shown, copied, exported, sent again, mocked and slowed down.
final class NetworkTests: XCTestCase {
    func testURLParts() throws {
        let entry = try entry()
        XCTAssertEqual(entry.host, "api.example.com")
        XCTAssertEqual(entry.path, "/v1/payments")
        XCTAssertEqual(entry.query.map(\.key), ["currency", "empty"])
        XCTAssertEqual(entry.query.map(\.value), ["MXN", ""])
    }

    func testFailedMeansNoStatusOrHTTPError() throws {
        XCTAssertFalse(try entry(status: 204).failed)
        XCTAssertTrue(try entry(status: 0).failed)
        XCTAssertTrue(try entry(status: 404).failed)
    }

    func testCurlQuotesAndDropsWhatCurlComputes() throws {
        let curl = try entry(body: "{\"note\":\"it's\"}", headers: #"{"Accept-Encoding":"br","Content-Length":"15","X-Id":"7"}"#).curl
        XCTAssertTrue(curl.hasPrefix("curl -X POST 'https://api.example.com/v1/payments?currency=MXN&empty'"))
        XCTAssertTrue(curl.contains("-H 'X-Id: 7'"))
        XCTAssertFalse(curl.contains("Accept-Encoding"))
        XCTAssertFalse(curl.contains("Content-Length"))
        XCTAssertTrue(curl.contains(#"--data '{"note":"it'\''s"}'"#), curl)
    }

    func testCurlOmitsBodiesThatCannotBeReplayed() throws {
        XCTAssertFalse(try entry(body: "<2048 binary bytes>").curl.contains("--data"))
        // Sessions recorded before the English conversion marked a binary body in Spanish.
        XCTAssertFalse(try entry(body: "<2048 bytes binarios>").curl.contains("--data"))
        XCTAssertFalse(try entry(body: "abc\n… (300000 bytes)").curl.contains("--data"))
    }

    func testPrettyUsesTheUsualColonSpacing() {
        let pretty = NetworkView.pretty(#"{"b":"x : y","a":{"n":-1500,"ok":true},"url":"https://a.b/c"}"#)
        XCTAssertTrue(pretty.contains(#""b": "x : y""#), pretty)  // the " : " inside a string is left alone
        XCTAssertTrue(pretty.contains(#""n": -1500"#), pretty)
        XCTAssertTrue(pretty.contains(#""url": "https://a.b/c""#), pretty)  // no escaped slashes
        XCTAssertLessThan(pretty.range(of: "\"a\"")!.lowerBound, pretty.range(of: "\"b\"")!.lowerBound)  // sorted keys
    }

    func testPrettyLeavesNonJSONAlone() {
        XCTAssertEqual(NetworkView.pretty("<html>hello</html>"), "<html>hello</html>")
        XCTAssertEqual(NetworkView.pretty("42"), "42")
        XCTAssertEqual(NetworkView.pretty(""), "")
    }

    func testHighlightKeepsTheTextIntact() {
        // More than one run means the token pattern compiled and matched: an invalid pattern would leave it uncolored.
        XCTAssertGreaterThan(AttributedString(NetworkView.highlighted(#"{"a": 1, "b": true}"#)).runs.count, 1)
        let text = NetworkView.pretty(#"{"a":[1,true,null,"x"]}"#)
        XCTAssertEqual(NetworkView.highlighted(text).string, text)
    }

    func testLongBodiesAreColoredToTheEnd() {
        // One string of 300,000 characters, plain (Base64) and with escapes, and something after it.
        for long in [String(repeating: "abcdef/+", count: 40_000), String(repeating: #"abc\"/+"#, count: 40_000)] {
            let text = "{\n  \"a\": \"" + long + "\",\n  \"b\": true\n}"
            let painted = NetworkView.highlighted(text)
            XCTAssertEqual(painted.string, text)
            let color = { (at: Int) in painted.attribute(.foregroundColor, at: at, effectiveRange: nil) as? NSColor }
            XCTAssertEqual(color(200_000), .systemGreen)
            XCTAssertEqual(color((text as NSString).range(of: "true", options: .backwards).location), .systemPurple)
            XCTAssertEqual(NetworkView.pretty(#"{"a":""# + long + #"","b":true}"#), text)
        }
    }

    func testScrollLeavesALongBodyOnlyAtItsEdges() {
        let leaves = { (delta: CGFloat, offset: CGFloat) in EdgeScroll.leaves(delta: delta, offset: offset, visible: 500, content: 2_000) }
        XCTAssertTrue(leaves(3, 0))
        XCTAssertFalse(leaves(-3, 0))
        XCTAssertTrue(leaves(-3, 1_500))
        XCTAssertFalse(leaves(3, 1_500))
        XCTAssertFalse(leaves(-3, 700))
    }

    func testCustomConditionsAreDeduplicated() {
        let profiles = [
            NetProfile(name: "Mine", latency: 200, kbps: 0, failures: 0),
            NetProfile(name: "Repeated", latency: 200, kbps: 0, failures: 0),
            NetProfile(name: "Like the built-in one", latency: 0, kbps: 0, failures: 100),
            NetProfile(name: "", latency: 5, kbps: 6, failures: 7),
        ]
        let conditions = PanelModel.conditions(adding: profiles)
        let ids = conditions.map(\.id)
        XCTAssertEqual(Set(ids).count, ids.count)  // unique ids: they are the picker tags
        XCTAssertEqual(ids.count, PanelModel.builtInConditions.count + 2)
        XCTAssertEqual(conditions.last?.name, "5 6 7")  // with no name, its values are shown
    }

    func testBuiltInConditionsMatchWhatTheLibraryParses() {
        // The injected library expects "<latency ms> <KB/s> <% failures>", or empty for the normal network.
        for condition in PanelModel.builtInConditions where !condition.id.isEmpty {
            XCTAssertEqual(condition.id.split(separator: " ").compactMap { Int($0) }.count, 3, condition.name)
        }
    }

    func testFullRequestReport() throws {
        let json =
            #"{"app":"a","method":"POST","url":"https://x.dev/api?b=1","time":0,"status":201,"ms":42,"requestHeaders":{"B":"2","A":"1"},"requestBody":"{}","responseHeaders":{},"responseBody":"ok","error":""}"#
        let report = try JSONDecoder().decode(NetEntry.self, from: Data(json.utf8)).report()
        XCTAssertTrue(report.hasPrefix("POST https://x.dev/api?b=1\n"))
        // Plain English whatever the Mac's language: never a localization key.
        XCTAssertTrue(report.contains("\nStatus: 201 · 42 ms · "), report)
        XCTAssertTrue(report.contains("## Request Headers\nA: 1\nB: 2"))  // sorted
        XCTAssertTrue(report.contains("## Request Body\n{}"))
        XCTAssertFalse(report.contains("## Response Headers"))  // empty sections are left out
        XCTAssertTrue(report.hasSuffix("## Response\nok"))
    }

    func testReportOfAFailedRequestSaysSo() throws {
        let json =
            #"{"app":"a","method":"GET","url":"https://x.dev/","time":0,"status":0,"ms":3,"requestHeaders":{},"requestBody":"","responseHeaders":{},"responseBody":"","error":"offline"}"#
        let report = try JSONDecoder().decode(NetEntry.self, from: Data(json.utf8)).report()
        XCTAssertTrue(report.contains("\nStatus: no response · 3 ms · "), report)
        XCTAssertTrue(report.hasSuffix("\nError: offline"), report)
    }

    /// Only rules that are on and have a pattern reach the library, in order, with the fields it reads.
    func testMockRulesFileHoldsOnlyActiveRules() throws {
        var first = MockRule()
        first.pattern = "/users/get-id/*"
        first.status = 404
        first.body = #"{"error":"none"}"#
        var off = first
        off.on = false
        let rules = try XCTUnwrap(JSONSerialization.jsonObject(with: MockRule.file([first, off, MockRule()])) as? [[String: Any]])
        XCTAssertEqual(rules.count, 1)
        XCTAssertEqual(rules[0]["pattern"] as? String, "/users/get-id/*")
        XCTAssertEqual(rules[0]["status"] as? Int, 404)
        XCTAssertEqual(rules[0]["body"] as? String, #"{"error":"none"}"#)
    }

    /// A rule made from a seen request drops the query and never copies a body the log only holds in part.
    func testMockRuleFromRequest() throws {
        let line =
            #"{"app":"a","method":"GET","url":"https://api.test/users/get-id/1?page=2","time":0,"status":200,"ms":1,"#
            + #""requestHeaders":{},"requestBody":"","responseHeaders":{"content-type":"text/plain"},"#
            + #""responseBody":"<900000 binary bytes>","error":"","mocked":true}"#
        let entry = try JSONDecoder().decode(NetEntry.self, from: Data(line.utf8))
        let rule = MockRule(from: entry)
        XCTAssertEqual(entry.mocked, true)
        XCTAssertEqual(rule.pattern, "https://api.test/users/get-id/1")
        XCTAssertEqual(rule.method, "GET")
        XCTAssertEqual(rule.body, "")
        XCTAssertEqual(rule.contentType, "text/plain")
    }

    /// Mirrors `SMCMatches` in Network.m: "URL contains", `*` for anything, pieces in order, method when given.
    func testMockRuleMatching() {
        var rule = MockRule()
        rule.pattern = "/users/get-id/*/detail"
        XCTAssertTrue(rule.matches(method: "GET", url: "https://api.test/users/get-id/1/detail?x=1"))
        XCTAssertFalse(rule.matches(method: "GET", url: "https://api.test/detail/users/get-id/1"))
        rule.pattern = "/api/user/info"
        rule.method = "post"
        XCTAssertTrue(rule.matches(method: "POST", url: "https://api.test/api/user/info"))
        XCTAssertFalse(rule.matches(method: "GET", url: "https://api.test/api/user/info"))
        rule.pattern = ""
        XCTAssertFalse(rule.matches(method: "POST", url: "https://api.test/"))
    }

    /// Rules saved before a field existed must keep loading, and a broken JSON body must be reported, not sent silently.
    func testMockRuleLoadsOlderRulesAndValidatesJSON() throws {
        let saved = #"[{"id":"7B0F0A5C-1C0B-4C59-9F0B-0B8E0B1F2A11","on":true,"method":"GET","pattern":"/a","status":201,"body":"{}"}]"#
        var rule = try XCTUnwrap(JSONDecoder().decode([MockRule].self, from: Data(saved.utf8)).first)
        XCTAssertEqual(rule.status, 201)
        XCTAssertEqual(rule.name, "")
        XCTAssertEqual(rule.contentType, "application/json")
        XCTAssertNil(rule.jsonError)
        rule.body = #"{"a": 1, "b" }"#
        XCTAssertNotNil(rule.jsonError)
        rule.contentType = "text/plain"
        XCTAssertNil(rule.jsonError)
    }

    func testHARCarriesRequestResponseAndWhatTheFormatLacks() throws {
        let line = #"""
            {"app":"a","method":"POST","url":"https://x.test/v1/users?id=7","time":1700000000.5,"status":201,"ms":42,
            "requestHeaders":{"Content-Type":"application/json"},"requestBody":"{\"a\":1}",
            "responseHeaders":{"content-type":"text/plain"},"responseBody":"ok","error":"","mocked":true}
            """#
        let entry = try JSONDecoder().decode(NetEntry.self, from: Data(line.utf8))
        let har = try XCTUnwrap(JSONSerialization.jsonObject(with: HAR.export([entry])) as? [String: Any])
        let log = try XCTUnwrap(har["log"] as? [String: Any])
        XCTAssertEqual(log["version"] as? String, "1.2")
        let item = try XCTUnwrap((log["entries"] as? [[String: Any]])?.first)
        XCTAssertEqual(item["startedDateTime"] as? String, "2023-11-14T22:13:20.458Z")  // logged when it ended, 42 ms later
        XCTAssertEqual(item["time"] as? Int, 42)
        XCTAssertEqual(item["_mocked"] as? Bool, true)
        let request = try XCTUnwrap(item["request"] as? [String: Any])
        XCTAssertEqual((request["queryString"] as? [[String: String]])?.first, ["name": "id", "value": "7"])
        XCTAssertEqual((request["postData"] as? [String: String])?["mimeType"], "application/json")
        let content = try XCTUnwrap((item["response"] as? [String: Any])?["content"] as? [String: Any])
        XCTAssertEqual(content["text"] as? String, "ok")
        XCTAssertEqual(content["mimeType"] as? String, "text/plain")
    }

    /// The log keeps a binary body as a size note: exporting the note as if it were the body would be a lie.
    func testHARDoesNotPassOffASizeNoteAsTheBody() throws {
        let line = #"""
            {"app":"a","method":"GET","url":"https://x.test/i.png","time":1,"status":200,"ms":1,"requestHeaders":{},"requestBody":"",
            "responseHeaders":{},"responseBody":"<40000 binary bytes>","error":""}
            """#
        let entry = try JSONDecoder().decode(NetEntry.self, from: Data(line.utf8))
        let har = try XCTUnwrap(JSONSerialization.jsonObject(with: HAR.export([entry])) as? [String: Any])
        let item = try XCTUnwrap(((har["log"] as? [String: Any])?["entries"] as? [[String: Any]])?.first)
        let content = try XCTUnwrap((item["response"] as? [String: Any])?["content"] as? [String: Any])
        XCTAssertEqual(content["text"] as? String, "")
        XCTAssertEqual(content["comment"] as? String, "<40000 binary bytes>")
    }

    func testErrorCodesAreParsedWithOrWithoutADomain() {
        XCTAssertEqual(ErrorCodes.parse("NSURLErrorDomain -1009")?.domain, NSURLErrorDomain)
        XCTAssertEqual(ErrorCodes.parse("Error Domain=NSURLErrorDomain Code=-1009")?.code, -1009)
        XCTAssertEqual(ErrorCodes.parse("errno 13")?.domain, NSPOSIXErrorDomain)
        XCTAssertNil(ErrorCodes.parse("-1009")?.domain)
        XCTAssertNil(ErrorCodes.parse("no number here"))
    }

    func testErrorCodesAreExplainedOnlyWhereTheyMeanSomething() {
        XCTAssertEqual(ErrorCodes.explain("NSURLErrorDomain -1009").map(\.domain), [NSURLErrorDomain])
        XCTAssertEqual(ErrorCodes.explain("errno 13").first?.text, "Permission denied")
        XCTAssertEqual(ErrorCodes.explain("http 404").map(\.domain), ["HTTP"])
        XCTAssertTrue(ErrorCodes.explain("-1009").contains { $0.domain == NSURLErrorDomain })
        XCTAssertEqual(ErrorCodes.explain("Made.Up.Domain 7"), [])
        XCTAssertEqual(ErrorCodes.explain("NSCocoaErrorDomain 4").count, 1)
        XCTAssertEqual(ErrorCodes.explain("NSURLErrorDomain 123456"), [])
    }

    func testResendPayload() throws {
        let draft = Resend(method: " post ", url: " https://api.test/items?page=2 ", headers: "Accept: */*\nX-Token:  a:b ", body: "{}")
        let payload = try draft.payload.get()
        XCTAssertEqual(payload["method"] as? String, "POST")
        XCTAssertEqual(payload["url"] as? String, "https://api.test/items?page=2")
        XCTAssertEqual(payload["headers"] as? [String: String], ["Accept": "*/*", "X-Token": "a:b"])  // only the first colon splits
        XCTAssertEqual(payload["body"] as? String, "{}")
    }

    func testResendRejectsWhatCannotBeSent() {
        func problem(_ draft: Resend) -> Resend.Problem? {
            if case .failure(let problem) = draft.payload { return problem } else { return nil }
        }
        XCTAssertEqual(problem(Resend(method: "GET", url: "ftp://files.test/a", headers: "", body: "")), .url)
        XCTAssertEqual(problem(Resend(method: "GET", url: "https://", headers: "", body: "")), .url)
        XCTAssertEqual(problem(Resend(method: "GET", url: "file:///etc/passwd", headers: "", body: "")), .url)
        XCTAssertEqual(problem(Resend(method: "GET 1", url: "https://a.test", headers: "", body: "")), .method)
        XCTAssertEqual(problem(Resend(method: "", url: "https://a.test", headers: "", body: "")), .method)
        XCTAssertEqual(problem(Resend(method: "GET", url: "https://a.test", headers: "no colon here", body: "")), .header)
        XCTAssertEqual(problem(Resend(method: "GET", url: "https://a.test", headers: "Bad Name: 1", body: "")), .header)
        let big = String(repeating: "x", count: Resend.limit)
        XCTAssertEqual(problem(Resend(method: "POST", url: "https://a.test", headers: "", body: big)), .size)
    }

    func testResendStartsFromTheLoggedRequest() throws {
        let json =
            #"{"app":"a","method":"POST","url":"https://a.test/x","time":1,"status":200,"ms":5,"requestHeaders":{"Content-Length":"2","Accept":"*/*"},"requestBody":"{}","responseHeaders":{},"responseBody":"","error":""}"#
        let entry = try JSONDecoder().decode(NetEntry.self, from: Data(json.utf8))
        let draft = Resend(entry)
        XCTAssertEqual(draft.headers, "Accept: */*")  // Content-Length is left for the session to compute
        XCTAssertEqual(draft.body, "{}")
        XCTAssertEqual(draft.method, "POST")
        XCTAssertFalse(draft.bodyLost)

        // A body the log cut short cannot be sent again as it was: empty, and flagged so nobody sends it unaware.
        let cut = json.replacingOccurrences(of: #""requestBody":"{}""#, with: #""requestBody":"abc\n… (900000 bytes in total)""#)
        let lost = Resend(try JSONDecoder().decode(NetEntry.self, from: Data(cut.utf8)))
        XCTAssertTrue(lost.bodyLost)
        XCTAssertEqual(lost.body, "")
    }

    func testNetworkFindingsCountPerEndpointAndLeaveTheQueryOut() throws {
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
        XCTAssertEqual(found.filter { $0.kind == "failures" }.map(\.endpoint).sorted(), ["GET x.test/gone", "POST x.test/save"])
        XCTAssertEqual(found.filter { $0.kind == "repeated" }.map(\.amount), ["3 in 5 s"])  // the fourth came a minute later
        XCTAssertEqual(found.filter { $0.kind == "slow" }.map(\.amount), ["2400 ms"])
        XCTAssertEqual(found.filter { $0.kind == "frequent" }.map(\.count), [4])
        XCTAssertFalse(NetFindings.text(entries).contains("secret"))
        XCTAssertEqual(entries[5].failure, "NSURLErrorDomain -1001")
        XCTAssertNil(entries[0].failure)
        XCTAssertEqual(NetFindings.text([]), "Network findings: 0 requests, 0 failed\nNothing stands out.")
        // The endpoints as JSON: the names of the query parameters, never their values.
        let listed = String(decoding: NetFindings.endpoints(entries), as: UTF8.self)
        XCTAssertFalse(listed.contains("secret"))
        let parsed = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(listed.utf8)) as? [String: Any])
        let all = try XCTUnwrap(parsed["endpoints"] as? [[String: Any]])
        XCTAssertEqual(all.map { $0["path"] as? String }, ["/gone", "/list", "/save"])
        XCTAssertEqual(all[1]["query"] as? [String], ["token"])
        XCTAssertEqual(all[1]["calls"] as? Int, 4)
        XCTAssertEqual(all[2]["statuses"] as? [Int], [500])
    }

    func testAnAgentCanOnlyResendToTheHostTheRequestWentTo() {
        XCTAssertTrue(CLI.sameHost("https://API.example.com/v2/users?x=1", "https://api.example.com/v1/users"))
        XCTAssertFalse(CLI.sameHost("https://evil.example/v1/users", "https://api.example.com/v1/users"))
        XCTAssertFalse(CLI.sameHost("http://api.example.com/v1", "https://api.example.com/v1"))
        XCTAssertFalse(CLI.sameHost("https://api.example.com:8443/v1", "https://api.example.com/v1"))
        XCTAssertFalse(CLI.sameHost("https://api.example.com@evil.example/v1", "https://api.example.com/v1"))
        XCTAssertFalse(CLI.sameHost("not a url", "https://api.example.com/v1"))
    }

    func testAMockRuleFromTheCommand() throws {
        let made = try XCTUnwrap(
            MockRule.new(pattern: " /cart ", options: ["status": "500", "method": "post", "body": "{}"], agent: false).rule)
        XCTAssertEqual(
            [made.pattern, made.method, made.body, made.contentType, made.name],
            ["/cart", "POST", "{}", "application/json", "From the command"])
        XCTAssertEqual([made.status, made.on ? 1 : 0], [500, 1])
        XCTAssertTrue(made.matches(method: "POST", url: "https://x.example/cart?id=1"))
        // From an agent, the name says so: those are the only rules an agent may switch or remove.
        XCTAssertEqual(MockRule.new(pattern: "/cart", options: ["name": "Empty\ncart"], agent: true).rule?.name, "agent: Empty cart")
        XCTAssertEqual(MockRule.new(pattern: "/cart", options: [:], agent: true).rule?.name, "agent: /cart")
        for (pattern, options) in [
            ("", [:]), ("**", [:]), ("/a", ["status": "99"]), ("/a", ["status": "ok"]), ("/a", ["method": "GE T"]), ("/a", ["type": ""]),
        ] {
            XCTAssertNil(MockRule.new(pattern: pattern, options: options, agent: false).rule, "\(pattern) \(options)")
            XCTAssertNotNil(MockRule.new(pattern: pattern, options: options, agent: false).problem)
        }
        XCTAssertNil(MockRule.new(pattern: "/a", options: ["body": String(repeating: "x", count: 1024 * 1024 + 1)], agent: false).rule)
        // The list never carries a body.
        var secret = made
        secret.body = "token-123"
        XCTAssertEqual(MockRule.list([secret]), ["1\ton\tPOST\t/cart\t500\tFrom the command"])
    }

    func testAMockCanBringHeadersAndTakeItsTime() throws {
        let words = ["mock", "add", "/cart", "--header", "Retry-After: 30", "--header", "X-Url: https://a.test:8080/x", "--delay", "1500"]
        let rule = try XCTUnwrap(MockRule.new(pattern: "/cart", options: CLI.Call(words).options, agent: false).rule)
        let file = try XCTUnwrap(JSONSerialization.jsonObject(with: MockRule.file([rule])) as? [[String: Any]])
        XCTAssertEqual(file[0]["headers"] as? [String: String], ["Retry-After": "30", "X-Url": "https://a.test:8080/x"])
        XCTAssertEqual(file[0]["delay"] as? Int, 1500)
        // Saved and read back: a field left out of `init(from:)` would be lost here.
        let back = try JSONDecoder().decode([MockRule].self, from: JSONEncoder().encode([rule]))
        XCTAssertEqual(back.map(\.headers), [rule.headers])
        XCTAssertEqual(back.map(\.delay), [1500])
        for options in [
            ["delay": "-1"], ["delay": "60001"], ["delay": "soon"], ["header": "no colon"], ["header": "Bad name: 1"], ["header": ": 1"],
        ] {
            XCTAssertNil(MockRule.new(pattern: "/cart", options: options, agent: false).rule, "\(options)")
        }
        // In the editor a line half written is said, and does not reach the app.
        var editing = MockRule()
        editing.pattern = "/cart"
        editing.headers = "A: 1\n\nhalf"
        XCTAssertEqual(editing.headerProblem, "half")
        let sent = try XCTUnwrap(JSONSerialization.jsonObject(with: MockRule.file([editing])) as? [[String: Any]])
        XCTAssertEqual(sent[0]["headers"] as? [String: String], ["A": "1"])
        XCTAssertEqual(HTTPHeader.parse("X-Empty:")?.value, "")
    }
}
