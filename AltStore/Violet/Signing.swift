import Foundation
import SideSign

struct VioletError: LocalizedError, CustomNSError {
    static let errorDomain = "com.8dj.Violet"
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
    // Keeps the message when the error is saved to the log.
    var errorUserInfo: [String: Any] { [NSLocalizedDescriptionKey: message] }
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
    var origin = ""
    var notes = [String]()
}

struct VioletOptions: Codable {
    var id = ""
    var name = ""
    var version = ""
    var minimum = ""
    var excluded = Set<String>()
    var removeAll = false
    var dropUncovered = true
    var anyDevice = true
    var fileSharing = false
    var removeSchemes = false
    var icon: Data?

    init() {}
    // Presets saved by older versions don't have every key.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(String.self, forKey: .id) ?? ""
        name = try c.decodeIfPresent(String.self, forKey: .name) ?? ""
        version = try c.decodeIfPresent(String.self, forKey: .version) ?? ""
        minimum = try c.decodeIfPresent(String.self, forKey: .minimum) ?? ""
        excluded = try c.decodeIfPresent(Set<String>.self, forKey: .excluded) ?? []
        removeAll = try c.decodeIfPresent(Bool.self, forKey: .removeAll) ?? false
        dropUncovered = try c.decodeIfPresent(Bool.self, forKey: .dropUncovered) ?? true
        anyDevice = try c.decodeIfPresent(Bool.self, forKey: .anyDevice) ?? true
        fileSharing = try c.decodeIfPresent(Bool.self, forKey: .fileSharing) ?? false
        removeSchemes = try c.decodeIfPresent(Bool.self, forKey: .removeSchemes) ?? false
        icon = try c.decodeIfPresent(Data.self, forKey: .icon)
    }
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

    static let violetID = "com.8dj.Violet"
    // SideStore's own markers. They let Violet see which apps are installed, and open them.
    static func installedType(_ bundle: String) -> String { "io.sidestore.Installed." + bundle }
    static func openScheme(_ bundle: String) -> String { "sidestore-" + bundle }

    private static func readable(_ entitlement: String) -> String? {
        switch entitlement {
        case "aps-environment": return "push notifications"
        case "com.apple.security.application-groups": return "shared app groups"
        case "com.apple.developer.icloud-services", "com.apple.developer.icloud-container-identifiers": return "iCloud"
        case "com.apple.developer.associated-domains": return "web links"
        case "com.apple.developer.applesignin": return "Sign in with Apple"
        case "com.apple.developer.healthkit": return "Health"
        case "com.apple.developer.in-app-payments": return "Apple Pay"
        case "com.apple.developer.networking.networkextension", "com.apple.developer.networking.vpn.api": return "VPN"
        case "com.apple.developer.siri": return "Siri"
        default: return nil
        }
    }

    private static func edit(_ url: URL, _ change: (inout [String: Any]) throws -> Void) throws {
        guard var plist = try PropertyListSerialization.propertyList(from: Data(contentsOf: url), format: nil) as? [String: Any] else {
            throw VioletError("This app has unreadable metadata.")
        }
        try change(&plist)
        try PropertyListSerialization.data(fromPropertyList: plist, format: .binary, options: 0).write(to: url, options: .atomic)
    }

    private static func checkSize(_ app: URL) throws {
        var bytes: Int64 = 0, count = 0
        let keys: Set<URLResourceKey> = [.fileSizeKey]
        guard let files = FileManager.default.enumerator(at: app, includingPropertiesForKeys: Array(keys)) else { return }
        for case let file as URL in files {
            bytes += Int64((try? file.resourceValues(forKeys: keys))?.fileSize ?? 0)
            count += 1
        }
        // The archive format used here stores sizes in 32 bits and counts in 16.
        guard bytes < 3_900_000_000, count < 65_000 else { throw VioletError("This app is too large to sign on this device.") }
    }

    static func sign(ipa: URL, p12: Data, password: String, profiles: [Data], options: VioletOptions, tweaks: [URL] = [],
                     keep: (@Sendable (URL) throws -> Void)? = nil) async throws -> VioletSignedApp {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }

        let key: ALTCertificate
        do { key = try ALTCertificate(p12Data: p12, password: password) }
        catch { throw VioletError("Cannot open the P12. Check its password and private key.") }
        guard key.x509.expiryDate > Date(), let der = key.data else {
            throw VioletError("The signing certificate has expired or cannot be read.")
        }
        // One old or damaged profile must not block the others.
        let available = profiles.compactMap { try? ALTProvisioningProfile(data: $0) }.filter { profile in
            profile.expirationDate > Date() && profile.creationDate <= Date() &&
            profile.certificates.contains(where: { $0.data == der })
        }
        guard !available.isEmpty else { throw VioletError("No current provisioning profile matches this certificate. Import a new one.") }

        let url: URL
        if try ipa.resourceValues(forKeys: [.isDirectoryKey]).isDirectory == true {
            // Violet's saved copy of an installed app is already unpacked.
            url = root.appendingPathComponent("App.app")
            try fm.copyItem(at: ipa, to: url)
        } else { url = try unpack(ipa, into: root) }
        try checkSize(url)
        try Task.checkCancellation()
        guard let original = ALTApplication(fileURL: url), let executable = original.executableURL else { throw VioletError("Invalid app bundle.") }
        guard try !VioletMachO.isEncrypted(Data(contentsOf: executable, options: .mappedIfSafe)) else {
            throw VioletError("This IPA is still encrypted by the App Store. Use a decrypted copy.")
        }
        #if os(iOS)
        let needed = original.minimumiOSVersion
        guard !options.minimum.isEmpty || ProcessInfo.processInfo.isOperatingSystemAtLeast(needed) else {
            throw VioletError("\(original.name) needs iOS \(needed.majorVersion).\(needed.minorVersion) or later.")
        }
        #endif
        let wanted = original.entitlements
        var notes = [String]()

        let oldID = original.bundleIdentifier
        let bundleID = options.id.trimmingCharacters(in: .whitespacesAndNewlines)
        let newID = bundleID.isEmpty ? oldID : bundleID
        guard VioletJIT.request(for: newID) != nil else { throw VioletError("Use letters, numbers, dots and hyphens in the bundle ID.") }
        // A Violet update may replace this copy, whatever ID it was signed with.
        guard newID != Bundle.main.bundleIdentifier || oldID == violetID || oldID == newID else {
            throw VioletError("That bundle ID belongs to Violet. Choose another one.")
        }
        let minimum = options.minimum.trimmingCharacters(in: .whitespaces)
        for value in [options.version, minimum] where !value.isEmpty {
            guard value.range(of: #"^[0-9]+(\.[0-9]+){0,3}$"#, options: .regularExpression) != nil else {
                throw VioletError("Use numeric versions like 1.2.3.")
            }
        }

        // These need their own profiles and signing rules. Leaving them in breaks installation.
        for (folder, label) in [("Watch", "Apple Watch app"), ("Extensions", "ExtensionKit extensions"), ("AppClips", "App Clip")] {
            let item = url.appendingPathComponent(folder)
            if fm.fileExists(atPath: item.path) { try fm.removeItem(at: item); notes.append("Removed: \(label)") }
        }
        try? fm.removeItem(at: url.appendingPathComponent("SC_Info"))

        try edit(url.appendingPathComponent("Info.plist")) { plist in
            plist["CFBundleIdentifier"] = newID
            if !options.name.isEmpty { plist["CFBundleDisplayName"] = options.name }
            if !options.version.isEmpty { plist["CFBundleShortVersionString"] = options.version }
            if !minimum.isEmpty { plist["MinimumOSVersion"] = minimum }
            if options.anyDevice { plist["UISupportedDevices"] = nil }
            if options.fileSharing {
                plist["UIFileSharingEnabled"] = true
                plist["LSSupportsOpeningDocumentsInPlace"] = true
            }
            var links = options.removeSchemes ? [] : plist["CFBundleURLTypes"] as? [[String: Any]] ?? []
            links = links.compactMap { link in
                guard let schemes = link["CFBundleURLSchemes"] as? [String] else { return link }
                var link = link
                link["CFBundleURLSchemes"] = schemes.filter { !$0.hasPrefix("sidestore-") }
                return schemes.allSatisfy { $0.hasPrefix("sidestore-") } ? nil : link
            }
            links.append(["CFBundleTypeRole": "Editor", "CFBundleURLName": newID, "CFBundleURLSchemes": [openScheme(newID)]])
            plist["CFBundleURLTypes"] = links
            var types = plist["UTExportedTypeDeclarations"] as? [[String: Any]] ?? []
            types.removeAll { ($0["UTTypeIdentifier"] as? String)?.hasPrefix("io.sidestore.Installed.") == true }
            types.append(["UTTypeConformsTo": [String](), "UTTypeDescription": "Installed by Violet", "UTTypeIconFiles": [String](),
                          "UTTypeIdentifier": installedType(newID), "UTTypeTagSpecification": [String: String]()])
            plist["UTExportedTypeDeclarations"] = types
            if let icon = options.icon {
                try icon.write(to: url.appendingPathComponent("VioletCustom.png"), options: .atomic)
                let icons = ["CFBundlePrimaryIcon": ["CFBundleIconFiles": ["VioletCustom"]]]
                plist["CFBundleIcons"] = icons
                plist["CFBundleIcons~ipad"] = icons
                plist["CFBundleIconFiles"] = ["VioletCustom"]
            }
        }
        let plugins = url.appendingPathComponent("PlugIns")
        var removed = 0
        if fm.fileExists(atPath: plugins.path) {
            for item in try fm.contentsOfDirectory(at: plugins, includingPropertiesForKeys: nil)
                where item.pathExtension.lowercased() == "appex" {
                guard let child = ALTApplication(fileURL: item) else { throw VioletError("Invalid extension metadata.") }
                let id = child.bundleIdentifier
                let target = VioletPolicy.remap(id, from: oldID, to: newID)
                let covered = target.hasPrefix(newID + ".") && available.contains { VioletPolicy.matches($0.bundleIdentifier, target) }
                if options.removeAll || options.excluded.contains(id) || (options.dropUncovered && !covered) {
                    try fm.removeItem(at: item)
                    removed += 1
                    continue
                }
                try edit(item.appendingPathComponent("Info.plist")) { plist in
                    plist["CFBundleIdentifier"] = target
                    if !minimum.isEmpty { plist["MinimumOSVersion"] = minimum }
                }
            }
        }
        if removed > 0 { notes.append("Removed: \(removed) app extension\(removed == 1 ? "" : "s")") }
        try VioletTweaks.install(tweaks, into: url, executable: executable)
        if !tweaks.isEmpty { notes.append("Tweaks added: \(tweaks.count)") }
        try Task.checkCancellation()

        guard let app = ALTApplication(fileURL: url) else { throw VioletError("Invalid app bundle.") }
        guard app.appExtensions.allSatisfy({ $0.bundleIdentifier.hasPrefix(app.bundleIdentifier + ".") }) else {
            throw VioletError("An extension still uses the original ID. Keep that ID or remove the extension.")
        }
        var selected = [ALTProvisioningProfile]()
        for bundle in [app] + Array(app.appExtensions) {
            let exact = available.filter({ VioletPolicy.matches($0.bundleIdentifier, bundle.bundleIdentifier) }).max(by: {
                let a = $0.bundleIdentifier == bundle.bundleIdentifier
                let b = $1.bundleIdentifier == bundle.bundleIdentifier
                return a == b ? $0.expirationDate < $1.expirationDate : b
            })
            // iOS checks the application-identifier in the signature against the profile. It doesn't compare the app's own bundle ID.
            // So a profile made for one app can sign others, as long as they carry that profile's identifier.
            let shared = bundle.bundleIdentifier == app.bundleIdentifier ? available.filter { !$0.bundleIdentifier.contains("*") }.max(by: {
                // Prefer one that Violet isn't using itself.
                let a = $0.bundleIdentifier != Bundle.main.bundleIdentifier
                let b = $1.bundleIdentifier != Bundle.main.bundleIdentifier
                return a == b ? $0.expirationDate < $1.expirationDate : b
            }) : nil
            if exact == nil, let shared { notes.append("Signed with a profile made for \(shared.bundleIdentifier)") }
            guard var profile = exact ?? shared else {
                throw VioletError("Your profile doesn’t cover \(bundle.bundleIdentifier). Use the profile’s bundle ID or import a matching profile.")
            }
            #if os(iOS)
            // iOS only updates an app that keeps its application-identifier. Another signer may have given Violet a different one.
            if oldID == violetID, bundle.bundleIdentifier == Bundle.main.bundleIdentifier,
               let current = ALTApplication(fileURL: Bundle.main.bundleURL)?.entitlements["application-identifier"] as? String,
               let allowed = profile.entitlements["application-identifier"] as? String,
               current == allowed || (allowed.hasSuffix("*") && current.hasPrefix(String(allowed.dropLast()))) {
                profile.identifier = current
            }
            #endif
            profile.bundleIdentifier = bundle.bundleIdentifier
            selected.append(profile)
        }
        let main = selected[0]
        guard selected.allSatisfy({ $0.teamIdentifier == main.teamIdentifier }) else {
            throw VioletError("All profiles must belong to one team.")
        }
        let granted = main.entitlements
        let lost = Set(wanted.keys.filter { granted[$0] == nil }.compactMap(readable)).sorted()
        if !lost.isEmpty { notes.append("Not included in your profile: " + lost.joined(separator: ", ")) }

        let team = ALTTeam(identifier: main.teamIdentifier, name: main.teamName, type: .unknown)
        let signer = ALTSigner(team: team, certificate: key)
        try await signer.signApp(at: url, provisioningProfiles: selected)
        try Task.checkCancellation()
        let output = try fm.zipAppBundle(at: url)
        let saved = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try fm.createDirectory(at: saved, withIntermediateDirectories: true)
        let label = (app.name + "-" + app.version).filter { $0.isLetter || $0.isNumber || "-_.".contains($0) }
        let result = saved.appendingPathComponent(String(label.prefix(90)) + "-Signed.ipa")
        try fm.moveItem(at: output, to: result)
        do { try keep?(url) } catch {
            try? fm.removeItem(at: saved)
            throw error
        }
        let expiry = selected.reduce(key.x509.expiryDate) { min($0, $1.expirationDate) }
        return VioletSignedApp(url: result, name: app.name, bundle: app.bundleIdentifier,
                               version: app.version, expires: expiry,
                               devices: selected.map { $0.deviceIDs },
                               allowsInstallation: selected.allSatisfy(supportsInstallation),
                               origin: oldID, notes: notes)
    }
}
