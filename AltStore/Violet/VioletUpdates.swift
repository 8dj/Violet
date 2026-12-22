#if os(iOS)
import Foundation

/// Finds newer versions of Violet and of apps signed from sources.
enum VioletUpdates {
    struct App { let version: String; let url: URL; let expected: VioletExpected }
    struct Release: Codable {
        let number: Int
        let url: URL
        let size: Int64
        let digest: String?
        var expected: VioletExpected { VioletExpected(size: size, digest: digest) }
    }

    static func number(_ tag: String) -> Int? {
        guard tag.hasPrefix("violet-v"), let range = tag.range(of: "-beta.") else { return nil }
        return Int(tag[range.upperBound...])
    }

    static func violet() async -> Release? {
        let defaults = UserDefaults.standard
        guard !defaults.bool(forKey: "violet.offline") else { return nil }
        let saved = defaults.data(forKey: "violet.release").flatMap { try? JSONDecoder().decode(Release.self, from: $0) }
        let fresh = Date().timeIntervalSince1970 - defaults.double(forKey: "violet.releaseChecked") < 6 * 3600
        var latest = saved
        if !fresh, let url = URL(string: "https://api.github.com/repos/8dj/Violet/releases"),
           let (data, response) = try? await URLSession.shared.data(from: url), (response as? HTTPURLResponse)?.statusCode == 200,
           let list = try? JSONDecoder().decode([VioletDownloads.Release].self, from: data) {
            defaults.set(Date().timeIntervalSince1970, forKey: "violet.releaseChecked")
            let found = list.filter { !$0.draft }.compactMap { item -> Release? in
                guard let number = number(item.tag_name),
                      let asset = item.assets.first(where: { $0.name.hasSuffix("NoWidget.ipa") }) else { return nil }
                return Release(number: number, url: asset.browser_download_url, size: asset.size,
                               digest: asset.digest?.replacingOccurrences(of: "sha256:", with: ""))
            }.max { $0.number < $1.number }
            if let found, let data = try? JSONEncoder().encode(found) { defaults.set(data, forKey: "violet.release"); latest = found }
        }
        guard let latest, latest.number > VioletBrand.release else { return nil }
        return latest
    }

    @MainActor static func apps(_ records: [VioletRecord]) -> [UUID: App] {
        guard DatabaseManager.shared.isStarted else { return [:] }
        var newest = [String: VioletRecord]()
        for record in records {
            let id = record.origin ?? record.bundle
            if let old = newest[id], old.version.compare(record.version, options: .numeric) != .orderedAscending { continue }
            newest[id] = record
        }
        guard !newest.isEmpty else { return [:] }
        let predicate = NSPredicate(format: "%K IN %@", #keyPath(StoreApp.bundleIdentifier), Array(newest.keys))
        var result = [UUID: App]()
        for app in StoreApp.all(satisfying: predicate, in: DatabaseManager.shared.viewContext) {
            guard let record = newest[app.bundleIdentifier], let next = app.latestSupportedVersion,
                  record.version.compare(next.version, options: .numeric) == .orderedAscending else { continue }
            result[record.id] = App(version: next.version, url: next.downloadURL,
                                    expected: VioletExpected(id: app.bundleIdentifier, version: next.version, build: next.buildVersion,
                                                             size: next.size, digest: next.sha256))
        }
        return result
    }
}
#endif
