#if os(iOS)
import Foundation
import Security
import SideSign

/// One optional local identity, isolated from the account refresh keychain.
struct VioletIdentity: Codable {
    let key: Data
    let profiles: [Data]
    let label: String
    let expires: Date

    private static var query: [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: "com.8dj.Violet.local-signing",
         kSecAttrAccount as String: "selected-identity"]
    }

    static func load() throws -> VioletIdentity? {
        var request = query
        request[kSecReturnData as String] = true
        var object: CFTypeRef?
        let status = SecItemCopyMatching(request as CFDictionary, &object)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let data = object as? Data else {
            throw VioletError("Unable to read the saved identity. Unlock your device and try again.")
        }
        return try PropertyListDecoder().decode(Self.self, from: data)
    }

    static func save(key: Data, password: String, profiles: [Data]) throws -> VioletIdentity {
        let cert = try ALTCertificate(p12Data: key, password: password)
        guard let certificateData = cert.data, cert.x509.expiryDate > Date() else {
            throw VioletError("The certificate is invalid or expired.")
        }
        let parsed = try profiles.map { try ALTProvisioningProfile(data: $0) }
        guard !parsed.isEmpty, parsed.allSatisfy({ profile in
            profile.creationDate <= Date() && profile.expirationDate > Date() &&
            profile.certificates.contains(where: { $0.data == certificateData })
        }) else {
            throw VioletError("Choose valid profiles that include this certificate.")
        }
        let identity = Self(key: key, profiles: profiles, label: cert.name, expires: cert.x509.expiryDate)
        let attributes: [String: Any] = [
            kSecValueData as String: try PropertyListEncoder().encode(identity),
            kSecAttrAccessible as String: kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        ]
        var result = SecItemUpdate(query as CFDictionary, attributes as CFDictionary)
        if result == errSecItemNotFound {
            let request = query.merging(attributes) { _, new in new }
            result = SecItemAdd(request as CFDictionary, nil)
        }
        guard result == errSecSuccess else { throw VioletError("Keychain could not save the identity. You can still sign for this session.") }
        return identity
    }

    static func forget() throws {
        let status = SecItemDelete(query as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else {
            throw VioletError("Unable to delete the saved identity.")
        }
    }
}
#endif
