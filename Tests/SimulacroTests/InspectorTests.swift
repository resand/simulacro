import Foundation
import SwiftUI
import Testing

@testable import Simulacro

/// What the Inspector says about a screen: its views, the code behind them and its accessibility.
struct InspectorTests {
    @Test func screenShowsTheSwiftUIViewInsideTheHostingController() throws {
        let json = """
            {"id":"7","app":"a","time":1,"speed":1,"controllers":[
              {"name":"UINavigationController","title":"","depth":0,"how":"root"},
              {"name":"SwiftUI.UIHostingController<SwiftUI.ModifiedContent<SwiftUI.LazyView<TestApp.ContentView>, SwiftUI.RootModifier>>","title":"Home","depth":1,"how":"stack"},
              {"name":"SwiftUI.UIHostingController<SwiftUI.AnyView>","title":"","depth":2,"how":"child"},
              {"name":"SwiftUI.UIHostingController<Swift.Optional<Shop.CartView>>","title":"","depth":2,"how":"presented"}],
             "elements":[{"type":"UIButton","identifier":"pay","label":"Pay","value":"","frame":"0,0 10×10"}]}
            """
        let screen = try JSONDecoder().decode(ScreenInfo.self, from: Data(json.utf8))
        #expect(screen.controllers.map(\.view) == [nil, "TestApp.ContentView", nil, "Shop.CartView"])
        // The command output is plain English whatever the Mac's language.
        #expect(screen.text.contains("Controllers (outermost first):"), Comment(rawValue: screen.text))
        #expect(screen.text.contains("    TestApp.ContentView  [SwiftUI]  \"Home\"  (stack)"), Comment(rawValue: screen.text))
        #expect(screen.text.contains("  pay | Pay |  | 0,0 10×10"), Comment(rawValue: screen.text))
        // Every relationship the library sends is one of the known ids (shown with `monitor.how.<id>`).
        #expect(screen.controllers.allSatisfy { ScreenInfo.hows.contains($0.how) })
    }

    /// The Inspector covers what it shows only when the app moved to another screen, not each time a clock ticks.
    @Test func anotherScreenIsNotTheSameOneChanged() throws {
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
        try #expect(!screen(["Home", "Pay", "10:42"]).isAnother(than: home))
        try #expect(!screen([]).isAnother(than: screen([])))
        try #expect(screen(["Settings", "Language", "Pay"]).isAnother(than: home))
        try #expect(screen(["Home", "Pay", "10:41"], title: "Other").isAnother(than: home))
    }

