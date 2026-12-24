import Foundation

/// A mocked response: requests matching `method` and `pattern` get `status` and `body` without reaching the server.
struct MockRule: Codable, Identifiable {
    var id = UUID()
    var name = ""  // only to tell rules apart
    var on = true
    var method = ""  // empty = any
    var pattern = ""  // the URL must contain it; `*` stands for anything
    var status = 200
    var body = ""
    var contentType = "application/json"
    var headers = ""  // one "Name: value" per line, besides the content type
    var delay = 0  // ms before it answers

    /// The longest delay, the same the library accepts (Network.m).
    static let delays = 0...60_000

    init() {}

    /// Every field is optional on disk, so rules saved by an earlier version keep loading when one is added.
    init(from decoder: Decoder) throws {
        let saved = try decoder.container(keyedBy: CodingKeys.self)
        id = try saved.decodeIfPresent(UUID.self, forKey: .id) ?? id
        name = try saved.decodeIfPresent(String.self, forKey: .name) ?? name
        on = try saved.decodeIfPresent(Bool.self, forKey: .on) ?? on
        method = try saved.decodeIfPresent(String.self, forKey: .method) ?? method
        pattern = try saved.decodeIfPresent(String.self, forKey: .pattern) ?? pattern
        status = try saved.decodeIfPresent(Int.self, forKey: .status) ?? status
        body = try saved.decodeIfPresent(String.self, forKey: .body) ?? body
        contentType = try saved.decodeIfPresent(String.self, forKey: .contentType) ?? contentType
        headers = try saved.decodeIfPresent(String.self, forKey: .headers) ?? headers
        delay = try saved.decodeIfPresent(Int.self, forKey: .delay) ?? delay
    }

    /// Same matching as the library (`SMCMatches` in Network.m): method, then the pattern's pieces between `*`
    /// found in the URL in order. Keep both in step.
    func matches(method requested: String, url: String) -> Bool {
        guard !pattern.isEmpty, method.isEmpty || method.caseInsensitiveCompare(requested) == .orderedSame else { return false }
        var rest = url[...]
        for piece in pattern.split(separator: "*") {
            guard let found = rest.range(of: piece) else { return false }
            rest = rest[found.upperBound...]
        }
        return true
    }

    /// The first line of `headers` that is not a header, or nil. Such a line is left out of the answer.
    var headerProblem: String? {
        headers.split(whereSeparator: \.isNewline).map(String.init).first {
            !$0.trimmingCharacters(in: .whitespaces).isEmpty && HTTPHeader.parse($0) == nil
        }
    }

    /// Why the body is not valid JSON, or `nil` if it is (or is empty, or the rule does not claim to be JSON).
    var jsonError: String? {
        guard contentType.lowercased().contains("json"), !body.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        do {
            _ = try JSONSerialization.jsonObject(with: Data(body.utf8), options: .fragmentsAllowed)
            return nil
        } catch {
            return (error as NSError).userInfo[NSDebugDescriptionErrorKey] as? String ?? error.localizedDescription
        }
    }

    /// A rule that repeats what a seen request got, ready to be edited.
    init(from entry: NetEntry) {
        method = entry.method
        // Without the query: the same endpoint with other parameters should still match.
        pattern = entry.url.split(separator: "?", maxSplits: 1).first.map(String.init) ?? entry.url
        status = entry.status == 0 ? 200 : entry.status
        body = NetEntry.whole(entry.responseBody) ? NetworkView.pretty(entry.responseBody) : ""
        contentType = entry.responseHeaders.value("Content-Type") ?? "application/json"
    }

    /// What marks a rule an agent added (through the MCP server): the only ones an agent may switch or remove.
    static let agentMark = "agent: "

