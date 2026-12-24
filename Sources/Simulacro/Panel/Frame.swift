import AVFoundation
import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// Dresses a screenshot: a device frame, a background and a canvas of a given proportion. Drawn with
/// shapes, no device artwork: a generic frame, not a picture of a particular phone.
// ponytail: no sensor housing is drawn: the frame is deliberately generic. A framed video with no background
// gets black around the frame (H.264 has no transparency).
enum Frame {
    struct Options: Equatable {
        var bezel = false
        var background = "none"  // one of `backgrounds`
        var ratio = "original"  // one of `ratios`
        /// For "custom": the colour as "#RRGGBB", and the one it fades to at the bottom (empty = a solid colour).
        var color = "#5B8DEF"
        var fade = ""
        /// For "image": the path of the picture, which fills the canvas (cropped around its centre, never stretched).
        var image = ""

        var plain: Bool { !bezel && background == "none" && ratio == "original" }
        static var saved: Options {
            let store = UserDefaults.standard
            return Options(
                bezel: store.bool(forKey: "captures.bezel"), background: store.string(forKey: "captures.background") ?? "none",
                ratio: store.string(forKey: "captures.ratio") ?? "original",
                color: store.string(forKey: "captures.background_color") ?? "#5B8DEF",
                fade: store.string(forKey: "captures.background_fade") ?? "",
                image: store.string(forKey: "captures.background_image") ?? "")
        }
    }

    /// Stable ids; each is shown with the key `settings.background.<id>`. Colours are top and bottom of a gradient.
    static let backgrounds: [(id: String, colors: [CGFloat])] = [
        ("none", []), ("white", [1, 1, 1, 1, 1, 1]), ("black", [0, 0, 0, 0, 0, 0]),
        ("sky", [0.36, 0.62, 0.98, 0.62, 0.86, 0.99]), ("dusk", [0.33, 0.25, 0.66, 0.96, 0.55, 0.50]),
        ("mint", [0.20, 0.72, 0.62, 0.72, 0.94, 0.80]), ("custom", []), ("image", []),
    ]

    /// "#RRGGBB" (the "#" is optional) as red, green and blue from 0 to 1; nil for anything else.
    static func rgb(_ hex: String) -> [CGFloat]? {
        let digits = hex.hasPrefix("#") ? String(hex.dropFirst()) : hex
        // `allSatisfy`: `UInt32("+12345", radix: 16)` would take a sign for a digit.
        guard digits.utf8.count == 6, digits.allSatisfy(\.isHexDigit), let value = UInt32(digits, radix: 16) else { return nil }
        return [CGFloat((value >> 16) & 0xFF) / 255, CGFloat((value >> 8) & 0xFF) / 255, CGFloat(value & 0xFF) / 255]
    }

    static func hex(_ rgb: [CGFloat]) -> String {
        "#" + rgb.prefix(3).map { String(format: "%02X", Int((min(1, max(0, $0)) * 255).rounded())) }.joined()
    }

    /// Top and bottom colours of the backdrop, six numbers; nil when it has none (or is a picture).
    static func gradient(_ options: Options) -> [CGFloat]? {
        if options.background == "custom" {
            guard let top = rgb(options.color) else { return nil }
            return top + (rgb(options.fade) ?? top)
        }
        return backgrounds.first { $0.id == options.background }.flatMap { $0.colors.count == 6 ? $0.colors : nil }
    }

    /// Where a picture goes to cover an area without being stretched: scaled until both sides reach, then centred.
    static func fill(_ picture: CGSize, in area: CGSize) -> CGRect {
        guard picture.width > 0, picture.height > 0 else { return CGRect(origin: .zero, size: area) }
        let scale = max(area.width / picture.width, area.height / picture.height)
        let size = CGSize(width: picture.width * scale, height: picture.height * scale)
        return CGRect(x: (area.width - size.width) / 2, y: (area.height - size.height) / 2, width: size.width, height: size.height)
    }
    /// Width over height; "original" keeps whatever the content needs.
    static let ratios: [(id: String, value: CGFloat)] = [
        ("original", 0), ("1:1", 1), ("4:3", 4.0 / 3), ("16:9", 16.0 / 9), ("9:16", 9.0 / 16),
    ]

    /// Corner radius of the screen, in pixels, guessed from its shape: tall phones have round corners, tablets
    /// slightly round ones, and the classic 16:9 phones square ones.
    static func cornerRadius(of screen: CGSize) -> CGFloat {
        let shape = max(screen.width, screen.height) / max(1, min(screen.width, screen.height))
        let short = min(screen.width, screen.height)
        if shape > 1.9 { return short * 0.145 }
        return shape < 1.6 ? short * 0.022 : 0
    }

