#if os(iOS)
import Foundation
import CryptoKit
import SideSign
import WidgetKit
import UserNotifications

struct VioletExpected: Sendable {
    var id: String?
    var version: String?
    var build: String?
    var size: Int64?
    var digest: String?

    func verify(_ url: URL) throws {
        guard size != nil || digest != nil else { return }
        let bytes = try Data(contentsOf: url, options: .mappedIfSafe)
        if let size, size > 0, bytes.count != size { throw VioletError("File size differs from the source. Download again.") }
        if let digest, !digest.isEmpty {
            let actual = SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined()
            guard actual == digest.lowercased() else { throw VioletError("Checksum mismatch. This file was rejected.") }
        }
    }
}

struct VioletRecord: Codable, Identifiable, Sendable {
    let id: UUID
    var name: String
    let bundle: String
    let version: String
    let date: Date
    let size: Int
    let expiry: Date?
    let extensions: [String]
    let details: String
    let debug: Bool?
    var favorite = false
    var origin: String?
    var install: Bool?
    var notes: [String]?
    var folder: URL { VioletLibrary.root.appendingPathComponent(id.uuidString) }
    var url: URL { folder.appendingPathComponent("App.ipa") }
    var icon: URL { folder.appendingPathComponent("Icon.png") }
    var filename: String {
        let safe = (name + "-" + version).filter { $0.isLetter || $0.isNumber || "-_.".contains($0) }
        return String(safe.prefix(90)) + (expiry == nil ? "" : "-Signed") + ".ipa"
    }

    func persist() throws {
        try JSONEncoder().encode(self).write(to: folder.appendingPathComponent("info.json"), options: [.atomic, .completeFileProtection])
    }
}