    /// A rule from the words of `simulacro mock add`, or why not. From an agent its name carries `agentMark`, so the
    /// person sees in Settings which rules they did not write.
    static func new(pattern: String, options: [String: String], agent: Bool) -> (rule: MockRule?, problem: String?) {
        var rule = MockRule()
        rule.pattern = pattern.trimmingCharacters(in: .whitespaces)
        guard !rule.pattern.isEmpty, rule.pattern.count <= 2000 else {
            return (nil, "Give the part of the URL to answer for, e.g. `mock add /cart --status 500`.")
        }
        // Only `*`: every request of the app would get this answer.
        guard rule.pattern.contains(where: { $0 != "*" }) else { return (nil, "That pattern matches every request. Name part of the URL.") }
        if let status = options["status"] {
            guard let code = Int(status), (100...599).contains(code) else { return (nil, "--status takes an HTTP status, 100 to 599.") }
            rule.status = code
        }
        if let method = options["method"] {
            guard !method.isEmpty, method.allSatisfy({ $0.isLetter && $0.isASCII }) else {
                return (nil, "--method takes a method name, like GET.")
            }
            rule.method = method.uppercased()
        }
        rule.body = options["body"] ?? ""
        // ponytail: 1 MB inline; a bigger body is pasted in Settings ▸ Network.
        guard rule.body.utf8.count <= 1024 * 1024 else { return (nil, "That body is over 1 MB.") }
        if let type = options["type"] {
            guard !type.isEmpty, !type.contains(where: \.isNewline) else { return (nil, "--type takes a content type, like text/plain.") }
            rule.contentType = type
        }
        rule.headers = options["header"] ?? ""
        if let line = rule.headerProblem { return (nil, "Not a header: \(line). It goes as --header \"Name: value\".") }
        if let delay = options["delay"] {
            guard let ms = Int(delay), delays.contains(ms) else { return (nil, "--delay takes milliseconds, 0 to \(delays.upperBound).") }
            rule.delay = ms
        }
        let name = (options["name"] ?? "").split(whereSeparator: \.isNewline).joined(separator: " ")
        rule.name = agent ? agentMark + (name.isEmpty ? rule.pattern : name) : (name.isEmpty ? "From the command" : name)
        return (rule, nil)
    }

    /// One line per rule for `simulacro mock`: number, state, method, pattern, status, name. Never the body.
    static func list(_ rules: [MockRule]) -> [String] {
        rules.enumerated().map { index, rule in
            "\(index + 1)\t\(rule.on ? "on" : "off")\t\(rule.method.isEmpty ? "any" : rule.method)\t\(rule.pattern)\t\(rule.status)\t\(rule.name)"
        }
    }

    /// What the library reads: the rules that are on and have a pattern, in order (the first match wins).
    static func file(_ rules: [MockRule]) -> Data {
        let active = rules.filter { $0.on && !$0.pattern.isEmpty }.map { rule -> [String: Any] in
            let fields = rule.headers.split(whereSeparator: \.isNewline).compactMap { HTTPHeader.parse($0) }
            return [
                "method": rule.method, "pattern": rule.pattern, "status": rule.status, "body": rule.body,
                "contentType": rule.contentType, "headers": Dictionary(fields.map { ($0.name, $0.value) }) { $1 }, "delay": rule.delay,
            ]
        }
        return (try? JSONSerialization.data(withJSONObject: active)) ?? Data("[]".utf8)
    }
}

/// A header as it is written in an editor or after `--header`.
enum HTTPHeader {
    /// "Name: value" in two, or nil. A name with a space would let one header smuggle in another.
    static func parse(_ line: some StringProtocol) -> (name: String, value: String)? {
        let pair = line.split(separator: ":", maxSplits: 1, omittingEmptySubsequences: false).map {
            $0.trimmingCharacters(in: .whitespaces)
        }
        guard pair.count == 2, !pair[0].isEmpty, !pair[0].contains(where: \.isWhitespace), !line.contains(where: \.isNewline) else {
            return nil
        }
        return (pair[0], pair[1])
    }
}
