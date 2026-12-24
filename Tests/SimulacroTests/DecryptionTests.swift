import CryptoKit
import Foundation
import Security
import XCTest

@testable import Simulacro

/// Every key and text here is made up.
final class DecryptionTests: XCTestCase {
    private let key = Data((1...32).map { UInt8($0) })
    private let plain = #"{"saldo":1250.5,"nombre":"Prueba ñ"}"#

    private func json(_ object: [String: Any]) throws -> String {
        String(decoding: try JSONSerialization.data(withJSONObject: object), as: UTF8.self)
    }
    private func url(_ data: Data) -> String {
        data.base64EncodedString().replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_").replacingOccurrences(
            of: "=", with: "")
    }
    private var pasted: Decryption.Material { .init(pasted: key.base64EncodedString()) }

    func testGCMInEveryOrder() throws {
        let box = try AES.GCM.seal(Data(plain.utf8), using: SymmetricKey(data: key))
        let iv = Data(box.nonce)
        let text = box.ciphertext
        let tag = box.tag
        let bodies: [(Decryption.Order, String)] = [
            (.ivTextTag, try json(["encryptedData": (iv + text + tag).base64EncodedString()])),
            (.ivTagText, try json(["encryptedData": (iv + tag + text).base64EncodedString()])),
            (.textTag, try json(["iv": iv.base64EncodedString(), "encryptedData": (text + tag).base64EncodedString()])),
            (.tagText, try json(["iv": url(iv), "encryptedData": url(tag + text)])),
            (
                .text,
                try json(["iv": iv.base64EncodedString(), "tag": tag.base64EncodedString(), "encryptedData": text.base64EncodedString()])
            ),
        ]
        for (order, body) in bodies {
            XCTAssertTrue(Decryption.looksEncrypted(body), order.rawValue)
            let opened = Decryption.open(body, with: pasted)
            XCTAssertEqual(opened.map(\.text), [plain], order.rawValue)
            XCTAssertEqual(opened.first?.order, order)
            XCTAssertEqual(opened.first?.name, "AES-256-GCM")
            XCTAssertEqual(opened.first?.field, "encryptedData")
            XCTAssertEqual(opened.first?.key, "Base64, 32 bytes")
            XCTAssertEqual(opened.first?.sure, true)
            // Any other key: nothing, never a wrong text.
            XCTAssertEqual(Decryption.open(body, with: .init(pasted: Data(count: 32).base64EncodedString())), [])
        }
    }

    /// Fixing the wrong thing must not read it: it is what the advanced part of a rule is for.
    func testHintsAreObeyed() throws {
        let box = try AES.GCM.seal(Data(plain.utf8), using: SymmetricKey(data: key))
        let body = try json(["a": try XCTUnwrap(box.combined).base64EncodedString()])
        XCTAssertEqual(Decryption.open(body, with: pasted, hints: .init(field: "a", scheme: .gcm, order: .ivTextTag)).count, 1)
        for hints in [Decryption.Hints(field: "b"), .init(scheme: .cbc), .init(order: .ivTagText)] {
            XCTAssertEqual(Decryption.open(body, with: pasted, hints: hints), [])
        }
    }

    func testKeysAreReadHoweverTheyComeWritten() throws {
        let text = "una clave de prueba"
        let hashed = Data(SHA256.hash(data: Data(text.utf8)))
        for (pasted, key) in [
            (key.map { String(format: "%02x", $0) }.joined(), key), ("base64:" + key.base64EncodedString(), key),
            ("  " + url(key) + "\n", key),
            ("0123456789abcdefghijklmnopqrstuv", Data("0123456789abcdefghijklmnopqrstuv".utf8)), (text, hashed),
        ] {
            let body = try XCTUnwrap(try AES.GCM.seal(Data(plain.utf8), using: SymmetricKey(data: key)).combined).base64EncodedString()
            XCTAssertEqual(Decryption.open(body, with: .init(pasted: pasted)).map(\.text), [plain], pasted)
        }
        XCTAssertTrue(Decryption.Material(pasted: "  \n").isEmpty)
    }

    func testCBCAndECB() throws {
        let iv = Data((0..<16).map { UInt8($0 * 7 + 3) })
        let text = try XCTUnwrap(Decryption.aes(key, iv: iv, Data(plain.utf8), encrypting: true))
        let front = try json(["data": (iv + text).base64EncodedString()])
        XCTAssertEqual(Decryption.open(front, with: pasted).first?.text, plain)
        let apart = try json(["data": text.base64EncodedString(), "iv": iv.map { String(format: "%02x", $0) }.joined()])
        XCTAssertEqual(Decryption.open(apart, with: pasted).first?.name, "AES-256-CBC")
        // An IV that never travels: only a rule, or having seen the app use it, can know it.
        let alone = try json(["data": text.base64EncodedString()])
        let half = Decryption.open(alone, with: pasted).first
        XCTAssertNotEqual(half?.text, plain)
        XCTAssertNotEqual(half?.sure, true)
        XCTAssertEqual(Decryption.open(alone, with: pasted, hints: .init(iv: iv)).first?.text, plain)
        XCTAssertEqual(Decryption.open(alone, with: .init(seen: [.init(data: key, iv: iv)])).first?.text, plain)
        let ecb = try XCTUnwrap(Decryption.aes(key, iv: nil, Data("hola, texto suelto".utf8), encrypting: true)).base64EncodedString()
        let opened = Decryption.open(ecb, with: pasted).first
        XCTAssertEqual(opened?.text, "hola, texto suelto")
        XCTAssertEqual(opened?.sure, false)  // no tag and not JSON: said as probable
    }

    /// Random bytes under many keys: without a tag, only what reads as text may be taken for the answer.
    func testNothingIsMadeUp() {
        let keys = (0..<200).map { _ in Decryption.Raw(data: SymmetricKey(size: .bits256).withUnsafeBytes { Data($0) }) }
        for size in [16, 32, 48, 160] {
            let body = Data((0..<size).map { _ in UInt8.random(in: 0...255) }).base64EncodedString()
            XCTAssertEqual(Decryption.open(body, with: .init(seen: keys)), [], "\(size)")
        }
    }

    private func rsa() throws -> (secret: SecKey, open: SecKey) {
        let secret = try XCTUnwrap(
            SecKeyCreateRandomKey([kSecAttrKeyType: kSecAttrKeyTypeRSA, kSecAttrKeySizeInBits: 2048] as CFDictionary, nil))
        return (secret, try XCTUnwrap(SecKeyCopyPublicKey(secret)))
    }

    func testJWE() throws {
        let pair = try rsa()
        let content = Data((0..<64).map { UInt8($0 + 9) })  // A256CBC-HS512: half signs, half encrypts
        let header = url(Data(#"{"alg":"RSA-OAEP-256","enc":"A256CBC-HS512"}"#.utf8))
        let wrapped = try XCTUnwrap(SecKeyCreateEncryptedData(pair.open, .rsaEncryptionOAEPSHA256, content as CFData, nil)) as Data
        let iv = Data(count: 16)
        let text = try XCTUnwrap(Decryption.aes(content.suffix(32), iv: iv, Data(plain.utf8), encrypting: true))
        let length = withUnsafeBytes(of: UInt64(header.utf8.count * 8).bigEndian) { Data($0) }
        let code = HMAC<SHA512>.authenticationCode(
            for: Data(header.utf8) + iv + text + length, using: SymmetricKey(data: content.prefix(32)))
        let token = [header, url(wrapped), url(iv), url(text), url(Data(code).prefix(32))].joined(separator: ".")
        let body = try json(["jwe": token])
        XCTAssertTrue(Decryption.looksEncrypted(body))
        XCTAssertEqual(Decryption.open(body, with: .init(seen: [.init(data: content)])).map(\.text), [plain])

        // The private key, in each of the ways a project keeps it.
        let der = try XCTUnwrap(SecKeyCopyExternalRepresentation(pair.secret, nil)) as Data
        let pem =
            "-----BEGIN RSA PRIVATE KEY-----\n" + der.base64EncodedString(options: .lineLength64Characters)
            + "\n-----END RSA PRIVATE KEY-----"
        for pasted in [pem, der.base64EncodedString(), Data(pem.utf8).base64EncodedString(), pem.replacingOccurrences(of: "\n", with: "")] {
            XCTAssertEqual(Decryption.open(body, with: .init(pasted: pasted)).first?.name, "JWE · RSA-OAEP-256 · A256CBC-HS512")
        }
        let changed = try json(["jwe": token.dropLast(4) + "AAAA"])
        XCTAssertEqual(Decryption.open(changed, with: .init(seen: [.init(data: content)])), [])
    }

    /// A key per message, wrapped with RSA beside it: the shape of a home-made envelope.
    func testHybridEnvelope() throws {
        let pair = try rsa()
        let wrapped = try XCTUnwrap(SecKeyCreateEncryptedData(pair.open, .rsaEncryptionPKCS1, key as CFData, nil)) as Data
        let box = try AES.GCM.seal(Data(plain.utf8), using: SymmetricKey(data: key))
        let body = try json([
            "nonce": Data(box.nonce).base64EncodedString(), "data": (box.ciphertext + box.tag).base64EncodedString(),
            "wrapped": wrapped.base64EncodedString(),
        ])
        XCTAssertTrue(Decryption.looksEncrypted(body))
        XCTAssertEqual(Decryption.open(body, with: .init(seen: [.init(data: Data(count: 32)), .init(data: key)])).map(\.field), ["data"])
        let der = try XCTUnwrap(SecKeyCopyExternalRepresentation(pair.secret, nil)) as Data
        XCTAssertEqual(Decryption.open(body, with: .init(pasted: der.base64EncodedString())).first?.text, plain)
        // Wrapped as text, as some apps do.
        XCTAssertEqual(Decryption.open(body, with: .init(seen: [.init(data: Data(key.base64EncodedString().utf8))])).first?.text, plain)
    }

    func testRNCryptorAndOpenSSL() throws {
        let password = "clave inventada"
        let salts = Data((0..<16).map { UInt8($0) })
        let iv = Data(repeating: 5, count: 16)
        let made = try XCTUnwrap(Decryption.derived(password, salt: salts.prefix(8)))
        let signing = try XCTUnwrap(Decryption.derived(password, salt: salts.suffix(8)))
        let text = try XCTUnwrap(Decryption.aes(made, iv: iv, Data(plain.utf8), encrypting: true))
        let message = Data([3, 1]) + salts + iv + text
        let body = (message + Data(HMAC<SHA256>.authenticationCode(for: message, using: SymmetricKey(data: signing)))).base64EncodedString()
        XCTAssertEqual(Decryption.open(body, with: .init(pasted: password)).first?.name, "RNCryptor")
        XCTAssertEqual(Decryption.open(body, with: .init(pasted: password)).first?.text, plain)
        XCTAssertEqual(Decryption.open(body, with: .init(pasted: "otra")), [])
        XCTAssertEqual(Decryption.open(body, with: .init(seen: [.init(data: made)])).first?.text, plain)

        // printf '{"a":1}' | openssl enc -aes-256-cbc -md md5 -k prueba -base64
        let salted = Decryption.open("U2FsdGVkX1/RfpAGTixnM/XwSmV5/pXJ+BmdvH1LtpY=", with: .init(pasted: "prueba")).first
        XCTAssertEqual(salted?.text, #"{"a":1}"#)
        XCTAssertEqual(salted?.scheme, .openssl)
    }

    func testPlacesInsideABody() throws {
        XCTAssertEqual(Decryption.strings(#"{"a":{"b":["x","y"]},"n":1}"#).map(\.field), ["a.b[0]", "a.b[1]"])
        XCTAssertEqual(Decryption.strings(#""solo""#).map(\.text), ["solo"])
        XCTAssertEqual(Decryption.strings("data=abc%2Bd&iv=12").map(\.text), ["abc+d", "12"])
        // An envelope written in base64 inside the field, as Laravel does.
        let inner = Data(#"{"iv":"AAAA","value":"BBBB","mac":"cc"}"#.utf8).base64EncodedString()
        XCTAssertEqual(Decryption.strings(try json(["p": inner])).map(\.field), ["p.iv", "p.mac", "p.value"])
    }

    func testOrdinaryBodiesAreNotTakenForEncrypted() throws {
        let picture = Data([0x89, 0x50, 0x4E, 0x47] + (0..<200).map { _ in UInt8.random(in: 128...255) }).base64EncodedString()
        for body in [
            "", "{}", plain, #"{"token":"eyJhbGciOiJIUzI1NiJ9.eyJzdWIiOiIxMjM0NTY3ODkwIn0.abcdefghijklmnopqrstuvwxyz0123456789ABCDEFG"}"#,
            "<!DOCTYPE html><html><body>Hola</body></html>", "<40000 binary bytes>", try json(["image": picture]),
            #"{"id":"0f8fad5b-d9cb-469f-a165-70867728950e","name":"A name that is long enough to matter"}"#,
        ] { XCTAssertFalse(Decryption.looksEncrypted(body), body) }
    }

    func testSeveralFieldsTogether() throws {
        let seal = { (text: String) in
            try XCTUnwrap(AES.GCM.seal(Data(text.utf8), using: SymmetricKey(data: self.key)).combined).base64EncodedString()
        }
        let opened = Decryption.open(try json(["uid": try seal("abc"), "body": try seal(plain)]), with: pasted)
        let shown = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(Decryption.text(opened).utf8)) as? [String: Any])
        XCTAssertEqual(shown["uid"] as? String, "abc")
        XCTAssertEqual((shown["body"] as? [String: Any])?["saldo"] as? Double, 1250.5)
    }

    func testKeysFromTheLibraryAreOnlyForThisSimulacro() throws {
        let own = try XCTUnwrap(Seal.key())
        let other = try XCTUnwrap(Seal.key())
        let file = try XCTUnwrap(JSONSerialization.jsonObject(with: XCTUnwrap(Seal.file(apps: ["a.b"], for: own))) as? [String: Any])
        XCTAssertEqual(file["apps"] as? [String], ["a.b"])
        // What the library does with that file (Injected/Keys.m).
        let bytes = try XCTUnwrap(Data(base64Encoded: try XCTUnwrap(file["key"] as? String)))
        let kind = [kSecAttrKeyType: kSecAttrKeyTypeECSECPrimeRandom, kSecAttrKeyClass: kSecAttrKeyClassPublic] as CFDictionary
        let reader = try XCTUnwrap(SecKeyCreateWithData(bytes as CFData, kind, nil))
        let iv = Data(repeating: 9, count: 16)
        for (record, expected) in [(Data([32]) + key, nil), (Data([32]) + key + iv, iv as Data?)] {
            let sealed = try XCTUnwrap(
                SecKeyCreateEncryptedData(reader, .eciesEncryptionCofactorVariableIVX963SHA256AESGCM, record as CFData, nil) as Data?)
            let raw = Seal.open(sealed.base64EncodedString(), with: own)
            XCTAssertEqual(raw?.data, key)
            XCTAssertEqual(raw?.iv, expected)
            XCTAssertNil(Seal.open(sealed.base64EncodedString(), with: other))
        }
    }

    func testRules() throws {
        var rule = DecryptRule(app: "a.b")
        XCTAssertTrue(rule.applies(app: "a.b", url: "https://x.test/pay"))
        XCTAssertFalse(rule.applies(app: "a.c", url: "https://x.test/pay"))
        rule.pattern = "/pay*done"
        XCTAssertFalse(rule.applies(app: "a.b", url: "https://x.test/pay"))
        XCTAssertTrue(rule.applies(app: "a.b", url: "https://x.test/pay/1/done"))
        rule.scheme = .gcm
        rule.iv = "000102030405060708090a0b0c0d0e0f"
        XCTAssertEqual(rule.hints.iv, Data((0..<16).map { UInt8($0) }))
        XCTAssertEqual(try JSONDecoder().decode(DecryptRule.self, from: JSONEncoder().encode(rule)), rule)
        // From another version: what is not known is left to be found out.
        let old = try JSONDecoder().decode(DecryptRule.self, from: Data(#"{"app":"a.b","scheme":"future"}"#.utf8))
        XCTAssertNil(old.scheme)
        XCTAssertTrue(old.on)
    }

    /// Writes one item of its own in the login keychain and takes it away.
    func testTheKeychainKeepsAKey() throws {
        guard ProcessInfo.processInfo.environment["SIMULACRO_TEST_KEYCHAIN"] != nil else { throw XCTSkip("writes in the keychain") }
        let id = UUID()
        defer { Secret.delete(id) }
        XCTAssertNil(Secret.save("primera", for: id))
        XCTAssertNil(Secret.save("clave ñ", for: id))  // again: replaced
        XCTAssertEqual(Secret.load(id), "clave ñ")
        Secret.delete(id)
        XCTAssertNil(Secret.load(id))
    }

    /// With an app that encrypts, run in a simulator with a copy of the library whose files are at `SIMULACRO_TEST_KEYS`
    /// and its session is `SIMULACRO_TEST_SESSION`: every body it sends has to be read (NOTAS.md, "Cuerpos cifrados").
    func testReadsWhatARealAppEncrypts() async throws {
        let environment = ProcessInfo.processInfo.environment
        guard let path = environment["SIMULACRO_TEST_KEYS"], let session = environment["SIMULACRO_TEST_SESSION"] else {
            throw XCTSkip("needs an app that encrypts")
        }
        let own = try XCTUnwrap(Seal.key())
        try SharedFile.write(
            try XCTUnwrap(Seal.file(apps: ["dev.renes.simulacro.testapp", "dev.renes.simulacro.testbench"], for: own)), to: path)
        defer { unlink(path) }
        var seen: [Decryption.Raw] = []
        var entries: [NetEntry] = []
        for _ in 0..<80 where entries.count < 9 {
            lutimes(path, nil)
            try await Task.sleep(for: .milliseconds(500))
            let lines = try Data(contentsOf: URL(fileURLWithPath: session)).split(separator: 10)
            seen = lines.compactMap { try? JSONDecoder().decode(Decryptor.Sealed.self, from: Data($0)) }
                .compactMap { Seal.open($0.sealed, with: own) }
            entries = lines.compactMap { try? JSONDecoder().decode(NetEntry.self, from: Data($0)) }
        }
        XCTAssertEqual(entries.count, 9)
        for entry in entries {
            var sides = await Decryptor.open(entry, [(.init(seen: seen), .init())])
            if entry.url.contains("kind=fixed") {  // the app never uses that key: only pasted
                XCTAssertTrue(sides.request.opened.isEmpty && sides.response.opened.isEmpty)
                sides = await Decryptor.open(entry, [(.init(pasted: "AQIDBAUGBwgJCgsMDQ4PEBESExQVFhcYGRobHB0eHyA="), .init())])
            }
            print(
                "KIND", entry.query.first?.value ?? "", sides.request.opened.first?.name ?? "NOT READ",
                sides.response.opened.first?.text ?? "NOT READ")
            for side in [sides.request, sides.response] {
                XCTAssertTrue(side.encrypted)
                XCTAssertTrue(Decryption.text(side.opened).contains("0000-TEST"), entry.url)
            }
        }
    }

    func testReadsAheadOnlyWhatCanHaveChanged() {
        let ids = (0..<30).map { _ in UUID() }
        let all = Dictionary(uniqueKeysWithValues: ids.map { ($0, 5) })
        func waiting(_ stamps: [UUID: Int], ruled: Int, now: Int, locked: Set<UUID> = []) -> [UUID] {
            Decryptor.waiting(ids, stamps: stamps, ruled: ruled, now: now) { locked.contains($0) }
        }
        XCTAssertEqual(waiting([:], ruled: 0, now: 0), ids.reversed(), "None read yet: all, latest first")
        XCTAssertEqual(waiting(all, ruled: 5, now: 5, locked: Set(ids)), [], "Nothing new")
        XCTAssertEqual(waiting(all, ruled: 6, now: 6).count, 30, "The rules changed")
        XCTAssertEqual(waiting(all, ruled: 0, now: 6, locked: [ids[29], ids[0]]), [ids[29]], "One more key: only the latest locked ones")
    }

    func testPadlockOfARequest() {
        let read = Decryption.Opened(text: "{}", field: "", scheme: .gcm, order: nil, name: "", key: "", sure: true)
        let open = Decryptor.Side(opened: [read], encrypted: true)
        let shut = Decryptor.Side(encrypted: true)
        XCTAssertNil(Decryptor.Sides().locked)
        XCTAssertEqual(Decryptor.Sides(request: open).locked, false)
        XCTAssertEqual(Decryptor.Sides(request: open, response: shut).locked, true, "One side still cannot be read")
    }

    /// Going back to a request showed its encrypted body until it was read again.
    @MainActor func testKeepsWhatItReadUntilTheSessionChanges() async throws {
        let line =
            #"{"app":"a","method":"POST","url":"https://a.b/c","time":1,"status":200,"ms":1,"requestHeaders":{},"requestBody":"","#
            + #""responseHeaders":{},"responseBody":"{\"data\":\"\#(Data((0..<64).map { UInt8(255 - $0) }).base64EncodedString())\"}","error":""}"#
        let entry = try JSONDecoder().decode(NetEntry.self, from: Data(line.utf8))
        let decryptor = Decryptor()
        await decryptor.read([entry])
        XCTAssertEqual(decryptor.known[entry.id]?.locked, true)
        decryptor.forget()
        XCTAssertNil(decryptor.known[entry.id])
    }
}
