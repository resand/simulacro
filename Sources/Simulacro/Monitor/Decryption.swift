import CommonCrypto
import CryptoKit
import Foundation
import Security

/// Reads the bodies an app encrypts by itself, on top of TLS. Nobody says how each app does it: given a key, the usual
/// ways of laying out a message are tried, and the ones that carry a tag (GCM, JWE, RNCryptor) say which is right.
enum Decryption {
    enum Scheme: String, Codable, CaseIterable, Sendable {
        case gcm, chacha, cbc, ecb, jwe, rncryptor, openssl

        /// Technical names, the same in every language.
        var name: String {
            switch self {
            case .gcm: "AES-GCM"
            case .chacha: "ChaCha20-Poly1305"
            case .cbc: "AES-CBC"
            case .ecb: "AES-ECB"
            case .jwe: "JWE"
            case .rncryptor: "RNCryptor"
            case .openssl: "OpenSSL (Salted__)"
            }
        }
    }

    /// How the pieces of a message come: the IV in front of the text or somewhere else, and where the tag is, if any.
    enum Order: String, Codable, CaseIterable, Sendable {
        case ivTextTag, ivTagText, textTag, tagText, text
        var ivInFront: Bool { self == .ivTextTag || self == .ivTagText }
    }

    /// What a rule fixes; what it leaves out is tried.
    struct Hints: Sendable {
        var field = ""
        var scheme: Scheme?
        var order: Order?
        var iv: Data?
    }

    /// A body, or one field of it, read.
    struct Opened: Equatable, Sendable {
        let text: String
        let field: String  // empty: the whole body
        let scheme: Scheme
        let order: Order?
        let name: String  // "AES-256-GCM"
        let key: String  // how the key was read: "Base64, 32 bytes"; empty for one the app used
        let sure: Bool  // it carried a tag that matches, or what came out is JSON
    }

    // MARK: Keys

    struct Raw: Sendable {
        let data: Data
        var how = ""
        var iv: Data?
    }

    /// Everything a pasted key can mean, or the keys an app was seen using.
    struct Material: @unchecked Sendable {  // `SecKey` is immutable
        var raws: [Raw] = []
        var password: String?
        var rsa: SecKey?
        var isEmpty: Bool { raws.isEmpty && password == nil && rsa == nil }

        /// The keys an app was seen using, the latest first: a message usually has its own.
        init(seen: [Raw]) { raws = seen.reversed().flatMap { [$0] + Self.nested($0) } }

        init(pasted: String) {
            let text = pasted.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty else { return }
            password = text
            rsa = Self.privateKey(text)
            if rsa != nil { return }
            let sizes = [16, 24, 32, 48, 64]
            var bare = text
            for prefix in ["base64:", "hex:", "0x"] where bare.lowercased().hasPrefix(prefix) {
                bare = String(bare.dropFirst(prefix.count))
            }
            if let data = Decryption.hex(bare), sizes.contains(data.count) { raws.append(Raw(data: data, how: "Hex, \(data.count) bytes")) }
            if let data = Decryption.base64(bare), sizes.contains(data.count) {
                raws.append(Raw(data: data, how: "Base64, \(data.count) bytes"))
            }
            let plain = Data(text.utf8)
            if sizes.contains(plain.count) { raws.append(Raw(data: plain, how: "Text, \(plain.count) bytes")) }
            raws.append(Raw(data: Data(SHA256.hash(data: plain)), how: "SHA-256 of the text"))
            raws.append(Raw(data: Data(Insecure.MD5.hash(data: plain)), how: "MD5 of the text"))
        }

        /// Some apps wrap the key already written as text.
        private static func nested(_ raw: Raw) -> [Raw] {
            guard let text = String(data: raw.data, encoding: .utf8) else { return [] }
            return [Decryption.hex(text), Decryption.base64(text)].compactMap { $0 }
                .filter { [16, 24, 32, 48, 64].contains($0.count) }.map { Raw(data: $0, how: raw.how, iv: raw.iv) }
        }

