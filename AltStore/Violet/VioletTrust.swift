import Foundation
import Security
import CryptoKit

/// A private HTTPS certificate for 127.0.0.1, made on this device.
/// iOS only shows its install prompt when the manifest comes from trusted HTTPS.
enum VioletTrust {
    struct Chain: @unchecked Sendable {
        let leaf: SecCertificate
        let root: SecCertificate
        let identity: SecIdentity
    }

    private static let tag = Data("com.8dj.Violet.device-install".utf8)
    private static let rootKey = "violet.deviceRoot", leafKey = "violet.deviceLeaf", madeKey = "violet.deviceMade"

    /// True once the person has installed and trusted the profile in Settings.
    static var isReady: Bool {
        guard let chain = try? chain() else { return false }
        return isTrusted(chain)
    }

    /// True once the profile is installed, even while its switch in Certificate Trust Settings is still off.
    /// iOS can only find the root by itself if the profile put it there.
    static var isInstalled: Bool {
        guard let chain = try? chain() else { return false }
        var trust: SecTrust?
        guard SecTrustCreateWithCertificates([chain.leaf] as CFArray, SecPolicyCreateBasicX509(), &trust) == errSecSuccess, let trust else { return false }
        SecTrustSetNetworkFetchAllowed(trust, false)
        _ = SecTrustEvaluateWithError(trust, nil)
        return SecTrustGetCertificateCount(trust) > 1
    }

    static func isTrusted(_ chain: Chain, anchor: Bool = false) -> Bool {
        var trust: SecTrust?
        let policy = SecPolicyCreateSSL(true, "127.0.0.1" as CFString)
        guard SecTrustCreateWithCertificates([chain.leaf, chain.root] as CFArray, policy, &trust) == errSecSuccess, let trust else { return false }
        SecTrustSetNetworkFetchAllowed(trust, false)
        if anchor { SecTrustSetAnchorCertificates(trust, [chain.root] as CFArray) }
        return SecTrustEvaluateWithError(trust, nil)
    }

    static func chain() throws -> Chain {
        let defaults = UserDefaults.standard
        // iOS rejects server certificates that last longer than 825 days.
        let fresh = Date().timeIntervalSince1970 - defaults.double(forKey: madeKey) < 780 * 86400
        if fresh, let rootData = defaults.data(forKey: rootKey), let leafData = defaults.data(forKey: leafKey),
           let root = SecCertificateCreateWithData(nil, rootData as CFData), let leaf = SecCertificateCreateWithData(nil, leafData as CFData),
           let identity = identity(for: leaf) {
            return Chain(leaf: leaf, root: root, identity: identity)
        }
        return try make()
    }

    static func reset() {
        SecItemDelete([kSecClass: kSecClassKey, kSecAttrApplicationTag: tag] as CFDictionary)
        for key in [rootKey, leafKey, madeKey] { UserDefaults.standard.removeObject(forKey: key) }
    }

    private static func make() throws -> Chain {
        reset()
        // The root key only ever exists in memory. Once it has signed this one certificate it is gone,
        // so trusting the root can never let anyone imitate another website.
        let rootPrivate = try newKey(permanent: false)
        let leafPrivate = try newKey(permanent: true)
        let rootName = name("Violet (this device only)")
        let rootPublic = try publicBytes(rootPrivate), leafPublic = try publicBytes(leafPrivate)
        let root = try certificate(subject: rootName, issuer: rootName, publicKey: rootPublic, signer: rootPrivate, extensions: [
            ext([0x55, 0x1d, 0x13], critical: true, seq(tlv(0x01, [0xff]) + tlv(0x02, [0]))),
            ext([0x55, 0x1d, 0x0f], critical: true, [0x03, 0x02, 0x01, 0x06]),
            ext([0x55, 0x1d, 0x0e], critical: false, tlv(0x04, digest(rootPublic)))
        ])
        let leaf = try certificate(subject: name("127.0.0.1"), issuer: rootName, publicKey: leafPublic, signer: rootPrivate, extensions: [
            ext([0x55, 0x1d, 0x13], critical: true, seq([])),
            ext([0x55, 0x1d, 0x0f], critical: true, [0x03, 0x02, 0x07, 0x80]),
            ext([0x55, 0x1d, 0x25], critical: false, seq(oid([0x2b, 6, 1, 5, 5, 7, 3, 1]))),
            ext([0x55, 0x1d, 0x11], critical: false, seq(tlv(0x87, [127, 0, 0, 1]) + tlv(0x82, Array("localhost".utf8)))),
            ext([0x55, 0x1d, 0x23], critical: false, seq(tlv(0x80, digest(rootPublic))))
        ])
        guard let rootCert = SecCertificateCreateWithData(nil, root as CFData), let leafCert = SecCertificateCreateWithData(nil, leaf as CFData) else {
            throw VioletError("Couldn’t prepare on-device installing.")
        }
        let status = SecItemAdd([kSecClass: kSecClassCertificate, kSecValueRef: leafCert] as CFDictionary, nil)
        guard status == errSecSuccess || status == errSecDuplicateItem, let identity = identity(for: leafCert) else {
            throw VioletError("Couldn’t save the on-device install certificate. Unlock your iPhone and try again.")
        }
        UserDefaults.standard.set(root, forKey: rootKey)
        UserDefaults.standard.set(leaf, forKey: leafKey)
        UserDefaults.standard.set(Date().timeIntervalSince1970, forKey: madeKey)
        return Chain(leaf: leafCert, root: rootCert, identity: identity)
    }

