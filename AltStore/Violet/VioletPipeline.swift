#if os(iOS)
import UIKit
import CoreData
import SideSign
import Nuke

struct VioletBox<Value>: @unchecked Sendable { let value: Value }

/// Every install, update and re-sign in Violet runs through here:
/// get the app, sign it with the saved certificate, hand it to iOS, remember it.
@MainActor
enum VioletPipeline {
    struct Extras {
        var ask = false
        var exportOnly = false
    }

    private struct Facts {
        var url: URL?
        var name = ""
        var bundle = ""
        var digest: String?
        var version: String?
        var build: String?
        var store: NSManagedObjectID?
        var installed: NSManagedObjectID?
        var resigned: String?
        var fromStore: Bool { store != nil }
    }

    private static var tail: Task<Void, Never>?

    /// Installs wait their turn, because iOS shows one prompt at a time.
    static func run(_ operation: AppOperation, extras: Extras = .init(), progress: Progress, context: NSManagedObjectContext) async throws -> InstalledApp {
        let previous = tail
        let gate = Gate()
        tail = Task { await gate.wait() }
        defer { gate.open() }
        await previous?.value
        try Task.checkCancellation()
        return try await work(operation, extras: extras, progress: progress, context: context)
    }

    @MainActor private final class Gate {
        private var waiting: CheckedContinuation<Void, Never>?
        private var done = false
        func wait() async { if done { return }; await withCheckedContinuation { waiting = $0 } }
        func open() { done = true; waiting?.resume(); waiting = nil }
    }

    private static func facts(_ operation: AppOperation) -> Facts {
        func read(_ app: AppProtocol) -> Facts {
            var facts = Facts()
            facts.name = app.name
            facts.bundle = app.bundleIdentifier
            facts.url = app.url
            var version = app as? AppVersion
            let store = app as? StoreApp ?? version?.app ?? app.storeApp
            if version == nil, app is StoreApp { version = store?.latestSupportedVersion }
            if let store {
                facts.store = store.objectID
                facts.name = store.name
                facts.bundle = store.bundleIdentifier
                if !(app is InstalledApp) { facts.url = version?.downloadURL ?? store.downloadURL }
            }
            if let version {
                facts.version = version.version
                facts.build = version.buildVersion
                facts.digest = version.sha256
            }
            if let installed = app as? InstalledApp ?? store?.installedApp {
                facts.installed = installed.objectID
                facts.resigned = installed.resignedBundleIdentifier
                if app is InstalledApp {
                    // Re-signing keeps the version the source listed.
                    facts.url = installed.fileURL
                    facts.version = installed.version
                    facts.build = installed.storeBuildVersion
                    facts.digest = nil
                }
            }
            return facts
        }
        let app = operation.app
        if let context = (app as? NSManagedObject)?.managedObjectContext {
            var facts = Facts()
            context.performAndWait { facts = read(app) }
            return facts
        }
        return read(app)
    }

