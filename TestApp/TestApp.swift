// Minimal native app for testing Simulacro: appearance, deep link, network (URLSession) and camera (AVFoundation).
import AVFoundation
import CommonCrypto
import CoreLocation
import CryptoKit
import MapKit
import Network
import OSLog
import SwiftUI
import UserNotifications
import Vision
import VisionKit
import WebKit

@main
struct TestAppMain: App {
    init() {
        // To test connecting from code, as an app would paste it: TESTAPP_DYLIB=<path> at launch.
        if let path = ProcessInfo.processInfo.environment["TESTAPP_DYLIB"], getenv("SIMULACRO_LOADED") == nil {
            _ = dlopen(path, RTLD_NOW)
        }
    }
    var body: some Scene { WindowGroup { ContentView() } }
}

// To verify Simulacro's "shake" and "memory warning" without looking at the screen: /tmp/testapp-gestures.txt.
func noteGesture(_ name: String) {
    let file = "/tmp/testapp-gestures.txt"
    let line = "\(name) \(Int(Date().timeIntervalSince1970))\n"
    try? ((try? String(contentsOfFile: file, encoding: .utf8)) ?? "").appending(line).write(toFile: file, atomically: true, encoding: .utf8)
}
extension UIWindow {
    open override func motionEnded(_ motion: UIEvent.EventSubtype, with event: UIEvent?) {
        if motion == .motionShake { noteGesture("shake") }
        super.motionEnded(motion, with: event)
    }
}

