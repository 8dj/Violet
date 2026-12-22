import Foundation
import SideSign

struct VioletError: LocalizedError {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}

struct VioletSignedApp: Identifiable, Sendable {
    let id = UUID()
    let url: URL
    let name: String
    let bundle: String
    let version: String
    let expires: Date
    let devices: [[String]]
    let allowsInstallation: Bool
}

enum VioletSigning {
    // App Store profiles have neither a device list nor the in-house flag.
    // This only controls UI eligibility. iOS still verifies the signed profile.
    static func supportsInstallation(_ profile: ALTProvisioningProfile) -> Bool {
        if !profile.deviceIDs.isEmpty { return true }
        let data = profile.data
        guard let start = data.range(of: Data("<?xml".utf8)),
              let end = data.range(of: Data("</plist>".utf8), in: start.upperBound..<data.endIndex),
              let plist = try? PropertyListSerialization.propertyList(
                from: data.subdata(in: start.lowerBound..<end.upperBound), options: [], format: nil
              ) as? [String: Any] else { return false }
        return plist["ProvisionsAllDevices"] as? Bool == true
    }

    static func unpack(_ ipa: URL, into root: URL) throws -> URL {
        let fm = FileManager.default
        // Validate the same private copy we unpack, including non-Payload entries.
        let archive = try SideSign.Archive.Reader.open(at: ipa)
        try archive.goToFirstFile()
        var apps = Set<String>()
        repeat {
            let path = try archive.currentFilename()
            let parts = path.split(separator: "/")
            guard !path.hasPrefix("/"), !path.contains("\\"), !path.contains("\0"),
                  !parts.contains(".."), !parts.contains(".") else {
                throw VioletError("Unsafe IPA file path.")
            }
            if parts.count >= 2, parts[0] == "Payload", parts[1].hasSuffix(".app") {
                apps.insert(String(parts[1]))
            }
        } while archive.goToNextFile()
        guard apps.count == 1 else { throw VioletError("Select an IPA containing one iOS app.") }
        let url = try fm.unzipAppBundle(at: ipa, to: root)
        // Edit only the unpacked temporary copy. Never follow links outside it.
        let base = root.resolvingSymlinksInPath().path + "/"
        guard url.resolvingSymlinksInPath().path.hasPrefix(base),
              let files = fm.enumerator(at: url, includingPropertiesForKeys: [.isSymbolicLinkKey],
                                        errorHandler: { _, _ in false }) else {
            throw VioletError("Cannot safely read the app.")
        }
        for case let file as URL in files {
            guard try file.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink != true else {
                throw VioletError("The IPA contains a symbolic link.")
            }
        }
        return url
    }

    static func sign(ipa: URL, p12: Data, password: String, profiles: [Data], options: VioletOptions) async throws -> VioletSignedApp {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }

