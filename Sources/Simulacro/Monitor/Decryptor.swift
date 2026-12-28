import Foundation
import Observation
import Security

/// How to read the bodies one app encrypts, written by the person. The key itself is in the Mac's keychain.
struct DecryptRule: Codable, Identifiable, Equatable {
    var id = UUID()
    var on = true
    var app = ""
    var pattern = ""  // part of the URL, as in a mocked response; empty = every request
    // What is left empty is found out for each body.
    var field = ""
    var scheme: Decryption.Scheme?
    var order: Decryption.Order?
    var iv = ""  // only for one that never travels

    init(app: String = "") { self.app = app }

    /// Every field is optional on disk, so rules saved by an earlier version keep loading when one is added.
    init(from decoder: Decoder) throws {
        let saved = try decoder.container(keyedBy: CodingKeys.self)
        id = try saved.decodeIfPresent(UUID.self, forKey: .id) ?? id
        on = try saved.decodeIfPresent(Bool.self, forKey: .on) ?? on
        app = try saved.decodeIfPresent(String.self, forKey: .app) ?? app
        pattern = try saved.decodeIfPresent(String.self, forKey: .pattern) ?? pattern
        field = try saved.decodeIfPresent(String.self, forKey: .field) ?? field
        scheme = try? saved.decodeIfPresent(Decryption.Scheme.self, forKey: .scheme)
        order = try? saved.decodeIfPresent(Decryption.Order.self, forKey: .order)
        iv = try saved.decodeIfPresent(String.self, forKey: .iv) ?? iv
    }

    func applies(app: String, url: String) -> Bool {
        guard on, app == self.app else { return false }
        var place = MockRule()
        place.pattern = pattern
        return pattern.isEmpty || place.matches(method: "", url: url)
    }

    var hints: Decryption.Hints {
        let bytes = [Decryption.hex(iv), Decryption.base64(iv), Data(iv.utf8)].compactMap { $0 }.first { $0.count == 16 || $0.count == 12 }
        return .init(field: field, scheme: scheme, order: order, iv: iv.isEmpty ? nil : bytes)
    }
}

/// The keys of the rules and the secret texts of the panel, in the login keychain: never in the preferences, a session or a log.
enum Secret {
    private static func query(_ id: UUID) -> [CFString: Any] {
        [kSecClass: kSecClassGenericPassword, kSecAttrService: "dev.renes.simulacro.decryption", kSecAttrAccount: id.uuidString]
    }

    static let savedText = "Simulacro: saved text"  // as Keychain Access shows it

    /// Nil if it was saved; otherwise what the keychain said.
    static func save(_ text: String, for id: UUID, label: String = "Simulacro: decryption key") -> String? {
        SecItemDelete(query(id) as CFDictionary)
        var item = query(id)
        item[kSecValueData] = Data(text.utf8)
        item[kSecAttrLabel] = label
        let status = SecItemAdd(item as CFDictionary, nil)
        return status == errSecSuccess ? nil : SecCopyErrorMessageString(status, nil) as String? ?? "\(status)"
    }

    static func load(_ id: UUID) -> String? {
        var asked = query(id)
        var found: CFTypeRef?
        asked[kSecReturnData] = true
        guard SecItemCopyMatching(asked as CFDictionary, &found) == errSecSuccess else { return nil }
        return (found as? Data).map { String(decoding: $0, as: UTF8.self) }
    }

    static func delete(_ id: UUID) { SecItemDelete(query(id) as CFDictionary) }
}

/// Which bodies can be read and with what: the rules of the person and, for the apps it was turned on for, the keys the
/// library sees them use. What comes out is shown and nothing else: not saved, not exported, not told to an agent.
@Observable @MainActor
final class Decryptor {
    struct Side: Sendable {
        var opened: [Decryption.Opened] = []
        var encrypted = false  // it looks so: offered to decrypt
        var token = false  // it can be read, with an encrypted field in it: offered too, without the padlock
        var locked: Bool { encrypted && opened.isEmpty }
    }
    struct Sides: Sendable {
        var request = Side(), response = Side()
        /// For the list: nil if nothing came encrypted, true while a body of it cannot be read.
        var locked: Bool? {
            if request.locked || response.locked { return true }
            return request.opened.isEmpty && response.opened.isEmpty ? nil : false
        }
    }

