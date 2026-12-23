#if os(iOS)
import Foundation
import Security
import LocalAuthentication
import CryptoKit
import CommonCrypto
import UserNotifications
import SideSign

/// Locks what Violet keeps in the Keychain with a key that only Violet's own folder holds.
/// Apps signed with the same one-app profile can reach each other's Keychain items. They can't reach this folder.
enum VioletSeal {
    private static let mark = Data("VIOLET1:".utf8)
    private static var folder: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("VioletSeal")
    }
    private static var keyFile: URL { folder.appendingPathComponent("key") }
    /// A locked copy of the certificates (never the password), in case another app clears the shared Keychain.
    private static var copyFile: URL { folder.appendingPathComponent("vault") }

    private static func key(create: Bool) throws -> SymmetricKey? {
        if FileManager.default.fileExists(atPath: keyFile.path) {
            guard let data = try? Data(contentsOf: keyFile), data.count == 32 else { throw VioletError("Unlock your iPhone and try again.") }
            return SymmetricKey(data: data)
        }
        guard create else { return nil }
        let key = SymmetricKey(size: .bits256)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try key.withUnsafeBytes { Data($0) }.write(to: keyFile, options: [.atomic, .completeFileProtection])
        return key
    }

    static func isClosed(_ data: Data) -> Bool { data.starts(with: mark) }

    static func close(_ data: Data) throws -> Data {
        guard let key = try Self.key(create: true), let box = try AES.GCM.seal(data, using: key).combined else { throw VioletError("Couldn’t protect your certificate.") }
        return mark + box
    }

    /// Returns nil when the key is gone, which means Violet was deleted and installed again.
    static func open(_ data: Data) throws -> Data? {
        guard isClosed(data) else { return data }
        guard let key = try Self.key(create: false), let box = try? AES.GCM.SealedBox(combined: Data(data.dropFirst(mark.count))) else { return nil }
        return try? AES.GCM.open(box, using: key)
    }

    static func keepCopy(_ closed: Data) { try? closed.write(to: copyFile, options: [.atomic, .completeFileProtection]) }
    static func copy() -> Data? { try? Data(contentsOf: copyFile) }
    static func dropCopy() { try? FileManager.default.removeItem(at: copyFile) }
}

enum VioletSecret {
    // Never store the password with the exportable vault. Bind it to one P12.
    static func account(_ key: Data) -> String {
        SHA256.hash(data: key).map { String(format: "%02x", $0) }.joined()
    }

