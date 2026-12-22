#if os(iOS)
import Foundation
import CryptoKit
import SideSign
import WidgetKit
import UserNotifications

/// Rejects a download that isn't the file its source promised.
struct VioletExpected: Sendable {
    var digest: String?

    func verify(_ url: URL) throws {
        guard let digest = digest?.trimmingCharacters(in: .whitespaces).lowercased(), !digest.isEmpty else { return }
        var hash = SHA256()
        let file = try FileHandle(forReadingFrom: url)
        defer { try? file.close() }
        while let part = try file.read(upToCount: 1_048_576), !part.isEmpty { hash.update(data: part) }
        guard hash.finalize().map({ String(format: "%02x", $0) }).joined() == digest else {
            throw VioletError("The download doesn’t match its source’s checksum, so Violet didn’t install it.")
        }
    }
}

/// An IPA saved by Beta 9 or earlier. Violet now installs directly, but keeps these until their owner deletes them.
struct VioletRecord: Codable, Identifiable, Sendable {
    let id: UUID
    var name: String
    let version: String
    let date: Date
    let size: Int
    var folder: URL { VioletLibrary.root.appendingPathComponent(id.uuidString) }
    var url: URL { folder.appendingPathComponent("App.ipa") }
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
#endif
