#if os(iOS) && targetEnvironment(simulator)
import UIKit

/// Lets GitHub's simulator drive Violet with a throwaway certificate. Never part of a build for a real device.
@MainActor
enum VioletSimulator {
    private static var server: VioletServer?
    private static var started = false
    private static let folder = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0].appendingPathComponent("VioletTest")

    static func run(_ tabs: UITabBarController) {
        guard !started, FileManager.default.fileExists(atPath: folder.path) else { return }
        started = true
        let defaults = UserDefaults.standard
        Task { @MainActor in
            var lines = [String]()
            func note(_ text: String) { lines.append(text); try? lines.joined(separator: "\n").write(to: folder.appendingPathComponent("result.txt"), atomically: true, encoding: .utf8) }
            do {
                if defaults.bool(forKey: "violetSeed") {
                    let key = try Data(contentsOf: folder.appendingPathComponent("test.p12"))
                    let profile = try Data(contentsOf: folder.appendingPathComponent("good.mobileprovision"))
                    _ = try VioletIdentity.save(key: key, password: "test", profiles: [profile])
                    try VioletSecret.remember("test", for: key)
                    NotificationCenter.default.post(name: .violetIdentityChanged, object: nil)
                    note("identity saved")
                    let files = try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil).filter { $0.pathExtension == "ipa" }.sorted { $0.lastPathComponent < $1.lastPathComponent }
                    for file in files {
                        let copy = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".ipa")
                        try FileManager.default.copyItem(at: file, to: copy)
                        await install(.install(AppManager.shared.resolveApp(for: .url(copy))), file.lastPathComponent, note)
                    }
                    for app in InstalledApp.fetchAppsForRefreshingAll(in: DatabaseManager.shared.viewContext).prefix(1) {
                        await install(.refresh(app), "refresh " + app.name, note)
                    }
                    note("installed: \(InstalledApp.all(in: DatabaseManager.shared.viewContext).map { "\($0.name) \($0.version) \($0.resignedBundleIdentifier) \(FileManager.default.fileExists(atPath: $0.fileURL.path))" }.sorted())")
                }
                if defaults.bool(forKey: "violetSource") {
                    for _ in 0..<30 where StoreApp.all(in: DatabaseManager.shared.viewContext).isEmpty { try await Task.sleep(nanoseconds: 1_000_000_000) }
                    try await Task.sleep(nanoseconds: 6_000_000_000)
                    for source in Source.all(in: DatabaseManager.shared.viewContext) {
                        note("source: \(source.name) \(source.identifier) error=\(source.error?.localizedDescription ?? "none") apps=\(source.apps.map { "\($0.name) \($0.latestSupportedVersion?.version ?? "-") installed=\($0.installedApp?.version ?? "-") update=\($0.installedApp?.hasUpdate ?? false)" })")
                    }
                }
                if defaults.bool(forKey: "violetServe") {
                    let chain = try VioletTrust.chain()
                    let file = folder.appendingPathComponent("A.ipa")
                    let next = try VioletServer(file: file, chain: chain) { _ in }
                    try await next.run()
                    next.setManifest(try VioletServer.manifest(package: next.package, bundle: "com.example.test", name: "Test & Co", version: "1.0"))
                    next.setProfile(try VioletTrust.profile(for: chain))
                    server = next
                    try (SecCertificateCopyData(chain.root) as Data).write(to: folder.appendingPathComponent("root.cer"))
                    note("trusted: \(VioletTrust.isReady)")
                    note("valid with its own root: \(VioletTrust.isTrusted(chain, anchor: true))")
                    note("manifest: \(next.localManifest?.absoluteString ?? "")")
                    note("package: \(next.package.absoluteString)")
                    note("profile: \(next.profile.absoluteString)")
                }
            } catch { note("FAILED: \(error)") }
            show(defaults.string(forKey: "violetScreen") ?? "", tabs)
            note("done")
        }
    }

    private static func install(_ operation: AppOperation, _ name: String, _ note: @escaping (String) -> Void) async {
        await withCheckedContinuation { (next: CheckedContinuation<Void, Never>) in
            _ = AppManager.shared.violet(operation) { result in
                DispatchQueue.main.async {
                    switch result {
                    case .success: note("ok: \(name)")
                    case .failure(let error): note("FAILED: \(name): \(error.localizedDescription)")
                    }
                    next.resume()
                }
            }
        }
    }

    private static func show(_ screen: String, _ tabs: UITabBarController) {
        let navigation = tabs.selectedViewController as? UINavigationController
        switch screen {
        case "certificates": navigation?.pushViewController(VioletSettings.page("Certificates", VioletCertificatesView()), animated: false)
        case "method": navigation?.pushViewController(VioletSettings.page("Install Method", VioletMethodView()), animated: false)
        case "icons": navigation?.pushViewController(VioletSettings.page("App Icon", VioletIconsView()), animated: false)
        case "log": navigation?.pushViewController(VioletErrorLog.controller(), animated: false)
        case "setup": Task { _ = await VioletInstallSetup.present() }
        case "options":
            Task {
                var options = VioletOptions()
                options.id = "com.example.notes"
                _ = await VioletOptionsView.ask(name: "Notes Plus", bundle: "com.example.notes", start: options)
            }
        case "error":
            let app = AnyApp(name: "Notes Plus", bundleIdentifier: "com.example.notes", url: nil, storeApp: nil)
            let error = VioletError("Your provisioning profile doesn’t cover Notes Plus. Add a wildcard profile, or one made for com.example.notes.")
            AppManager.shared.log(error, operation: .install, app: app)
            ToastView(error: AppManager.shared.getMappedError(for: .install(app), error: error), opensLog: true).show(in: navigation?.topViewController ?? tabs)
        case "detail":
            if let app = StoreApp.first(satisfying: NSPredicate(format: "%K == %@", #keyPath(StoreApp.bundleIdentifier), StoreApp.altstoreAppID), in: DatabaseManager.shared.viewContext) {
                navigation?.pushViewController(AppViewController.makeAppViewController(app: app), animated: false)
            }
        default: break
        }
    }
}
#endif