    private static func work(_ operation: AppOperation, extras: Extras, progress: Progress, context: NSManagedObjectContext) async throws -> InstalledApp {
        var facts = facts(operation)
        let identity = try await VioletCredentials.unlock()
        progress.completedUnitCount = 2

        guard let source = facts.url else { throw VioletError("This app has no download for your iOS version.") }
        var file = source
        var temporary = [URL]()
        defer { temporary.forEach(VioletLibrary.discard) }
        if !source.isFileURL {
            file = try await download(source, digest: facts.digest, into: progress)
            temporary.append(file)
        } else {
            guard FileManager.default.fileExists(atPath: file.path) else {
                throw VioletError("Violet no longer has a copy of \(facts.name). Add its IPA again.")
            }
            if facts.installed == nil { temporary.append(file) }
        }
        progress.completedUnitCount = max(progress.completedUnitCount, 50)

        let found = try await Task.detached { [file] in try AppManager.readAppMetadata(from: file, packageType: file.pathExtension == "app" ? .app : .ipa) }.value
        if facts.fromStore, found.bundleIdentifier != facts.bundle, found.bundleIdentifier != facts.resigned {
            throw VioletError("This source listed \(facts.name), but the download is a different app (\(found.bundleIdentifier)). Violet didn’t install it.")
        }
        if !facts.fromStore, facts.installed == nil {
            facts.name = found.name
            facts.bundle = found.bundleIdentifier
            let known = NSPredicate(format: "%K == %@", #keyPath(InstalledApp.bundleIdentifier), found.bundleIdentifier)
            if let existing = InstalledApp.first(satisfying: known, in: DatabaseManager.shared.viewContext) { facts.resigned = existing.resignedBundleIdentifier }
        }

        var options = VioletOptions(), tweaks = [URL]()
        options.id = try target(facts, identity.profiles)
        if extras.ask || UserDefaults.standard.bool(forKey: "violet.askOptions") {
            guard let answer = await VioletOptionsView.ask(name: facts.name, bundle: facts.bundle, start: options) else { throw CancellationError() }
            options = answer.options
            tweaks = answer.tweaks
            temporary += tweaks
        }
        let taken = options.id
        let conflict = NSPredicate(format: "%K == %@ AND %K != %@", #keyPath(InstalledApp.resignedBundleIdentifier), taken, #keyPath(InstalledApp.bundleIdentifier), facts.bundle)
        if let other = InstalledApp.first(satisfying: conflict, in: DatabaseManager.shared.viewContext) {
            throw VioletError("\(other.name) already uses the app ID \(taken). Hold + and choose Change App Before Installing to pick another one.")
        }

        // iOS only replaces an app when both copies come from the same team.
        if !extras.exportOnly, VioletInstaller.isInstalled(taken), let id = facts.installed ?? existing(taken),
           let app = try? DatabaseManager.shared.viewContext.existingObject(with: id) as? InstalledApp,
           let old = ALTApplication(fileURL: app.fileURL)?.provisioningProfile?.teamIdentifier,
           let new = identity.profiles.lazy.compactMap({ try? ALTProvisioningProfile(data: $0) }).first?.teamIdentifier, old != new {
            throw VioletError("\(app.name) was signed with a different certificate, and iOS won’t replace it. Delete it from your Home Screen, then install it again.")
        }

        let copy = UUID().uuidString
        let slot = InstalledApp.payloadURL(forSignature: copy)
        let exportOnly = extras.exportOnly
        var saved = false
        defer { if !saved { try? FileManager.default.removeItem(at: slot.deletingLastPathComponent()) } }
        let signed = try await Task.detached { [file, options, tweaks] in
            try await VioletSigning.sign(ipa: file, p12: identity.key, password: identity.password, profiles: identity.profiles, options: options, tweaks: tweaks) { app in
                guard !exportOnly else { return }
                try FileManager.default.createDirectory(at: slot.deletingLastPathComponent(), withIntermediateDirectories: true)
                try FileManager.default.moveItem(at: app, to: slot)
            }
        }.value
        temporary.append(signed.url.deletingLastPathComponent())
        // The same goes for the identifier inside the signature, which changes with a different kind of profile.
        if !extras.exportOnly, VioletInstaller.isInstalled(taken), let id = facts.installed ?? existing(taken),
           let app = try? DatabaseManager.shared.viewContext.existingObject(with: id) as? InstalledApp,
           let old = ALTApplication(fileURL: app.fileURL)?.entitlements["application-identifier"] as? String,
           let new = ALTApplication(fileURL: slot)?.entitlements["application-identifier"] as? String, old != new {
            throw VioletError("\(app.name) was signed with a different profile, and iOS won’t replace it. Delete it from your Home Screen, then install it again.")
        }
        try Task.checkCancellation()
        progress.completedUnitCount = 75

        if exportOnly {
            await VioletAlert.share(signed.url)
            throw CancellationError()
        }
        // iOS closes Violet while replacing it, so Violet's own record is saved first.
        let isViolet = signed.bundle == Bundle.main.bundleIdentifier
        if !isViolet {
            try await VioletInstaller.install(signed) { progress.completedUnitCount = 75 + Int64($0 * 24) }
        }
        let result = try await remember(signed, copy: copy, slot: slot, facts: facts, serial: identity.serial, context: context)
        saved = true
        if isViolet {
            do { try await VioletInstaller.install(signed) { progress.completedUnitCount = 75 + Int64($0 * 24) } } catch {
                // Still the old version, so keep offering the update.
                let box = VioletBox(value: (context, result.objectID)), running = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String
                await context.perform {
                    guard let running, let app = try? box.value.0.existingObject(with: box.value.1) as? InstalledApp else { return }
                    app.version = running
                    try? box.value.0.save()
                }
                throw error
            }
        }
        progress.completedUnitCount = 100
        VioletLibrary.widget(identity.until, signed: signed.name)
        return result
    }

    private static func existing(_ resigned: String) -> NSManagedObjectID? {
        InstalledApp.first(satisfying: NSPredicate(format: "%K == %@", #keyPath(InstalledApp.resignedBundleIdentifier), resigned), in: DatabaseManager.shared.viewContext)?.objectID
    }

    /// Picks the bundle ID that the person's profile allows.
    private static func target(_ facts: Facts, _ profiles: [Data]) throws -> String {
        let running = Bundle.main.bundleIdentifier ?? ""
        if facts.bundle == VioletSigning.violetID { return running }
        let all = profiles.compactMap { try? ALTProvisioningProfile(data: $0) }
        let parsed = all.filter { $0.expirationDate > Date() }
        guard !parsed.isEmpty else {
            let ended = all.map(\.expirationDate).max().map { " on " + $0.formatted(date: .abbreviated, time: .omitted) } ?? ""
            throw VioletError("Your provisioning profile expired\(ended). Add a new one in Settings → Certificates.")
        }
        func covered(_ id: String) -> Bool { parsed.contains { VioletPolicy.matches($0.bundleIdentifier, id) } }
        if let resigned = facts.resigned, covered(resigned) { return resigned }
        if covered(facts.bundle) { return facts.bundle }
        // A profile for com.team.* covers com.team.<the app's own ID>.
        if let wide = parsed.first(where: { $0.bundleIdentifier.hasSuffix(".*") }) { return wide.bundleIdentifier.dropLast() + facts.bundle }
        // A profile made for one app still signs others under their own IDs.
        return facts.resigned ?? facts.bundle
    }

    private static func download(_ url: URL, digest: String?, into progress: Progress) async throws -> URL {
        var address = url
        // Without a checksum, plain HTTP could be swapped for another app on the way.
        if url.scheme?.lowercased() == "http", digest == nil, var parts = URLComponents(url: url, resolvingAgainstBaseURL: false) {
            parts.scheme = "https"
            address = parts.url ?? url
        }
        guard ["http", "https"].contains(address.scheme?.lowercased() ?? ""), address.host != nil else { throw VioletError("This download link isn’t valid.") }
        let file: URL = try await withCheckedThrowingContinuation { next in
            let task = URLSession.shared.downloadTask(with: address) { file, response, error in
                do {
                    if let error { throw error }
                    guard let file, let http = response as? HTTPURLResponse else { throw VioletError("The download failed. Try again.") }
                    guard (200...299).contains(http.statusCode) else {
                        throw VioletError(http.statusCode == 404 ? "The source’s download link no longer works (404). Try refreshing the source." : "The download server returned an error (\(http.statusCode)). Try again later.")
                    }
                    let target = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".ipa")
                    try FileManager.default.moveItem(at: file, to: target)
                    next.resume(returning: target)
                } catch { next.resume(throwing: error) }
            }
            progress.addChild(task.progress, withPendingUnitCount: 48)
            task.resume()
        }
        do { try await Task.detached { try VioletExpected(digest: digest).verify(file) }.value } catch {
            try? FileManager.default.removeItem(at: file)
            throw error
        }
        return file
    }

    private static func remember(_ signed: VioletSignedApp, copy: String, slot: URL, facts: Facts, serial: String, context: NSManagedObjectContext) async throws -> InstalledApp {
        let box = VioletBox(value: context), info = VioletBox(value: facts)
        let result: VioletBox<InstalledApp> = try await context.perform {
            let context = box.value, facts = info.value
            guard let bundle = ALTApplication(fileURL: slot) else { throw VioletError("Violet couldn’t save its copy of this app.") }
            let match = NSPredicate(format: "%K == %@", #keyPath(InstalledApp.resignedBundleIdentifier), signed.bundle)
            let app = try InstalledApp.first(satisfying: match, in: context)
                ?? InstalledApp(resignedAppBundle: bundle, originalBundleIdentifier: facts.bundle, certificateSerialNumber: serial, storeBuildVersion: facts.build, context: context)
            app.update(resignedAppBundle: bundle, certificateSerialNumber: serial, storeBuildVersion: facts.build)
            app.certificateStatus = .valid(isCrossSigned: false)
            app.expirationDate = signed.expires
            app.refreshedDate = Date()
            app.appBundleFingerprint = copy
            app.isActive = true
            if let id = facts.store, let store = context.object(with: id) as? StoreApp {
                app.storeApp = store
                app.releaseTrack = store.latestSupportedVersion?.releaseTrack
                // Follow the source's version, or a mismatch inside the app would show an update forever.
                if let version = facts.version { app.version = version }
            }
            try context.save()
            return VioletBox(value: app)
        }
        return result.value
    }
}

extension InstalledApp {
    /// Some apps keep their icon only inside a compiled asset catalog. Use the source's picture for those.
    /// Don't load it with UIImage(named:in:): that crashes for some of them.
    @MainActor
    func violetIcon() async -> UIImage? {
        if let icon = try? await loadIcon() { return icon }
        if let url = storeApp?.iconURL, let icon = try? await ImagePipeline.shared.image(for: url) { return icon }
        return UIImage(systemName: "app.dashed")?.withTintColor(.secondaryLabel, renderingMode: .alwaysOriginal)
    }
}

extension AppManager {
    /// Starts work in the background and reports progress the way SideStore's screens expect.
    func violet(_ operation: AppOperation, extras: VioletPipeline.Extras = .init(), group: RefreshGroup? = nil,
                completion: @escaping (Result<InstalledApp, Error>) -> Void) -> RefreshGroup {
        let group = group ?? RefreshGroup(dbContext: DatabaseManager.shared.persistentContainer.newBackgroundContext())
        let box = VioletBox(value: (operation, extras, group, completion))
        self.set(group.progress, for: operation)
        group.progress.cancellationHandler = { box.value.2.cancel() }
        group.activeTask = Task { @MainActor in
            let (operation, extras, group, completion) = box.value
            let result = await self.violetResult(operation, extras: extras, progress: group.progress, context: group.dbContext)
            self.set(nil, for: operation)
            group.progress.cancellationHandler = nil
            group.set(result, forAppWithBundleIdentifier: operation.bundleIdentifier)
            completion(result)
            NotificationCenter.default.post(name: .violetInstallEnded, object: nil)
        }
        return group
    }

    @MainActor
    func violetResult(_ operation: AppOperation, extras: VioletPipeline.Extras = .init(), progress: Progress, context: NSManagedObjectContext) async -> Result<InstalledApp, Error> {
        do { return .success(try await VioletPipeline.run(operation, extras: extras, progress: progress, context: context)) }
        catch let error where error is CancellationError || (error as? URLError)?.code == .cancelled || Task.isCancelled { return .failure(CancellationError()) }
        catch {
            self.log(error, operation: operation.loggedErrorOperation, app: operation.app)
            return .failure(self.getMappedError(for: operation, error: error))
        }
    }

    func violetRefresh(_ apps: [InstalledApp], group: RefreshGroup?) -> RefreshGroup {
        let group = group ?? RefreshGroup(dbContext: DatabaseManager.shared.persistentContainer.newBackgroundContext())
        let box = VioletBox(value: (apps, group))
        var parts = [Progress]()
        for app in apps {
            let part = Progress.discreteProgress(totalUnitCount: 100)
            group.progress.addChild(part, withPendingUnitCount: 100 / Int64(max(1, apps.count)))
            parts.append(part)
            self.set(part, for: .refresh(app))
        }
        group.activeTask = Task { @MainActor in
            let (apps, group) = box.value
            var stopped = false
            for (index, app) in apps.enumerated() {
                let result: Result<InstalledApp, Error> = stopped ? .failure(CancellationError())
                    : await self.violetResult(.refresh(app), progress: parts[index], context: group.dbContext)
                // Cancelling one prompt cancels the rest, instead of asking again for each app.
                if case .failure(let error) = result, error is CancellationError { stopped = true }
                self.set(nil, for: .refresh(app))
                group.set(result, forAppWithBundleIdentifier: app.bundleIdentifier)
            }
            group.completionHandler?(group.results)
            NotificationCenter.default.post(name: .violetInstallEnded, object: nil)
        }
        return group
    }

    /// StikDebug attaches a debugger, which only works for apps signed with a development certificate.
    @MainActor
    func violetJIT(_ app: InstalledApp) async throws {
        guard ALTApplication(fileURL: app.fileURL)?.entitlements["get-task-allow"] as? Bool == true else {
            throw VioletError("JIT needs a development certificate. \(app.name) is signed with a distribution one.")
        }
        guard let url = VioletJIT.request(for: app.resignedBundleIdentifier), await UIApplication.shared.open(url) else {
            throw VioletError("Install and set up StikDebug first, then try again.")
        }
    }

    func violetForget(_ app: InstalledApp) {
        let id = app.objectID
        DatabaseManager.shared.persistentContainer.performBackgroundTask { context in
            guard let app = try? context.existingObject(with: id) as? InstalledApp else { return }
            if let copy = app.appBundleFingerprint {
                try? FileManager.default.removeItem(at: InstalledApp.payloadURL(forSignature: copy).deletingLastPathComponent())
            }
            context.delete(app)
            try? context.save()
        }
    }
}
#endif