        /// PEM, its base64, or that written in base64 once more, which is how it travels in a settings file.
        private static func privateKey(_ text: String, depth: Int = 0) -> SecKey? {
            let body = text.replacingOccurrences(of: "-----[A-Z ]+-----", with: "", options: .regularExpression)
            guard depth < 3, body.count > 200, let der = Decryption.base64(body.filter { !$0.isWhitespace }) else { return nil }
            guard der.first == 0x30 else { return String(data: der, encoding: .utf8).flatMap { privateKey($0, depth: depth + 1) } }
            // PKCS#8 is the same key behind a fixed 26-byte header; macOS only takes it bare.
            for bytes in [der, der.dropFirst(26)] {
                let kind = [kSecAttrKeyType: kSecAttrKeyTypeRSA, kSecAttrKeyClass: kSecAttrKeyClassPrivate] as CFDictionary
                if let key = SecKeyCreateWithData(Data(bytes) as CFData, kind, nil) { return key }
            }
            return nil
        }
    }

    // MARK: Finding what is encrypted

    /// A piece of a body that decodes to bytes, with its place in the JSON ("data.items[0]").
    struct Blob: Sendable {
        let field: String
        let text: String
        let data: Data
    }

    static func hex(_ text: String) -> Data? {
        guard text.count >= 2, text.count % 2 == 0, text.utf8.allSatisfy({ isxdigit(Int32($0)) != 0 }) else { return nil }
        let digits = Array(text)
        return Data(stride(from: 0, to: digits.count, by: 2).compactMap { UInt8(String(digits[$0...$0 + 1]), radix: 16) })
    }

    /// Standard or URL-safe, with or without its padding.
    static func base64(_ text: String) -> Data? {
        var plain = text.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
            .replacingOccurrences(of: "\r", with: "").replacingOccurrences(of: "\n", with: "")
        while plain.hasSuffix("=") { plain.removeLast() }
        guard !plain.isEmpty, plain.count % 4 != 1 else { return nil }
        return Data(base64Encoded: plain + String(repeating: "=", count: (4 - plain.count % 4) % 4))
    }

    /// The texts of a body and where each one is. A text that is JSON itself, in base64 or not, is looked into.
    static func strings(_ body: String, depth: Int = 0) -> [(field: String, text: String)] {
        let text = body.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let json = try? JSONSerialization.jsonObject(with: Data(text.utf8), options: .fragmentsAllowed) else {
            // A form: `data=…&iv=…`. Base64 also ends in "=", so what decodes whole is not one.
            if depth == 0, base64(text) == nil, text.contains("="), !text.contains(where: \.isWhitespace) {
                var form = URLComponents()
                form.percentEncodedQuery =
                    text.unicodeScalars.allSatisfy(\.isASCII) ? text.addingPercentEncoding(withAllowedCharacters: formed) : nil
                let items = (form.queryItems ?? []).compactMap { item in item.value.map { (field: item.name, text: $0) } }
                if !items.isEmpty { return items }
            }
            return text.isEmpty ? [] : [("", text)]
        }
        var found: [(field: String, text: String)] = []
        func walk(_ value: Any, _ place: String) {
            guard found.count < 2000 else { return }
            switch value {
            case let object as [String: Any]:
                for key in object.keys.sorted() { walk(object[key] as Any, place.isEmpty ? key : place + "." + key) }
            case let list as [Any]: for (index, item) in list.enumerated() { walk(item, place + "[\(index)]") }
            case let text as String:
                let inside = text.hasPrefix("{") ? text : text.count > 24 ? base64(text).flatMap { String(data: $0, encoding: .utf8) } : nil
                if depth < 2, let inside, inside.hasPrefix("{"), inside.hasSuffix("}") {
                    found += strings(inside, depth: depth + 1).map {
                        (place.isEmpty ? $0.field : place + "." + $0.field, $0.text)
                    }
                } else {
                    found.append((place, text))
                }
            default: break
            }
        }
        walk(json, "")
        return found
    }
    private static let formed = CharacterSet.urlQueryAllowed.union(CharacterSet(charactersIn: "%"))

    static func blobs(_ body: String) -> [Blob] {
        strings(body).flatMap { item in
            [hex(item.text), base64(item.text)].compactMap { $0 }.map { Blob(field: item.field, text: item.text, data: $0) }
        }
    }