    /// Where everything goes: the size of the canvas and the rectangle of the screen inside it.
    static func layout(screen: CGSize, _ options: Options) -> (canvas: CGSize, screen: CGRect, bezel: CGFloat) {
        let bezel = options.bezel ? (min(screen.width, screen.height) * 0.035).rounded() : 0
        var device = CGSize(width: screen.width + bezel * 2, height: screen.height + bezel * 2)
        // Room around the device only when there is something to see behind it.
        let margin = options.background == "none" && options.ratio == "original" ? 0 : (max(device.width, device.height) * 0.08).rounded()
        device.width += margin * 2
        device.height += margin * 2
        var canvas = device
        if let ratio = ratios.first(where: { $0.id == options.ratio })?.value, ratio > 0 {
            // Grow one side until the proportion fits; the screenshot is never cropped or scaled.
            if canvas.width / canvas.height < ratio {
                canvas.width = (canvas.height * ratio).rounded()
            } else {
                canvas.height = (canvas.width / ratio).rounded()
            }
        }
        let origin = CGPoint(x: ((canvas.width - screen.width) / 2).rounded(), y: ((canvas.height - screen.height) / 2).rounded())
        return (canvas, CGRect(origin: origin, size: screen), bezel)
    }

    static func compose(_ image: CGImage, _ options: Options) -> CGImage? {
        compose(image, screen: CGSize(width: image.width, height: image.height), options)
    }

