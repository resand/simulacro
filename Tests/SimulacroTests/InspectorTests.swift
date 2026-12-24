import SwiftUI
import XCTest

@testable import Simulacro

/// What the Inspector says about a screen: its views, the code behind them and its accessibility.
final class InspectorTests: XCTestCase {
    func testScreenShowsTheSwiftUIViewInsideTheHostingController() throws {
        let json = """
            {"id":"7","app":"a","time":1,"speed":1,"controllers":[
              {"name":"UINavigationController","title":"","depth":0,"how":"root"},
              {"name":"SwiftUI.UIHostingController<SwiftUI.ModifiedContent<SwiftUI.LazyView<TestApp.ContentView>, SwiftUI.RootModifier>>","title":"Home","depth":1,"how":"stack"},
              {"name":"SwiftUI.UIHostingController<SwiftUI.AnyView>","title":"","depth":2,"how":"child"},
              {"name":"SwiftUI.UIHostingController<Swift.Optional<Shop.CartView>>","title":"","depth":2,"how":"presented"}],
             "elements":[{"type":"UIButton","identifier":"pay","label":"Pay","value":"","frame":"0,0 10×10"}]}
            """
        let screen = try JSONDecoder().decode(ScreenInfo.self, from: Data(json.utf8))
        XCTAssertEqual(screen.controllers.map(\.view), [nil, "TestApp.ContentView", nil, "Shop.CartView"])
        // The command output is plain English whatever the Mac's language.
        XCTAssertTrue(screen.text.contains("Controllers (outermost first):"), screen.text)
        XCTAssertTrue(screen.text.contains("    TestApp.ContentView  [SwiftUI]  \"Home\"  (stack)"), screen.text)
        XCTAssertTrue(screen.text.contains("  pay | Pay |  | 0,0 10×10"), screen.text)
        // Every relationship the library sends is one of the known ids (shown with `monitor.how.<id>`).
        XCTAssertTrue(screen.controllers.allSatisfy { ScreenInfo.hows.contains($0.how) })
    }

    /// The Inspector covers what it shows only when the app moved to another screen, not each time a clock ticks.
    func testAnotherScreenIsNotTheSameOneChanged() throws {
        func screen(_ labels: [String], title: String = "") throws -> ScreenInfo {
            let elements = labels.enumerated().map {
                #"{"type":"T","identifier":"","label":"\#($0.element)","value":"","frame":"0,\#($0.offset) 10×10"}"#
            }
            let json = """
                {"id":"7","app":"a","time":1,"controllers":[{"name":"FlutterViewController","title":"\(title)","depth":0,"how":"root"}],
                 "elements":[\(elements.joined(separator: ","))]}
                """
            return try JSONDecoder().decode(ScreenInfo.self, from: Data(json.utf8))
        }
        let home = try screen(["Home", "Pay", "10:41"])
        XCTAssertFalse(try screen(["Home", "Pay", "10:42"]).isAnother(than: home))
        XCTAssertFalse(try screen([]).isAnother(than: screen([])))
        XCTAssertTrue(try screen(["Settings", "Language", "Pay"]).isAnother(than: home))
        XCTAssertTrue(try screen(["Home", "Pay", "10:41"], title: "Other").isAnother(than: home))
    }

    func testAtosOutputGivesFileAndLine() {
        XCTAssertEqual(
            Source.parse("ABStateView.body.getter (in App.debug.dylib) (/Users/me/App/Sources/AB State/ABStateView.swift:34)\n"),
            Source.Location(file: "/Users/me/App/Sources/AB State/ABStateView.swift", line: 34))
        XCTAssertNil(Source.parse("ContentView.body.getter (in TestApp) + 0\n"))  // no debug information
        XCTAssertNil(Source.parse("@objc LegacyController.legacyTapped() (in TestApp) (/<compiler-generated>:0)"))  // thunk with no file
        XCTAssertNil(Source.parse(""))
    }

