import Foundation
import Security
import CryptoKit

/// The iPhone's long-lived TLS identity for hosting: a P-256 key and a self-signed certificate.
///
/// Peers pin the SHA-256 of the certificate from the pairing link, exactly as they do for Android
/// and computer hosts, so no certificate authority is involved. Keeping the identity in the keychain
/// keeps the pin stable, which ties interrupted-transfer recovery to the same iPhone.
public struct HostIdentity: @unchecked Sendable {
    public let identity: SecIdentity
    public let certificate: Data
    public var pin: String { SHA256.hash(data: certificate).map { String(format: "%02x", $0) }.joined() }

    static let label = "Skiff device identity"
    static let tag = Data("local.personal.skiff.host-identity".utf8)

    /// Loads the identity from the keychain, creating it on first use.
    /// `keychain` adds attributes to every keychain call (tests use it to target a disposable keychain).
    public static func loadOrCreate(keychain: [String: Any] = [:]) throws -> HostIdentity {
        if let existing = try load(keychain: keychain) { return existing }
        // The private key is generated inside the keychain and never leaves it.
        var privateAttributes: [String: Any] = [kSecAttrIsPermanent as String: true, kSecAttrApplicationTag as String: tag, kSecAttrLabel as String: label]
        #if os(iOS)
        privateAttributes[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        #endif
        let attributes: [String: Any] = [kSecAttrKeyType as String: kSecAttrKeyTypeECSECPrimeRandom, kSecAttrKeySizeInBits as String: 256,
                                         kSecPrivateKeyAttrs as String: privateAttributes]
        var error: Unmanaged<CFError>?
        guard let secKey = SecKeyCreateRandomKey(attributes.merging(keychain) { $1 } as CFDictionary, &error) else { throw error!.takeRetainedValue() as Error }
        let certificate: Data
        do {
            guard let publicKey = SecKeyCopyPublicKey(secKey), let point = SecKeyCopyExternalRepresentation(publicKey, nil) as Data? else {
                throw PeerError.rejected("Could not read this iPhone's sharing key.")
            }
            certificate = try selfSignedCertificate(publicKey: point) { tbs in
                var failure: Unmanaged<CFError>?
                guard let signature = SecKeyCreateSignature(secKey, .ecdsaSignatureMessageX962SHA256, tbs as CFData, &failure) as Data? else { throw failure!.takeRetainedValue() as Error }
                return signature
            }
        } catch { remove(keychain: keychain); throw error }
        guard let secCertificate = SecCertificateCreateWithData(nil, certificate as CFData) else { remove(keychain: keychain); throw PeerError.rejected("Could not create this iPhone's sharing certificate.") }
        let certificateItem: [String: Any] = [kSecClass as String: kSecClassCertificate, kSecValueRef as String: secCertificate, kSecAttrLabel as String: label]
        do { try check(SecItemAdd(certificateItem.merging(keychain) { $1 } as CFDictionary, nil)) }
        catch { remove(keychain: keychain); throw error }
        guard let created = try load(keychain: keychain) else { remove(keychain: keychain); throw PeerError.rejected("This iPhone's sharing identity could not be saved.") }
        return created
    }

    static func load(keychain: [String: Any]) throws -> HostIdentity? {
        var query: [String: Any] = [kSecClass as String: kSecClassIdentity, kSecAttrLabel as String: label,
                                    kSecReturnRef as String: true, kSecMatchLimit as String: kSecMatchLimitOne]
        query.merge(searchScope(keychain)) { $1 }
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        if status == errSecItemNotFound { return nil }
        try check(status)
        let identity = result as! SecIdentity
        var certificate: SecCertificate?
        try check(SecIdentityCopyCertificate(identity, &certificate))
        return HostIdentity(identity: identity, certificate: SecCertificateCopyData(certificate!) as Data)
    }

    /// Deletes the stored identity, for example to reset this iPhone's pairing identity.
    public static func remove(keychain: [String: Any] = [:]) {
        let scope = searchScope(keychain)
        SecItemDelete(scope.merging([kSecClass as String: kSecClassKey, kSecAttrApplicationTag as String: tag]) { $1 } as CFDictionary)
        SecItemDelete(scope.merging([kSecClass as String: kSecClassCertificate, kSecAttrLabel as String: label]) { $1 } as CFDictionary)
    }

    /// Lookups target the same keychain items were added to (macOS tests use a disposable keychain).
    private static func searchScope(_ keychain: [String: Any]) -> [String: Any] {
        #if os(macOS)
        if let search = keychain[kSecUseKeychain as String] { return [kSecMatchSearchList as String: [search]] }
        #endif
        return [:]
    }

    private static func check(_ status: OSStatus) throws {
        guard status == errSecSuccess else {
            let detail = SecCopyErrorMessageString(status, nil) as String? ?? "error \(status)"
            throw PeerError.rejected("Keychain: \(detail)")
        }
    }

    /// A minimal X.509 v3 certificate, CN=Skiff, valid for ten years, signed by its own key.
    /// `publicKey` is the uncompressed P-256 point; `sign` returns a DER ECDSA-SHA256 signature.
    static func selfSignedCertificate(publicKey point: Data, now: Date = Date(), sign: (Data) throws -> Data) throws -> Data {
        let ecdsaSHA256 = DER.sequence([DER.oid([0x2A, 0x86, 0x48, 0xCE, 0x3D, 0x04, 0x03, 0x02])])
        let name = DER.sequence([DER.set([DER.sequence([DER.oid([0x55, 0x04, 0x03]), DER.tlv(0x0C, Array("Skiff".utf8))])])])
        var serial = [UInt8](repeating: 0, count: 16)
        guard SecRandomCopyBytes(kSecRandomDefault, serial.count, &serial) == errSecSuccess else { throw PeerError.rejected("No secure randomness available.") }
        serial[0] &= 0x7F
        let publicKey = DER.sequence([
            DER.sequence([DER.oid([0x2A, 0x86, 0x48, 0xCE, 0x3D, 0x02, 0x01]), DER.oid([0x2A, 0x86, 0x48, 0xCE, 0x3D, 0x03, 0x01, 0x07])]),
            DER.bitString(Array(point))
        ])
        let tbs = DER.sequence([
            DER.tlv(0xA0, DER.integer([2])), DER.integer(serial), ecdsaSHA256, name,
            DER.sequence([DER.time(now.addingTimeInterval(-86_400)), DER.time(now.addingTimeInterval(3650 * 86_400))]),
            name, publicKey
        ])
        let signature = try sign(Data(tbs))
        return Data(DER.sequence([tbs, ecdsaSHA256, DER.bitString(Array(signature))]))
    }
}

enum DER {
    static func tlv(_ tag: UInt8, _ content: [UInt8]) -> [UInt8] { [tag] + length(content.count) + content }
    static func length(_ count: Int) -> [UInt8] {
        guard count >= 0x80 else { return [UInt8(count)] }
        var bytes: [UInt8] = []; var value = count
        while value > 0 { bytes.insert(UInt8(value & 0xFF), at: 0); value >>= 8 }
        return [0x80 | UInt8(bytes.count)] + bytes
    }
    static func sequence(_ parts: [[UInt8]]) -> [UInt8] { tlv(0x30, parts.flatMap { $0 }) }
    static func set(_ parts: [[UInt8]]) -> [UInt8] { tlv(0x31, parts.flatMap { $0 }) }
    static func oid(_ encoded: [UInt8]) -> [UInt8] { tlv(0x06, encoded) }
    static func bitString(_ bytes: [UInt8]) -> [UInt8] { tlv(0x03, [0] + bytes) }
    static func integer(_ bytes: [UInt8]) -> [UInt8] {
        var value = Array(bytes.drop { $0 == 0 }); if value.isEmpty { value = [0] }
        if value[0] & 0x80 != 0 { value.insert(0, at: 0) }
        return tlv(0x02, value)
    }
    /// UTCTime before 2050, GeneralizedTime from 2050 (RFC 5280).
    static func time(_ date: Date) -> [UInt8] {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX"); formatter.timeZone = TimeZone(identifier: "UTC")
        let year = Calendar(identifier: .gregorian).dateComponents(in: TimeZone(identifier: "UTC")!, from: date).year!
        formatter.dateFormat = year < 2050 ? "yyMMddHHmmss'Z'" : "yyyyMMddHHmmss'Z'"
        return tlv(year < 2050 ? 0x17 : 0x18, Array(formatter.string(from: date).utf8))
    }
}
