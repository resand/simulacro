import Foundation
import SwiftUI
import Testing

@testable import Simulacro

/// Screenshots and recordings: frame, backdrop, cutting and measuring.
struct CaptureTests {
    @Test func fileStampIs24HourWhateverTheSystemUses() {
        // With the system on 12 h, "8:33:47 am" ended up inside the file name.
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .current
        let evening = calendar.date(from: DateComponents(year: 2026, month: 12, day: 16, hour: 20, minute: 5, second: 9))!
        #expect(Simctl.stamp(evening) == "2026-12-16-200509")
    }

    @Test @MainActor func panelSizeIsRoundedUpToWholePoints() {
        // A window only measures whole points: with 469.5 it resized endlessly and the app quit.
        let view = NSHostingView(rootView: WholePoints { Color.clear.frame(width: 280.5, height: 469.5) })
        #expect(view.fittingSize == CGSize(width: 281, height: 470))
    }

    @Test func plainOptionsLeaveTheScreenshotAlone() {
        let screen = CGSize(width: 1206, height: 2622)
        let plain = Frame.layout(screen: screen, Frame.Options())
        #expect(plain.canvas == screen)
        #expect(plain.screen == CGRect(origin: .zero, size: screen))
        #expect(Frame.Options().plain)
    }

    @Test func frameAndProportionGrowTheCanvasWithoutScaling() {
        let screen = CGSize(width: 1000, height: 2000)
        let framed = Frame.layout(screen: screen, Frame.Options(bezel: true))
        #expect(framed.bezel == 35)
        #expect(framed.canvas == CGSize(width: 1070, height: 2070))  // no margin with nothing behind
        let wide = Frame.layout(screen: screen, Frame.Options(bezel: true, background: "sky", ratio: "16:9"))
        #expect(wide.screen.size == screen)  // never scaled
        #expect(abs((wide.canvas.width / wide.canvas.height) - (16.0 / 9)) <= 0.001)
        #expect(abs(wide.screen.midX - (wide.canvas.width / 2)) <= 1)
        #expect(wide.canvas.height > 2070)
    }

    @Test func cornersAreGuessedFromTheShapeOfTheScreen() {
        #expect(Frame.cornerRadius(of: CGSize(width: 1000, height: 2170)) == 145)  // a tall phone
        #expect(Frame.cornerRadius(of: CGSize(width: 750, height: 1334)) == 0)  // a 16:9 phone
        #expect(Frame.cornerRadius(of: CGSize(width: 2064, height: 2752)) > 0)  // a tablet
        #expect(Frame.cornerRadius(of: CGSize(width: 2170, height: 1000)) == 145)  // landscape
    }

