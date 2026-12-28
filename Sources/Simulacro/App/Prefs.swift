import AVFoundation
import ServiceManagement
import SwiftUI
import UniformTypeIdentifiers

/// Preferences read outside the views. The views use `@AppStorage` with the same keys.
enum Prefs {
    private static var store: UserDefaults { .standard }
    static var side: String { store.string(forKey: "panel.side") ?? "auto" }  // auto, right, left
    static var folder: URL {
        store.string(forKey: "captures.folder").map { URL(fileURLWithPath: $0) }
            ?? URL.desktopDirectory
    }
    /// Metres per second along a location route.
    static var speed: Double { store.object(forKey: "location.speed") as? Double ?? 1.4 }
    static var gifFPS: Double { store.object(forKey: "gif.fps") as? Double ?? 10 }
    static var gifWidth: Double { store.object(forKey: "gif.width") as? Double ?? 480 }
    static var copyShots: Bool { store.object(forKey: "captures.copy") as? Bool ?? true }
    static var keepSessions: Int { store.object(forKey: "sessions.max") as? Int ?? 100 }

    /// The keys had Spanish names before the code moved to English. Copies each old value to its new key
    /// when the new one is absent; the old keys are left in place. Call once at launch, before anything reads.
    static func migrate() {
        let keys = [
            "panel.lado": "panel.side", "capturas.carpeta": "captures.folder", "capturas.copiar": "captures.copy",
            "gif.ancho": "gif.width", "red.agrupar": "network.grouped", "red.perfiles": "network.profiles",
            "registro.sistema": "log.system", "sesiones.max": "sessions.max", "acciones": "actions",
        ]
        // Old stored values that were Spanish words.
        let values = ["derecha": "right", "izquierda": "left", "todo": "all", "errores": "errors", "nada": "none"]
        for (old, new) in keys where store.object(forKey: new) == nil {
            guard let value = store.object(forKey: old) else { continue }
            let mapped = ["panel.side", "log.system"].contains(new) ? (value as? String).flatMap { values[$0] } : nil
            store.set(mapped ?? value, forKey: new)
        }
    }

    /// The injected library reads from here which system messages to keep: all, errors or none.
    static func writeSystemLogMode() {
        let file = PanelModel.sessionsFolder.deletingLastPathComponent().appendingPathComponent("system-log-mode")
        try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? (store.string(forKey: "log.system") ?? "all").write(to: file, atomically: true, encoding: .utf8)
    }

    static func load<T: Decodable>(_ key: String) -> [T] {
        store.data(forKey: key).flatMap { try? JSONDecoder().decode([T].self, from: $0) } ?? []
    }
    static func save<T: Encodable>(_ value: [T], _ key: String) {
        // A field on show may write back what it was given: one drawn with made-up data replaced the real one (2026-12-28).
        guard Snapshot.path == nil else { return }
        store.set(try? JSONEncoder().encode(value), forKey: key)
    }
}
