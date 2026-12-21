import CoreData

@main
struct VioletLaunchChecks {
    static func main() throws {
        let suite = UUID().uuidString
        let settings = UserDefaults(suiteName: suite)!
        defer { settings.removePersistentDomain(forName: suite) }
        precondition(!VioletSigningPreference.usesCertificate(in: settings))
        VioletSigningPreference.selectCertificate(true, in: settings)
        precondition(VioletSigningPreference.usesCertificate(in: UserDefaults(suiteName: suite)!))
        VioletSigningPreference.selectCertificate(false, in: settings)
        precondition(!VioletSigningPreference.usesCertificate(in: settings))
        let now = Date()
        let key = Data([0x30, 1, 2])
        let profile = Data([4, 5])
        let encoder = PropertyListEncoder()
        let saved = VioletIdentity(key: key, profiles: [profile], label: "Legacy", expires: now)
        let legacy = try VioletIdentity.decode(encoder.encode(saved))
        precondition(legacy.saved == saved && legacy.draft == nil)
        for draft in [VioletIdentity.Draft(key: key), .init(profiles: [profile]), .init(key: key, profiles: [profile])] {
            for previous in [nil, saved] {
                let vault = VioletIdentity.Vault(saved: previous, draft: draft)
                let restored = try VioletIdentity.decode(encoder.encode(vault))
                precondition(restored == vault)
            }
        }
        print("Violet signing draft and migration checks passed")
        precondition(!VioletLaunchPolicy.canRegisterExtension(expiration: nil, now: now))
        precondition(!VioletLaunchPolicy.canRegisterExtension(expiration: now, now: now))
        precondition(VioletLaunchPolicy.canRegisterExtension(expiration: now.addingTimeInterval(60), now: now))

        let model = NSManagedObjectModel()
        let entity = NSEntityDescription()
        entity.name = "LaunchCheck"
        entity.managedObjectClassName = "NSManagedObject"
        model.entities = [entity]
        let db = NSPersistentContainer(name: "LaunchCheck", managedObjectModel: model)
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let url = folder.appendingPathComponent("LaunchCheck.sqlite")
        db.persistentStoreDescriptions = [NSPersistentStoreDescription(url: url)]
        let coordinator = db.persistentStoreCoordinator
        precondition(!VioletLaunchPolicy.hasLoadedStore(db))
        // A failed registration leaves the first SQLite store attached.
        let first = try coordinator.addPersistentStore(ofType: NSSQLiteStoreType, configurationName: nil, at: url, options: nil)
        for _ in 0..<5 {
            precondition(VioletLaunchPolicy.hasLoadedStore(db))
            precondition(coordinator.persistentStores.count == 1)
        }
        try coordinator.remove(first)
        precondition(!VioletLaunchPolicy.hasLoadedStore(db))
        print("Violet launch checks passed")
    }
}