    @Test func composeDrawsBackgroundFrameAndScreen() throws {
        let side = 200
        let context = try #require(
            CGContext(
                data: nil, width: side, height: side * 2, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.setFillColor(CGColor(red: 1, green: 0, blue: 0, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: side, height: side * 2))
        let shot = try #require(context.makeImage())
        let framed = try #require(Frame.compose(shot, Frame.Options(bezel: true, background: "white", ratio: "1:1")))
        #expect(framed.width == framed.height)
        let pixel = { (x: Int, y: Int) -> [UInt8] in
            let data = framed.dataProvider?.data as Data? ?? Data()
            let offset = y * framed.bytesPerRow + x * 4
            return Array(data[offset..<offset + 4])
        }
        #expect(pixel(2, 2) == [255, 255, 255, 255])  // background
        let original = Array((shot.dataProvider?.data as Data? ?? Data()).prefix(4))
        #expect(pixel(framed.width / 2, framed.height / 2) == original)  // the screenshot, colours untouched
        // And a transparent canvas when only the frame is asked for.
        let bare = try #require(Frame.compose(shot, Frame.Options(bezel: true)))
        let data = bare.dataProvider?.data as Data? ?? Data()
        #expect(data[3] == 0)  // alpha of the corner pixel
    }

    @Test func screenshotIsFittedWholeAndNeverEnlarged() {
        #expect(
            Design.fit(CGSize(width: 1000, height: 2000), in: CGSize(width: 600, height: 500))
                == CGRect(x: 175, y: 0, width: 250, height: 500))
        #expect(
            Design.fit(CGSize(width: 100, height: 100), in: CGSize(width: 600, height: 500))
                == CGRect(x: 250, y: 200, width: 100, height: 100))
        #expect(Design.fit(.zero, in: CGSize(width: 600, height: 500)) == .zero)
    }

    @Test func pointerMapsToAPixelOnlyInsideTheImage() {
        let image = CGSize(width: 1000, height: 2000)
        let drawn = CGRect(x: 175, y: 0, width: 250, height: 500)
        #expect(Design.pixel(at: CGPoint(x: 175, y: 0), image: image, drawn: drawn) == .zero)
        #expect(Design.pixel(at: CGPoint(x: 300, y: 250), image: image, drawn: drawn) == CGPoint(x: 500, y: 1000))
        #expect(Design.pixel(at: CGPoint(x: 10, y: 10), image: image, drawn: drawn) == nil)
    }

    @Test func gapsBetweenGuidesAreGivenInPoints() {
        let guides = [
            Design.Guide(vertical: true, position: 300), Design.Guide(vertical: true, position: 48),
            Design.Guide(vertical: false, position: 90),
            Design.Guide(vertical: true, position: 348),
        ]
        #expect(Design.distances(guides, vertical: true, scale: 3) == [84, 16])
        #expect(Design.distances(guides, vertical: false, scale: 3) == [])
    }

    @Test func coloursAreWrittenAsHexAndAsCode() {
        #expect(Design.hex(1, 0.5, 0) == "#FF8000")
        #expect(Design.hex(2, -1, 0.999) == "#FF00FF")
        #expect(Design.swiftUI(1, 0.5, 0) == "Color(red: 1.000, green: 0.500, blue: 0.000)")
    }

    @Test func trimRange() {
        #expect(Frame.trimRange(from: 1, to: 3, duration: 10) == 1...3)
        #expect(Frame.trimRange(from: -5, to: 99, duration: 10) == 0...10)  // clamped to the video
        #expect(Frame.trimRange(from: 3, to: 1, duration: 10) == nil)
        #expect(Frame.trimRange(from: 2, to: 2, duration: 10) == nil)
        #expect(Frame.trimRange(from: 0, to: 1, duration: 0) == nil)
        #expect(Frame.trimRange(from: .nan, to: 1, duration: 10) == nil)
    }

    @Test func backdropHasTheCanvasSizeAndAnEmptyScreen() throws {
        let options = Frame.Options(bezel: true, background: "white", ratio: "original")
        let screen = CGSize(width: 200, height: 440)
        let backdrop = try #require(Frame.compose(nil, screen: screen, options))
        let layout = Frame.layout(screen: screen, options)
        #expect(CGSize(width: backdrop.width, height: backdrop.height) == layout.canvas)
    }

    @Test func pixelsPerPoint() {
        #expect(MCP.pixelsPerPoint(width: 1206, height: 2622) == 3)  // iPhone 18 Pro
        #expect(MCP.pixelsPerPoint(width: 2622, height: 1206) == 3)  // the same, turned
        #expect(MCP.pixelsPerPoint(width: 750, height: 1334) == 2)  // small phone
        #expect(MCP.pixelsPerPoint(width: 2048, height: 2732) == 2)  // iPad
    }

    @Test func aCustomBackdropIsASolidColourAGradientOrAPictureThatCoversWithoutStretching() throws {
        #expect(Frame.rgb("#FF8000") == [1, 128.0 / 255, 0])
        #expect(Frame.rgb("00ff00") == [0, 1, 0])
        #expect(Frame.rgb("#12345") == nil)
        #expect(Frame.rgb("#GGGGGG") == nil)
        #expect(Frame.rgb("+12345") == nil)
        #expect(Frame.hex([1, 128.0 / 255, 0]) == "#FF8000")
        #expect(Frame.hex([2, -1, 0.5]) == "#FF0080")
        #expect(Frame.gradient(Frame.Options(background: "custom", color: "#FF0000")) == [1, 0, 0, 1, 0, 0])
        #expect(Frame.gradient(Frame.Options(background: "custom", color: "#FF0000", fade: "#0000FF")) == [1, 0, 0, 0, 0, 1])
        #expect(Frame.gradient(Frame.Options(background: "custom", color: "red")) == nil)
        #expect(Frame.gradient(Frame.Options(background: "image")) == nil)
        #expect(!Frame.Options(background: "custom").plain)
        // A wide picture behind a tall canvas: full height, the sides cut evenly.
        #expect(
            Frame.fill(CGSize(width: 400, height: 100), in: CGSize(width: 100, height: 200))
                == CGRect(x: -350, y: 0, width: 800, height: 200))
        #expect(Frame.fill(.zero, in: CGSize(width: 10, height: 20)) == CGRect(x: 0, y: 0, width: 10, height: 20))
        // A picture that is not there does not stop the capture.
        let shot = try #require(
            Frame.compose(nil, screen: CGSize(width: 100, height: 200), Frame.Options(background: "image", image: "/nonexistent.png")))
        #expect(shot.width > 100)
    }

    @Test func aScreenPictureIsKeptSmall() throws {
        // A screenshot of a 3x device: kept at one pixel per point, and a thumbnail that keeps its shape.
        let space = try #require(CGColorSpace(name: CGColorSpace.sRGB))
        let context = try #require(
            CGContext(
                data: nil, width: 1206, height: 2622, bitsPerComponent: 8, bytesPerRow: 0, space: space,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        let image = try #require(context.makeImage())
        let shot = try #require(PanelModel.screenShot(of: image))
        #expect(shot.thumb.width == 120 && shot.thumb.height == 260)
        let kept = try #require(NSBitmapImageRep(data: shot.png))
        #expect(kept.pixelsWide == 402 && kept.pixelsHigh == 874)
    }
}
