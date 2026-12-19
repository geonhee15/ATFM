import CryptoKit
import Foundation
import Security

/// Just enough DER to write one certificate and to find the public key in another.
enum DER {
    static func length(_ count: Int) -> [UInt8] {
        if count < 0x80 { return [UInt8(count)] }
        var bytes: [UInt8] = []
        var left = count
        while left > 0 {
            bytes.insert(UInt8(left & 0xff), at: 0)
            left >>= 8
        }
        return [0x80 | UInt8(bytes.count)] + bytes
    }

    static func element(_ tag: UInt8, _ content: [UInt8]) -> [UInt8] { [tag] + length(content.count) + content }
    static func sequence(_ parts: [UInt8]...) -> [UInt8] { element(0x30, parts.flatMap { $0 }) }
    static func set(_ parts: [UInt8]...) -> [UInt8] { element(0x31, parts.flatMap { $0 }) }
    static func oid(_ bytes: [UInt8]) -> [UInt8] { element(0x06, bytes) }
    static func text(_ string: String) -> [UInt8] { element(0x0c, Array(string.utf8)) }
    static func bits(_ bytes: [UInt8]) -> [UInt8] { element(0x03, [0] + bytes) }

    /// A positive whole number.
    static func integer(_ bytes: [UInt8]) -> [UInt8] {
        var bytes = bytes
        while bytes.count > 1, bytes[0] == 0, bytes[1] & 0x80 == 0 { bytes.removeFirst() }
        if (bytes.first ?? 0) & 0x80 != 0 { bytes.insert(0, at: 0) }
        return element(0x02, bytes)
    }

    static func time(_ date: Date) -> [UInt8] {
        let format = DateFormatter()
        format.locale = Locale(identifier: "en_US_POSIX")
        format.timeZone = TimeZone(identifier: "UTC")
        format.dateFormat = "yyMMddHHmmss'Z'"
        return element(0x17, Array(format.string(from: date).utf8))
    }

    /// The element that starts at `offset`: its tag, where what is in it lies, and where the next one starts.
    static func read(_ bytes: [UInt8], at offset: Int) -> (tag: UInt8, content: Range<Int>, end: Int)? {
        guard offset >= 0, offset + 2 <= bytes.count else { return nil }
        var index = offset + 1
        var length = Int(bytes[index])
        index += 1
        if length & 0x80 != 0 {
            let count = length & 0x7f
            guard count >= 1, count <= 4, index + count <= bytes.count else { return nil }
            length = 0
            for _ in 0..<count {
                length = length << 8 | Int(bytes[index])
                index += 1
            }
        }
        guard index + length <= bytes.count else { return nil }
        return (bytes[offset], index..<(index + length), index + length)
    }

    /// The public key of a certificate with everything that says what kind of key it is (SubjectPublicKeyInfo),
    /// byte for byte as it stands in the certificate.
    static func publicKeyInfo(ofCertificate certificate: Data) -> Data? {
        let bytes = Array(certificate)
        guard let whole = read(bytes, at: 0), whole.tag == 0x30, let body = read(bytes, at: whole.content.lowerBound), body.tag == 0x30 else { return nil }
        var offset = body.content.lowerBound
        var field = 0                     // serial, algorithm, issuer, validity, subject, key
        while offset < body.content.upperBound, let item = read(bytes, at: offset) {
            if field == 0, item.tag == 0xa0 {         // the version, which only newer certificates carry
                offset = item.end
                continue
            }
            if field == 5 { return item.tag == 0x30 ? Data(bytes[offset..<item.end]) : nil }
            field += 1
            offset = item.end
        }
        return nil
    }
}

/// Who this Mac is to a phone: an id, a key that never leaves the Mac, and a certificate made from the two.
/// Paired phones remember the certificate, so it is made once and kept.
final class PhoneKeys {
    let deviceID: String
    let certificate: Data
    let publicKeyInfo: Data
    let identity: SecIdentity

    private init(deviceID: String, certificate: Data, publicKeyInfo: Data, identity: SecIdentity) {
        self.deviceID = deviceID
        self.certificate = certificate
        self.publicKeyInfo = publicKeyInfo
        self.identity = identity
    }

    private static let keyKind: [String: Any] = [kSecAttrKeyType as String: kSecAttrKeyTypeECSECPrimeRandom, kSecAttrKeySizeInBits as String: 256]

    /// What is kept in `directory`, or a new id, key and certificate (`isNew`: every phone has to pair again).
    static func load(directory: URL) -> (keys: PhoneKeys, isNew: Bool)? {
        let file = directory.appendingPathComponent("identity.json")
        if let data = try? Data(contentsOf: file), let kept = try? JSONDecoder().decode(Kept.self, from: data),
           let raw = Data(base64Encoded: kept.key), let certificate = Data(base64Encoded: kept.certificate),
           let keys = make(deviceID: kept.deviceId, rawKey: raw, certificate: certificate) {
            return (keys, false)
        }
        guard let key = SecKeyCreateRandomKey(keyKind as CFDictionary, nil), let raw = SecKeyCopyExternalRepresentation(key, nil) as Data? else { return nil }
        let deviceID = UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased()
        guard let certificate = makeCertificate(deviceID: deviceID, key: key), let keys = make(deviceID: deviceID, rawKey: raw, certificate: certificate) else { return nil }
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        if let data = try? JSONEncoder().encode(Kept(deviceId: deviceID, key: raw.base64EncodedString(), certificate: certificate.base64EncodedString())) {
            try? data.write(to: file, options: .atomic)
            try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
        }
        return (keys, true)
    }

