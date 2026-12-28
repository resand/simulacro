import Foundation
import Testing

@testable import Simulacro

struct MemoryTests {
    private func reading(_ objects: [String: Int], screens: [[String: Any]] = []) throws -> MemoryReading {
        try #require(
            MemoryReading([
                "app": "a", "pid": 42, "memory": 25_000_000, "screens": screens,
                "objects": objects.map { ["name": $0.key, "count": $0.value, "bytes": $0.value * 32] as [String: Any] },
            ]))
    }

    @Test func whatGrewComesFirst() throws {
        let before = try reading(["Shop.Row": 90, "Shop.Cart": 1, "Shop.Old": 5])
        let now = try reading(["Shop.Row": 90, "Shop.Cart": 4, "Shop.Old": 2])
        #expect(Memory.rows(now, since: before).map(\.name) == ["Shop.Cart", "Shop.Row", "Shop.Old"])
        #expect(Memory.rows(now, since: before).map(\.change) == [3, 0, -3])
        #expect(Memory.rows(now, since: nil).map(\.change) == [0, 0, 0])
        #expect(MemoryReading(["app": "a", "pid": 0]) == nil, "a process to look into is never 0 or 1")
    }

    @Test func closedScreensAreCountedByType() throws {
        let now = try reading(
            [:],
            screens: [
                ["name": "Shop.Home", "ago": 3.0], ["name": "Shop.Pay", "ago": 4.0], ["name": "Shop.Pay", "ago": 9.0, "title": "Pay"],
            ])
        #expect(Memory.closed(now).map(\.name) == ["Shop.Pay", "Shop.Home"])
        #expect(Memory.closed(now).map(\.count) == [2, 1])
        #expect(Memory.closed(now).first?.title == "Pay" && Memory.closed(now).first?.ago == 9)
    }

    /// As `leaks --quiet --nostacks --noContent --groupByType` wrote it for an app with a cycle on purpose.
    @Test func readsTheLeaksOfApplesTool() throws {
        let output = """
            Process 86455: 79797 nodes malloced for 9310 KB
            Process 86455: 40 leaks for 1312 total leaked bytes.

                40 (1.28K) << TOTAL >>

                  38 (1.19K) ROOT LEAK: malloc<32>
                     20 (640 bytes) malloc<32>
                        1 (32 bytes) malloc<32>

                  5 (320 bytes) ROOT LEAK: NSMutableDictionary

                  2 (96 bytes) ROOT CYCLE: OrderNode
                     1 (48 bytes) __strong other --> ROOT CYCLE: OrderNode
                        __strong other --> CYCLE BACK TO OrderNode

            """
        let leaks = Memory.leaks(in: output, own: ["Shop.OrderNode", "Shop.Cart"])
        #expect(leaks.unnamed == 38)
        #expect(leaks.found.map(\.name) == ["OrderNode", "NSMutableDictionary"], "the app's own first")
        let cycle = try #require(leaks.found.first)
        #expect(cycle.cycle && cycle.own && cycle.count == 2 && cycle.size == "96 bytes")
        #expect(cycle.tree.hasPrefix("2 (96 bytes) ROOT CYCLE: OrderNode\n   1 (48 bytes) __strong other"), "\(cycle.tree)")
        // With a single root the tool writes no total before it.
        #expect(Memory.leaks(in: "x\n\n    38 (1.19K) ROOT LEAK: malloc<32>\n       1 (32 bytes) malloc<32>\n").unnamed == 38)
        let text = Memory.text(try reading(["Shop.OrderNode": 2]), leaks: leaks, objects: true)
        #expect(text.contains("OrderNode ×2 (96 bytes), they keep each other alive"), "\(text)")
        #expect(text.contains("Also 1 system types and 38 blocks without a type."), "\(text)")
    }

    @Test func namesAFunctionAsItsAuthorDoes() {
        #expect(Activity.function("Shop.Cart.load(id: Swift.Int) async throws -> ()") == "Cart.load")
        #expect(
            Activity.function(
                "closure #1 @Sendable (__C.NSTimer) -> () in Shop.Home.scene(_: __C.UIScene, willConnectTo: __C.UISceneSession) -> ()")
                == "Home.scene")
        #expect(Activity.function("Shop.HomeView.body.getter : some") == "HomeView.body")
        #expect(Activity.function("static Shop.Api.decode<A>(A) -> ()") == "Api.decode")
        #expect(Activity.function("(extension in Shop):__C.UIView.shake() -> ()") == "UIView.shake")
        #expect(Activity.function("-[SHPCart loadWithId:]") == "-[SHPCart loadWithId:]")
        #expect(Activity.function("Shop.warmUp() -> ()") == "Shop.warmUp")
    }

    @Test func aFreezeSaysHowLongAndWhere() throws {
        func line(_ refs: String) throws -> Activity.Item {
            let text =
                #"{"app":"a","time":100,"event":{"kind":"hang","title":"","detail":"__semwait_signal","ms":1364,"refs":["# + refs + "]}}"
            let entry = try JSONDecoder().decode(EventEntry.self, from: Data(text.utf8))
            return try #require(Activity.items(requests: [], console: [], events: [entry], crash: nil).first)
        }
        let item = try line(
            #"{"name":"reabstraction thunk helper from X","own":true},{"name":"Shop.Cart.parse() -> ()","own":true},{"name":"main","own":true}"#
        )
        #expect(item.kind == "hang")
        #expect(item.refs.map(\.name) == ["Shop.Cart.parse() -> ()"])
        #expect(Activity.plain(item) == "The app froze for 1.4 s in Cart.parse")
        #expect(Activity.plain(try line("")) == "The app froze for 1.4 s")
        #expect(Activity.kinds.contains { $0.id == item.kind })
    }

    /// Thread Sanitizer has its own malloc: nothing could be counted, and the tab said that nothing was leaked.
    @Test func aSanitizerIsNotACleanBillOfHealth() throws {
        let reading = try #require(MemoryReading(["app": "a", "pid": 42, "memory": 1, "sanitizer": "Thread Sanitizer"]))
        let text = Memory.text(reading, leaks: nil, objects: true)
        #expect(text.contains("cannot be looked at: the app was built with Thread Sanitizer"))
        #expect(!text.contains("Leaked types") && !text.contains("Objects of the app"))
    }

    @Test func aFlutterScreenSaysWhatHoldsIt() throws {
        let now = try reading(
            ["Order": 100],
            screens: [
                [
                    "name": "_CartState", "ago": -1.0, "kept": ["closure", "Cart.listeners", "Cart.shared"], "file": "/a/cart.dart",
                    "line": 26,
                ]
            ])
        #expect(Memory.closed(now).first?.ref.file == "/a/cart.dart" && Memory.closed(now).first?.ref.line == 26)
        let text = Memory.text(now, leaks: nil, objects: false)
        #expect(text.contains("  _CartState ×1, held by closure ← Cart.listeners ← Cart.shared"), Comment(rawValue: text))
    }

    @Test func whatPilesUpSaysWhoHasIt() throws {
        let before = try reading(["Entry": 100, "Cart": 1])
        var now = try reading(["Entry": 300, "Cart": 1])
        now.holders = ["Entry": .init(kept: ["history"], file: nil, line: nil)]
        #expect(Memory.grown(now, since: before).map(\.name) == ["Entry"])
        let row = try #require(Memory.grown(now, since: before).first)
        #expect(row.id != row.grownID, "it is in two lists, and with one id the second drew the row of the first")
        let shut = try reading(["Entry": 300, "PayState": 2], screens: [["name": "PayState", "ago": 3.0]])
        #expect(Memory.grown(shut, since: before).map(\.name) == ["Entry"], "a closed screen has a list of its own")
        #expect(Memory.grown(now, since: nil).isEmpty && Memory.grown(before, since: now).isEmpty)
        #expect(Memory.text(now, since: before, leaks: nil, objects: false).contains("  Entry +200, now 300, held by history"))
    }

    /// The tool may start a cycle by the closure, whose block has no name of the app.
    @Test func aClosureThatKeepsItsObjectIsOfTheApp() {
        let output =
            "x\n\n    2 (96 bytes) ROOT CYCLE: Closure context\n       1 (48 bytes) __strong self --> LeakyLoader\n          onDone --> CYCLE\n"
        #expect(Memory.leaks(in: output, own: ["Shop.LeakyLoader"]).found.first?.own == true)
        #expect(Memory.leaks(in: output, own: ["Shop.Loader"]).found.first?.own == false)
    }

    /// Swift names a private class with its file: `Shop.(Hidden in _86121A…)`. Apple's tool says `Hidden`.
    @Test func aPrivateClassIsOfTheApp() throws {
        let hash = "_86121A3F0C2B4D5E6F708192A3B4C5D6"
        let now = try reading(["Shop.(Hidden in \(hash))": 2], screens: [["name": "Shop.(Pay in \(hash))", "ago": 3.0]])
        #expect(now.objects.keys.first == "Shop.Hidden" && now.screens.first?.name == "Shop.Pay")
        let output = "x\n\n    2 (96 bytes) ROOT CYCLE: Hidden\n       1 (48 bytes) __strong o --> CYCLE BACK TO Hidden\n"
        #expect(Memory.leaks(in: output, own: Set(now.objects.keys)).found.first?.own == true)
        #expect(Activity.function("Shop.Cart.(load in \(hash))() -> ()") == "Cart.load")
        #expect(Activity.function("closure #1 () -> () in Shop.Cart.(load in \(hash))() -> ()") == "Cart.load")
        #expect(Activity.function("Shop.(CartView in \(hash)).body.getter : some") == "CartView.body")
        let table = "0000000100001000 t _$s4Shop6Hidden33\(hash)LLC4loadyyF"
        #expect(Source.symbolAddresses(for: "Shop.(Hidden in \(hash))", in: table) == ["0x0000000100001000"])
    }

    @Test func twoClassesWithOneNameAreAddedUp() throws {
        let now = try #require(
            MemoryReading([
                "app": "a", "pid": 42, "partial": true,
                "objects": [["name": "Item", "count": 500, "bytes": 5000], ["name": "Item", "count": 3, "bytes": 30]],
            ]))
        #expect(now.objects["Item"] == .init(count: 503, bytes: 5030))
        #expect(Memory.text(now, leaks: nil, objects: false).contains(Memory.cut), "what was not looked at is said")
    }
}
