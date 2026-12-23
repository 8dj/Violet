#if os(iOS)
import SwiftUI
import UniformTypeIdentifiers
import SideSign

/// Small awaitable wrappers around UIKit, so each step can simply wait for the one before it.
@MainActor
enum VioletAlert {
    /// The top screen, once any alert or sheet has finished opening or closing.
    static func presenter() async -> UIViewController? {
        for _ in 0..<600 where !Task.isCancelled {
            let windows = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.flatMap(\.windows).filter { $0.windowLevel == .normal && !$0.isHidden }
            var top = (windows.first(where: \.isKeyWindow) ?? windows.first)?.rootViewController
            while let next = top?.presentedViewController { top = next }
            if let top, !top.isBeingPresented, !top.isBeingDismissed, !(top is UIAlertController), top.viewIfLoaded?.window != nil { return top }
            try? await Task.sleep(nanoseconds: 100_000_000)
        }
        return nil
    }

    static func confirm(_ title: String, _ message: String, action: String, destructive: Bool = false) async -> Bool {
        guard let presenter = await presenter() else { return false }
        return await withCheckedContinuation { next in
            let alert = UIAlertController(title: title, message: message, preferredStyle: .alert)
            alert.addAction(UIAlertAction(title: "Cancel", style: .cancel) { _ in next.resume(returning: false) })
            let go = UIAlertAction(title: action, style: destructive ? .destructive : .default) { _ in next.resume(returning: true) }
            alert.addAction(go)
            if !destructive { alert.preferredAction = go }
            presenter.present(alert, animated: true)
        }
    }

    static func password(_ title: String, _ message: String) async -> String? {
        guard let presenter = await presenter() else { return nil }
        return await withCheckedContinuation { next in
            let alert = UIAlertController(title: title, message: message, preferredStyle: .alert)
            alert.addTextField { $0.isSecureTextEntry = true; $0.placeholder = "Password"; $0.autocapitalizationType = .none; $0.autocorrectionType = .no }
            alert.addAction(UIAlertAction(title: "Cancel", style: .cancel) { _ in next.resume(returning: nil) })
            let go = UIAlertAction(title: "Continue", style: .default) { [weak alert] _ in next.resume(returning: alert?.textFields?.first?.text ?? "") }
            alert.addAction(go)
            alert.preferredAction = go
            presenter.present(alert, animated: true)
        }
    }

    static func share(_ url: URL) async {
        guard let presenter = await presenter() else { return }
        await withCheckedContinuation { (next: CheckedContinuation<Void, Never>) in
            var done = false
            let sheet = UIActivityViewController(activityItems: [url], applicationActivities: nil)
            sheet.popoverPresentationController?.sourceView = presenter.view
            sheet.popoverPresentationController?.sourceRect = CGRect(x: presenter.view.bounds.midX, y: presenter.view.bounds.midY, width: 0, height: 0)
            sheet.completionWithItemsHandler = { activity, completed, _, _ in
                // Backing out of one app leaves the sheet open.
                guard !done, completed || activity == nil else { return }
                done = true
                next.resume()
            }
            presenter.present(sheet, animated: true)
        }
    }

    static func files(_ types: [UTType], multiple: Bool = false) async -> [URL] {
        guard let presenter = await presenter() else { return [] }
        return await withCheckedContinuation { next in
            let picker = UIDocumentPickerViewController(forOpeningContentTypes: types, asCopy: true)
            picker.allowsMultipleSelection = multiple
            let choice = VioletChoice { next.resume(returning: $0) }
            choices.insert(choice)
            picker.delegate = choice
            picker.presentationController?.delegate = choice
            presenter.present(picker, animated: true)
        }
    }

    /// Shows a SwiftUI sheet and waits for its answer. Swiping it away answers nil.
    static func sheet<Answer, Content: View>(_ content: (@escaping (Answer?) -> Void) -> Content) async -> Answer? {
        guard let presenter = await presenter() else { return nil }
        return await withCheckedContinuation { next in
            var done = false
            weak var host: UIViewController?
            let controller = UIHostingController(rootView: content { answer in
                guard !done else { return }
                done = true
                host?.dismiss(animated: true)
                next.resume(returning: answer)
            })
            controller.view.tintColor = VioletBrand.violet
            host = controller
            presenter.present(controller, animated: true)
        }
    }

    fileprivate static var choices = Set<VioletChoice>()
}