struct ContentView: View {
    @Environment(\.colorScheme) private var scheme
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.dynamicTypeSize) private var typeSize
    @State private var link = "—"
    @State private var network = "—"
    @State private var picking = false
    @State private var browsing = false
    @State private var pushed = false
    @State private var mapped = false
    @State private var route: Route?
    @State private var previewing = true
    @State private var picked = "—"
    @State private var taps = 0
    @State private var typed = ""
    @State private var secret = ""
    @State private var flag = false
    @StateObject private var camera = Camera()
    @StateObject private var pushes = Pushes()
    @StateObject private var place = Place()

    var body: some View {
        NavigationStack {
            List {
                Section("UIKit") { Legacy().frame(height: 44) }
                Section("Camera (AVFoundation)") {
                    if previewing { Preview(session: camera.session).frame(height: 200).clipShape(RoundedRectangle(cornerRadius: 12)) }
                    row("Permission", camera.permission)
                    row("Device", camera.device)
                    row("Frames", "\(camera.frames)")
                    row("Code read", camera.code)
                    row("Photo", camera.photo)
                    row("System picker", picked)
                    Button("Open picker (UIImagePickerController)") { picking = true }
                    Button("Take photo") { camera.takePhoto() }.accessibilityIdentifier("testapp.photo")
                }
                Section("Appearance") {
                    row("Scheme", scheme == .dark ? "dark" : "light")
                    row("Contrast", contrast == .increased ? "increased" : "normal")
                    row("Text size", "\(typeSize)")
                }
                Section("Deep link") { row("Last", link) }
                // Targets for Simulacro's `tap`, `type` and the defaults editor; state goes to /tmp/testapp-env.txt.
                Section("Input") {
                    Button("Count taps: \(taps)") { taps += 1 }.accessibilityIdentifier("testapp.tap")
                    TextField("Type here", text: $typed).accessibilityIdentifier("testapp.field")
                    SecureField("Secret", text: $secret).accessibilityIdentifier("testapp.secret")
                    Toggle("Flag", isOn: $flag).accessibilityIdentifier("testapp.flag")
                    HoldAndDouble()
                    Image(systemName: "star").onTapGesture {
                        taps += 100
                        noteGesture("star")
                    }  // deliberately unlabeled, for the audit
                    // Deliberately too pale to read, for the contrast check (about 1.6:1 on the row's background).
                    Text("Pale text").foregroundStyle(Color(white: 0.5).opacity(0.35)).accessibilityIdentifier("testapp.pale")
                }
                Section("Location") {
                    row("Coordinates", place.text)
                    Button("Read location") { place.start() }
                }
                LeakSection()
                Section("Push") {
                    row("Permission", pushes.permission)
                    row("Last", pushes.last)
                }
                // Request and response with a different body each, answered by the app itself on this Mac's loopback.
                Section("Encrypted both ways") {
                    ForEach(Exchange.allCases, id: \.self) { kind in Button(kind.rawValue) { exchange(kind) } }
                    Button("Copy the key of \(Exchange.fixed.rawValue)") { UIPasteboard.general.string = Exchange.fixedKey }
                    Text(network).font(.caption.monospaced())
                }
                Section("Network (URLSession)") {
                    Button("GET") { request("GET") }
                    Button("POST with JSON") { request("POST") }
                    Button("Test web view") { browsing = true }
                    Button("Custom session (async)") { request("GET", kind: "custom") }
                    Button("Redirect") { request("GET", path: "redirect/1") }
                    Button("Upload") { request("POST", kind: "upload") }
                    Button("Download") { request("GET", kind: "download") }
                    Button("Nonexistent host") { request("GET", host: "does-not-exist.invalid") }
                    Text(network).font(.caption.monospaced())
                }
            }
            .onReceive(NotificationCenter.default.publisher(for: UIApplication.didReceiveMemoryWarningNotification)) { _ in
                noteGesture("memory")
            }
            .onOpenURL { handle($0) }
            .onChange(of: taps) { dumpEnvironment() }
            .onChange(of: typed) { dumpEnvironment() }
            .onChange(of: flag) { dumpEnvironment() }
            .onAppear { camera.start() }
            .navigationTitle("TestApp")
            .navigationDestination(isPresented: $pushed) { DetailView() }
            .navigationDestination(isPresented: $mapped) { Map().navigationTitle("Map") }
            // The way an app with a coordinator pushes: one destination that switches on a route, one of them type-erased.
            .navigationDestination(item: $route) { route in
                switch route {
                case .orders: OrdersScreen()
                case .profile: ProfileScreen()
                case .erased: AnyView(ErasedScreen())
                }
            }
        }
        // On the stack and not on its root: a task of the root stops while another screen is pushed over it.
        .task {
            // `simctl openurl` asks "Open in TestApp?" the first time, which needs a tap. Writing the link to
            // this file runs the same shortcut with nobody at the screen: echo testapp://photo > /tmp/testapp-open
            let inbox = "/tmp/testapp-open"
            while !Task.isCancelled {
                if let text = try? String(contentsOfFile: inbox, encoding: .utf8) {
                    try? FileManager.default.removeItem(atPath: inbox)
                    if let url = URL(string: text.trimmingCharacters(in: .whitespacesAndNewlines)) { handle(url) }
                }
                try? await Task.sleep(for: .milliseconds(250))
            }
        }
        .sheet(isPresented: $browsing) { WebTest() }
        .fullScreenCover(isPresented: $picking) {
            Picker { result in
                picked = result
                try? result.write(toFile: "/tmp/testapp-picker.txt", atomically: true, encoding: .utf8)
                picking = false
            }.ignoresSafeArea()
        }
    }

    private func handle(_ url: URL) {
        link = url.absoluteString
        // Shortcuts to verify without touching the screen: testapp://photo, get, post, custom, fail, load?<path>.
        switch url.host {
        case "photo": camera.takePhoto()
        case "picker": picking = true
        case "env": dumpEnvironment()
        case "place": place.start()
        case "web": browsing = true
        case "nav": pushed = true
        case "map": mapped = true
        case "leak":  // testapp://leak?all, or one of Leak's
            if url.query == "all" { Task { await Leak.runAll() } } else { Leak(rawValue: url.query ?? "")?.run() }
        case "route": route = Route(rawValue: url.query ?? "")  // testapp://route?orders, profile, erased
        case "back":
            pushed = false
            mapped = false
            route = nil
        case "preview": previewing.toggle()  // destroys (or recreates) the camera preview
        case "layer":  // creates and destroys a preview layer: this used to crash the app with the simulated camera
            autoreleasepool { _ = AVCaptureVideoPreviewLayer(session: camera.session).connection }
            noteGesture("layer")
        case "wired":  // a session wired by hand, as Flutter's camera plugin does: `addConnection` used to throw
            let session = AVCaptureSession()
            if let device = AVCaptureDevice.default(for: .video), let input = try? AVCaptureDeviceInput(device: device) {
                let output = AVCaptureVideoDataOutput()
                let connection = AVCaptureConnection(inputPorts: input.ports, output: output)
                session.addInputWithNoConnections(input)
                session.addOutputWithNoConnections(output)
                if session.canAddConnection(connection) { session.addConnection(connection) }
                // The plugin then sizes its preview from the active format: nil there used to crash it.
                let size = CMVideoFormatDescriptionGetDimensions(device.activeFormat.formatDescription)
                let rate = device.activeFormat.videoSupportedFrameRateRanges.first?.maxFrameRate ?? 0
                noteGesture(
                    "wired=\(output.connections.count) format=\(size.width)x\(size.height)@\(Int(rate)) formats=\(device.formats.count)")
                // And sets up its outputs once they are connected: each of these used to close the app.
                output.videoSettings = [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA]
                let photos = AVCapturePhotoOutput()
                session.addOutput(photos)
                photos.maxPhotoDimensions = device.activeFormat.supportedMaxPhotoDimensions.last ?? size
                photos.isHighResolutionCaptureEnabled = true
                let layer = AVCaptureVideoPreviewLayer(session: session)
                layer.frame = CGRect(x: 0, y: 0, width: 200, height: 100)
                let area = layer.metadataOutputRectConverted(fromLayerRect: CGRect(x: 50, y: 50, width: 100, height: 50))
                let steady = output.connections.first?.preferredVideoStabilizationMode.rawValue ?? -1
                let intrinsics = output.connections.first?.isCameraIntrinsicMatrixDeliverySupported ?? true
                // A session with nothing in it (the plugin's, for sound) took nine seconds to start and as many to stop.
                let empty = AVCaptureSession()
                let began = Date()
                empty.startRunning()
                empty.stopRunning()
                let quick = Date().timeIntervalSince(began) < 1
                noteGesture(
                    "outputs photo=\(photos.maxPhotoDimensions.width) flash=\(photos.supportedFlashModes.count) torch=\(device.hasTorch) "
                        + "area=\(area) steady=\(steady) intrinsics=\(intrinsics) smooth=\(device.activeFormat.isCenterStageSupported) quick=\(quick)"
                )
            }
        case "size":  // waits to be told the size of the picture and asks the input's port, as a face recognition SDK does
            let session = AVCaptureSession()
            guard let device = AVCaptureDevice.default(for: .video), let input = try? AVCaptureDeviceInput(device: device) else { return }
            let output = AVCaptureVideoDataOutput()
            session.addInput(input)
            session.addOutput(output)
            noteGesture("size: waiting")
            var watch: NSObjectProtocol?
            watch = NotificationCenter.default.addObserver(
                forName: AVCaptureInput.Port.formatDescriptionDidChangeNotification, object: nil, queue: .main
            ) { note in
                guard let port = note.object as? AVCaptureInput.Port, port.input === input, let format = port.formatDescription else {
                    return
                }
                let size = CMVideoFormatDescriptionGetDimensions(format)
                let found = input.ports(for: .video, sourceDeviceType: nil, sourceDevicePosition: .unspecified).count
                let layer = AVCaptureVideoPreviewLayer(sessionWithNoConnection: session)
                let byHand = AVCaptureConnection(inputPort: port, videoPreviewLayer: layer)
                noteGesture(
                    "size=\(size.width)x\(size.height) \(port.mediaType.rawValue) enabled=\(port.isEnabled) ports=\(input.ports.count)/\(found) "
                        + "connected=\(output.connections.first?.inputPorts.count ?? -1) layer=\(byHand.isActive)")
                if let watch { NotificationCenter.default.removeObserver(watch) }
                session.stopRunning()
            }
            session.startRunning()
        case "lying":  // as an iPhone's sensor gives it, and upright once the app asks for it
            Task { noteGesture("lying " + (await Lying().run())) }
        case "framed":  // eight seconds of a preview with the default gravity, over an output that asks for no orientation
            framed()
        case "inputs":  // touches the session's inputs after creation: the fake input used to be freed by then
            noteGesture("inputs=\(camera.session.inputs.count)")
        case "crash":  // the last line before a crash must still reach the real stdout/stderr
            print("last line before crash")
            fatalError("crash on request")
        case "exit":
            print("last line before exit")
            exit(0)
        case "cookies":  // a cookie set in an ephemeral session must not show up in the shared one
            Task {
                let isolated = URLSession(configuration: .ephemeral)
                let inside = try? await isolated.data(from: URL(string: "https://httpbin.org/cookies/set?smc=1")!).0
                let outside = try? await URLSession.shared.data(from: URL(string: "https://httpbin.org/cookies")!).0
                let text = { (data: Data?) in String(decoding: data ?? Data(), as: UTF8.self).filter { !$0.isWhitespace } }
                try? "ephemeral=\(text(inside)) shared=\(text(outside))".write(
                    toFile: "/tmp/testapp-cookies.txt", atomically: true, encoding: .utf8)
            }
        case "log":
            print("line from print")
            NSLog("line from NSLog")
            let logger = Logger(subsystem: "dev.renes.simulacro.testapp", category: "test")
            logger.info("line from Logger info")
            logger.error("line from Logger error")
            logger.debug("line from Logger debug")
        case "shutter": Picker.press("simulacro.shutter")
        case "scan": DocumentScan.shared.start()  // then testapp://shutter
        case "video":  // the system's camera screen taking a movie; then testapp://shutter twice
            Picker.movies = true
            picking = true
        case "movie": Task { noteGesture("movie " + (await Recording().run())) }
        case "front": Task { noteGesture("front " + (await Recording().front())) }
        case "vision": Task.detached { noteGesture("vision " + askVision()) }
        case "ws":  // testapp://ws?ws://127.0.0.1:8765 : one text message out, one back, then close
            guard let address = url.query, let target = URL(string: address) else { break }
            let socket = URLSession.shared.webSocketTask(with: target)
            socket.resume()
            Task {
                var text = ""
                do {
                    try await socket.send(.string("hello from TestApp"))
                    if case .string(let answer) = try await socket.receive() { text = "ws \(answer)" }
                    socket.cancel(with: .normalClosure, reason: nil)
                } catch { text = "ws failed: \(error.localizedDescription)" }
                try? text.write(toFile: "/tmp/testapp-network.txt", atomically: true, encoding: .utf8)
            }
        case "get": request("GET")
        case "post": request("POST")
        case "custom": request("GET", kind: "custom")
        case "fail": request("GET", host: "does-not-exist.invalid")
        case "redir": request("GET", path: "redirect/1")
        case "bytes": request("GET", path: "bytes/40000")  // to measure the speed limit
        case "upload": request("POST", kind: "upload")
        case "download": request("GET", kind: "download")
        // testapp://crypto?gcm (jwe, cbc, chacha): a body encrypted by the app. `&http://127.0.0.1:8765/` sends it there.
        // keep: makes one and holds it; read: sends that one and opens it, as a response would be.
        case "crypto":
            let words = (url.query ?? "gcm").split(separator: "&", maxSplits: 1).map(String.init)
            sendEncrypted(words[0], to: words.count > 1 ? words[1] : nil)
        case "exchange":  // testapp://exchange?jwe (hybrid, password, fixed)
            if let kind = Exchange.allCases.first(where: { "\($0)" == url.query }) { exchange(kind) }
        case "load":  // same as the connection code Simulacro provides
            if getenv("SIMULACRO_LOADED") != nil {
                network = "already loaded"
            } else {
                network = dlopen(url.query ?? "", RTLD_NOW) == nil ? String(cString: dlerror()) : "library loaded"
            }
        default: break
        }
    }

    /// What Simulacro changes from outside, in one file: locale, time zone, location, defaults and input state.
    private func dumpEnvironment() {
        let defaults = UserDefaults.standard
        let lines = [
            "locale=\(Locale.current.identifier)", "languages=\(Locale.preferredLanguages.joined(separator: ","))",
            "timezone=\(TimeZone.current.identifier)", "location=\(place.text)",
            "note=\(defaults.string(forKey: "testapp.note") ?? "nil")", "count=\(defaults.integer(forKey: "testapp.count"))",
            "taps=\(taps)", "typed=\(typed)", "flag=\(flag)",
        ]
        try? lines.joined(separator: "\n").write(toFile: "/tmp/testapp-env.txt", atomically: true, encoding: .utf8)
    }

    private func row(_ title: String, _ value: String) -> some View {
        LabeledContent(title, value: value)
    }

    private func exchange(_ kind: Exchange) {
        network = "…"
        Task {
            var text = ""
            do {
                let port = try await Exchange.server()
                var request = URLRequest(url: URL(string: "http://127.0.0.1:\(port)/bank/\(kind)?kind=\(kind)")!)
                request.httpMethod = "POST"
                request.httpBody = try kind.request()
                request.setValue("application/json", forHTTPHeaderField: "Content-Type")
                text = "\(kind) " + kind.read(try await URLSession.shared.data(for: request).0)
            } catch { text = "\(kind) failed: \(error)" }
            noteGesture(text)
            network = text
        }
    }

    private func sendEncrypted(_ kind: String, to place: String? = nil) {
        guard let body = try? Envelope.make(kind), kind != "keep" else { return }
        var request = URLRequest(url: URL(string: (place ?? "https://httpbin.org/post") + "?kind=\(kind)")!)
        request.httpMethod = "POST"
        request.httpBody = body
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        network = "…"
        URLSession.shared.dataTask(with: request) { data, response, error in
            let text = error?.localizedDescription ?? "encrypted \(kind) \((response as? HTTPURLResponse)?.statusCode ?? 0)"
            if kind == "read" { noteGesture("read " + (Envelope.read() ?? "failed")) }
            DispatchQueue.main.async { network = text }
        }.resume()
    }

    /// `kind`: "" = `URLSession.shared` with a callback; "custom" = custom configuration with a session header and async;
    /// "upload" = uploadTask; "download" = downloadTask.
    private func request(_ method: String, kind: String = "", host: String = "httpbin.org", path: String? = nil) {
        var request = URLRequest(url: URL(string: "https://\(host)/\(path ?? method.lowercased())")!)
        request.httpMethod = method
        let body = Data(#"{"hello":"simulacro"}"#.utf8)
        if method == "POST" { request.setValue("application/json", forHTTPHeaderField: "Content-Type") }
        if method == "POST", kind != "upload" { request.httpBody = body }
        network = "…"
        let done = { (data: Data?, response: URLResponse?, error: Error?) in
            let status = (response as? HTTPURLResponse)?.statusCode
            let echo = String(decoding: data ?? Data(), as: UTF8.self)
            // httpbin echoes what it received: this shows whether the body and the session header arrived.
            let marks = (echo.contains("X-Test") ? " header" : "") + (echo.contains(#"\"hello\""#) ? " body" : "")
            let text =
                error.map { "\($0.localizedDescription) [\(($0 as NSError).code)]" }
                ?? "\(method) \(kind) \(status ?? 0), \(data?.count ?? 0) bytes,\(marks) \(response?.url?.path ?? "")"
            try? text.write(toFile: "/tmp/testapp-network.txt", atomically: true, encoding: .utf8)
            try? echo.write(toFile: "/tmp/testapp-echo.txt", atomically: true, encoding: .utf8)
            DispatchQueue.main.async { network = text }
        }
        switch kind {
        case "custom":
            let configuration = URLSessionConfiguration.ephemeral
            configuration.httpAdditionalHeaders = ["X-Test": "1"]
            Task {
                do {
                    let (data, response) = try await URLSession(configuration: configuration).data(for: request)
                    done(data, response, nil)
                } catch { done(nil, nil, error) }
            }
        case "upload":
            URLSession.shared.uploadTask(with: request, from: body, completionHandler: done).resume()
        case "download":
            URLSession.shared.downloadTask(with: request) { file, response, error in
                done(file.flatMap { try? Data(contentsOf: $0) }, response, error)
            }.resume()
        default:
            URLSession.shared.dataTask(with: request, completionHandler: done).resume()
        }
    }
}

/// Pushed screen with its own name, for Simulacro's screen inspection (testapp://nav).
struct DetailView: View {
    var body: some View {
        Text("Detail").accessibilityIdentifier("testapp.detail").navigationTitle("Detail")
    }
}

/// Screens without a navigation title, pushed by a route: what Simulacro can call them is their own type.
enum Route: String, Hashable { case orders, profile, erased }

/// Draws its own bar, as many apps do: a back button and a centred title.
struct OrdersScreen: View {
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        VStack {
            ZStack {
                Text("My orders").font(.headline)
                HStack {
                    Button("Back", systemImage: "chevron.left") { dismiss() }.labelStyle(.iconOnly).accessibilityIdentifier("testapp.back")
                    Spacer()
                }
            }
            .padding()
            Text("Jane Appleseed").frame(maxWidth: .infinity, alignment: .leading).padding()
            Spacer()
        }
        .toolbar(.hidden, for: .navigationBar)
    }
}

/// Says nothing about itself at the top: only its type names it.
struct ProfileScreen: View {
    var body: some View {
        VStack {
            Spacer()
            Text("Nothing up here")
        }
        .toolbar(.hidden, for: .navigationBar)
    }
}

struct ErasedScreen: View {
    var body: some View {
        VStack {
            Spacer()
            Text("Erased")
        }
        .toolbar(.hidden, for: .navigationBar)
    }
}

/// Plain old UIKit controller, for testing view inspection: a button with target/action and a gesture.
final class LegacyController: UIViewController {
    override func viewDidLoad() {
        super.viewDidLoad()
        let button = UIButton(type: .system)
        button.setTitle("UIKit Button", for: .normal)
        button.accessibilityIdentifier = "testapp.uikit"
        button.addTarget(self, action: #selector(legacyTapped), for: .touchUpInside)
        button.frame = CGRect(x: 0, y: 0, width: 140, height: 44)
        view.addSubview(button)
        view.addGestureRecognizer(UILongPressGestureRecognizer(target: self, action: #selector(legacyPressed(_:))))
        // A view that is not a control and only listens to a tap gesture, as cells and cards often do in UIKit.
        let card = UILabel(frame: CGRect(x: 150, y: 0, width: 90, height: 44))
        card.text = "Gesture"
        card.isUserInteractionEnabled = true
        card.accessibilityIdentifier = "testapp.gesture"
        card.addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(cardTapped)))
        view.addSubview(card)
        let segments = UISegmentedControl(items: ["A", "B"])
        segments.frame = CGRect(x: 250, y: 6, width: 90, height: 32)
        segments.selectedSegmentIndex = 0
        segments.accessibilityIdentifier = "testapp.segments"
        segments.addTarget(self, action: #selector(segmentChanged(_:)), for: .valueChanged)
        view.addSubview(segments)
    }
    @objc func cardTapped() { noteGesture("card") }
    @objc func segmentChanged(_ control: UISegmentedControl) { noteGesture("segment \(control.selectedSegmentIndex)") }
    @objc func legacyTapped() { noteGesture("button") }
    @objc func legacyPressed(_ recognizer: UILongPressGestureRecognizer) {}
}
struct Legacy: UIViewControllerRepresentable {
    func makeUIViewController(context: Context) -> LegacyController { LegacyController() }
    func updateUIViewController(_ controller: LegacyController, context: Context) {}
}

/// The system camera picker, as many apps use it.
struct Picker: UIViewControllerRepresentable {
    static var movies = false
    let done: (String) -> Void

    func makeUIViewController(context: Context) -> UIImagePickerController {
        let picker = UIImagePickerController()
        if UIImagePickerController.isSourceTypeAvailable(.camera) {
            picker.sourceType = .camera
            picker.cameraFlashMode = .auto
            if Self.movies {
                picker.mediaTypes = ["public.movie"]
                picker.cameraCaptureMode = .video
                picker.cameraDevice = .front
            }
            Self.movies = false
        }
        picker.delegate = context.coordinator
        return picker
    }
    func updateUIViewController(_ picker: UIImagePickerController, context: Context) {}
    func makeCoordinator() -> Coordinator { Coordinator(done: done) }

    final class Coordinator: NSObject, UIImagePickerControllerDelegate, UINavigationControllerDelegate {
        let done: (String) -> Void
        init(done: @escaping (String) -> Void) { self.done = done }
        func imagePickerController(
            _ picker: UIImagePickerController, didFinishPickingMediaWithInfo info: [UIImagePickerController.InfoKey: Any]
        ) {
            if let movie = info[.mediaURL] as? URL {
                Task { noteGesture("video " + (await describe(movie))) }
                return done("video")
            }
            let image = info[.originalImage] as? UIImage
            done(image.map { "photo \(Int($0.size.width))×\(Int($0.size.height))" } ?? "no image")
        }
        func imagePickerControllerDidCancel(_ picker: UIImagePickerController) { done("cancelled") }
    }

    /// Presses a button by its accessibility identifier, to test without touching the screen.
    static func press(_ identifier: String) {
        func find(_ view: UIView) -> UIControl? {
            if let control = view as? UIControl, control.accessibilityIdentifier == identifier { return control }
            return view.subviews.lazy.compactMap(find).first
        }
        let windows = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.flatMap(\.windows)
        windows.lazy.compactMap(find).first?.sendActions(for: .touchUpInside)
    }
}

/// What is really in a movie: that the file exists proves nothing.
func describe(_ url: URL) async -> String {
    let asset = AVURLAsset(url: url)
    guard let track = try? await asset.loadTracks(withMediaType: .video).first, let size = try? await track.load(.naturalSize),
        let duration = try? await asset.load(.duration)
    else { return "unreadable" }
    let generator = AVAssetImageGenerator(asset: asset)
    let frame = try? await generator.image(at: CMTime(value: 1, timescale: 2)).image
    return "\(Int(size.width))x\(Int(size.height)) \(String(format: "%.1f", duration.seconds))s frame=\(frame?.width ?? 0)"
}

/// Records with the front camera to a file, and counts the frames an output that asked for YUV receives.
@MainActor final class Recording: NSObject, AVCaptureFileOutputRecordingDelegate {
    private let session = AVCaptureSession()
    private var finished: CheckedContinuation<String, Never>?
    private final class Frames: NSObject, AVCaptureVideoDataOutputSampleBufferDelegate, @unchecked Sendable {
        var count = 0, kind = ""
        func captureOutput(_ output: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer, from connection: AVCaptureConnection) {
            guard let buffer = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }
            count += 1
            kind = "\(CVPixelBufferGetPixelFormatType(buffer)) planes=\(CVPixelBufferGetPlaneCount(buffer))"
        }
    }

    private func open(_ position: AVCaptureDevice.Position) -> AVCaptureDevice? {
        guard let device = AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: position),
            let input = try? AVCaptureDeviceInput(device: device), session.canAddInput(input)
        else { return nil }
        session.addInput(input)
        return input.device
    }

    func front() async -> String {
        let found = AVCaptureDevice.DiscoverySession(deviceTypes: [.builtInWideAngleCamera], mediaType: .video, position: .front).devices
        let all = AVCaptureDevice.DiscoverySession(deviceTypes: [.builtInWideAngleCamera], mediaType: .video, position: .unspecified)
            .devices
        let device = open(.front)
        let output = AVCaptureVideoDataOutput()
        let frames = Frames()
        output.videoSettings = [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange]
        output.setSampleBufferDelegate(frames, queue: DispatchQueue(label: "yuv"))
        session.addOutput(output)
        session.startRunning()
        try? await Task.sleep(for: .seconds(1))
        session.stopRunning()
        return "position=\(device?.position.rawValue ?? 0) found=\(found.count) of \(all.count) frames=\(frames.count > 10) \(frames.kind)"
    }

    func run() async -> String {
        _ = open(.front)
        let output = AVCaptureMovieFileOutput()
        guard session.canAddOutput(output) else { return "refused" }
        session.addOutput(output)
        session.startRunning()
        let url = URL.temporaryDirectory.appending(path: "\(UUID()).mov")
        let first = await record(output, to: url) { output.stopRecording() }
        let taken = await record(output, to: url) {}  // the file is there already: an error, not a movie
        output.maxRecordedDuration = CMTime(value: 1, timescale: 1)
        let limited = await record(output, to: URL.temporaryDirectory.appending(path: "\(UUID()).mov")) {}
        session.stopRunning()
        return "\(first) | taken: \(taken) | limit: \(limited)"
    }

    private func record(_ output: AVCaptureMovieFileOutput, to url: URL, stop: @escaping () -> Void) async -> String {
        await withCheckedContinuation { continuation in
            finished = continuation
            output.startRecording(to: url, recordingDelegate: self)
            DispatchQueue.main.asyncAfter(deadline: .now() + 2) { if output.isRecording { stop() } }
        }
    }

    nonisolated func fileOutput(
        _ output: AVCaptureFileOutput, didFinishRecordingTo url: URL, from connections: [AVCaptureConnection], error: Error?
    ) {
        Task { @MainActor in
            let code = (error as NSError?).map { "error \($0.code) " } ?? ""
            finished?.resume(returning: code + (await describe(url)))
            finished = nil
        }
    }
}

/// Requests that failed in the simulator for lack of hardware, over a line of text.
func askVision() -> String {
    let page = UIGraphicsImageRenderer(size: CGSize(width: 900, height: 600)).image { context in
        UIColor.white.setFill()
        context.fill(CGRect(x: 0, y: 0, width: 900, height: 600))
        ("INVOICE 12345" as NSString).draw(at: CGPoint(x: 100, y: 200), withAttributes: [.font: UIFont.boldSystemFont(ofSize: 64)])
    }
    func ask(_ request: VNRequest) -> String {
        do { try VNImageRequestHandler(cgImage: page.cgImage!).perform([request]) } catch { return "failed" }
        return "ok"
    }
    let text = VNRecognizeTextRequest()
    let read = ask(text)
    return
        "faces=\(ask(VNDetectFaceRectanglesRequest())) landmarks=\(ask(VNDetectFaceLandmarksRequest())) classes=\(ask(VNClassifyImageRequest())) "
        + "text=\(read) \(text.results?.first?.topCandidates(1).first?.string ?? "")"
}

/// A tall preview in a red frame: an iPhone fills it, with what the app's frames carry.
@MainActor private func framed() {
    let session = AVCaptureSession()
    guard let device = AVCaptureDevice.default(for: .video), let input = try? AVCaptureDeviceInput(device: device),
        let window = UIApplication.shared.connectedScenes.compactMap({ ($0 as? UIWindowScene)?.keyWindow }).first
    else { return noteGesture("framed: no camera") }
    session.addInput(input)
    session.addOutput(AVCaptureVideoDataOutput())
    let layer = AVCaptureVideoPreviewLayer(session: session)
    layer.frame = CGRect(x: 60, y: 160, width: 270, height: 480)
    layer.borderColor = UIColor.red.cgColor
    layer.borderWidth = 2
    layer.backgroundColor = UIColor.yellow.cgColor
    window.layer.addSublayer(layer)
    session.startRunning()
    DispatchQueue.main.asyncAfter(deadline: .now() + 8) {
        session.stopRunning()
        layer.removeFromSuperlayer()
    }
}

private final class Told: @unchecked Sendable { var yes = false }

/// Where the test image's code has its "up", in the frames of an output that asks for no orientation and of one that does.
final class Lying: NSObject, AVCaptureVideoDataOutputSampleBufferDelegate, AVCaptureMetadataOutputObjectsDelegate, @unchecked Sendable {
    private let queue = DispatchQueue(label: "testapp.lying")
    private var frame: CVPixelBuffer?

    func captureOutput(_ output: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer, from connection: AVCaptureConnection) {
        frame = CMSampleBufferGetImageBuffer(sampleBuffer)
    }

    /// The codes read, with the part of the picture each one takes: those outside what the frames carry must not come.
    private var codes: [String: String] = [:]
    func metadataOutput(_ output: AVCaptureMetadataOutput, didOutput objects: [AVMetadataObject], from connection: AVCaptureConnection) {
        for case let code as AVMetadataMachineReadableCodeObject in objects {
            codes[code.stringValue ?? "?"] = String(format: "%.2f+%.2f", code.bounds.minX, code.bounds.width)
        }
    }
    private func read() -> String {
        defer { codes = [:] }
        return codes.sorted { $0.key < $1.key }.map { "\($0.key):\($0.value)" }.joined(separator: ",")
    }

    func run() async -> String {
        let session = AVCaptureSession()
        guard let device = AVCaptureDevice.default(for: .video), let input = try? AVCaptureDeviceInput(device: device) else {
            return "no camera"
        }
        let output = AVCaptureVideoDataOutput()
        output.videoSettings = [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA]
        output.setSampleBufferDelegate(self, queue: queue)
        session.addInput(input)
        session.addOutput(output)
        let reader = AVCaptureMetadataOutput()
        session.addOutput(reader)
        reader.setMetadataObjectsDelegate(self, queue: queue)
        reader.metadataObjectTypes = [.qr]
        session.startRunning()
        defer { session.stopRunning() }
        let asked = output.connection(with: .video)?.videoOrientation.rawValue ?? -1
        try? await Task.sleep(for: .milliseconds(600))
        let first = queue.sync { up() + " codes " + read() }
        // What it already says, said to it: nothing changes.
        output.connection(with: .video)?.videoOrientation = .landscapeRight
        try? await Task.sleep(for: .milliseconds(600))
        let same = queue.sync { up() }
        output.connection(with: .video)?.videoOrientation = .portrait
        try? await Task.sleep(for: .milliseconds(300))
        _ = queue.sync { read() }
        try? await Task.sleep(for: .milliseconds(600))
        let upright = queue.sync { up() + " codes " + read() }
        // Another camera without stopping: its port is announced too.
        guard let front = AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: .front),
            let other = try? AVCaptureDeviceInput(device: front)
        else { return "no front camera" }
        let told = Told()
        let watch = NotificationCenter.default.addObserver(
            forName: AVCaptureInput.Port.formatDescriptionDidChangeNotification, object: nil, queue: .main
        ) { if ($0.object as? AVCaptureInput.Port)?.input === other { told.yes = true } }
        session.beginConfiguration()
        session.removeInput(input)
        session.addInput(other)
        session.commitConfiguration()
        try? await Task.sleep(for: .milliseconds(600))
        NotificationCenter.default.removeObserver(watch)
        return "orientation=\(asked) unasked=\(first) | landscapeRight=\(same) | portrait=\(upright) | changed camera told=\(told.yes)"
    }

    private func up() -> String {
        guard let frame else { return "no frame" }
        let request = VNDetectBarcodesRequest()
        request.revision = VNDetectBarcodesRequestRevision1
        request.usesCPUOnly = true
        try? VNImageRequestHandler(cvPixelBuffer: frame).perform([request])
        let size = "\(CVPixelBufferGetWidth(frame))x\(CVPixelBufferGetHeight(frame))"
        guard let code = request.results?.first else { return size + " no code" }
        let x = code.topLeft.x - code.bottomLeft.x
        let y = code.topLeft.y - code.bottomLeft.y
        return size + (abs(x) > abs(y) ? (x < 0 ? " up is left" : " up is right") : (y > 0 ? " up is up" : " up is down"))
    }
}

