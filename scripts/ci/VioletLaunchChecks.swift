import CoreData

@main
struct VioletLaunchChecks {
    static func main() throws {
        let now = Date()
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