    /// Without an image, only what goes around the screen: the backdrop a video is laid over.
    static func compose(_ image: CGImage?, screen size: CGSize, _ options: Options) -> CGImage? {
        let (canvas, screen, bezel) = layout(screen: size, options)
        // The screenshot's own colour space (the simulator's can be wide gamut): drawing it into another would shift its colours.
        let own = image?.colorSpace.flatMap { $0.model == .rgb && $0.supportsOutput ? $0 : nil }
        let space = own ?? CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        guard
            let context = CGContext(
                data: nil, width: Int(canvas.width), height: Int(canvas.height), bitsPerComponent: 8, bytesPerRow: 0, space: space,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { return nil }
        if options.background == "image", !options.image.isEmpty,
            let source = CGImageSourceCreateWithURL(URL(fileURLWithPath: options.image) as CFURL, nil),
            let picture = CGImageSourceCreateImageAtIndex(source, 0, nil)
        {
            // A picture that is gone or is not one leaves the backdrop empty: the capture is still taken.
            context.interpolationQuality = .high
            context.draw(picture, in: fill(CGSize(width: picture.width, height: picture.height), in: canvas))
        }
        if let colors = gradient(options) {
            let stops = [colors[0], colors[1], colors[2], 1, colors[3], colors[4], colors[5], 1]
            if let gradient = CGGradient(colorSpace: space, colorComponents: stops, locations: [0, 1], count: 2) {
                context.drawLinearGradient(gradient, start: CGPoint(x: 0, y: canvas.height), end: .zero, options: [])
            }
        }
        let radius = cornerRadius(of: size)
        if options.bezel {
            let body = screen.insetBy(dx: -bezel, dy: -bezel)
            let outline = CGPath(roundedRect: body, cornerWidth: radius + bezel, cornerHeight: radius + bezel, transform: nil)
            context.saveGState()
            if options.background != "none" {
                context.setShadow(offset: CGSize(width: 0, height: -bezel * 0.6), blur: bezel * 2.5, color: CGColor(gray: 0, alpha: 0.35))
            }
            context.addPath(outline)
            context.setFillColor(CGColor(gray: 0.07, alpha: 1))
            context.fillPath()
            context.restoreGState()
            // A lighter rim, so the frame reads as an edge on a dark background too.
            context.addPath(outline)
            context.setStrokeColor(CGColor(gray: 0.45, alpha: 1))
            context.setLineWidth(max(2, bezel * 0.12))
            context.strokePath()
        }
        context.saveGState()
        // The mask only where there is a frame or a background to show through the corners.
        if !options.plain, radius > 0, options.bezel || options.background != "none" {
            context.addPath(CGPath(roundedRect: screen, cornerWidth: radius, cornerHeight: radius, transform: nil))
            context.clip()
        }
        if let image { context.draw(image, in: screen) }
        context.restoreGState()
        return context.makeImage()
    }

    /// Rewrites a PNG in place with the options applied. False if the file could not be read or written.
    @discardableResult
    static func apply(_ options: Options, to url: URL) -> Bool {
        guard !options.plain else { return true }
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil), let image = CGImageSourceCreateImageAtIndex(source, 0, nil),
            let framed = compose(image, options),
            let destination = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil)
        else { return false }
        CGImageDestinationAddImage(destination, framed, nil)
        return CGImageDestinationFinalize(destination)
    }

    /// Rewrites a recording in place with the same frame, background and proportion as the screenshots.
    static func apply(_ options: Options, toVideo url: URL) async -> Bool {
        guard !options.plain else { return true }
        let asset = AVURLAsset(url: url)
        guard let track = try? await asset.loadTracks(withMediaType: .video).first,
            let natural = try? await track.load(.naturalSize), let transform = try? await track.load(.preferredTransform),
            let duration = try? await asset.load(.duration), let rate = try? await track.load(.nominalFrameRate)
        else { return false }
        let upright = CGRect(origin: .zero, size: natural).applying(transform)
        let size = CGSize(width: abs(upright.width), height: abs(upright.height))
        var (canvas, screen, _) = layout(screen: size, options)
        // H.264 wants even sizes; the screen stays centred, so top-left and bottom-left origins agree.
        canvas = CGSize(width: (canvas.width / 2).rounded(.up) * 2, height: (canvas.height / 2).rounded(.up) * 2)
        screen.origin = CGPoint(x: ((canvas.width - size.width) / 2).rounded(), y: ((canvas.height - size.height) / 2).rounded())
        guard let backdrop = compose(nil, screen: size, options) else { return false }

        // Upright first, then moved to its place: the video is never scaled. The same transform from start to end.
        let moved = transform.concatenating(CGAffineTransform(translationX: -upright.minX + screen.minX, y: -upright.minY + screen.minY))
        let range = CMTimeRange(start: .zero, duration: duration)
        var placed = AVVideoCompositionLayerInstruction.Configuration(assetTrack: track)
        placed.addTransformRamp(.init(timeRange: range, start: moved, end: moved))
        let instruction = AVVideoCompositionInstruction(
            configuration: .init(layerInstructions: [AVVideoCompositionLayerInstruction(configuration: placed)], timeRange: range))
        var composition = AVVideoComposition.Configuration()
        composition.renderSize = canvas
        composition.frameDuration = CMTime(value: 1, timescale: CMTimeScale(max(1, min(60, rate.rounded()))))
        composition.instructions = [instruction]

        let whole = CGRect(origin: .zero, size: canvas)
        let parent = CALayer()
        parent.frame = whole
        let back = CALayer()
        back.frame = whole
        back.contents = backdrop
        back.contentsGravity = .center  // the backdrop may be a pixel smaller than the even canvas
        let video = CALayer()
        video.frame = whole
        let mask = CAShapeLayer()
        let radius = options.bezel || options.background != "none" ? cornerRadius(of: size) : 0
        mask.path = CGPath(roundedRect: screen, cornerWidth: radius, cornerHeight: radius, transform: nil)
        video.mask = mask
        parent.addSublayer(back)
        parent.addSublayer(video)
        composition.animationTool = AVVideoCompositionCoreAnimationTool(postProcessingAsVideoLayer: video, in: parent)

        let output = url.deletingLastPathComponent().appendingPathComponent(".simulacro-framing-\(UUID().uuidString).mp4")
        defer { try? FileManager.default.removeItem(at: output) }
        guard let export = AVAssetExportSession(asset: asset, presetName: AVAssetExportPresetHighestQuality) else { return false }
        export.videoComposition = AVVideoComposition(configuration: composition)
        guard (try? await export.export(to: output, as: .mp4)) != nil else { return false }
        return (try? FileManager.default.replaceItemAt(url, withItemAt: output)) != nil
    }

    /// Writes the part of a video between two seconds to a new file next to it ("name-trimmed.mp4"), without re-encoding.
    static func trim(_ url: URL, from start: Double, to end: Double) async -> URL? {
        let asset = AVURLAsset(url: url)
        guard let seconds = try? await asset.load(.duration).seconds, let range = trimRange(from: start, to: end, duration: seconds),
            let export = AVAssetExportSession(asset: asset, presetName: AVAssetExportPresetPassthrough)
        else { return nil }
        // A second cut of the same video is another file: the first may be the good one.
        let base = url.deletingPathExtension().path + "-trimmed"
        var named = URL(fileURLWithPath: base + ".mp4")
        var number = 2
        while FileManager.default.fileExists(atPath: named.path) {
            named = URL(fileURLWithPath: "\(base)-\(number).mp4")
            number += 1
        }
        export.timeRange = CMTimeRange(
            start: CMTime(seconds: range.lowerBound, preferredTimescale: 600),
            end: CMTime(seconds: range.upperBound, preferredTimescale: 600))
        return (try? await export.export(to: named, as: .mp4)) != nil ? named : nil
    }

    /// The part to keep, clamped to the video; nil when nothing would be left.
    static func trimRange(from start: Double, to end: Double, duration: Double) -> ClosedRange<Double>? {
        guard start.isFinite, end.isFinite, duration.isFinite, duration > 0 else { return nil }
        let low = max(0, start)
        let high = min(duration, end)
        return high - low >= 0.05 ? low...high : nil
    }
}
