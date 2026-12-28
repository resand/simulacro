// Memory and freezes done wrong on purpose, next to one done right, for Simulacro's Memory tab and Activity.
import SwiftUI
import UIKit

/// What each button (and testapp://leak?<its name>, or all) does, and what Simulacro must say.
enum Leak: String, CaseIterable {
    case closure  // "LeakyClosureScreen" among the closed screens
    case timer  // "LeakyTimerScreen" among them
    case navigation  // "KeptScreen" among them: what is kept is the navigation it is in
    case clean  // nothing
    case cycle  // "LeakyOrder", twice, in Find Leaks
    case object  // "LeakyLoader" there too: it has a closure that uses it
    case delegate  // "LeakyList" there too: its delegate keeps it, and it keeps its delegate
    case pile  // "LeakyEntry", 100 more each time, among what grows
    case stack  // "LeakyStackScreen", 8 more, and the stack 9 screens deep. It stays open: pull it down to close it
    case path  // the same in SwiftUI: "StackedModel", 11 more, and the stack 12 screens deep
    case freeze  // a freeze of a second and a half in Activity, in `blockTheMainThread`

    @MainActor func run() {
        switch self {
        case .closure: show(LeakyClosureScreen())
        case .timer: show(LeakyTimerScreen())
        case .navigation:
            let screen = KeptScreen()
            show(screen)
            LeakyEntry.navigation = screen.navigationController
        case .clean: show(CleanScreen())
        case .cycle: LeakyOrder.makeCycle()
        case .object: LeakyLoader().load()
        case .delegate: LeakyOwner().start()
        case .pile: LeakyEntry.all += (0..<100).map { _ in LeakyEntry() }
        case .stack:
            let screens = UINavigationController(rootViewController: PlainScreen())
            for _ in 0..<8 { screens.pushViewController(LeakyStackScreen(), animated: false) }
            Self.root?.present(screens, animated: true)
        case .path: Self.root?.present(UIHostingController(rootView: StackedScreens()), animated: true)
        case .freeze: blockTheMainThread()
        }
    }

    /// Opens the screen and closes it a second later.
    @MainActor private func show(_ screen: UIViewController) {
        Self.root?.present(UINavigationController(rootViewController: screen), animated: true)
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak screen] in screen?.dismiss(animated: true) }
    }

    /// The screen in front of it, if it has presented any.
    @MainActor private static func top(_ screen: UIViewController) -> UIViewController {
        screen.presentedViewController.map(top) ?? screen
    }

    @MainActor private static var root: UIViewController? {
        UIApplication.shared.connectedScenes.compactMap { ($0 as? UIWindowScene)?.keyWindow }.first?.rootViewController.map(top)
    }

    /// One after another, with time for each to open and close.
    @MainActor static func runAll() async {
        for leak in allCases.filter({ $0 != .stack && $0 != .path }) + [.stack, .path] {
            leak.run()
            try? await Task.sleep(for: .seconds(2))
        }
    }
}

struct LeakSection: View {
    var body: some View {
        Section("Memory and freezes") {
            Button("Screen kept by a closure (leaks)") { Leak.closure.run() }
            Button("Screen kept by a timer (leaks)") { Leak.timer.run() }
            Button("Screen in a navigation somebody keeps (leaks)") { Leak.navigation.run() }
            Button("Screen that is freed") { Leak.clean.run() }
            Button("Two objects that keep each other (leaks)") { Leak.cycle.run() }
            Button("Object kept by its own closure (leaks)") { Leak.object.run() }
            Button("Delegate that is not weak (leaks)") { Leak.delegate.run() }
            Button("List that is never emptied (grows)") { Leak.pile.run() }
            Button("Screens that pile up, in UIKit (grows)") { Leak.stack.run() }
            Button("Screens that pile up, in SwiftUI (grows)") { Leak.path.run() }
            Button("Freeze for a second and a half") { Leak.freeze.run() }
        }
    }
}

class PlainScreen: UIViewController {
    override func viewDidLoad() {
        super.viewDidLoad()
        title = String(describing: type(of: self))
        view.backgroundColor = .systemBackground
    }
}

final class CleanScreen: PlainScreen {}
final class KeptScreen: PlainScreen {}

final class LeakyClosureScreen: PlainScreen {
    private var refresh: (() -> Void)?
    override func viewDidLoad() {
        super.viewDidLoad()
        refresh = { self.view.setNeedsLayout() }  // should be [weak self]
    }
}

final class LeakyTimerScreen: PlainScreen {
    private var ticks = 0
    override func viewDidLoad() {
        super.viewDidLoad()
        Timer.scheduledTimer(timeInterval: 1, target: self, selector: #selector(tick), userInfo: nil, repeats: true)  // never invalidated
    }
    @objc private func tick() { ticks += 1 }
}

final class LeakyOrder {
    var next: LeakyOrder?
    static func makeCycle() {
        let one = LeakyOrder()
        let two = LeakyOrder()
        one.next = two
        two.next = one  // should be weak
    }
}

private final class LeakyLoader {
    private var onDone: (() -> Void)?
    private var loads = 0
    func load() { onDone = { self.loads += 1 } }  // should be [weak self]
}

protocol LeakyListDelegate: AnyObject {}
final class LeakyList { var delegate: LeakyListDelegate? }  // should be weak
final class LeakyOwner: LeakyListDelegate {
    private let list = LeakyList()
    func start() { list.delegate = self }
}

final class LeakyEntry {
    @MainActor static var all: [LeakyEntry] = []
    @MainActor static var navigation: UINavigationController?
}

final class LeakyStackScreen: PlainScreen {}

/// A path that is only added to.
struct StackedScreens: View {
    @State private var path: [Int] = []
    var body: some View {
        NavigationStack(path: $path) {
            Text("Bottom").navigationTitle("Bottom").navigationDestination(for: Int.self) { StackedScreen(number: $0) }
        }
        // One by one, as someone who goes on tapping: a path set at once only builds its last screen.
        .task {
            for number in 1...11 {
                path.append(number)
                try? await Task.sleep(for: .milliseconds(600))
            }
        }
    }
}

final class StackedModel: ObservableObject {}

struct StackedScreen: View {
    let number: Int
    @StateObject private var model = StackedModel()
    var body: some View { Text("Stacked \(number)").navigationTitle("Stacked \(number)") }
}

@inline(never) func blockTheMainThread() { Thread.sleep(forTimeInterval: 1.5) }