    private struct Kept: Codable {
        var deviceId: String
        var key: String
        var certificate: String
    }

    private static func make(deviceID: String, rawKey: Data, certificate: Data) -> PhoneKeys? {
        var kind = keyKind
        kind[kSecAttrKeyClass as String] = kSecAttrKeyClassPrivate
        guard PhoneWho.isValid(id: deviceID), let key = SecKeyCreateWithData(rawKey as CFData, kind as CFDictionary, nil),
              let parsed = SecCertificateCreateWithData(nil, certificate as CFData), let info = DER.publicKeyInfo(ofCertificate: certificate),
              let identity = makeIdentity(certificate: parsed, key: key) else { return nil }
        return PhoneKeys(deviceID: deviceID, certificate: certificate, publicKeyInfo: info, identity: identity)
    }

    /// A certificate signed with its own key, the device id as its name — what every KDE Connect device carries.
    static func makeCertificate(deviceID: String, key: SecKey, now: Date = Date()) -> Data? {
        guard let publicKey = SecKeyCopyPublicKey(key), let point = SecKeyCopyExternalRepresentation(publicKey, nil) as Data? else { return nil }
        let keyInfo = DER.sequence(DER.sequence(DER.oid([0x2a, 0x86, 0x48, 0xce, 0x3d, 0x02, 0x01]), DER.oid([0x2a, 0x86, 0x48, 0xce, 0x3d, 0x03, 0x01, 0x07])), DER.bits(Array(point)))
        let name = DER.sequence(DER.set(DER.sequence(DER.oid([0x55, 0x04, 0x0a]), DER.text("KDE"))),
                                DER.set(DER.sequence(DER.oid([0x55, 0x04, 0x0b]), DER.text("KDE Connect"))),
                                DER.set(DER.sequence(DER.oid([0x55, 0x04, 0x03]), DER.text(deviceID))))
        let algorithm = DER.sequence(DER.oid([0x2a, 0x86, 0x48, 0xce, 0x3d, 0x04, 0x03, 0x02]))       // ECDSA with SHA-256
        var serial = [UInt8](repeating: 0, count: 8)
        _ = SecRandomCopyBytes(kSecRandomDefault, serial.count, &serial)
        serial[0] = (serial[0] & 0x7f) | 0x01
        let body = DER.sequence(DER.element(0xa0, DER.integer([2])), DER.integer(serial), algorithm, name,
                                DER.sequence(DER.time(now.addingTimeInterval(-365 * 86_400)), DER.time(now.addingTimeInterval(3_650 * 86_400))), name, keyInfo)
        guard let signature = SecKeyCreateSignature(key, .ecdsaSignatureMessageX962SHA256, Data(body) as CFData, nil) as Data? else { return nil }
        return Data(DER.sequence(body, algorithm, DER.bits(Array(signature))))
    }

    /// A key and its certificate as one thing the system's TLS takes, without putting either into a keychain.
    /// (The function is in Security.framework but not in its headers.)
    private static func makeIdentity(certificate: SecCertificate, key: SecKey) -> SecIdentity? {
        typealias Create = @convention(c) (CFAllocator?, SecCertificate, SecKey) -> Unmanaged<SecIdentity>?
        guard let symbol = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "SecIdentityCreate") else { return nil }
        return unsafeBitCast(symbol, to: Create.self)(kCFAllocatorDefault, certificate, key)?.takeRetainedValue()
    }

    /// The eight characters both screens show while pairing: both public keys, the greater first, and the time the
    /// request was made, hashed. (A device that speaks the older version leaves the time out.)
    // MARK: The certificate as text (Bluetooth: there is no TLS handshake to show it in, so each side says it)

    var pem: String { Self.pem(certificate) }

    static func pem(_ certificate: Data) -> String {
        "-----BEGIN CERTIFICATE-----\n" + certificate.base64EncodedString(options: [.lineLength64Characters, .endLineWithLineFeed]) + "\n-----END CERTIFICATE-----\n"
    }

    /// The certificate out of its text form, however the lines are broken. nil: not one.
    static func certificate(pem: String) -> Data? {
        guard pem.utf8.count <= 16_384 else { return nil }
        let letters = pem.replacingOccurrences(of: "-----BEGIN CERTIFICATE-----", with: "").replacingOccurrences(of: "-----END CERTIFICATE-----", with: "").filter { !$0.isWhitespace }
        guard !letters.isEmpty, let data = Data(base64Encoded: letters), SecCertificateCreateWithData(nil, data as CFData) != nil else { return nil }
        return data
    }

    /// The name a certificate is made out to — for a KDE Connect device, its id.
    static func commonName(of certificate: Data) -> String? {
        guard let parsed = SecCertificateCreateWithData(nil, certificate as CFData) else { return nil }
        var name: CFString?
        guard SecCertificateCopyCommonName(parsed, &name) == errSecSuccess else { return nil }
        return name as String?
    }

    static func verificationKey(_ one: Data, _ other: Data, timestamp: Int?) -> String {
        var data = one.lexicographicallyPrecedes(other) ? other + one : one + other
        if let timestamp { data.append(Data(String(timestamp).utf8)) }
        return SHA256.hash(data: data).prefix(4).map { String(format: "%02X", $0) }.joined()
    }
}
