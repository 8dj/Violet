import CoreData

enum VioletLaunchPolicy {
    // The app has one SQLite store. Check its actual URL, not the success
    // of the later registration step or the presence of an unrelated store.
    static func hasLoadedStore(_ container: NSPersistentContainer) -> Bool {
        let descriptions = container.persistentStoreDescriptions
        guard descriptions.count == 1, let url = descriptions.first?.url else { return false }
        return container.persistentStoreCoordinator.persistentStore(for: url) != nil
    }

    // Only used to inventory Violet's own optional extensions at launch.
    static func canRegisterExtension(expiration: Date?, now: Date = Date()) -> Bool {
        guard let expiration else { return false }
        return expiration > now
    }
}