    func testSymbolLookupPrefersTheBodyOfASwiftUIView() {
        let table = """
            0000000100001000 T _$s7TestApp11ContentViewVACycfC
            0000000100002000 t _$s7TestApp11ContentViewV4bodyQrvg
            0000000100003000 t _$s7TestApp16LegacyControllerC11viewDidLoadyyF
            0000000100004000 s _$s7TestApp11ContentViewVMn
                             U _$s7SwiftUI4ViewP
            """
        XCTAssertEqual(Source.symbolAddresses(for: "TestApp.ContentView", in: table), ["0x0000000100002000", "0x0000000100001000"])
        XCTAssertEqual(Source.symbolAddresses(for: "TestApp.LegacyController", in: table), ["0x0000000100003000"])
        XCTAssertEqual(Source.symbolAddresses(for: "TestApp.Missing", in: table), [])
    }

    func testOwnTypesAreFoundInsideGenericSystemNames() {
        let ref = { CodeRef(name: $0, own: false, image: nil, base: nil, address: nil) }
        XCTAssertEqual(
            ref("SwiftUI.UIHostingController<SwiftUI.ModifiedContent<SwiftUI.LazyView<TestApp.ContentView>, SwiftUI.RootModifier>>")
                .ownTypes, ["TestApp.ContentView"])
        XCTAssertEqual(
            ref("SwiftUI.UIKitPlatformViewHost<SwiftUI.PlatformViewControllerRepresentableAdaptor<TestApp.Legacy>>").ownTypes,
            ["TestApp.Legacy"])
        XCTAssertEqual(ref("SwiftUI.NavigationStackHostingController<SwiftUI.AnyView>").ownTypes, [])
        XCTAssertEqual(ref("UIButton").ownTypes, [])
        XCTAssertEqual(
            ref("SwiftUI.NavigationStackHostingController<SwiftUI.AnyView>.(HostingView in $1ca66e02c)").short,
            "NavigationStackHostingController.HostingView")
        XCTAssertEqual(ref("SwiftUI._UIHostingView<SwiftUI.ModifiedContent<A.B, SwiftUI.RootModifier>>").short, "_UIHostingView")
        XCTAssertEqual(ref("UIWindow").short, "UIWindow")
        XCTAssertEqual(CodeRef.fileLabel("/x/HomeView.swift", line: 7), "HomeView.swift:7")
        XCTAssertFalse(CodeRef.fileLabel("/x/@__swiftmacro_15Shop.swift", line: 2).contains("swiftmacro"))
        XCTAssertEqual(
            CodeRef(name: "TestApp.LegacyController", own: true, image: nil, base: nil, address: nil).ownTypes, ["TestApp.LegacyController"]
        )
    }

    func testTouchTextIsPlainEnglish() throws {
        let json = """
            {"id":"1","app":"a","point":"10,20","frame":"0,0 5×5","images":[],
             "path":[{"name":"UIButton","own":false},{"name":"TestApp.LegacyView","own":true}],
             "controllers":[{"ref":{"name":"TestApp.LegacyController","own":true},"title":"Home"}],
             "actions":[{"event":"touchUpInside","selector":"legacyTapped","ref":{"name":"TestApp.LegacyController","own":true}}],
             "gestures":[],"control":"UIButton","identifier":"pay","label":"Pay"}
            """
        let touch = try JSONDecoder().decode(TouchInfo.self, from: Data(json.utf8))
        // `what` is a localization key for the interface; the text prints the English word, never the key.
        XCTAssertEqual(touch.references.map(\.what), ["inspect.action", "inspect.controller", "common.view"])
        let text = touch.text { _ in nil }
        XCTAssertTrue(text.contains("Point: 10,20  ·  frame: 0,0 5×5"), text)
        XCTAssertTrue(text.contains("Identifier: pay\nLabel: Pay\nControl: UIButton"), text)
        XCTAssertTrue(text.contains("Action: touchUpInside → TestApp.LegacyController.legacyTapped"), text)
        XCTAssertTrue(text.contains("Controller: TestApp.LegacyController"), text)
        XCTAssertTrue(text.contains("View: TestApp.LegacyView"), text)
        XCTAssertFalse(text.contains("inspect."), text)
        for item in touch.references { XCTAssertNotNil(TouchInfo.whatNames[item.what], item.what) }
    }