/// VisionKit's document scanner, whose own screen closed the app with the simulated camera.
final class DocumentScan: NSObject, VNDocumentCameraViewControllerDelegate {
    static let shared = DocumentScan()
    func start() {
        guard VNDocumentCameraViewController.isSupported else { return noteGesture("scan unsupported") }
        let scanner = VNDocumentCameraViewController()
        scanner.delegate = self
        scanner.modalPresentationStyle = .overFullScreen  // or the root goes away, and with it the task that reads the shortcuts
        let windows = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.flatMap(\.windows)
        windows.first(where: \.isKeyWindow)?.rootViewController?.present(scanner, animated: true)
    }
    func documentCameraViewController(_ controller: VNDocumentCameraViewController, didFinishWith scan: VNDocumentCameraScan) {
        noteGesture("scan pages=\(scan.pageCount) size=\(scan.imageOfPage(at: 0).size) title=\(scan.title)")
        controller.dismiss(animated: true)
    }
    func documentCameraViewControllerDidCancel(_ controller: VNDocumentCameraViewController) {
        noteGesture("scan cancelled")
        controller.dismiss(animated: true)
    }
}

/// Page that writes to the console and uses fetch and XMLHttpRequest, to test the monitor in web views.
struct WebTest: UIViewRepresentable {
    func makeUIView(context: Context) -> WKWebView {
        let web = WKWebView()
        web.loadHTMLString(
            """
            <meta name=viewport content="width=device-width"><h2>Test page</h2><pre id=o></pre><script>
            const o = document.getElementById('o');
            console.log('hello from the web', {n: 1});
            console.warn('warning');
            fetch('/post', {method: 'POST', headers: {'Content-Type': 'application/json'}, body: JSON.stringify({hello: 'web'})})
              .then(r => r.json()).then(j => { o.textContent += 'fetch ' + j.data + '\\n'; console.info('fetch done'); });
            const x = new XMLHttpRequest(); x.open('GET', '/get?via=xhr'); x.setRequestHeader('X-Test', '1');
            x.onload = () => { o.textContent += 'xhr ' + x.status + '\\n'; }; x.send();
            fetch('https://does-not-exist.invalid/').catch(e => console.error('fetch failed', e));
            setTimeout(() => { doesNotExist(); }, 300);
            </script>
            """, baseURL: URL(string: "https://httpbin.org/"))
        return web
    }
    func updateUIView(_ web: WKWebView, context: Context) {}
}