    private static func isJWE(_ text: String) -> Bool {
        let parts = text.split(separator: ".", omittingEmptySubsequences: false)
        return parts.count == 5 && header(String(parts[0]))?["enc"] != nil
    }
    private static func header(_ text: String) -> [String: Any]? {
        base64(text).flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
    }

    /// Whether a body is worth offering to decrypt: most of it is bytes that say nothing by themselves. A picture or a
    /// compressed file, which begin in a known way, are not. Nor is a body that can be read and carries an encrypted token.
    static func looksEncrypted(_ body: String) -> Bool {
        guard body.utf8.count >= 24, NetEntry.whole(body) else { return false }
        let texts = strings(body)
        let known: [[UInt8]] = [
            [0xFF, 0xD8, 0xFF], [0x89, 0x50, 0x4E, 0x47], [0x1F, 0x8B], [0x50, 0x4B, 0x03], [0x25, 0x50, 0x44, 0x46], [0x47, 0x49, 0x46],
        ]
        let opaque = texts.filter { item in
            if isJWE(item.text) { return true }
            guard item.text.utf8.count >= 24, let data = hex(item.text) ?? base64(item.text), data.count >= 16 else { return false }
            return String(data: data, encoding: .utf8) == nil && !known.contains { data.starts(with: $0) }
        }
        return opaque.reduce(0) { $0 + $1.text.utf8.count } * 2 >= body.utf8.count
    }

    /// Whether a field of it is an encrypted token, however little of the body it is: a key can be tried on it.
    static func carriesToken(_ body: String) -> Bool { NetEntry.whole(body) && strings(body).contains { isJWE($0.text) } }

    // MARK: Opening

    /// The fields of a body that the key reads; none if it reads nothing.
    // ponytail: the eight longest pieces and six candidates for the IV; a body with more encrypted fields shows those.
    static func open(_ body: String, with material: Material, hints: Hints = Hints()) -> [Opened] {
        guard !material.isEmpty, NetEntry.whole(body) else { return [] }
        let texts = strings(body)
        var found: [Opened] = []
        func wants(_ scheme: Scheme) -> Bool { hints.scheme == nil || hints.scheme == scheme }

        if wants(.jwe) {
            for item in texts where (hints.field.isEmpty || hints.field == item.field) && isJWE(item.text) {
                if let opened = openJWE(item.text, field: item.field, material) { found.append(opened) }
            }
        }
        let all = blobs(body)
        var material = material
        // A private key does not open the body but the key that travels beside it.
        if let rsa = material.rsa {
            for blob in all where blob.data.count == SecKeyGetBlockSize(rsa) {
                for algorithm in [SecKeyAlgorithm.rsaEncryptionOAEPSHA256, .rsaEncryptionOAEPSHA1, .rsaEncryptionPKCS1] {
                    guard let key = SecKeyCreateDecryptedData(rsa, algorithm, blob.data as CFData, nil) as Data? else { continue }
                    material.raws += Material(seen: [Raw(data: key, how: "RSA")]).raws
                }
            }
        }
        let short = all.filter { $0.data.count == 12 || $0.data.count == 16 }.prefix(6)
        let messages = all.filter { ($0.data.count >= 16) && (hints.field.isEmpty || hints.field == $0.field) }
            .sorted { $0.data.count > $1.data.count }.prefix(8)
        for blob in messages where !found.contains(where: { $0.field == blob.field }) {
            let ivs = (hints.iv.map { [$0] } ?? []) + short.filter { $0.field != blob.field }.map(\.data)
            let tags = short.filter { $0.field != blob.field && $0.data.count == 16 }.map(\.data)
            if let opened = open(blob, material, ivs: ivs, tags: tags, hints: hints) { found.append(opened) }
        }
        return found
    }