    private static func query(_ key: Data) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: "com.8dj.Violet.signing-password",
         kSecAttrAccount as String: account(key)]
    }

    static func exists(_ key: Data) -> Bool {
        var q = query(key)
        q[kSecUseAuthenticationUI as String] = kSecUseAuthenticationUIFail
        q[kSecReturnAttributes as String] = true
        var result: CFTypeRef?
        let status = SecItemCopyMatching(q as CFDictionary, &result)
        return status == errSecSuccess || status == errSecInteractionNotAllowed
    }

    static func forget(_ key: Data) throws {
        let status = SecItemDelete(query(key) as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else {
            throw VioletError("Could not remove the saved password. Unlock the device and retry.")
        }
    }

    /// The password sits in the Keychain on this device only. Face ID is an extra step people can turn on.
    static func remember(_ password: String, for key: Data) throws {
        try forget(key)
        var q = query(key)
        if UserDefaults.standard.bool(forKey: "violet.askFace") {
            guard let acl = SecAccessControlCreateWithFlags(nil, kSecAttrAccessibleWhenPasscodeSetThisDeviceOnly, .userPresence, nil) else {
                throw VioletError("Set a device passcode to use Face ID with your certificate.")
            }
            q[kSecAttrAccessControl as String] = acl
        } else {
            q[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        }
        q[kSecValueData as String] = try VioletSeal.close(Data(password.utf8))
        guard SecItemAdd(q as CFDictionary, nil) == errSecSuccess else {
            throw VioletError("The Keychain couldn’t save the password. Unlock your iPhone and try again.")
        }
    }

    /// Locks passwords saved by Beta 10 and earlier. Ones behind Face ID are already out of reach.
    static func closeOld(_ keys: [Data]) {
        for key in keys {
            var q = query(key)
            q[kSecReturnData as String] = true
            q[kSecUseAuthenticationUI as String] = kSecUseAuthenticationUIFail
            var result: CFTypeRef?
            guard SecItemCopyMatching(q as CFDictionary, &result) == errSecSuccess, let data = result as? Data,
                  !VioletSeal.isClosed(data), let closed = try? VioletSeal.close(data) else { continue }
            SecItemUpdate(query(key) as CFDictionary, [kSecValueData as String: closed] as CFDictionary)
        }
    }

    /// Returns nil when the saved password can't be used any more and has to be typed again.
    static func read(_ key: Data) async throws -> String? {
        try await Task.detached {
            var q = query(key)
            q[kSecReturnData as String] = true
            q[kSecUseOperationPrompt as String] = "Use the saved P12 password for signing"
            var result: CFTypeRef?
            guard SecItemCopyMatching(q as CFDictionary, &result) == errSecSuccess,
                  let bytes = result as? Data else {
                throw CancellationError()
            }
            return try VioletSeal.open(bytes).flatMap { String(data: $0, encoding: .utf8) }
        }.value
    }

    static func checkTrust(_ data: Data) throws -> String {
        guard let cert = SecCertificateCreateWithData(nil, data as CFData),
              let policy = SecPolicyCreateRevocation(CFOptionFlags(kSecRevocationUseAnyAvailableMethod | kSecRevocationRequirePositiveResponse)) else {
            throw VioletError("Cannot check this certificate.")
        }
        var trust: SecTrust?
        guard SecTrustCreateWithCertificates(cert, [SecPolicyCreateBasicX509(), policy] as CFArray, &trust) == errSecSuccess,
              let trust else { throw VioletError("Cannot check certificate trust.") }
        var error: CFError?
        guard SecTrustEvaluateWithError(trust, &error) else {
            if let error, CFErrorGetCode(error) == Int(errSecCertificateRevoked) { throw VioletError("Certificate revoked. Replace this identity.") }
            throw VioletError("Trust or revocation status could not be confirmed. Check connectivity and the certificate chain.")
        }
        return "Certificate trust and revocation check passed."
    }
}

enum VioletBackup {
    private static func derive(_ password: String, _ salt: Data) throws -> SymmetricKey {
        guard password.count >= 12 else { throw VioletError("Use a backup password of at least 12 characters.") }
        let bytes = Data(password.utf8)
        var key = Data(count: 32)
        let status = key.withUnsafeMutableBytes { output in
            salt.withUnsafeBytes { s in
                bytes.withUnsafeBytes { input in
                    CCKeyDerivationPBKDF(CCPBKDFAlgorithm(kCCPBKDF2), input.bindMemory(to: Int8.self).baseAddress,
                        bytes.count, s.bindMemory(to: UInt8.self).baseAddress, salt.count,
                        CCPseudoRandomAlgorithm(kCCPRFHmacAlgSHA256), 600000, output.bindMemory(to: UInt8.self).baseAddress, 32)
                }
            }
        }
        guard status == kCCSuccess else { throw VioletError("Cannot protect backup.") }
        return SymmetricKey(data: key)
    }

    static func export(_ password: String) throws -> URL {
        let vault = try VioletIdentity.load()
        guard let saved = vault.saved else { throw VioletError("Verify a certificate first.") }
        let salt = withUnsafeBytes(of: UUID().uuid) { Data($0) }
        let data = try PropertyListEncoder().encode([saved] + (vault.others ?? []))
        guard let box = try AES.GCM.seal(data, using: derive(password, salt)).combined else {
            throw VioletError("Cannot protect backup.")
        }
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".violet")
        try (salt + box).write(to: url, options: [.atomic, .completeFileProtection])
        return url
    }

    static func restore(_ url: URL, password: String) throws {
        let access = url.startAccessingSecurityScopedResource()
        defer { if access { url.stopAccessingSecurityScopedResource() } }
        let data = try Data(contentsOf: url, options: .mappedIfSafe)
        guard data.count > 44, data.count < 64_000_000 else { throw VioletError("Invalid backup size.") }
        let key = try derive(password, Data(data.prefix(16)))
        let raw = try AES.GCM.open(AES.GCM.SealedBox(combined: data.dropFirst(16)), using: key)
        let identities = try PropertyListDecoder().decode([VioletIdentity].self, from: raw)
        var vault = try VioletIdentity.load()
        guard !identities.isEmpty, vault.draft == nil else { throw VioletError("Finish your current identity first and check the backup.") }
        // Imported metadata is not evidence of verification on this device.
        var others = vault.others ?? []
        for identity in identities where identity.key != vault.saved?.key && !others.contains(where: { $0.key == identity.key }) {
            guard !identity.profiles.isEmpty, identity.profiles.allSatisfy({ (try? ALTProvisioningProfile(data: $0)) != nil }) else {
                throw VioletError("Invalid profile in backup.")
            }
            others.append(VioletIdentity(key: identity.key, profiles: identity.profiles, label: identity.label, expires: .distantPast))
        }
        vault.others = others
        try VioletIdentity.write(vault)
    }
}
#endif