        let key: ALTCertificate
        do {
            key = try ALTCertificate(p12Data: p12, password: password)
        } catch {
            throw VioletError("Cannot open the P12. Check its password and private key.")
        }
        guard key.x509.expiryDate > Date(), let der = key.data else {
            throw VioletError("The signing certificate has expired or cannot be read.")
        }
        let available = try profiles.map { try ALTProvisioningProfile(data: $0) }
        let url = try unpack(ipa, into: root)
        try Task.checkCancellation()
        let bundleID = options.id.trimmingCharacters(in: .whitespacesAndNewlines)
        let info = url.appendingPathComponent("Info.plist")
        guard var plist = try PropertyListSerialization.propertyList(from: Data(contentsOf: info), format: nil) as? [String: Any],
              let oldID = plist["CFBundleIdentifier"] as? String else { throw VioletError("Invalid app metadata.") }
        let newID = bundleID.isEmpty ? oldID : bundleID
        guard VioletJIT.request(for: newID) != nil, newID != Bundle.main.bundleIdentifier || newID == oldID else {
            throw VioletError("Use a valid app ID. Do not overwrite Violet.")
        }
        plist["CFBundleIdentifier"] = newID
        if !options.name.isEmpty { plist["CFBundleDisplayName"] = options.name }
        if !options.version.isEmpty {
            guard options.version.range(of: #"^[0-9]+(\.[0-9]+){0,2}$"#, options: .regularExpression) != nil else {
                throw VioletError("Use a numeric version like 1.2.3.")
            }
            plist["CFBundleShortVersionString"] = options.version
        }
        if let icon = options.icon {
            try icon.write(to: url.appendingPathComponent("VioletCustom.png"), options: .atomic)
            let icons = ["CFBundlePrimaryIcon": ["CFBundleIconFiles": ["VioletCustom"]]]
            plist["CFBundleIcons"] = icons
            plist["CFBundleIcons~ipad"] = icons
            plist["CFBundleIconFiles"] = ["VioletCustom"]
        }
        try PropertyListSerialization.data(fromPropertyList: plist, format: .binary, options: 0).write(to: info, options: .atomic)
        let plugins = url.appendingPathComponent("PlugIns")
        if fm.fileExists(atPath: plugins.path) {
            for item in try fm.contentsOfDirectory(at: plugins, includingPropertiesForKeys: nil)
                where item.pathExtension.lowercased() == "appex" {
                let file = item.appendingPathComponent("Info.plist")
                guard var child = try PropertyListSerialization.propertyList(from: Data(contentsOf: file), format: nil) as? [String: Any],
                      let id = child["CFBundleIdentifier"] as? String else { throw VioletError("Invalid extension metadata.") }
                if options.removeAll || options.excluded.contains(id) {
                    try fm.removeItem(at: item)
                } else if oldID != newID {
                    child["CFBundleIdentifier"] = VioletPolicy.remap(id, from: oldID, to: newID)
                    try PropertyListSerialization.data(fromPropertyList: child, format: .binary, options: 0).write(to: file, options: .atomic)
                }
            }
        }
        try Task.checkCancellation()
        guard let app = ALTApplication(fileURL: url) else { throw VioletError("Invalid app bundle.") }
        guard app.appExtensions.allSatisfy({ $0.bundleIdentifier.hasPrefix(app.bundleIdentifier + ".") }) else {
            throw VioletError("Extensions still use the original ID. Keep that ID or remove the extensions.")
        }
        let bundles = [app] + Array(app.appExtensions)
        var selected = [ALTProvisioningProfile]()
        for bundle in bundles {
            guard var profile = available.filter({
                VioletPolicy.matches($0.bundleIdentifier, bundle.bundleIdentifier) &&
                $0.expirationDate > Date() && $0.creationDate <= Date() &&
                $0.certificates.contains(where: { $0.data == der })
            }).max(by: {
                let a = $0.bundleIdentifier == bundle.bundleIdentifier
                let b = $1.bundleIdentifier == bundle.bundleIdentifier
                return a == b ? $0.expirationDate < $1.expirationDate : b
            }) else {
                throw VioletError("No valid profile matches \(bundle.bundleIdentifier) and this certificate. Choose a matching profile, use the profile’s app ID, or remove unsupported extensions.")
            }
            profile.bundleIdentifier = bundle.bundleIdentifier
            selected.append(profile)
        }
        let main = selected[0]
        guard selected.allSatisfy({ $0.teamIdentifier == main.teamIdentifier }) else {
            throw VioletError("All profiles must belong to one team.")
        }
        let team = ALTTeam(identifier: main.teamIdentifier, name: main.teamName, type: .unknown)
        let signer = ALTSigner(team: team, certificate: key)
        try await signer.signApp(at: url, provisioningProfiles: selected)
        try Task.checkCancellation()\n        let output = try fm.zipAppBundle(at: url)
        let saved = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try fm.createDirectory(at: saved, withIntermediateDirectories: true)
        let label = (app.name + "-" + app.version).filter { $0.isLetter || $0.isNumber || "-_.".contains($0) }
        let result = saved.appendingPathComponent(String(label.prefix(90)) + "-Signed.ipa")
        try fm.moveItem(at: output, to: result)
        let expiry = selected.reduce(key.x509.expiryDate) { min($0, $1.expirationDate) }
        return VioletSignedApp(url: result, name: app.name, bundle: app.bundleIdentifier,
                               version: app.buildVersion, expires: expiry,
                               devices: selected.map { $0.deviceIDs },
                               allowsInstallation: selected.allSatisfy(supportsInstallation))
    }
}