struct Preview: UIViewRepresentable {
    let session: AVCaptureSession
    final class View: UIView {
        override class var layerClass: AnyClass { AVCaptureVideoPreviewLayer.self }
    }
    func makeUIView(context: Context) -> View {
        let view = View()
        view.backgroundColor = .black
        let layer = view.layer as! AVCaptureVideoPreviewLayer
        layer.session = session
        layer.videoGravity = .resizeAspectFill
        return view
    }
    func updateUIView(_ view: View, context: Context) {}
}

final class Place: NSObject, ObservableObject, CLLocationManagerDelegate {
    @Published var text = "—"
    private let manager = CLLocationManager()

    override init() {
        super.init()
        manager.delegate = self
    }

    // Requested when the button is tapped, so the system prompt does not cover the screen at launch.
    func start() {
        manager.requestWhenInUseAuthorization()
        manager.startUpdatingLocation()
    }

    func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        guard let c = locations.last?.coordinate else { return }
        text = String(format: "%.4f, %.4f", c.latitude, c.longitude)
    }

    func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {
        text = "no location"
    }
}

final class Pushes: NSObject, ObservableObject, UNUserNotificationCenterDelegate {
    @Published var permission = "—"
    @Published var last = "—"

    override init() {
        super.init()
        let center = UNUserNotificationCenter.current()
        center.delegate = self
        // The system alert covers the app and leaves it inactive, and nothing but a finger can answer it:
        // `SIMCTL_CHILD_TESTAPP_NO_PUSH=1` launches without asking, for checks that cannot touch the screen.
        if ProcessInfo.processInfo.environment["TESTAPP_NO_PUSH"] != nil { return }
        center.requestAuthorization(options: [.alert, .sound]) { granted, _ in
            DispatchQueue.main.async { self.permission = granted ? "granted" : "denied" }
        }
    }