private final class VioletChoice: NSObject, UIDocumentPickerDelegate, UIAdaptivePresentationControllerDelegate {
    private var done: (([URL]) -> Void)?
    init(_ done: @escaping ([URL]) -> Void) { self.done = done }
    @MainActor private func finish(_ urls: [URL]) {
        done?(urls)
        done = nil
        VioletAlert.choices.remove(self)
    }
    func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) { finish(urls) }
    func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) { finish([]) }
    func presentationControllerDidDismiss(_ presentationController: UIPresentationController) { finish([]) }
}

/// Finds the certificate and its password, and only asks for what is missing.
@MainActor
enum VioletCredentials {
    struct Unlocked: Sendable {
        let key: Data
        let password: String
        let profiles: [Data]
        let serial: String
        let until: Date
    }

    static func unlock() async throws -> Unlocked {
        var saved = try VioletIdentity.load().saved
        if saved == nil {
            guard await VioletAlert.confirm("Add your certificate", "Violet signs apps with your own P12 and its provisioning profile. You only do this once.", action: "Add") else { throw CancellationError() }
            saved = try await add([])
        }
        guard var identity = saved else { throw CancellationError() }
        let password = try await password(for: identity)
        if !identity.isVerified { identity = try VioletIdentity.save(key: identity.key, password: password, profiles: identity.profiles) }
        guard identity.usableUntil > Date() || identity.expires > Date() else {
            throw VioletError("Your certificate expired on \(identity.expires.formatted(date: .abbreviated, time: .omitted)). Add a new one in Settings → Certificates.")
        }
        let certificate = try ALTCertificate(p12Data: identity.key, password: password)
        return Unlocked(key: identity.key, password: password, profiles: identity.profiles, serial: certificate.x509.serialNumber, until: identity.usableUntil)
    }

    static func password(for identity: VioletIdentity) async throws -> String {
        if VioletSecret.exists(identity.key) {
            if let value = try await VioletSecret.read(identity.key), (try? ALTCertificate(p12Data: identity.key, password: value)) != nil {
                try? VioletSecret.remember(value, for: identity.key)
                return value
            }
        }
        return try await ask(identity.key, name: identity.name)
    }

    private static func ask(_ key: Data, name: String) async throws -> String {
        var message = "Enter the password for \(name). Violet remembers it on this iPhone."
        if (try? ALTCertificate(p12Data: key, password: "")) != nil { try VioletSecret.remember("", for: key); return "" }
        while true {
            guard let value = await VioletAlert.password("Certificate Password", message) else { throw CancellationError() }
            if (try? ALTCertificate(p12Data: key, password: value)) != nil { try VioletSecret.remember(value, for: key); return value }
            message = "That password didn’t open the certificate. Try again."
        }
    }

    static var types: [UTType] { ["p12", "pfx", "mobileprovision"].map { UTType(filenameExtension: $0) ?? .data } }

    /// Imports a P12 and its profiles in any order, asking for whichever one is missing.
    @discardableResult
    static func add(_ given: [URL]) async throws -> VioletIdentity {
        var urls = given.isEmpty ? await VioletAlert.files(types, multiple: true) : given
        guard !urls.isEmpty else { throw CancellationError() }
        var key: Data?, profiles = [Data]()
        func take(_ urls: [URL]) throws {
            defer { urls.forEach(VioletLibrary.discard) }
            for url in urls {
                let access = url.startAccessingSecurityScopedResource()
                defer { if access { url.stopAccessingSecurityScopedResource() } }
                let size = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
                guard size > 0, size <= 8_388_608 else { throw VioletError("\(url.lastPathComponent) isn’t a certificate or profile.") }
                let data = try Data(contentsOf: url)
                if url.pathExtension.lowercased() == "mobileprovision" {
                    guard let profile = try? ALTProvisioningProfile(data: data) else { throw VioletError("\(url.lastPathComponent) isn’t a valid provisioning profile.") }
                    guard profile.expirationDate > Date() else { throw VioletError("\(url.lastPathComponent) expired on \(profile.expirationDate.formatted(date: .abbreviated, time: .omitted)).") }
                    profiles.append(data)
                } else {
                    guard data.first == 0x30 else { throw VioletError("\(url.lastPathComponent) isn’t a valid P12.") }
                    key = data
                }
            }
        }
        try take(urls)
        var password = ""
        if key == nil {
            // A new profile for a certificate Violet already has.
            let vault = try VioletIdentity.load()
            let certificates = Set(profiles.compactMap { try? ALTProvisioningProfile(data: $0) }.flatMap { $0.certificates.compactMap(\.data) })
            let known = ([vault.saved].compactMap { $0 } + (vault.others ?? [])).first { identity in
                identity.profiles.compactMap { try? ALTProvisioningProfile(data: $0) }.contains { $0.certificates.contains { $0.data.map(certificates.contains) == true } }
            }
            if let known {
                key = known.key
                password = try await Self.password(for: known)
                profiles += known.profiles.filter { !profiles.contains($0) }
            } else {
                guard await VioletAlert.confirm("Now choose the P12", "That was the profile. Pick the .p12 file that came with it.", action: "Choose") else { throw CancellationError() }
                urls = await VioletAlert.files(types, multiple: true)
                try take(urls)
            }
        }
        guard let key else { throw CancellationError() }
        if password.isEmpty { password = try await ask(key, name: "this certificate") }
        if profiles.isEmpty {
            guard await VioletAlert.confirm("Now choose the profile", "Pick the .mobileprovision file that came with this certificate.", action: "Choose") else { throw CancellationError() }
            try take(await VioletAlert.files(types, multiple: true))
        }
        let identity = try VioletIdentity.save(key: key, password: password, profiles: profiles)
        VioletLibrary.widget(identity.usableUntil)
        NotificationCenter.default.post(name: .violetIdentityChanged, object: nil)
        return identity
    }
}

