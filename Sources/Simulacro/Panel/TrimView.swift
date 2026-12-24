import AVKit
import SwiftUI

/// A window with the system's own trimming bar (the one QuickTime shows) for a recording just made.
struct TrimView: NSViewRepresentable {
    let url: URL
    let done: @MainActor @Sendable (URL?) -> Void

    func makeNSView(context: Context) -> AVPlayerView {
        let view = AVPlayerView()
        view.player = AVPlayer(url: url)
        view.controlsStyle = .inline
        // The bar can only open once the item is ready to play.
        context.coordinator.observation = view.player?.currentItem?.observe(\.status) { item, _ in
            guard item.status == .readyToPlay else { return }
            DispatchQueue.main.async { context.coordinator.begin(view, url: url, done: done) }
        }
        return view
    }

    func updateNSView(_ view: AVPlayerView, context: Context) {}
    func makeCoordinator() -> Coordinator { Coordinator() }

    @MainActor
    final class Coordinator {
        var observation: NSKeyValueObservation?
        private var began = false
        private weak var view: AVPlayerView?

        func begin(_ view: AVPlayerView, url: URL, done: @escaping @MainActor @Sendable (URL?) -> Void) {
            guard !began, view.canBeginTrimming else { return }
            began = true
            self.view = view
            // The handler may come on any thread: it carries only the button pressed, and the rest is read back here.
            view.beginTrimming { result in
                Task { @MainActor in
                    guard result == .okButton, let item = self.view?.player?.currentItem else { return done(nil) }
                    // The ends the user chose; an untouched end is "invalid" and means the edge of the video.
                    let start = item.reversePlaybackEndTime.isValid ? item.reversePlaybackEndTime.seconds : 0
                    let end = item.forwardPlaybackEndTime.isValid ? item.forwardPlaybackEndTime.seconds : item.duration.seconds
                    done(await Frame.trim(url, from: start, to: end))
                }
            }
        }
    }
}

extension PanelModel {
    func showTrim(_ url: URL) {
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 420, height: 640), styleMask: [.titled, .closable, .resizable], backing: .buffered,
            defer: false)
        window.title = L("panel.trim")
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(
            rootView: TrimView(url: url) { [weak window] trimmed in
                window?.close()
                guard let trimmed else { return }
                self.saved = trimmed
                self.error = ""
                DispatchQueue.main.asyncAfter(deadline: .now() + 8) { if self.saved == trimmed { self.saved = nil } }
            })
        window.center()
        window.present()
        trimWindow = window
    }
}