    // With the app open: show the banner anyway and record the text.
    func userNotificationCenter(
        _ center: UNUserNotificationCenter, willPresent notification: UNNotification,
        withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void
    ) {
        let content = notification.request.content
        DispatchQueue.main.async { self.last = content.body.isEmpty ? content.title : content.body }
        completionHandler([.banner, .sound])
    }
}

final class Camera: NSObject, ObservableObject, AVCaptureVideoDataOutputSampleBufferDelegate,
    AVCaptureMetadataOutputObjectsDelegate, AVCapturePhotoCaptureDelegate
{
    @Published var device = "—"
    @Published var permission = "—"
    @Published var frames = 0
    @Published var code = "—"
    @Published var photo = "—"
    let session = AVCaptureSession()
    private let photoOutput = AVCapturePhotoOutput()
    private let queue = DispatchQueue(label: "testapp.camera")

    func start() {
        permission = ["undecided", "restricted", "denied", "authorized"][AVCaptureDevice.authorizationStatus(for: .video).rawValue]
        guard let camera = AVCaptureDevice.default(for: .video) else {
            device = "none (nil)"
            return
        }
        device = camera.localizedName
        guard let input = try? AVCaptureDeviceInput(device: camera), session.canAddInput(input)
        else {
            device += " (no input)"
            return
        }
        session.addInput(input)
        let video = AVCaptureVideoDataOutput()
        video.setSampleBufferDelegate(self, queue: queue)
        if session.canAddOutput(video) { session.addOutput(video) }
        let metadata = AVCaptureMetadataOutput()
        if session.canAddOutput(metadata) {
            session.addOutput(metadata)
            metadata.setMetadataObjectsDelegate(self, queue: .main)
            if metadata.availableMetadataObjectTypes.contains(.qr) { metadata.metadataObjectTypes = [.qr] }
        }
        if session.canAddOutput(photoOutput) { session.addOutput(photoOutput) }
        queue.async { self.session.startRunning() }
        // Dump the state so it can be verified from the Mac without looking at the screen.
        Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { _ in
            let state =
                "permission=\(self.permission) device=\(self.device) frames=\(self.frames) code=\(self.code) photo=\(self.photo) running=\(self.session.isRunning)\n"
            try? state.write(toFile: "/tmp/testapp-state.txt", atomically: true, encoding: .utf8)
        }
    }

    func takePhoto() {
        guard session.isRunning else {
            photo = "session stopped"
            return
        }
        photoOutput.capturePhoto(with: AVCapturePhotoSettings(), delegate: self)
    }

    func captureOutput(_ output: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer, from connection: AVCaptureConnection) {
        DispatchQueue.main.async { self.frames += 1 }
    }

    func metadataOutput(_ output: AVCaptureMetadataOutput, didOutput objects: [AVMetadataObject], from connection: AVCaptureConnection) {
        if let value = (objects.first as? AVMetadataMachineReadableCodeObject)?.stringValue { code = value }
    }

    func photoOutput(_ output: AVCapturePhotoOutput, didFinishProcessingPhoto photo: AVCapturePhoto, error: Error?) {
        let text = error?.localizedDescription ?? "\(photo.fileDataRepresentation()?.count ?? 0) bytes"
        DispatchQueue.main.async { self.photo = text }
    }
}

