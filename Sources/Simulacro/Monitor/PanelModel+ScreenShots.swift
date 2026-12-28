import CoreGraphics
import Foundation

/// A picture of each screen of the session being viewed, and the file its code is in.
extension PanelModel {
    /// On unless turned off in the Activity tab's filter menu.
    static var takesScreenShots: Bool { UserDefaults.standard.object(forKey: "activity.thumbs") as? Bool ?? true }

    /// A picture is only good for a screen that has just appeared: this many seconds after, the app may be elsewhere.
    static let shotWindow = 3.0

    func forgetScreenShots() {
        screenShots = [:]
        wantsShot = nil
        lastShot = nil
    }

    /// For every `screen` line as it is read. Only for one that is appearing now: a session read again from the start
    /// would get a picture of today's screen for each of its old ones.
    func screenAppeared(_ entry: EventEntry) {
        // It came up before the picture of the screen before it was done: that picture may already show this one.
        if let last = lastShot, entry.time > last.time, entry.time <= last.ended { screenShots[last.time] = nil }
        // Not while the app is behind another one: the picture would be of that other app.
        let behind = ["background", "inactive"].contains(
            events.last { ["background", "inactive", "active", "foreground"].contains($0.event.kind) }?.event.kind ?? "")
        // Nor while a flow records or runs: those take their own pictures of every step.
        guard Self.takesScreenShots, Simctl.device == nil, !behind, !recordingFlow, flowProcess == nil,
            monitorWindow?.isVisible == true, session?.running == true,
            Date().timeIntervalSince1970 - entry.time < Self.shotWindow
        else { return }
        wantsShot = entry.time
        shootScreen()
    }

    func shootScreen() {
        guard !shooting, let time = wantsShot else { return }
        wantsShot = nil
        guard Date().timeIntervalSince1970 - time < Self.shotWindow else { return }
        shooting = true
        let viewed = current
        DispatchQueue.global(qos: .utility).async {
            let shot = Audit.screenshot().flatMap { Self.screenShot(of: $0) }
            let ended = Date().timeIntervalSince1970
            DispatchQueue.main.async {
                self.shooting = false
                // Kept only if this is still the session it was taken for and no other screen came up meanwhile (one
                // that did and is written a moment later takes it back: see `screenAppeared`).
                let passed = self.events.contains { $0.event.kind == "screen" && $0.time > time && $0.time <= ended }
                if let shot, self.current == viewed, !passed {
                    self.screenShots[time] = shot
                    self.lastShot = (time, ended)
                    // ponytail: the latest 120 screens keep their picture (about 60 KB each); the rest lose it.
                    if self.screenShots.count > 120, let oldest = self.screenShots.keys.min() { self.screenShots[oldest] = nil }
                }
                self.shootScreen()
            }
        }
    }

    /// A screenshot as it is kept: the PNG at one pixel per point, and a small image that costs nothing to draw in
    /// every header of the list.
    nonisolated static func screenShot(of image: CGImage, thumbWidth: Int = 120) -> ScreenShot? {
        guard let png = MCP.points(image), image.width > 0, let space = CGColorSpace(name: CGColorSpace.sRGB) else { return nil }
        let height = max(1, image.height * thumbWidth / image.width)
        guard
            let context = CGContext(
                data: nil, width: thumbWidth, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: space,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { return nil }
        context.interpolationQuality = .high
        context.draw(image, in: CGRect(x: 0, y: 0, width: thumbWidth, height: height))
        return context.makeImage().map { ScreenShot(png: png, thumb: $0) }
    }

    /// Looks for the file of each screen and each freeze in the timeline, each type once and off the main thread. What is found
    /// lands in `sources`, shared with the Inspector.
    func locateScreens() {
        locate(
            activity.flatMap { item in
                item.kind == "screen" ? Activity.code(item) + Activity.code(item, front: false) : item.kind == "hang" ? item.refs : []
            })
    }

    func locate(_ wanted: [CodeRef]) {
        let images = appImages
        guard !images.isEmpty else { return }
        let pending = Array(Set(wanted).subtracting(searched))
        guard !pending.isEmpty else { return }
        searched.formUnion(pending)  // at once: this runs again in half a second
        DispatchQueue.global().async {
            DispatchQueue.concurrentPerform(iterations: pending.count) { index in
                let location = Source.locate(pending[index], images: images)
                DispatchQueue.main.async { self.sources[pending[index]] = location }
            }
        }
    }
}
