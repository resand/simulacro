import Foundation
import Testing

@testable import Simulacro

// The tests cover logic that needs neither a simulator nor a screen. Each one holds something that already failed or
// that would break silently. Run with `swift test`. There is no bundle here, so `L("key")` returns the key itself.

func entry(body: String = "", headers: String = "{}", status: Int = 200) throws -> NetEntry {
    let json = """
        {"app":"a","time":1,"method":"POST","url":"https://api.example.com/v1/payments?currency=MXN&empty","status":\(status),"ms":5,
         "requestHeaders":\(headers),"requestBody":\(String(decoding: try JSONEncoder().encode(body), as: UTF8.self)),
         "responseHeaders":{},"responseBody":"","error":""}
        """
    return try JSONDecoder().decode(NetEntry.self, from: Data(json.utf8))
}

func element(_ identifier: String, _ label: String, _ frame: String, _ traits: String?) throws -> ScreenInfo.Element {
    var fields = ["type": "T", "identifier": identifier, "label": label, "value": "", "frame": frame] as [String: Any]
    if let traits {
        fields["traits"] = traits
        fields["accessible"] = true
    }
    return try JSONDecoder().decode(ScreenInfo.Element.self, from: JSONSerialization.data(withJSONObject: fields))
}

/// For the tests that need something this Mac may not have: skipped, and said so, unless every variable is there.
func needs(_ variables: String..., why: Comment) -> ConditionTrait {
    .enabled(if: variables.allSatisfy { ProcessInfo.processInfo.environment[$0] != nil }, why)
}

func mcp(_ message: [String: Any], run: ([String]) -> (Int32, String) = { _ in (0, "") }) -> [String: Any]? {
    MCP.answer(message, run: run, shot: { Data([1, 2, 3]) })
}
