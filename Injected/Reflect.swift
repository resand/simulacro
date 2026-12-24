// The SwiftUI view a hosting controller really shows. Its class says `UIHostingController<AnyView>`: the view an app
// pushes on a `NavigationStack` is type-erased. The values SwiftUI keeps still know what they wrap, and Swift's own
// reflection reads it without touching memory by hand. Read-only.
import UIKit

/// The type of the view of a hosting controller or hosting view that is not SwiftUI's own: `Shop.CartView`. "" when
/// there is none to tell (a screen that is a bare `VStack`), so that a piece of a screen is never taken for it.
/// After a line break, the binary the type is declared in, when it can be told (not for a generic type), for the
/// caller to know whether it is the app's.
// swift-format-ignore: AlwaysUseLowerCamelCase
@_cdecl("SMCSwiftRootViewType")
public func SMCSwiftRootViewType(_ object: AnyObject) -> NSString {
    /// A stored property by name, in the type or the classes it inherits from. Only SwiftUI's own types are read: the
    /// properties of a type of the app are never gone through (reading an `unowned` reference whose object is gone
    /// stops the app), which is also why the walk below ends at the app's view and does not look inside it.
    func property(_ name: String, of value: Any) -> Any? {
        var mirror: Mirror? = Mirror(reflecting: value)
        while let current = mirror {
            if String(reflecting: current.subjectType).hasPrefix("SwiftUI."),
                let found = current.children.first(where: { $0.label == name })
            {
                return found.value
            }
            mirror = current.superclassMirror
        }
        return nil
    }
    // A hosting controller keeps its hosting view in `host`; a hosting view keeps the view in `_rootView`.
    // ponytail: these names, and the ones below, are SwiftUI's own and not promised (seen in iOS 27.0). If they change
    // the answer is "", never a crash; the names to look for then come from a dump of `Mirror(reflecting:)`.
    guard var view = property("_rootView", of: property("host", of: object) ?? object) else { return "" }
    // Down through what SwiftUI wraps a view in, to the first type that is not SwiftUI's:
    // AnyView → storage → view; ModifiedContent → content; `if`/`switch` (_ConditionalContent) → storage → the case
    // that is showing; Optional → what it holds.
    for _ in 0..<24 {
        let name = String(reflecting: type(of: view))
        guard name.hasPrefix("SwiftUI.") || name.hasPrefix("Swift.Optional<") else {
            var info = Dl_info()
            let declared = dladdr(unsafeBitCast(type(of: view), to: UnsafeRawPointer.self), &info) != 0 ? info.dli_fname : nil
            return "\(name.prefix(300))\n\(declared.map { String(cString: $0) } ?? "")" as NSString
        }
        let mirror = Mirror(reflecting: view)
        let inner: Any?
        if mirror.displayStyle == .enum || mirror.displayStyle == .optional {
            inner = mirror.children.first?.value
        } else {
            inner = ["content", "storage", "view"].lazy.compactMap { property($0, of: view) }.first
        }
        guard let inner else { return "" }
        view = inner
    }
    return ""
}