    /// `grep -n` lines become file, line and text; a colon inside the code must not break it, and noise is skipped.
    func testParseGrepOutput() {
        let output = """
            /repo/App/NavBar.swift:48:    Image(.arrowLeftIcon) // a: b
            Binary file matches
            /repo/App/Filter.swift:101:    Image(.arrowLeftIcon)
            """
        XCTAssertEqual(
            Source.parseGrep(output),
            [
                Source.Hit(location: Source.Location(file: "/repo/App/NavBar.swift", line: 48), text: "    Image(.arrowLeftIcon) // a: b"),
                Source.Hit(location: Source.Location(file: "/repo/App/Filter.swift", line: 101), text: "    Image(.arrowLeftIcon)"),
            ])
        XCTAssertEqual(Source.mentions(of: "abc", under: ["/tmp"]).count, 0)  // too short to mean anything
    }

    /// From a translated text to the code that shows it: `.strings` key, then the generated accessor's name.
    func testTranslatedTextLeadsToItsAccessor() {
        XCTAssertEqual(Source.stringsKey(#""records.options.failed" = "Fallida";"#), "records.options.failed")
        XCTAssertNil(Source.stringsKey("// comment"))
        let file = """
            public enum L10n {
              public enum Records {
                public enum Options {
                  /// Fallida
                  public static var failed: String { tr("T", "records.options.failed") }
                }
              }
            }
            let loose = 1
            """.split(separator: "\n", omittingEmptySubsequences: false)
        XCTAssertEqual(Source.accessor(in: file, at: 4), "Options.failed")
        XCTAssertNil(Source.accessor(in: file, at: 3))  // a comment declares nothing
        XCTAssertNil(Source.accessor(in: file, at: 8))  // nothing encloses it
    }

    /// The whole path on a throwaway project: text → key → accessor → the view that uses it, not the generated file.
    func testMentionsFollowATranslatedText() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("simulacro-mentions-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let write = { (name: String, text: String) in
            try text.write(to: root.appendingPathComponent(name), atomically: true, encoding: .utf8)
        }
        try write("T.strings", "\"records.options.failed\" = \"Fallida\";\n")
        try write("L10n.swift", "enum Options {\n    /// Fallida\n    static var failed: String { tr(\"records.options.failed\") }\n}\n")
        try write("View.swift", "let a = 1\nlet tabs = [Options.failed]\n")
        let found = Source.mentions(of: "Fallida", under: [root.path])
        XCTAssertEqual(found.map(\.via), ["Options.failed"])
        XCTAssertEqual(found.first?.location.line, 2)
        XCTAssertEqual(found.first.map { ($0.location.file as NSString).lastPathComponent }, "View.swift")
    }

    func testAuditFindsMissingLabelsSmallTargetsAndRepeatedNames() throws {
        let issues = Audit.issues([
            try element("ok", "Save", "0,0 100×44", "button"),
            try element("field", "", "0,0 338×22", "control"),
            try element("", "", "0,0 60×60", "image"),
            try element("a", "Delete", "0,0 44×44", "button"),
            try element("b", "Delete", "0,50 44×44", "button"),
            try element("off", "", "0,0 10×10", "button,disabled"),
            try element("text", "Hello", "0,0 10×10", "text"),
        ])
        XCTAssertEqual(issues.map(\.kind), ["label", "target", "image", "duplicate"])
        XCTAssertEqual(issues.last?.element, "Delete")
        XCTAssertTrue(Audit.text([]).contains("No issues"))
    }

    /// A library from before traits existed still decodes, and nothing is flagged without them.
    func testAuditIsQuietWithoutTraits() throws {
        XCTAssertEqual(Audit.issues([try element("x", "", "0,0 5×5", nil)]), [])
        // One VoiceOver does stop at, with nothing to say: an icon with only a gesture, in SwiftUI or Flutter.
        let icon = try JSONDecoder().decode(
            ScreenInfo.Element.self,
            from: Data(#"{"type":"Icon","identifier":"","label":"","value":"","traits":"","frame":"0,0 48×48","accessible":true}"#.utf8))
        XCTAssertEqual(Audit.issues([icon]).map(\.kind), ["label"])
        XCTAssertEqual(Audit.size("16,668 370×52"), CGSize(width: 370, height: 52))
        XCTAssertNil(Audit.size("nonsense"))
    }

    func testContrastRatio() {
        XCTAssertEqual(Audit.ratio([0, 0, 0], [1, 1, 1]), 21, accuracy: 0.01)
        XCTAssertEqual(Audit.ratio([1, 1, 1], [1, 1, 1]), 1, accuracy: 0.001)
        XCTAssertEqual(Audit.ratio([0.6, 0.6, 0.6], [1, 1, 1]), 2.85, accuracy: 0.05)  // #999 on white: the classic failure
    }

    /// A 300×120 px screenshot at 3x: one element of grey text on white, one of black on white.
    func testContrastFlagsOnlyTheWeakText() throws {
        let space = try XCTUnwrap(CGColorSpace(name: CGColorSpace.sRGB))
        let context = try XCTUnwrap(
            CGContext(
                data: nil, width: 300, height: 120, bitsPerComponent: 8, bytesPerRow: 0, space: space,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.setFillColor(CGColor(gray: 1, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: 300, height: 120))
        // CoreGraphics draws from the bottom: the weak "text" ends up in the top half of the image.
        context.setFillColor(CGColor(srgbRed: 0.6, green: 0.6, blue: 0.6, alpha: 1))  // sRGB: a generic grey is converted on the way in
        context.fill(CGRect(x: 30, y: 80, width: 120, height: 18))
        context.setFillColor(CGColor(gray: 0, alpha: 1))
        context.fill(CGRect(x: 30, y: 20, width: 120, height: 18))
        let image = try XCTUnwrap(context.makeImage())
        func element(_ name: String, _ frame: String, traits: String = "staticText") -> ScreenInfo.Element {
            let json =
                #"{"type":"T","identifier":"\#(name)","label":"Label","value":"","frame":"\#(frame)","traits":"\#(traits)","accessible":true}"#
            return try! JSONDecoder().decode(ScreenInfo.Element.self, from: Data(json.utf8))  // swiftlint:disable:this force_try
        }
        let elements = [
            element("weak", "0,0 100×20"), element("strong", "0,20 100×20"), element("picture", "0,0 100×20", traits: "image"),
        ]
        let issues = Audit.contrast(elements, in: image)
        XCTAssertEqual(issues.map(\.element), ["weak"])
        XCTAssertEqual(issues.first?.kind, "contrast")
        XCTAssertTrue(["2.8:1", "2.9:1"].contains(issues.first?.measure ?? ""), issues.first?.measure ?? "")
        XCTAssertNil(Audit.bestContrast(rgba: [UInt8](repeating: 255, count: 400)))  // one flat colour: nothing to compare
    }

    /// A widget of Flutter brings its file and line; one no longer there gives no place. The link each editor takes.
    func testCodeOfAWidget() throws {
        let ref = { (file: String) in
            try JSONDecoder().decode(CodeRef.self, from: Data(#"{"name":"Home","own":true,"file":"\#(file)","line":31}"#.utf8))
        }
        XCTAssertEqual(Source.locate(try ref(#filePath), images: []), Source.Location(file: #filePath, line: 31))
        XCTAssertNil(Source.locate(try ref("/nowhere/main.dart"), images: []))
        let place = Source.Location(file: "/a b/main.dart", line: 31)
        XCTAssertEqual(Source.editorLink(place, editor: "com.microsoft.VSCode")?.absoluteString, "vscode://file/a%20b/main.dart:31")
        XCTAssertNil(Source.editorLink(place, editor: "com.apple.dt.Xcode"))
    }
}