extension Notification.Name {
    static let violetIdentityChanged = Notification.Name("violet.identity.changed")
    /// Posted once an install, update or re-sign is over, whatever the outcome.
    static let violetInstallEnded = Notification.Name("violet.install.ended")
    static let violetFiles = Notification.Name("violet.files")
}

struct VioletCertificatesView: View {
    @State private var vault = VioletIdentity.Vault()
    @State private var message = ""
    @State private var failure = false
    @State private var removing: VioletIdentity?
    @State private var busy = false

    var body: some View {
        VioletPage {
            if let saved = vault.saved {
                Section { card(saved, active: true) } header: { Text("In use") } footer: {
                    if isForOneApp(saved) { Text("This profile was made for one app. It installs others too, but notifications, Health and opening files from other apps may not work in them.") }
                }
            }
            if let others = vault.others, !others.isEmpty {
                Section("Others") {
                    ForEach(others, id: \.key) { item in
                        SwiftUI.Button { use(item) } label: { card(item, active: false) }.buttonStyle(.plain)
                            .swipeActions { SwiftUI.Button("Delete", role: .destructive) { removing = item } }
                    }
                }
            }
            Section {
                SwiftUI.Button { run { try await VioletCredentials.add([]); return "Certificate added." } } label: { Label("Add Certificate", systemImage: "plus") }
            } footer: { Text("Select your .p12 and .mobileprovision together. To add a profile to a certificate you already have, pick just the profile.") }
            if !message.isEmpty { Section { Text(message).foregroundColor(failure ? .red : .secondary) } }
            if let saved = vault.saved {
                Section {
                    SwiftUI.Button("Check if It’s Revoked") {
                        run {
                            let password = try await VioletCredentials.password(for: saved)
                            return try await Task.detached {
                                guard let data = try ALTCertificate(p12Data: saved.key, password: password).data else { throw VioletError("This certificate can’t be read.") }
                                return try VioletSecret.checkTrust(data)
                            }.value
                        }
                    }
                    SwiftUI.Button("Remind Me Before It Expires") {
                        run { try await VioletLibrary.remind(saved.usableUntil, name: "Your signing certificate"); return "You’ll get a reminder three days before." }
                    }
                    SwiftUI.Button("Export Backup") { backup() }
                }
            }
            Section { SwiftUI.Button("Restore Backup") { restore() } }
            if let saved = vault.saved { Section { SwiftUI.Button("Delete Certificate", role: .destructive) { removing = saved } } }
        }
        .disabled(busy)
        .onAppear(perform: reload)
        .onReceive(NotificationCenter.default.publisher(for: .violetIdentityChanged)) { _ in reload() }
        .alert("Delete \(removing?.name ?? "certificate")?", isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } })) {
            SwiftUI.Button("Delete", role: .destructive) { delete() }
            SwiftUI.Button("Cancel", role: .cancel) {}
        } message: { Text("Apps you already installed keep working. You’ll need the files again to sign with it.") }
    }

    private func isForOneApp(_ item: VioletIdentity) -> Bool {
        !item.profiles.compactMap { try? ALTProvisioningProfile(data: $0) }.contains { $0.bundleIdentifier.contains("*") }
    }

    private func card(_ item: VioletIdentity, active: Bool) -> some View {
        let profiles = item.profiles.compactMap { try? ALTProvisioningProfile(data: $0) }
        // Rounded the same way as the buttons in My Apps.
        let days = Int((item.usableUntil.timeIntervalSinceNow / 86400).rounded())
        let covers = profiles.map { $0.bundleIdentifier == "*" ? "Works with any app" : $0.bundleIdentifier.hasSuffix(".*") ? "Works with \($0.bundleIdentifier.dropLast(2)) apps" : "Made for \($0.bundleIdentifier)" }
        let devices = profiles.map(\.deviceIDs.count).max() ?? 0
        let kind = profiles.first.map { VioletSigning.supportsInstallation($0) ? (devices == 0 ? "Enterprise" : "\(devices) device\(devices == 1 ? "" : "s")") : "App Store only" } ?? "No profile"
        return HStack(spacing: 14) {
            Image(systemName: active ? "checkmark.seal.fill" : "seal").font(.title2).foregroundColor(active ? VioletBrand.tint : .secondary).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 5) {
                Text(item.name).font(.headline).foregroundColor(.primary)
                HStack(spacing: 6) {
                    if !item.isVerified { VioletChip(text: "Needs password", color: .orange) }
                    else if days < 0 || item.usableUntil <= Date() { VioletChip(text: "Expired", color: .red) }
                    else { VioletChip(text: "\(days) day\(days == 1 ? "" : "s") left", color: days < 14 ? .orange : .green) }
                    VioletChip(text: kind, color: .secondary)
                }
                Text(covers.joined(separator: ", ")).font(.caption).foregroundColor(.secondary).lineLimit(2)
            }
            Spacer(minLength: 0)
        }.padding(.vertical, 4).contentShape(Rectangle()).accessibilityElement(children: .combine)
    }

    private func reload() {
        do { vault = try VioletIdentity.load() } catch { failure = true; message = error.localizedDescription }
        VioletLibrary.widget(vault.saved?.usableUntil)
    }

    private func run(_ work: @escaping @MainActor () async throws -> String) {
        busy = true
        message = ""
        Task { @MainActor in
            defer { busy = false; reload() }
            do { message = try await work(); failure = false }
            catch is CancellationError {}
            catch { message = error.localizedDescription; failure = true }
        }
    }

    private func use(_ item: VioletIdentity) {
        run {
            var next = try VioletIdentity.load()
            next.select(item)
            try VioletIdentity.write(next)
            let password = try await VioletCredentials.password(for: item)
            _ = try VioletIdentity.save(key: item.key, password: password, profiles: item.profiles)
            NotificationCenter.default.post(name: .violetIdentityChanged, object: nil)
            return ""
        }
    }

    private func delete() {
        guard let item = removing else { return }
        run {
            try VioletSecret.forget(item.key)
            var next = try VioletIdentity.load()
            if next.saved?.key == item.key { next.saved = nil }
            let rest = (next.others ?? []).filter { $0.key != item.key }
            next.others = rest.isEmpty ? nil : rest
            next.draft = nil
            if next.saved == nil && next.others == nil { try VioletIdentity.forget() } else { try VioletIdentity.write(next) }
            NotificationCenter.default.post(name: .violetIdentityChanged, object: nil)
            return ""
        }
    }

    private func backup() {
        run {
            guard let secret = await VioletAlert.password("Protect Backup", "Choose a password with at least 12 characters. You’ll need it to restore.") else { throw CancellationError() }
            let file = try await Task.detached { try VioletBackup.export(secret) }.value
            await VioletAlert.share(file)
            VioletLibrary.discard(file)
            return ""
        }
    }

    private func restore() {
        run {
            guard let file = await VioletAlert.files([UTType(filenameExtension: "violet") ?? .data, .data]).first else { throw CancellationError() }
            defer { VioletLibrary.discard(file) }
            guard let secret = await VioletAlert.password("Restore Backup", "Enter the password you chose for this backup.") else { throw CancellationError() }
            do { try await Task.detached { try VioletBackup.restore(file, password: secret) }.value }
            catch let error as VioletError { throw error }
            catch { throw VioletError("That password didn’t open the backup.") }
            return "Restored. Tap a certificate to use it."
        }
    }
}
#endif
