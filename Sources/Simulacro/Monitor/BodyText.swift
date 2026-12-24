import AppKit
import SwiftUI

/// A long body, in its own scrolling area: only what is on screen is laid out, where a `Text` measures all of it at once.
/// The selection crosses the whole body and ⌘F searches in it.
struct BodyText: NSViewRepresentable {
    /// From this many characters on, a body is shown here.
    static let threshold = 20_000
    static let height: CGFloat = 560

    let text: String

    func makeNSView(context: Context) -> NSScrollView {
        let view = SearchableText(usingTextLayoutManager: false)
        view.layoutManager?.allowsNonContiguousLayout = true
        view.isEditable = false
        view.isRichText = false
        view.drawsBackground = false
        view.usesFindBar = true
        view.isIncrementalSearchingEnabled = true
        view.textContainerInset = NSSize(width: 0, height: 4)
        view.textContainer?.lineFragmentPadding = 0
        view.textContainer?.widthTracksTextView = true
        view.isVerticallyResizable = true
        view.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: .greatestFiniteMagnitude)
        view.autoresizingMask = .width
        view.setAccessibilityLabel(L("monitor.body_text"))
        let scroll = EdgeScroll()
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.documentView = view
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        // The monitor redraws often: the same text is not laid out again, nor its selection lost.
        guard let view = scroll.documentView as? NSTextView, view.string != text else { return }
        let painted = NSMutableAttributedString(attributedString: NetworkView.highlighted(text))
        let size = NSFont.preferredFont(forTextStyle: .callout).pointSize
        painted.addAttribute(
            .font, value: NSFont.monospacedSystemFont(ofSize: size, weight: .regular), range: NSRange(location: 0, length: painted.length))
        view.textStorage?.setAttributedString(painted)
        view.setSelectedRange(NSRange(location: 0, length: 0))
        view.scroll(.zero)
    }
}

/// ⌘F opens the search of the body that has the focus; the app has no Find menu that would do it.
private final class SearchableText: NSTextView {
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        guard window?.firstResponder === self, event.modifierFlags.intersection(.deviceIndependentFlagsMask) == .command,
            event.charactersIgnoringModifiers == "f"
        else { return super.performKeyEquivalent(with: event) }
        let item = NSMenuItem()
        item.tag = NSTextFinder.Action.showFindInterface.rawValue
        performTextFinderAction(item)
        return true
    }
}

/// At its top or bottom, a new gesture moves the page it is in instead of stopping there.
final class EdgeScroll: NSScrollView {
    private var passes = false

    override func scrollWheel(with event: NSEvent) {
        // Decided once per gesture, so that one that reaches the end does not drag the page along.
        if event.phase == .began || (event.phase == [] && event.momentumPhase == []) {
            passes = Self.leaves(
                delta: event.scrollingDeltaY, offset: contentView.bounds.minY, visible: contentView.bounds.height,
                content: documentView?.frame.height ?? 0)
        }
        if passes { nextResponder?.scrollWheel(with: event) } else { super.scrollWheel(with: event) }
    }

    /// Whether there is nothing left to show in the direction of the gesture. A positive delta goes up.
    nonisolated static func leaves(delta: CGFloat, offset: CGFloat, visible: CGFloat, content: CGFloat) -> Bool {
        delta > 0 ? offset <= 0.5 : delta < 0 ? offset + visible >= content - 0.5 : false
    }
}