    @Test func atosOutputGivesFileAndLine() {
        #expect(
            Source.parse("ABStateView.body.getter (in App.debug.dylib) (/Users/me/App/Sources/AB State/ABStateView.swift:34)\n")
                == Source.Location(file: "/Users/me/App/Sources/AB State/ABStateView.swift", line: 34))
        #expect(Source.parse("ContentView.body.getter (in TestApp) + 0\n") == nil)  // no debug information
        #expect(Source.parse("@objc LegacyController.legacyTapped() (in TestApp) (/<compiler-generated>:0)") == nil)  // thunk with no file
        #expect(Source.parse("") == nil)
    }

    @Test func symbolLookupPrefersTheBodyOfASwiftUIView() {
        let table = """
            0000000100001000 T _$s7TestApp11ContentViewVACycfC
            0000000100002000 t _$s7TestApp11ContentViewV4bodyQrvg
            0000000100003000 t _$s7TestApp16LegacyControllerC11viewDidLoadyyF
            0000000100004000 s _$s7TestApp11ContentViewVMn
                             U _$s7SwiftUI4ViewP
            """
        #expect(Source.symbolAddresses(for: "TestApp.ContentView", in: table) == ["0x0000000100002000", "0x0000000100001000"])
        #expect(Source.symbolAddresses(for: "TestApp.LegacyController", in: table) == ["0x0000000100003000"])
        #expect(Source.symbolAddresses(for: "TestApp.Missing", in: table) == [])
    }

    @Test func ownTypesAreFoundInsideGenericSystemNames() {
        let ref = { CodeRef(name: $0, own: false, image: nil, base: nil, address: nil) }
        #expect(
            ref("SwiftUI.UIHostingController<SwiftUI.ModifiedContent<SwiftUI.LazyView<TestApp.ContentView>, SwiftUI.RootModifier>>")
                .ownTypes == ["TestApp.ContentView"])
        #expect(
            ref("SwiftUI.UIKitPlatformViewHost<SwiftUI.PlatformViewControllerRepresentableAdaptor<TestApp.Legacy>>").ownTypes == [
                "TestApp.Legacy"
            ])
        #expect(ref("SwiftUI.NavigationStackHostingController<SwiftUI.AnyView>").ownTypes == [])
        #expect(ref("UIButton").ownTypes == [])
        #expect(
            ref("SwiftUI.NavigationStackHostingController<SwiftUI.AnyView>.(HostingView in $1ca66e02c)").short
                == "NavigationStackHostingController.HostingView")
        #expect(ref("SwiftUI._UIHostingView<SwiftUI.ModifiedContent<A.B, SwiftUI.RootModifier>>").short == "_UIHostingView")
        #expect(ref("UIWindow").short == "UIWindow")
        #expect(CodeRef.fileLabel("/x/HomeView.swift", line: 7) == "HomeView.swift:7")
        #expect(!CodeRef.fileLabel("/x/@__swiftmacro_15Shop.swift", line: 2).contains("swiftmacro"))
        #expect(
            CodeRef(name: "TestApp.LegacyController", own: true, image: nil, base: nil, address: nil).ownTypes == [
                "TestApp.LegacyController"
            ])
    }

    @Test func touchTextIsPlainEnglish() throws {
        let json = """
            {"id":"1","app":"a","point":"10,20","frame":"0,0 5×5","images":[],
             "path":[{"name":"UIButton","own":false},{"name":"TestApp.LegacyView","own":true}],
             "controllers":[{"ref":{"name":"TestApp.LegacyController","own":true},"title":"Home"}],
             "actions":[{"event":"touchUpInside","selector":"legacyTapped","ref":{"name":"TestApp.LegacyController","own":true}}],
             "gestures":[],"control":"UIButton","identifier":"pay","label":"Pay"}
            """
        let touch = try JSONDecoder().decode(TouchInfo.self, from: Data(json.utf8))
        // `what` is a localization key for the interface; the text prints the English word, never the key.
        #expect(touch.references.map(\.what) == ["inspect.action", "inspect.controller", "common.view"])
        let text = touch.text { _ in nil }
        #expect(text.contains("Point: 10,20  ·  frame: 0,0 5×5"), Comment(rawValue: text))
        #expect(text.contains("Identifier: pay\nLabel: Pay\nControl: UIButton"), Comment(rawValue: text))
        #expect(text.contains("Action: touchUpInside → TestApp.LegacyController.legacyTapped"), Comment(rawValue: text))
        #expect(text.contains("Controller: TestApp.LegacyController"), Comment(rawValue: text))
        #expect(text.contains("View: TestApp.LegacyView"), Comment(rawValue: text))
        #expect(!text.contains("inspect."), Comment(rawValue: text))
        for item in touch.references { #expect(TouchInfo.whatNames[item.what] != nil, Comment(rawValue: item.what)) }
    }

    /// `grep -n` lines become file, line and text; a colon inside the code must not break it, and noise is skipped.
    @Test func parseGrepOutput() {
        let output = """
            /repo/App/NavBar.swift:48:    Image(.arrowLeftIcon) // a: b
            Binary file matches
            /repo/App/Filter.swift:101:    Image(.arrowLeftIcon)
            """
        #expect(
            Source.parseGrep(output) == [
                Source.Hit(location: Source.Location(file: "/repo/App/NavBar.swift", line: 48), text: "    Image(.arrowLeftIcon) // a: b"),
                Source.Hit(location: Source.Location(file: "/repo/App/Filter.swift", line: 101), text: "    Image(.arrowLeftIcon)"),
            ])
        #expect(Source.mentions(of: "abc", under: ["/tmp"]).count == 0)  // too short to mean anything
    }

    /// From a translated text to the code that shows it: `.strings` key, then the generated accessor's name.
    @Test func translatedTextLeadsToItsAccessor() {
        #expect(Source.stringsKey(#""records.options.failed" = "Fallida";"#) == "records.options.failed")
        #expect(Source.stringsKey("// comment") == nil)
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
        #expect(Source.accessor(in: file, at: 4) == "Options.failed")
        #expect(Source.accessor(in: file, at: 3) == nil)  // a comment declares nothing
        #expect(Source.accessor(in: file, at: 8) == nil)  // nothing encloses it
    }

    /// The whole path on a throwaway project: text → key → accessor → the view that uses it, not the generated file.
    @Test func mentionsFollowATranslatedText() throws {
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
        #expect(found.map(\.via) == ["Options.failed"])
        #expect(found.first?.location.line == 2)
        #expect(found.first.map { ($0.location.file as NSString).lastPathComponent } == "View.swift")
    }

    @Test func auditFindsMissingLabelsSmallTargetsAndRepeatedNames() throws {
        let issues = Audit.issues([
            try element("ok", "Save", "0,0 100×44", "button"),
            try element("field", "", "0,0 338×22", "control"),
            try element("", "", "0,0 60×60", "image"),
            try element("a", "Delete", "0,0 44×44", "button"),
            try element("b", "Delete", "0,50 44×44", "button"),
            try element("off", "", "0,0 10×10", "button,disabled"),
            try element("text", "Hello", "0,0 10×10", "text"),
        ])
        #expect(issues.map(\.kind) == ["label", "target", "image", "duplicate"])
        #expect(issues.last?.element == "Delete")
        #expect(Audit.text([]).contains("No issues"))
    }

    /// A library from before traits existed still decodes, and nothing is flagged without them.
    @Test func auditIsQuietWithoutTraits() throws {
        #expect(Audit.issues([try element("x", "", "0,0 5×5", nil)]) == [])
        // One VoiceOver does stop at, with nothing to say: an icon with only a gesture, in SwiftUI or Flutter.
        let icon = try JSONDecoder().decode(
            ScreenInfo.Element.self,
            from: Data(#"{"type":"Icon","identifier":"","label":"","value":"","traits":"","frame":"0,0 48×48","accessible":true}"#.utf8))
        #expect(Audit.issues([icon]).map(\.kind) == ["label"])
        #expect(Audit.size("16,668 370×52") == CGSize(width: 370, height: 52))
        #expect(Audit.size("nonsense") == nil)
    }

    @Test func contrastRatio() {
        #expect(abs(Audit.ratio([0, 0, 0], [1, 1, 1]) - 21) <= 0.01)
        #expect(abs(Audit.ratio([1, 1, 1], [1, 1, 1]) - 1) <= 0.001)
        #expect(abs(Audit.ratio([0.6, 0.6, 0.6], [1, 1, 1]) - 2.85) <= 0.05)  // #999 on white: the classic failure
    }

    /// A 300×120 px screenshot at 3x: one element of grey text on white, one of black on white.
    @Test func contrastFlagsOnlyTheWeakText() throws {
        let space = try #require(CGColorSpace(name: CGColorSpace.sRGB))
        let context = try #require(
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
        let image = try #require(context.makeImage())
        func element(_ name: String, _ frame: String, traits: String = "staticText") -> ScreenInfo.Element {
            let json =
                #"{"type":"T","identifier":"\#(name)","label":"Label","value":"","frame":"\#(frame)","traits":"\#(traits)","accessible":true}"#
            return try! JSONDecoder().decode(ScreenInfo.Element.self, from: Data(json.utf8))  // swiftlint:disable:this force_try
        }
        let elements = [
            element("weak", "0,0 100×20"), element("strong", "0,20 100×20"), element("picture", "0,0 100×20", traits: "image"),
        ]
        let issues = Audit.contrast(elements, in: image)
        #expect(issues.map(\.element) == ["weak"])
        #expect(issues.first?.kind == "contrast")
        #expect(["2.8:1", "2.9:1"].contains(issues.first?.measure ?? ""), Comment(rawValue: issues.first?.measure ?? ""))
        #expect(Audit.bestContrast(rgba: [UInt8](repeating: 255, count: 400)) == nil)  // one flat colour: nothing to compare
    }

    /// A widget of Flutter brings its file and line; one no longer there gives no place. The link each editor takes.
    @Test func codeOfAWidget() throws {
        let ref = { (file: String) in
            try JSONDecoder().decode(CodeRef.self, from: Data(#"{"name":"Home","own":true,"file":"\#(file)","line":31}"#.utf8))
        }
        #expect(Source.locate(try ref(#filePath), images: []) == Source.Location(file: #filePath, line: 31))
        #expect(Source.locate(try ref("/nowhere/main.dart"), images: []) == nil)
        let place = Source.Location(file: "/a b/main.dart", line: 31)
        #expect(Source.editorLink(place, editor: "com.microsoft.VSCode")?.absoluteString == "vscode://file/a%20b/main.dart:31")
        #expect(Source.editorLink(place, editor: "com.apple.dt.Xcode") == nil)
    }
}