    var rules: [DecryptRule] = Prefs.load("network.decrypt_rules") {
        didSet {
            Prefs.save(rules, "network.decrypt_rules")
            changes += 1
            ruled = changes
        }
    }
    /// The apps whose keys the library may tell. None unless chosen.
    var apps: [String] = UserDefaults.standard.stringArray(forKey: "network.decrypt_apps") ?? [] {
        didSet {
            UserDefaults.standard.set(apps, forKey: "network.decrypt_apps")
            write()
            changes += 1
            ruled = changes
        }
    }
    /// The keys seen in the session on show, the latest last. In memory only.
    private(set) var seen: [Decryption.Raw] = []
    /// Grows with whatever can change what is read: the views read again.
    private(set) var changes = 0
    /// What was read of each request of the session on show, so that going back to one does not show it encrypted first.
    /// In memory only, and gone with the session.
    private(set) var known: [NetEntry.ID: Sides] = [:]
    /// The value of `changes` each was read at, and the one when a rule or the chosen apps last changed.
    @ObservationIgnored private var stamps: [NetEntry.ID: Int] = [:]
    @ObservationIgnored private var ruled = 0

    @ObservationIgnored private var materials: [UUID: Decryption.Material] = [:]
    @ObservationIgnored private var written = false
    @ObservationIgnored private let started = Date().timeIntervalSince1970
    @ObservationIgnored private lazy var own: SecKey? = Seal.key()

    // MARK: Keys the app uses

    /// Written by the library in the session, sealed for this Simulacro. The next one cannot read it.
    struct Sealed: Decodable { let time: Double, sealed: String }

    nonisolated static let path = "/tmp/simulacro-keys.json"

    /// Tells the library whose keys to give and who for.
    private func write() {
        written = true
        guard !apps.isEmpty, let own, let file = Seal.file(apps: apps, for: own) else {
            unlink(Self.path)
            return
        }
        try? SharedFile.write(file, to: Self.path)
    }

    /// The file has to be of this Simulacro, not one left by another, and be touched for the library to heed it.
    func keepAlive() {
        guard !apps.isEmpty else { return }
        if !written || lutimes(Self.path, nil) != 0 { write() }
    }

    func take(_ line: Sealed) {
        // One from before this Simulacro opened was sealed for another.
        guard line.time >= started, let own, let raw = Seal.open(line.sealed, with: own) else { return }
        seen.append(raw)
        // ponytail: the last 400; an older request of a long session may lose its key.
        if seen.count > 400 { seen.removeFirst(seen.count - 400) }
        changes += 1
    }

    /// The session on show changed: the keys of the other are not its own.
    func forget() {
        known = [:]
        stamps = [:]
        guard !seen.isEmpty else { return }
        seen = []
        changes += 1
    }

    // MARK: Rules

    /// Saves the rule and its key; nil if it went well.
    func add(_ rule: DecryptRule, key: String) -> String? {
        if let problem = Secret.save(key, for: rule.id) { return problem }
        materials[rule.id] = Decryption.Material(pasted: key)
        rules.removeAll { $0.id == rule.id }
        rules.insert(rule, at: 0)
        return nil
    }

    func remove(_ rule: DecryptRule) {
        Secret.delete(rule.id)
        materials[rule.id] = nil
        rules.removeAll { $0.id == rule.id }
    }

    // MARK: Reading

    /// The request being looked at.
    func read(_ entry: NetEntry) async {
        let now = changes
        let sides = await open(entry)
        if !Task.isCancelled { keep([(entry.id, sides)], at: now) }
    }

    /// Ahead of being looked at, and for the padlocks of the list.
    func read(_ entries: [NetEntry]) async {
        // Keys and requests come in bursts, and each one starts this again.
        try? await Task.sleep(for: .milliseconds(150))
        let now = changes
        let waiting = Self.waiting(entries.map(\.id), stamps: stamps, ruled: ruled, now: now) { known[$0]?.locked == true }
        let byID = Dictionary(uniqueKeysWithValues: entries.map { ($0.id, $0) })
        var done: [(NetEntry.ID, Sides)] = []
        for entry in waiting.compactMap({ byID[$0] }) {
            if Task.isCancelled { break }
            done.append((entry.id, await open(entry, ifLooks: true)))
            // A few at a time: each time, the list is drawn again.
            if done.count == 25 {
                keep(done, at: now, over: false)
                done = []
            }
        }
        if !done.isEmpty { keep(done, at: now, over: false) }
    }