/// Bodies the app encrypts by itself, in the ways real ones do. Keys made on the spot, except the fixed one.
enum Envelope {
    static let kinds = ["gcm", "jwe", "cbc", "chacha"]
    fileprivate static let own = SecKeyCreateRandomKey(
        [kSecAttrKeyType: kSecAttrKeyTypeRSA, kSecAttrKeySizeInBits: 2048] as CFDictionary, nil)!
    fileprivate static let other = SecKeyCopyPublicKey(own)!
    nonisolated(unsafe) private static var kept: (wrapped: Data, box: AES.GCM.SealedBox)?

    static func make(_ kind: String) throws -> Data {
        let plain = Data(#"{"kind":"\#(kind)","account":"0000-TEST","balance":1250.5}"#.utf8)
        var fields: [String: String] = [:]
        switch kind {
        case "jwe":  // RSA-OAEP-256 and A256CBC-HS512
            let key = Data((0..<64).map { _ in UInt8.random(in: 0...255) })
            let iv = Data((0..<16).map { _ in UInt8.random(in: 0...255) })
            let head = url(Data(#"{"alg":"RSA-OAEP-256","enc":"A256CBC-HS512"}"#.utf8))
            let text = cbc(plain, key: key.suffix(32), iv: iv)
            let length = withUnsafeBytes(of: UInt64(head.utf8.count * 8).bigEndian) { Data($0) }
            let code = HMAC<SHA512>.authenticationCode(for: Data(head.utf8) + iv + text + length, using: SymmetricKey(data: key.prefix(32)))
            fields["jwe"] = [head, url(wrap(key)), url(iv), url(text), url(Data(code).prefix(32))].joined(separator: ".")
        case "cbc":  // one key and one IV for everything, which never travel
            fields["data"] = cbc(plain, key: Data("a fixed key only for this sample!".utf8.prefix(32)), iv: Data("sample fixed iv!".utf8))
                .base64EncodedString()
        case "chacha":
            let key = SymmetricKey(size: .bits256)
            fields["data"] = try ChaChaPoly.seal(plain, using: key).combined.base64EncodedString()
            fields["key"] = wrap(key.withUnsafeBytes { Data($0) }).base64EncodedString()
        default:  // gcm, keep, read
            if kind != "read" || kept == nil {
                let key = SymmetricKey(size: .bits256)
                kept = (wrap(key.withUnsafeBytes { Data($0) }), try AES.GCM.seal(plain, using: key))
            }
            guard let kept else { break }
            fields = [
                "iv": Data(kept.box.nonce).base64EncodedString(), "wrappedKey": kept.wrapped.base64EncodedString(),
                "payload": (kept.box.ciphertext + kept.box.tag).base64EncodedString(),
            ]
        }
        return try JSONEncoder().encode(fields)
    }

    static func read() -> String? {
        guard let kept, let key = SecKeyCreateDecryptedData(own, .rsaEncryptionOAEPSHA256, kept.wrapped as CFData, nil) as Data?,
            let plain = try? AES.GCM.open(kept.box, using: SymmetricKey(data: key))
        else { return nil }
        return String(decoding: plain, as: UTF8.self)
    }

    private static func wrap(_ key: Data) -> Data {
        SecKeyCreateEncryptedData(other, .rsaEncryptionOAEPSHA256, key as CFData, nil)! as Data
    }
    fileprivate static func url(_ data: Data) -> String {
        data.base64EncodedString().replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }
    private static func cbc(_ plain: Data, key: Data, iv: Data) -> Data {
        let key = [UInt8](key)
        let iv = [UInt8](iv)
        let plain = [UInt8](plain)
        var out = [UInt8](repeating: 0, count: plain.count + 16)
        var count = 0
        CCCrypt(
            CCOperation(kCCEncrypt), CCAlgorithm(kCCAlgorithmAES), CCOptions(kCCOptionPKCS7Padding), key, key.count, iv, plain, plain.count,
            &out,
            out.count, &count)
        return Data(out.prefix(count))
    }
}

/// Whole conversations of apps that encrypt what they send and what they get, in the ways seen in real ones.
enum Exchange: String, CaseIterable {
    case jwe = "JWE, two algorithms"
    case hybrid = "RSA + AES-GCM envelope"
    case password = "RNCryptor, one password"
    case fixed = "AES-GCM, one key"

    private static let question = Data(#"{"account":"0000-TEST","page":1,"pageSize":20}"#.utf8)
    private static let answer = Data(
        #"{"success":true,"data":{"account":"0000-TEST","balance":1250.5,"movements":[{"concept":"Sample payment","amount":-25}]},"errors":[],"responseCode":200}"#
            .utf8)
    private static let secret = "a password only for this sample"

    /// The key of `fixed`, whose bodies come already made: the app never uses it, so it cannot be seen and has to be
    /// pasted, as with an app that encrypts by itself (Dart does).
    static let fixedKey = "AQIDBAUGBwgJCgsMDQ4PEBESExQVFhcYGRobHB0eHyA="
    private static let fixedQuestion =
        "Hne769Ib2RQE4nka6gnBm5Ew7EIikhbO/xDxeCC/T1vMXhELp/eNdtKiAzAi1sM23lQJLoykp5/phiz4Sfl/mfPYFXdbRS7P/kA="
    private static let fixedAnswer =
        "NYNZFp+17igSpwwMFRfgYsT4q5tTSyEC2veAvRp8iH0aZ1z9TUIZgl2ng+aTMG6ZUAEIBW6BN3DcTxVzaPVkMtrIflk7PGXRPd6dMThKS7VBN1V4KX28lFxzo2Wfjl/NbUtV0Bbbcxcw+7f0Kw/G7gsC1k/Ou5JqZxgxM1RnbmDPh3HC0uTXYlS8j4Oc+FIBoi+A9NWdVt6vCNBQ+PjbKC/punhjwDnXk/1V5IsmzCQc5fE="

    func request() throws -> Data {
        switch self {
        case .jwe: try Self.json(["data": Self.token(Self.question, .rsaEncryptionOAEPSHA256, "RSA-OAEP-256", "A256CBC-HS512", half: 32)])
        case .hybrid:
            try Self.envelope(
                Self.question, .rsaEncryptionOAEPSHA256, iv: "iv", text: "payloadData", key: "wrappedKey", own: "appPublicKey")
        case .password: Data(Self.locked(Self.question).base64EncodedString().utf8)
        case .fixed: try Self.json(["encryptedData": Self.fixedQuestion])
        }
    }

    /// What the server says, with other algorithms and field names than the request.
    func response() throws -> Data {
        switch self {
        case .jwe: try Self.json(["data": Self.token(Self.answer, .rsaEncryptionOAEPSHA1, "RSA-OAEP", "A128CBC-HS256", half: 16)])
        case .hybrid: try Self.envelope(Self.answer, .rsaEncryptionPKCS1, iv: "nonce", text: "data", key: "wrapped", own: nil)
        case .password: Data(Self.locked(Self.answer).base64EncodedString().utf8)
        case .fixed: try Self.json(["encryptedData": Self.fixedAnswer])
        }
    }

    /// Opens the answer the way the app would.
    func read(_ body: Data) -> String {
        let fields = (try? JSONDecoder().decode([String: String].self, from: body)) ?? [:]
        let bytes = { (name: String) in Data(base64Encoded: fields[name] ?? "") ?? Data() }
        var plain: Data?
        switch self {
        case .jwe:
            let parts = (fields["data"] ?? "").split(separator: ".").map { Self.plain(String($0)) }
            guard parts.count == 5, let key = Self.unwrap(parts[1], .rsaEncryptionOAEPSHA1) else { break }
            plain = Self.crypt(kCCDecrypt, parts[3], key: key.suffix(16), iv: parts[2])
        case .hybrid:
            guard let key = Self.unwrap(bytes("wrapped"), .rsaEncryptionPKCS1), let nonce = try? AES.GCM.Nonce(data: bytes("nonce")),
                let box = try? AES.GCM.SealedBox(nonce: nonce, ciphertext: bytes("data").dropLast(16), tag: bytes("data").suffix(16))
            else { break }
            plain = try? AES.GCM.open(box, using: SymmetricKey(data: key))
        case .password:
            guard let data = Data(base64Encoded: body), data.count > 66 else { break }
            plain = Self.crypt(kCCDecrypt, data[34...].dropLast(32), key: Self.derived(data[2..<10]), iv: data[18..<34])
        case .fixed: return "not opened by the app"
        }
        return plain == Self.answer ? "ok" : "failed"
    }

    private static func json(_ fields: [String: String]) throws -> Data { try JSONEncoder().encode(fields) }
    private static func random(_ count: Int) -> Data { Data((0..<count).map { _ in UInt8.random(in: 0...255) }) }
    private static func wrap(_ key: Data, _ algorithm: SecKeyAlgorithm) -> Data {
        SecKeyCreateEncryptedData(Envelope.other, algorithm, key as CFData, nil)! as Data
    }
    private static func unwrap(_ key: Data, _ algorithm: SecKeyAlgorithm) -> Data? {
        SecKeyCreateDecryptedData(Envelope.own, algorithm, key as CFData, nil) as Data?
    }
    private static func plain(_ text: String) -> Data {
        let standard = text.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        return Data(base64Encoded: standard + String(repeating: "=", count: (4 - standard.count % 4) % 4)) ?? Data()
    }

    private static func token(_ text: Data, _ algorithm: SecKeyAlgorithm, _ alg: String, _ enc: String, half: Int) -> String {
        let key = random(half * 2)
        let iv = random(16)
        let head = Envelope.url(Data(#"{"alg":"\#(alg)","enc":"\#(enc)"}"#.utf8))
        let hidden = crypt(kCCEncrypt, text, key: key.suffix(half), iv: iv)!
        let signed = Data(head.utf8) + iv + hidden + withUnsafeBytes(of: UInt64(head.utf8.count * 8).bigEndian) { Data($0) }
        let signing = SymmetricKey(data: key.prefix(half))
        let code =
            half == 32
            ? Data(HMAC<SHA512>.authenticationCode(for: signed, using: signing))
            : Data(HMAC<SHA256>.authenticationCode(for: signed, using: signing))
        return [head, Envelope.url(wrap(key, algorithm)), Envelope.url(iv), Envelope.url(hidden), Envelope.url(code.prefix(half))].joined(
            separator: ".")
    }

    private static func envelope(_ text: Data, _ algorithm: SecKeyAlgorithm, iv: String, text field: String, key: String, own: String?)
        throws -> Data
    {
        let made = SymmetricKey(size: .bits256)
        let box = try AES.GCM.seal(text, using: made)
        var fields = [
            iv: Data(box.nonce).base64EncodedString(), field: (box.ciphertext + box.tag).base64EncodedString(),
            key: wrap(made.withUnsafeBytes { Data($0) }, algorithm).base64EncodedString(),
        ]
        if let own {  // as other systems expect it (SPKI): Apple's bytes behind the header of a 2048-bit RSA key
            let header = Data(base64Encoded: "MIIBIjANBgkqhkiG9w0BAQEFAAOCAQ8A")!
            fields[own] = (header + (SecKeyCopyExternalRepresentation(Envelope.other, nil)! as Data)).base64EncodedString()
        }
        return try json(fields)
    }

    /// RNCryptor's third format: version, options, two salts, IV, text and signature.
    private static func locked(_ text: Data) -> Data {
        let salt = random(8)
        let other = random(8)
        let iv = random(16)
        let message = Data([3, 1]) + salt + other + iv + crypt(kCCEncrypt, text, key: derived(salt), iv: iv)!
        return message + Data(HMAC<SHA256>.authenticationCode(for: message, using: SymmetricKey(data: derived(other))))
    }
    private static func derived(_ salt: Data) -> Data {
        let salt = [UInt8](salt)
        var key = [UInt8](repeating: 0, count: 32)
        CCKeyDerivationPBKDF(
            CCPBKDFAlgorithm(kCCPBKDF2), secret, secret.utf8.count, salt, salt.count, CCPseudoRandomAlgorithm(kCCPRFHmacAlgSHA1), 10_000,
            &key, 32)
        return Data(key)
    }

    /// AES-CBC in steps (create, update, final), as the libraries do.
    private static func crypt(_ operation: Int, _ text: Data, key: Data, iv: Data) -> Data? {
        let key = [UInt8](key)
        let iv = [UInt8](iv)
        let text = [UInt8](text)
        var cryptor: CCCryptorRef?
        guard
            CCCryptorCreate(
                CCOperation(operation), CCAlgorithm(kCCAlgorithmAES), CCOptions(kCCOptionPKCS7Padding), key, key.count, iv, &cryptor) == 0
        else { return nil }
        defer { CCCryptorRelease(cryptor) }
        var out = [UInt8](repeating: 0, count: text.count + 32)
        var last = [UInt8](repeating: 0, count: 32)
        var moved = 0
        var rest = 0
        guard CCCryptorUpdate(cryptor, text, text.count, &out, out.count, &moved) == 0,
            CCCryptorFinal(cryptor, &last, last.count, &rest) == 0
        else {
            return nil
        }
        return Data(out.prefix(moved) + last.prefix(rest))
    }

    // MARK: The server

    @MainActor private static var listening: (listener: NWListener, port: UInt16)?

    /// Only on 127.0.0.1: nothing outside this Mac reaches it.
    @MainActor static func server() async throws -> UInt16 {
        if let listening { return listening.port }
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
        let listener = try NWListener(using: parameters)
        listener.newConnectionHandler = { connection in
            connection.start(queue: .global())
            receive(connection, Data())
        }
        listener.start(queue: .global())
        for _ in 0..<50 {
            if let port = listener.port?.rawValue, port != 0 {
                listening = (listener, port)
                return port
            }
            try await Task.sleep(for: .milliseconds(20))
        }
        throw URLError(.cannotConnectToHost)
    }

    /// Answers once the whole request is in: its body is as long as Content-Length says.
    private static func receive(_ connection: NWConnection, _ before: Data) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 65536) { data, _, ended, error in
            let all = before + (data ?? Data())
            guard error == nil, let end = all.range(of: Data("\r\n\r\n".utf8)) else {
                if error == nil, !ended { receive(connection, all) } else { connection.cancel() }
                return
            }
            let head = String(decoding: all[..<end.lowerBound], as: UTF8.self)
            let length =
                head.lowercased().components(separatedBy: "content-length: ").dropFirst().first.flatMap { Int($0.prefix { $0.isNumber }) }
                ?? 0
            if all.count - end.upperBound < length, !ended { return receive(connection, all) }
            let kind = allCases.first { head.contains("/bank/\($0)?") }
            let body = (try? kind?.response()) ?? Data("{}".utf8)
            let top = "HTTP/1.1 200 OK\r\nContent-Type: application/json\r\nContent-Length: \(body.count)\r\nConnection: close\r\n\r\n"
            connection.send(content: Data(top.utf8) + body, completion: .contentProcessed { _ in connection.cancel() })
        }
    }
}

/// Two things only a finger can do: a long press and a double tap. The label says how many of each arrived.
struct HoldAndDouble: View {
    @State private var held = 0
    @State private var doubled = 0
    var body: some View {
        Text("Held \(held), doubled \(doubled)")
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(.rect)  // the whole row, not just the letters
            .accessibilityIdentifier("testapp.hold")
            .onTapGesture(count: 2) { doubled += 1 }
            .onLongPressGesture(minimumDuration: 0.8) { held += 1 }
    }
}
