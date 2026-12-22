import CoreData

@main
struct VioletLaunchChecks {
    static func main() throws {
        precondition(VioletJIT.request(for: " com.example.App-1 ")?.absoluteString == "stikdebug://enable-jit?bundle-id=com.example.App-1")
        for bad in ["", "a..b", "com.app&pid=1", "foo/bar", "app?x", ".app"] {
            precondition(VioletJIT.request(for: bad) == nil)
        }
        let now = Date()
        let key = Data([0x30, 1, 2])
        let profile = Data([4, 5])
        let encoder = PropertyListEncoder()
        let saved = VioletIdentity(key: key, profiles: [profile], label: "Legacy", expires: now)
        precondition(VioletPolicy.matches("com.demo.*", "com.demo.app"))
        precondition(!VioletPolicy.matches("com.demo.*", "com.demox.app"))
        precondition(!VioletPolicy.matches("*", "com..bad"))
        precondition(VioletPolicy.remap("com.app.widget", from: "com.app", to: "org.clone") == "org.clone.widget")
        var vault = VioletIdentity.Vault(saved: saved)
        let second = VioletIdentity(key: Data([3]), profiles: [profile], label: "Second", expires: now)
        vault.select(second)
        precondition(vault.saved == second && vault.others == [saved])
        vault.select(saved)
        let switched = try VioletIdentity.decode(encoder.encode(vault))
        precondition(switched.saved == saved && switched.others == [second])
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