    private static func open(_ blob: Blob, _ material: Material, ivs: [Data], tags: [Data], hints: Hints) -> Opened? {
        func wants(_ scheme: Scheme) -> Bool { hints.scheme == nil || hints.scheme == scheme }
        func result(_ data: Data, _ scheme: Scheme, _ order: Order?, _ name: String, _ key: String, sure: Bool) -> Opened {
            Opened(text: readable(data), field: blob.field, scheme: scheme, order: order, name: name, key: key, sure: sure)
        }
        let data = blob.data
        if let password = material.password {
            if wants(.rncryptor), let plain = openRNCryptor(data, password: password) {
                return result(plain, .rncryptor, nil, "RNCryptor", "Password", sure: true)
            }
            if wants(.openssl), let plain = openSalted(data, password: password), let text = printable(plain) {
                return result(plain, .openssl, nil, "AES-256-CBC · OpenSSL", "Password", sure: isJSON(text))
            }
        }
        // Tags first: the only ones that cannot be wrong.
        for raw in material.raws where [16, 24, 32].contains(raw.data.count) {
            for scheme in [Scheme.gcm, .chacha] where wants(scheme) && (scheme == .gcm || raw.data.count == 32) {
                for order in Order.allCases where hints.order == nil || hints.order == order {
                    for (iv, text, tag) in pieces(data, order, ivs: ivs + (raw.iv.map { [$0] } ?? []), tags: tags) {
                        guard let plain = authenticated(scheme, raw.data, iv, text, tag) else { continue }
                        let name = scheme == .gcm ? "AES-\(raw.data.count * 8)-GCM" : scheme.name
                        return result(plain, scheme, order, name, raw.how, sure: true)
                    }
                }
            }
        }
        for raw in material.raws where [16, 24, 32].contains(raw.data.count) {
            let size = raw.data.count * 8
            // Its key is new in each message when it comes from a password: what the app used opens it all the same.
            if wants(.rncryptor), let (iv, text) = rnCryptorText(data), let plain = aes(raw.data, iv: iv, text),
                let words = printable(plain)
            {
                return result(plain, .rncryptor, nil, "RNCryptor", raw.how, sure: isJSON(words))
            }
            if wants(.cbc) {
                // The IV that is known goes first: taken as the front of the message, sixteen bytes would be lost unnoticed.
                var tries: [(Order, Data, Data)] = []
                if hints.order?.ivInFront != true {
                    for iv in (raw.iv.map { [$0] } ?? []) + ivs where iv.count == 16 { tries.append((.text, iv, data)) }
                }
                if hints.order?.ivInFront != false, data.count >= 32 { tries.append((.ivTextTag, data.prefix(16), data.dropFirst(16))) }
                if hints.order?.ivInFront != true { tries.append((.text, Data(count: 16), data)) }
                for (order, iv, text) in tries {
                    guard let plain = aes(raw.data, iv: iv, text), let words = printable(plain) else { continue }
                    return result(plain, .cbc, order, "AES-\(size)-CBC", raw.how, sure: isJSON(words))
                }
            }
            if wants(.ecb), let plain = aes(raw.data, iv: nil, data), let words = printable(plain) {
                return result(plain, .ecb, .text, "AES-\(size)-ECB", raw.how, sure: isJSON(words))
            }
        }
        return nil
    }

    /// The ways of cutting a message in IV, text and tag for one order.
    private static func pieces(_ data: Data, _ order: Order, ivs: [Data], tags: [Data]) -> [(Data, Data, Data)] {
        let outside = ivs.filter { $0.count >= 12 }
        switch order {
        case .ivTextTag:
            return [12, 16].filter { data.count >= $0 + 16 }.map { (data.prefix($0), data.dropFirst($0).dropLast(16), data.suffix(16)) }
        case .ivTagText:
            return [12, 16].filter { data.count >= $0 + 16 }.map {
                (data.prefix($0), data.dropFirst($0 + 16), data.dropFirst($0).prefix(16))
            }
        case .textTag: return data.count < 16 ? [] : outside.map { ($0, data.dropLast(16), data.suffix(16)) }
        case .tagText: return data.count < 16 ? [] : outside.map { ($0, data.dropFirst(16), data.prefix(16)) }
        case .text: return outside.flatMap { iv in tags.filter { $0 != iv }.map { (iv, data, $0) } }
        }
    }

    private static func authenticated(_ scheme: Scheme, _ key: Data, _ iv: Data, _ text: Data, _ tag: Data, about: Data = Data()) -> Data? {
        let key = SymmetricKey(data: key)
        if scheme == .chacha {
            guard iv.count == 12, let nonce = try? ChaChaPoly.Nonce(data: iv),
                let box = try? ChaChaPoly.SealedBox(nonce: nonce, ciphertext: text, tag: tag)
            else { return nil }
            return try? ChaChaPoly.open(box, using: key, authenticating: about)
        }
        guard let nonce = try? AES.GCM.Nonce(data: iv), let box = try? AES.GCM.SealedBox(nonce: nonce, ciphertext: text, tag: tag) else {
            return nil
        }
        return try? AES.GCM.open(box, using: key, authenticating: about)
    }

