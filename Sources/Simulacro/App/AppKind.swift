import Foundation

/// What an app is made with. Most works the same in both; what does not is asked here and nowhere else, so that the
/// panel, the monitor, Settings and the command say the same.
enum AppKind: String {
    case native, flutter

    /// Of an app's bundle on disk: Flutter's engine travels inside.
    init(bundle: URL) {
        let engine = bundle.appendingPathComponent("Frameworks/Flutter.framework")
        self = FileManager.default.fileExists(atPath: engine.path) ? .flutter : .native
    }

    /// Mocked responses are given by the library in the place of URLSession. Dart makes its requests itself, encrypted
    /// before they leave it: nothing outside the app's own code can answer them.
    var takesMocks: Bool { self == .native }

    /// Said next to the app's name; nothing for a native one, which is what is expected.
    var badge: String? { self == .flutter ? "Flutter" : nil }

    /// For the command: why a mocked response does nothing.
    static let noMocks = "mocked responses do not reach the requests a Flutter app makes from Dart (its native plugins' do)"
}
