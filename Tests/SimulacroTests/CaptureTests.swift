import SwiftUI
import XCTest

@testable import Simulacro

/// Screenshots and recordings: frame, backdrop, cutting and measuring.
final class CaptureTests: XCTestCase {
    func testFileStampIs24HourWhateverTheSystemUses() {
        // With the system on 12 h, "8:33:47 am" ended up inside the file name.
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .current
        let evening = calendar.date(from: DateComponents(year: 2026, month: 12, day: 16, hour: 20, minute: 5, second: 9))!
        XCTAssertEqual(Simctl.stamp(evening), "2026-12-16-200509")
    }

    @MainActor
    func testPanelSizeIsRoundedUpToWholePoints() {
        // A window only measures whole points: with 469.5 it resized endlessly and the app quit.
        let view = NSHostingView(rootView: WholePoints { Color.clear.frame(width: 280.5, height: 469.5) })
        XCTAssertEqual(view.fittingSize, CGSize(width: 281, height: 470))
    }

    func testPlainOptionsLeaveTheScreenshotAlone() {
        let screen = CGSize(width: 1206, height: 2622)
        let plain = Frame.layout(screen: screen, Frame.Options())
        XCTAssertEqual(plain.canvas, screen)
        XCTAssertEqual(plain.screen, CGRect(origin: .zero, size: screen))
        XCTAssertTrue(Frame.Options().plain)
    }

    func testFrameAndProportionGrowTheCanvasWithoutScaling() {
        let screen = CGSize(width: 1000, height: 2000)
        let framed = Frame.layout(screen: screen, Frame.Options(bezel: true))
        XCTAssertEqual(framed.bezel, 35)
        XCTAssertEqual(framed.canvas, CGSize(width: 1070, height: 2070))  // no margin with nothing behind
        let wide = Frame.layout(screen: screen, Frame.Options(bezel: true, background: "sky", ratio: "16:9"))
        XCTAssertEqual(wide.screen.size, screen)  // never scaled
        XCTAssertEqual(wide.canvas.width / wide.canvas.height, 16.0 / 9, accuracy: 0.001)
        XCTAssertEqual(wide.screen.midX, wide.canvas.width / 2, accuracy: 1)
        XCTAssertGreaterThan(wide.canvas.height, 2070)
    }

    func testCornersAreGuessedFromTheShapeOfTheScreen() {
        XCTAssertEqual(Frame.cornerRadius(of: CGSize(width: 1000, height: 2170)), 145)  // a tall phone
        XCTAssertEqual(Frame.cornerRadius(of: CGSize(width: 750, height: 1334)), 0)  // a 16:9 phone
        XCTAssertGreaterThan(Frame.cornerRadius(of: CGSize(width: 2064, height: 2752)), 0)  // a tablet
        XCTAssertEqual(Frame.cornerRadius(of: CGSize(width: 2170, height: 1000)), 145)  // landscape
    }