    /// AES-CBC, or ECB without an IV, both with the usual padding.
    static func aes(_ key: Data, iv: Data?, _ text: Data, encrypting: Bool = false) -> Data? {
        guard encrypting || (!text.isEmpty && text.count % 16 == 0) else { return nil }
        let key = Data(key)
        let text = Data(text)
        let iv = iv.map { Data($0) }
        var out = Data(count: text.count + 16)
        let room = out.count
        var written = 0
        let options = CCOptions((encrypting ? kCCOptionPKCS7Padding : 0) | (iv == nil ? kCCOptionECBMode : 0))
        let status = out.withUnsafeMutableBytes { out in
            key.withUnsafeBytes { key in
                text.withUnsafeBytes { text in
                    (iv ?? Data(count: 16)).withUnsafeBytes { iv in
                        CCCrypt(
                            CCOperation(encrypting ? kCCEncrypt : kCCDecrypt), CCAlgorithm(kCCAlgorithmAES), options, key.baseAddress,
                            key.count,
                            iv.baseAddress, text.baseAddress, text.count, out.baseAddress, room, &written)
                    }
                }
            }
        }
        guard status == kCCSuccess else { return nil }
        if encrypting { return out.prefix(written) }
        // Checked here: CommonCrypto looks at the last byte alone, and one wrong key in sixteen would pass.
        let padding = Int(out[written - 1])
        guard (1...16).contains(padding), out[(written - padding)..<written].allSatisfy({ $0 == UInt8(padding) }) else { return nil }
        return out.prefix(written - padding)
    }

    // MARK: Known envelopes

    private static func openJWE(_ text: String, field: String, _ material: Material) -> Opened? {
        let parts = text.split(separator: ".", omittingEmptySubsequences: false).map(String.init)
        let bytes = parts.map { base64($0) ?? Data() }
        guard let header = header(parts[0]), let enc = header["enc"] as? String else { return nil }
        let alg = header["alg"] as? String ?? ""
        var keys = material.raws
        if let rsa = material.rsa {
            let algorithms: [String: SecKeyAlgorithm] = [
                "RSA-OAEP": .rsaEncryptionOAEPSHA1, "RSA-OAEP-256": .rsaEncryptionOAEPSHA256, "RSA-OAEP-384": .rsaEncryptionOAEPSHA384,
                "RSA-OAEP-512": .rsaEncryptionOAEPSHA512, "RSA1_5": .rsaEncryptionPKCS1,
            ]
            if let algorithm = algorithms[alg], let key = SecKeyCreateDecryptedData(rsa, algorithm, bytes[1] as CFData, nil) as Data? {
                keys.insert(Raw(data: key, how: "RSA"), at: 0)
            }
        }
        if alg.hasSuffix("KW") {
            for raw in material.raws where [16, 24, 32].contains(raw.data.count) {
                guard let key = try? AES.KeyWrap.unwrap(bytes[1], using: SymmetricKey(data: raw.data)) else { continue }
                keys.insert(Raw(data: key.withUnsafeBytes { Data($0) }, how: raw.how), at: 0)
            }
        }
        let about = Data(parts[0].utf8)
        for raw in keys {
            var plain: Data?
            if enc.hasSuffix("GCM") {
                plain =
                    [16, 24, 32].contains(raw.data.count) ? authenticated(.gcm, raw.data, bytes[2], bytes[3], bytes[4], about: about) : nil
            } else {
                // The first half of the key signs and the second one encrypts (RFC 7518, 5.2).
                let half = raw.data.count / 2
                guard [16, 24, 32].contains(half), bytes[4].count == half else { continue }
                let mac = SymmetricKey(data: raw.data.prefix(half))
                let length = withUnsafeBytes(of: UInt64(about.count * 8).bigEndian) { Data($0) }
                let signed = about + bytes[2] + bytes[3] + length
                let code =
                    half == 16
                    ? Data(HMAC<SHA256>.authenticationCode(for: signed, using: mac))
                    : half == 24
                        ? Data(HMAC<SHA384>.authenticationCode(for: signed, using: mac))
                        : Data(HMAC<SHA512>.authenticationCode(for: signed, using: mac))
                guard code.prefix(half) == bytes[4] else { continue }
                plain = aes(raw.data.suffix(half), iv: bytes[2], bytes[3])
            }
            guard var plain else { continue }
            if header["zip"] as? String == "DEF" { plain = (try? (plain as NSData).decompressed(using: .zlib) as Data) ?? plain }
            return Opened(
                text: readable(plain), field: field, scheme: .jwe, order: nil, name: "JWE · \(alg) · \(enc)", key: raw.how, sure: true)
        }
        return nil
    }