enum VioletLibrary {
    static let root = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("VioletLibrary")
    static func list() -> [VioletRecord] {
        let folders = (try? FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)) ?? []
        return folders.compactMap { folder -> VioletRecord? in
            guard let data = try? Data(contentsOf: folder.appendingPathComponent("info.json")),
                  let item = try? JSONDecoder().decode(VioletRecord.self, from: data),
                  item.id.uuidString == folder.lastPathComponent, FileManager.default.fileExists(atPath: item.url.path) else { return nil }
            return item
        }.sorted { $0.date > $1.date }
    }

    static func inspect(_ url: URL, expected: VioletExpected = .init(), signed: VioletSignedApp? = nil) throws -> VioletRecord {
        try expected.verify(url)
        let fm = FileManager.default
        let temp = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try fm.createDirectory(at: temp, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: temp) }
        let unpacked = try VioletSigning.unpack(url, into: temp)
        guard let app = ALTApplication(fileURL: unpacked) else { throw VioletError("Invalid app bundle.") }
        if let id = expected.id, app.bundleIdentifier != id { throw VioletError("The app ID differs from the source.") }
        if let version = expected.version, app.version != version { throw VioletError("The downloaded version differs from the source.") }
        if let build = expected.build, !build.isEmpty, app.buildVersion != build { throw VioletError("Unexpected build number.") }
        if expected.id != nil, !ProcessInfo.processInfo.isOperatingSystemAtLeast(app.minimumiOSVersion) {
            throw VioletError("This app needs a newer version of iOS.")
        }
        let permissions = app.infoPlist.keys.filter { $0.hasSuffix("UsageDescription") }.sorted()
        let binary = app.dumpMachOInfo().split(separator: "\n").filter { $0.hasPrefix("Architectures:") || $0.hasPrefix("Encrypted") }.joined(separator: "\n")
        let minimum = app.minimumiOSVersion
        let summary = ["Build \(app.buildVersion) · iOS \(minimum.majorVersion).\(minimum.minorVersion)+", binary,
                       "Permissions\n" + permissions.joined(separator: "\n"),
                       "Entitlements\n" + app.entitlements.keys.sorted().joined(separator: "\n")].joined(separator: "\n\n")
        var record = VioletRecord(id: UUID(), name: app.name, bundle: app.bundleIdentifier, version: app.version,
                                  date: Date(), size: try url.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0,
                                  expiry: signed?.expires, extensions: app.appExtensions.map(\.bundleIdentifier).sorted(),
                                  details: summary, debug: signed.map { _ in app.entitlements["get-task-allow"] as? Bool == true })
        record.origin = signed?.origin
        record.install = signed?.allowsInstallation
        record.notes = signed?.notes
        try Task.checkCancellation()
        try fm.createDirectory(at: record.folder, withIntermediateDirectories: true, attributes: [.protectionKey: FileProtectionType.complete])
        do {
            try fm.copyItem(at: url, to: record.url)
            try fm.setAttributes([.protectionKey: FileProtectionType.complete], ofItemAtPath: record.url.path)
            if let image = app.iconURL, image.resolvingSymlinksInPath().path.hasPrefix(unpacked.resolvingSymlinksInPath().path + "/") {
                try? fm.copyItem(at: image, to: record.icon)
            }
            try record.persist()
            return record
        } catch {
            try? fm.removeItem(at: record.folder)
            throw error
        }
    }

    /// The document picker leaves private copies behind. Remove them once they have been read.
    static func discard(_ url: URL) {
        let temp = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().path + "/"
        guard url.isFileURL, url.resolvingSymlinksInPath().path.hasPrefix(temp) else { return }
        try? FileManager.default.removeItem(at: url)
    }

    /// Clears leftovers from interrupted work. Runs once at launch, before anything uses the folder.
    static func sweep() {
        let fm = FileManager.default
        for item in (try? fm.contentsOfDirectory(at: fm.temporaryDirectory, includingPropertiesForKeys: [.contentModificationDateKey])) ?? [] {
            let date = (try? item.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate ?? Date()
            if Date().timeIntervalSince(date) > 3600 { try? fm.removeItem(at: item) }
        }
    }

    static func widget(_ expiry: Date?, signed: String? = nil) {
        guard let group = Bundle.main.altstoreAppGroup, let defaults = UserDefaults(suiteName: group) else { return }
        defaults.set(expiry, forKey: "violet.expiry")
        if let signed { defaults.set(signed, forKey: "violet.recent") }
        WidgetCenter.shared.reloadAllTimelines()
    }

    static func remind(_ date: Date, name: String) async throws {
        let center = UNUserNotificationCenter.current()
        guard try await center.requestAuthorization(options: [.alert, .sound]) else { throw VioletError("Allow notifications in Settings.") }
        guard date > Date() else { throw VioletError("Already expired.") }
        let content = UNMutableNotificationContent()
        content.title = "Violet expiration reminder"
        content.body = "\(name) expires on \(date.formatted(date: .abbreviated, time: .omitted))."
        let trigger = UNTimeIntervalNotificationTrigger(timeInterval: max(2, date.timeIntervalSinceNow - 3 * 86400), repeats: false)
        try await center.add(UNNotificationRequest(identifier: "violet.\(name).\(date.timeIntervalSince1970)", content: content, trigger: trigger))
    }
}

@MainActor
final class VioletTransfer: ObservableObject {
    @Published var progress: Progress?
    @Published var paused = false
    private var task: URLSessionDownloadTask?
    func pause() {
        if paused { task?.resume() } else { task?.suspend() }
        paused.toggle()
    }
    func cancel() { task?.cancel() }
    func fetch(_ url: URL) async throws -> URL {
        guard !UserDefaults.standard.bool(forKey: "violet.offline") else { throw VioletError("Turn off offline signing to download.") }
        guard url.scheme?.lowercased() == "https", url.host != nil else { throw VioletError("Paste a secure HTTPS link.") }
        defer { task = nil; progress = nil; paused = false }
        return try await withCheckedThrowingContinuation { continuation in
            let download = URLSession.shared.downloadTask(with: url) { file, response, error in
                do {
                    if let error { throw error }
                    guard let file, let http = response as? HTTPURLResponse, http.url?.scheme == "https",
                          (200...299).contains(http.statusCode) else { throw VioletError("Download failed. Check the link.") }
                    let target = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".ipa")
                    try FileManager.default.moveItem(at: file, to: target)
                    continuation.resume(returning: target)
                } catch { continuation.resume(throwing: error) }
            }
            task = download
            progress = download.progress
            download.resume()
        }
    }
}
#endif