    func testComposeDrawsBackgroundFrameAndScreen() throws {
        let side = 200
        let context = try XCTUnwrap(
            CGContext(
                data: nil, width: side, height: side * 2, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.setFillColor(CGColor(red: 1, green: 0, blue: 0, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: side, height: side * 2))
        let shot = try XCTUnwrap(context.makeImage())
        let framed = try XCTUnwrap(Frame.compose(shot, Frame.Options(bezel: true, background: "white", ratio: "1:1")))
        XCTAssertEqual(framed.width, framed.height)
        let pixel = { (x: Int, y: Int) -> [UInt8] in
            let data = framed.dataProvider?.data as Data? ?? Data()
            let offset = y * framed.bytesPerRow + x * 4
            return Array(data[offset..<offset + 4])
        }
        XCTAssertEqual(pixel(2, 2), [255, 255, 255, 255])  // background
        let original = Array((shot.dataProvider?.data as Data? ?? Data()).prefix(4))
        XCTAssertEqual(pixel(framed.width / 2, framed.height / 2), original)  // the screenshot, colours untouched
        // And a transparent canvas when only the frame is asked for.
        let bare = try XCTUnwrap(Frame.compose(shot, Frame.Options(bezel: true)))
        let data = bare.dataProvider?.data as Data? ?? Data()
        XCTAssertEqual(data[3], 0)  // alpha of the corner pixel
    }

    func testScreenshotIsFittedWholeAndNeverEnlarged() {
        XCTAssertEqual(
            Design.fit(CGSize(width: 1000, height: 2000), in: CGSize(width: 600, height: 500)),
            CGRect(x: 175, y: 0, width: 250, height: 500))
        XCTAssertEqual(
            Design.fit(CGSize(width: 100, height: 100), in: CGSize(width: 600, height: 500)),
            CGRect(x: 250, y: 200, width: 100, height: 100))
        XCTAssertEqual(Design.fit(.zero, in: CGSize(width: 600, height: 500)), .zero)
    }

    func testPointerMapsToAPixelOnlyInsideTheImage() {
        let image = CGSize(width: 1000, height: 2000)
        let drawn = CGRect(x: 175, y: 0, width: 250, height: 500)
        XCTAssertEqual(Design.pixel(at: CGPoint(x: 175, y: 0), image: image, drawn: drawn), .zero)
        XCTAssertEqual(Design.pixel(at: CGPoint(x: 300, y: 250), image: image, drawn: drawn), CGPoint(x: 500, y: 1000))
        XCTAssertNil(Design.pixel(at: CGPoint(x: 10, y: 10), image: image, drawn: drawn))
    }

    func testGapsBetweenGuidesAreGivenInPoints() {
        let guides = [
            Design.Guide(vertical: true, position: 300), Design.Guide(vertical: true, position: 48),
            Design.Guide(vertical: false, position: 90),
            Design.Guide(vertical: true, position: 348),
        ]
        XCTAssertEqual(Design.distances(guides, vertical: true, scale: 3), [84, 16])
        XCTAssertEqual(Design.distances(guides, vertical: false, scale: 3), [])
    }

    func testColoursAreWrittenAsHexAndAsCode() {
        XCTAssertEqual(Design.hex(1, 0.5, 0), "#FF8000")
        XCTAssertEqual(Design.hex(2, -1, 0.999), "#FF00FF")
        XCTAssertEqual(Design.swiftUI(1, 0.5, 0), "Color(red: 1.000, green: 0.500, blue: 0.000)")
    }

    func testTrimRange() {
        XCTAssertEqual(Frame.trimRange(from: 1, to: 3, duration: 10), 1...3)
        XCTAssertEqual(Frame.trimRange(from: -5, to: 99, duration: 10), 0...10)  // clamped to the video
        XCTAssertNil(Frame.trimRange(from: 3, to: 1, duration: 10))
        XCTAssertNil(Frame.trimRange(from: 2, to: 2, duration: 10))
        XCTAssertNil(Frame.trimRange(from: 0, to: 1, duration: 0))
        XCTAssertNil(Frame.trimRange(from: .nan, to: 1, duration: 10))
    }

    func testBackdropHasTheCanvasSizeAndAnEmptyScreen() throws {
        let options = Frame.Options(bezel: true, background: "white", ratio: "original")
        let screen = CGSize(width: 200, height: 440)
        let backdrop = try XCTUnwrap(Frame.compose(nil, screen: screen, options))
        let layout = Frame.layout(screen: screen, options)
        XCTAssertEqual(CGSize(width: backdrop.width, height: backdrop.height), layout.canvas)
    }

    func testPixelsPerPoint() {
        XCTAssertEqual(MCP.pixelsPerPoint(width: 1206, height: 2622), 3)  // iPhone 18 Pro
        XCTAssertEqual(MCP.pixelsPerPoint(width: 2622, height: 1206), 3)  // the same, turned
        XCTAssertEqual(MCP.pixelsPerPoint(width: 750, height: 1334), 2)  // small phone
        XCTAssertEqual(MCP.pixelsPerPoint(width: 2048, height: 2732), 2)  // iPad
    }

    func testACustomBackdropIsASolidColourAGradientOrAPictureThatCoversWithoutStretching() throws {
        XCTAssertEqual(Frame.rgb("#FF8000"), [1, 128.0 / 255, 0])
        XCTAssertEqual(Frame.rgb("00ff00"), [0, 1, 0])
        XCTAssertNil(Frame.rgb("#12345"))
        XCTAssertNil(Frame.rgb("#GGGGGG"))
        XCTAssertNil(Frame.rgb("+12345"))
        XCTAssertEqual(Frame.hex([1, 128.0 / 255, 0]), "#FF8000")
        XCTAssertEqual(Frame.hex([2, -1, 0.5]), "#FF0080")
        XCTAssertEqual(Frame.gradient(Frame.Options(background: "custom", color: "#FF0000")), [1, 0, 0, 1, 0, 0])
        XCTAssertEqual(Frame.gradient(Frame.Options(background: "custom", color: "#FF0000", fade: "#0000FF")), [1, 0, 0, 0, 0, 1])
        XCTAssertNil(Frame.gradient(Frame.Options(background: "custom", color: "red")))
        XCTAssertNil(Frame.gradient(Frame.Options(background: "image")))
        XCTAssertFalse(Frame.Options(background: "custom").plain)
        // A wide picture behind a tall canvas: full height, the sides cut evenly.
        XCTAssertEqual(
            Frame.fill(CGSize(width: 400, height: 100), in: CGSize(width: 100, height: 200)), CGRect(x: -350, y: 0, width: 800, height: 200)
        )
        XCTAssertEqual(Frame.fill(.zero, in: CGSize(width: 10, height: 20)), CGRect(x: 0, y: 0, width: 10, height: 20))
        // A picture that is not there does not stop the capture.
        let shot = try XCTUnwrap(
            Frame.compose(nil, screen: CGSize(width: 100, height: 200), Frame.Options(background: "image", image: "/nonexistent.png")))
        XCTAssertGreaterThan(shot.width, 100)
    }

    func testAScreenPictureIsKeptSmall() throws {
        // A screenshot of a 3x device: kept at one pixel per point, and a thumbnail that keeps its shape.
        let space = try XCTUnwrap(CGColorSpace(name: CGColorSpace.sRGB))
        let context = try XCTUnwrap(
            CGContext(
                data: nil, width: 1206, height: 2622, bitsPerComponent: 8, bytesPerRow: 0, space: space,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        let shot = try XCTUnwrap(PanelModel.screenShot(of: try XCTUnwrap(context.makeImage())))
        XCTAssertEqual([shot.thumb.width, shot.thumb.height], [120, 260])
        let kept = try XCTUnwrap(NSBitmapImageRep(data: shot.png))
        XCTAssertEqual([kept.pixelsWide, kept.pixelsHigh], [402, 874])
    }
}