    /// Version 3: version, options, two salts of 8, IV, text and a signature of 32.
    private static func rnCryptorText(_ data: Data) -> (iv: Data, text: Data)? {
        let bytes = Data(data)
        guard bytes.count >= 66, bytes[0] == 3, bytes[1] <= 1 else { return nil }
        let start = bytes[1] == 1 ? 18 : 2
        return bytes.count >= start + 64 ? (bytes[start..<start + 16], bytes[(start + 16)...].dropLast(32)) : nil
    }

    private static func openRNCryptor(_ data: Data, password: String) -> Data? {
        let data = Data(data)
        guard let (iv, text) = rnCryptorText(data), data[1] == 1, let signing = derived(password, salt: data[10..<18]) else { return nil }
        let code = Data(HMAC<SHA256>.authenticationCode(for: data.dropLast(32), using: SymmetricKey(data: signing)))
        guard code == data.suffix(32), let key = derived(password, salt: data[2..<10]) else { return nil }
        return aes(key, iv: iv, text)
    }

    static func derived(_ password: String, salt: Data) -> Data? {
        let salt = [UInt8](salt)
        var key = [UInt8](repeating: 0, count: 32)
        let status = CCKeyDerivationPBKDF(
            CCPBKDFAlgorithm(kCCPBKDF2), password, password.utf8.count, salt, salt.count, CCPseudoRandomAlgorithm(kCCPRFHmacAlgSHA1),
            10_000, &key, 32)
        return status == kCCSuccess ? Data(key) : nil
    }

    /// What OpenSSL and CryptoJS write when given a password: "Salted__", the salt and the text.
    private static func openSalted(_ data: Data, password: String) -> Data? {
        let data = Data(data)
        guard data.count >= 32, data.starts(with: Data("Salted__".utf8)) else { return nil }
        var made = Data()
        var last = Data()
        while made.count < 48 {
            last = Data(Insecure.MD5.hash(data: last + Data(password.utf8) + data[8..<16]))
            made += last
        }
        return aes(made.prefix(32), iv: made[32..<48], data.dropFirst(16))
    }

    // MARK: What came out

    /// Text with no control characters: with a wrong key nothing like that comes out.
    private static func printable(_ data: Data) -> String? {
        guard !data.isEmpty, let text = String(data: data, encoding: .utf8) else { return nil }
        return text.unicodeScalars.contains { $0.value < 32 && ![9, 10, 13].contains($0.value) } ? nil : text
    }

    private static func isJSON(_ text: String) -> Bool {
        (text.hasPrefix("{") || text.hasPrefix("[")) && (try? JSONSerialization.jsonObject(with: Data(text.utf8))) != nil
    }

    private static func readable(_ data: Data) -> String { String(data: data, encoding: .utf8) ?? "<\(data.count) binary bytes>" }

    /// One body to show: the text of its only encrypted field or, with several, each one under its place.
    static func text(_ opened: [Opened]) -> String {
        guard Set(opened.map(\.text)).count > 1 else { return opened.first?.text ?? "" }
        let fields = opened.map { item in
            (item.field, (try? JSONSerialization.jsonObject(with: Data(item.text.utf8), options: .fragmentsAllowed)) ?? item.text)
        }
        let object = Dictionary(fields) { first, _ in first }
        return (try? JSONSerialization.data(withJSONObject: object)).map { String(decoding: $0, as: UTF8.self) } ?? opened[0].text
    }
}
