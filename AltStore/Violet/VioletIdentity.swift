import Foundation
#if os(iOS)
import Security
import SideSign
#endif

enum VioletJIT {
    static func request(for input: String) -> URL? {
        let id = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard id.count <= 255, id.range(of: #"^[A-Za-z0-9-]+(\.[A-Za-z0-9-]+)*$"#, options: .regularExpression) != nil else { return nil }
        var request = URLComponents()
        request.scheme = "stikdebug"
        request.host = "enable-jit"
        request.queryItems = [URLQueryItem(name: "bundle-id", value: id)]
        return request.url
    }
}

/// The selected local identity, isolated from the account refresh keychain.
struct VioletIdentity: Codable, Equatable {
    let key: Data
    let profiles: [Data]
    let label: String
    let expires: Date

    struct Draft: Codable, Equatable {
        var key: Data?
        var profiles: [Data] = []
    }

    // Keep the last verified identity intact until its replacement validates.
    struct Vault: Codable, Equatable {
        var saved: VioletIdentity?
        var draft: Draft?
        var others: [VioletIdentity]?

        mutating func select(_ identity: VioletIdentity) {
            var rest = (others ?? []).filter { $0.key != identity.key }
            if let saved, saved.key != identity.key { rest.append(saved) }
            self.saved = identity
            others = rest.isEmpty ? nil : rest
            draft = nil
        }
    }

    static func decode(_ data: Data) throws -> Vault {
        let decoder = PropertyListDecoder()
        // Beta 4 stored the identity directly. Decode it before the optional envelope.
        if let legacy = try? decoder.decode(Self.self, from: data) { return Vault(saved: legacy) }
        let vault = try decoder.decode(Vault.self, from: data)
        guard vault.draft != nil || vault.saved != nil || vault.others?.isEmpty == false else { throw CocoaError(.coderReadCorrupt) }
        return vault
    }

    #if os(iOS)
    private static var query: [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: "com.8dj.Violet.local-signing",
         kSecAttrAccount as String: "selected-identity"]
    }

    /// The first date on which something signed with this identity stops working.
    var usableUntil: Date {
        profiles.compactMap { try? ALTProvisioningProfile(data: $0) }.reduce(expires) { min($0, $1.expirationDate) }
    }
    /// Restored backups stay unverified until their password is entered here.
    var isVerified: Bool { expires != .distantPast }
    var name: String {
        let first = label.components(separatedBy: "\n").first ?? label
        return first.components(separatedBy: ": ").last?.components(separatedBy: " (").first ?? first
    }
    var team: String? { profiles.lazy.compactMap { try? ALTProvisioningProfile(data: $0) }.first?.teamIdentifier }

    static func load() throws -> Vault {
        var request = query
        request[kSecReturnData as String] = true
        var object: CFTypeRef?
        let status = SecItemCopyMatching(request as CFDictionary, &object)
        if status == errSecItemNotFound {
            // Another app with the same profile may have cleared the shared Keychain. Violet's own copy brings it back.
            guard let copy = VioletSeal.copy(), let data = try VioletSeal.open(copy), let vault = try? decode(data) else { return Vault() }
            try? write(vault)
            return vault
        }
        guard status == errSecSuccess, let data = object as? Data else {
            throw VioletError("Unable to read the saved identity. Unlock your device and try again.")
        }
        guard let open = try VioletSeal.open(data) else { return Vault() }
        let vault = try decode(open)
        if !VioletSeal.isClosed(data) {
            VioletSecret.closeOld(([vault.saved].compactMap { $0 } + (vault.others ?? [])).map(\.key))
            try? write(vault)
        }
        return vault
    }

    static func save(key: Data, password: String, profiles: [Data]) throws -> VioletIdentity {
        let cert: ALTCertificate
        do { cert = try ALTCertificate(p12Data: key, password: password) }
        catch { throw VioletError("Cannot open this P12. Check the password and make sure it includes a private key.") }
        guard let certificateData = cert.data, cert.x509.expiryDate > Date() else {
            throw VioletError("The certificate is invalid or expired.")
        }
        // Keep usable profiles. An expired one no longer blocks the rest.
        let usable = profiles.filter { data in
            guard let profile = try? ALTProvisioningProfile(data: data) else { return false }
            return profile.creationDate <= Date() && profile.expirationDate > Date() &&
                profile.certificates.contains(where: { $0.data == certificateData })
        }
        guard !usable.isEmpty else {
            throw VioletError("None of these profiles is current and matches this certificate. Import the profile that came with it.")
        }
        let details = parseCertificate(derData: certificateData)
        let identity = Self(key: key, profiles: usable,
                            label: "\(cert.x509.name)\nIssuer: \(details.issuer)", expires: cert.x509.expiryDate)
        var vault = try load()
        vault.select(identity)
        try write(vault)
        return identity
    }

    static func write(_ vault: Vault) throws {
        let closed = try VioletSeal.close(PropertyListEncoder().encode(vault))
        let attributes: [String: Any] = [
            kSecValueData as String: closed,
            kSecAttrAccessible as String: kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        ]
        var result = SecItemUpdate(query as CFDictionary, attributes as CFDictionary)
        if result == errSecItemNotFound {
            let request = query.merging(attributes) { _, new in new }
            result = SecItemAdd(request as CFDictionary, nil)
        }
        guard result == errSecSuccess else {
            throw VioletError("Keychain could not save the files (\(result)). Unlock this device and try again.")
        }
        VioletSeal.keepCopy(closed)
        guard try load() == vault else { throw VioletError("Could not verify the saved files. Please retry.") }
    }

    static func forget() throws {
        let vault = try load()
        for identity in (vault.others ?? []) + [vault.saved].compactMap({ $0 }) {
            try VioletSecret.forget(identity.key)
        }
        VioletSeal.dropCopy()
        let status = SecItemDelete(query as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else {
            throw VioletError("Unable to delete the saved identity.")
        }
    }
    #endif
}

enum VioletPolicy {
    static func matches(_ pattern: String, _ id: String) -> Bool {
        guard VioletJIT.request(for: id) != nil, !id.contains(" ") else { return false }
        if pattern == "*" { return true }
        if pattern.hasSuffix(".*") { return id.hasPrefix(String(pattern.dropLast())) }
        return pattern == id
    }

    static func remap(_ child: String, from original: String, to newID: String) -> String {
        guard child.hasPrefix(original + ".") else { return child }
        return newID + String(child.dropFirst(original.count))
    }
}