    private static func identity(for leaf: SecCertificate) -> SecIdentity? {
        var result: CFTypeRef?
        let query = [kSecClass: kSecClassIdentity, kSecReturnRef: true, kSecMatchLimit: kSecMatchLimitAll] as CFDictionary
        guard SecItemCopyMatching(query, &result) == errSecSuccess, let list = result as? [SecIdentity] else { return nil }
        let wanted = SecCertificateCopyData(leaf) as Data
        return list.first { item in
            var certificate: SecCertificate?
            guard SecIdentityCopyCertificate(item, &certificate) == errSecSuccess, let certificate else { return false }
            return SecCertificateCopyData(certificate) as Data == wanted
        }
    }

    /// The file that Settings offers to install. It holds only the public root certificate.
    static func profile(for chain: Chain) throws -> Data {
        let payload: [String: Any] = [
            "PayloadType": "com.apple.security.root", "PayloadVersion": 1, "PayloadIdentifier": "com.8dj.Violet.device-install.root",
            "PayloadUUID": UUID().uuidString, "PayloadDisplayName": "Violet (this device only)",
            "PayloadContent": SecCertificateCopyData(chain.root) as Data, "PayloadCertificateFileName": "Violet.cer"
        ]
        let profile: [String: Any] = [
            "PayloadType": "Configuration", "PayloadVersion": 1, "PayloadIdentifier": "com.8dj.Violet.device-install",
            "PayloadUUID": UUID().uuidString, "PayloadDisplayName": "Violet Installer", "PayloadOrganization": "Violet",
            "PayloadDescription": "Lets Violet install apps you sign, without sending anything off this device.", "PayloadContent": [payload]
        ]
        return try PropertyListSerialization.data(fromPropertyList: profile, format: .xml, options: 0)
    }

    // MARK: Keys and DER

    private static func newKey(permanent: Bool) throws -> SecKey {
        var attributes: [CFString: Any] = [kSecAttrKeyType: kSecAttrKeyTypeECSECPrimeRandom, kSecAttrKeySizeInBits: 256]
        if permanent {
            attributes[kSecPrivateKeyAttrs] = [kSecAttrIsPermanent: true, kSecAttrApplicationTag: tag,
                                               kSecAttrAccessible: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly] as [CFString: Any]
        }
        guard let key = SecKeyCreateRandomKey(attributes as CFDictionary, nil) else { throw VioletError("Couldn’t create a key for on-device installing.") }
        return key
    }

    private static func publicBytes(_ key: SecKey) throws -> [UInt8] {
        guard let open = SecKeyCopyPublicKey(key), let data = SecKeyCopyExternalRepresentation(open, nil) as Data? else {
            throw VioletError("Couldn’t read the on-device install key.")
        }
        return Array(data)
    }

    private static func digest(_ bytes: [UInt8]) -> [UInt8] { Array(Insecure.SHA1.hash(data: bytes)) }

    private static func tlv(_ tag: UInt8, _ content: [UInt8]) -> [UInt8] {
        var length = [UInt8]()
        if content.count < 128 { length = [UInt8(content.count)] } else {
            var value = content.count
            while value > 0 { length.insert(UInt8(value & 0xff), at: 0); value >>= 8 }
            length.insert(0x80 | UInt8(length.count), at: 0)
        }
        return [tag] + length + content
    }
    private static func seq(_ content: [UInt8]) -> [UInt8] { tlv(0x30, content) }
    private static func oid(_ content: [UInt8]) -> [UInt8] { tlv(0x06, content) }
    private static func bits(_ content: [UInt8]) -> [UInt8] { tlv(0x03, [0] + content) }
    private static func name(_ text: String) -> [UInt8] { seq(tlv(0x31, seq(oid([0x55, 0x04, 0x03]) + tlv(0x0c, Array(text.utf8))))) }
    private static func ext(_ id: [UInt8], critical: Bool, _ value: [UInt8]) -> [UInt8] {
        seq(oid(id) + (critical ? tlv(0x01, [0xff]) : []) + tlv(0x04, value))
    }
    private static func time(_ date: Date) -> [UInt8] {
        let format = DateFormatter()
        format.locale = Locale(identifier: "en_US_POSIX")
        format.timeZone = TimeZone(identifier: "UTC")
        format.dateFormat = "yyMMddHHmmss'Z'"
        return tlv(0x17, Array(format.string(from: date).utf8))
    }

    private static func certificate(subject: [UInt8], issuer: [UInt8], publicKey: [UInt8], signer: SecKey, extensions: [[UInt8]]) throws -> Data {
        let algorithm = seq(oid([0x2a, 0x86, 0x48, 0xce, 0x3d, 4, 3, 2]))
        let curve = seq(oid([0x2a, 0x86, 0x48, 0xce, 0x3d, 2, 1]) + oid([0x2a, 0x86, 0x48, 0xce, 0x3d, 3, 1, 7]))
        var serial = (0..<16).map { _ in UInt8.random(in: 0...255) }
        serial[0] = serial[0] & 0x3f | 0x40
        let validity = seq(time(Date().addingTimeInterval(-86400)) + time(Date().addingTimeInterval(820 * 86400)))
        let body = seq(tlv(0xa0, tlv(0x02, [2])) + tlv(0x02, serial) + algorithm + issuer + validity + subject +
                       seq(curve + bits(publicKey)) + tlv(0xa3, seq(extensions.flatMap { $0 })))
        guard let signature = SecKeyCreateSignature(signer, .ecdsaSignatureMessageX962SHA256, Data(body) as CFData, nil) as Data? else {
            throw VioletError("Couldn’t sign the on-device install certificate.")
        }
        return Data(seq(body + algorithm + bits(Array(signature))))
    }
}