    /// `over`: also in place of one just as recent, which the request being looked at reads more thoroughly.
    private func keep(_ read: [(NetEntry.ID, Sides)], at now: Int, over: Bool = true) {
        // Rules changed meanwhile, or another session: it will be read again.
        guard now >= ruled else { return }
        let fresh = read.filter { over ? stamps[$0.0] ?? -1 <= now : stamps[$0.0] ?? -1 < now }
        for (id, _) in fresh { stamps[id] = now }
        known.merge(fresh) { $1 }
    }

    /// Which requests to read, latest first: the new ones, all of them after a change of rules, and with one more key only
    /// the latest that are still locked (a response's key is seen after it arrives).
    // ponytail: the last twenty; an older one is read again on opening it.
    nonisolated static func waiting(
        _ ids: [NetEntry.ID], stamps: [NetEntry.ID: Int], ruled: Int, now: Int, locked: (NetEntry.ID) -> Bool
    ) -> [NetEntry.ID] {
        ids.reversed().enumerated().filter { place, id in
            guard let stamp = stamps[id], stamp >= ruled else { return true }
            return stamp < now && place < 20 && locked(id)
        }.map(\.element)
    }

    /// `ifLooks`: without trying the keys on a body that does not look encrypted.
    func open(_ entry: NetEntry, ifLooks: Bool = false) async -> Sides {
        var attempts: [(Decryption.Material, Decryption.Hints)] = []
        for rule in rules where rule.applies(app: entry.app, url: entry.url) {
            if materials[rule.id] == nil {
                let id = rule.id
                materials[id] = await Task.detached { Decryption.Material(pasted: Secret.load(id) ?? "") }.value
            }
            if let material = materials[rule.id] { attempts.append((material, rule.hints)) }
        }
        if let key = Snapshot.key { attempts.append((.init(pasted: key), .init())) }
        if apps.contains(entry.app), !seen.isEmpty { attempts.append((.init(seen: seen), .init())) }
        return await Self.open(entry, attempts, ifLooks: ifLooks)
    }

    nonisolated static func open(_ entry: NetEntry, _ attempts: [(Decryption.Material, Decryption.Hints)], ifLooks: Bool = false) async
        -> Sides
    {
        await Task.detached(priority: .userInitiated) {
            let side = { (body: String) in
                let encrypted = Decryption.looksEncrypted(body)
                let token = !encrypted && Decryption.carriesToken(body)
                if ifLooks, !encrypted, !token { return Side() }
                let tries = attempts.lazy.map { Decryption.open(body, with: $0.0, hints: $0.1) }.filter { !$0.isEmpty }
                return Side(opened: tries.first ?? [], encrypted: encrypted, token: token)
            }
            return Sides(request: side(entry.requestBody), response: side(entry.responseBody))
        }.value
    }
}

/// The other half of `Injected/Keys.m`: keep both in step.
enum Seal {
    static func key() -> SecKey? {
        SecKeyCreateRandomKey([kSecAttrKeyType: kSecAttrKeyTypeECSECPrimeRandom, kSecAttrKeySizeInBits: 256] as CFDictionary, nil)
    }

    static func file(apps: [String], for own: SecKey) -> Data? {
        guard let open = SecKeyCopyPublicKey(own), let bytes = SecKeyCopyExternalRepresentation(open, nil) as Data? else { return nil }
        return try? JSONSerialization.data(withJSONObject: ["apps": apps, "key": bytes.base64EncodedString()])
    }

    /// Its length in one byte, the key and, if the app gave it apart, the IV.
    static func open(_ sealed: String, with own: SecKey) -> Decryption.Raw? {
        let algorithm = SecKeyAlgorithm.eciesEncryptionCofactorVariableIVX963SHA256AESGCM
        guard let data = Data(base64Encoded: sealed), let plain = SecKeyCreateDecryptedData(own, algorithm, data as CFData, nil) as Data?,
            let length = plain.first.map(Int.init), plain.count == length + 1 || plain.count == length + 17
        else { return nil }
        let bytes = [UInt8](plain)
        return .init(data: Data(bytes[1...length]), iv: bytes.count > length + 1 ? Data(bytes[(length + 1)...]) : nil)
    }
}
