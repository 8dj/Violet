#if os(iOS)
import SwiftUI
import UniformTypeIdentifiers
import SideSign

struct VioletSignerView: View {
    static let usesCertificate = true
    var initialIPA: URL? = nil
    var expected = VioletExpected()
    var records: [VioletRecord] = []
    var manageOnly = false

    private enum Input: String, Identifiable {
        case ipa, key, profile, extra, icon, backup
        var id: String { rawValue }
        var types: [UTType] {
            switch self {
            case .icon: return [.image]
            case .key: return [UTType(filenameExtension: "p12") ?? .data, UTType(filenameExtension: "pfx") ?? .data]
            case .profile, .extra: return [UTType(filenameExtension: "mobileprovision") ?? .data]
            case .backup: return [UTType(filenameExtension: "violet") ?? .data]
            case .ipa: return [UTType(filenameExtension: "ipa") ?? .data, .zip]
            }
        }
    }

    @Environment(\.dismiss) private var dismiss
    @State private var vault = VioletIdentity.Vault()
    @State private var password = ""
    @State private var remembered = false
    @State private var remember = false
    @State private var editing = false
    @State private var selection: Input?
    @State private var exporting: URL?
    @State private var mostRecent: VioletRecord?
    @State private var backupPassword = ""
    @State private var queue = [VioletRecord]()
    @State private var options = VioletOptions()
    @State private var busy = false
    @State private var loaded = false
    @State private var status = ""
    @State private var failure: String?
    @State private var task: Task<Void, Never>?
    @State private var completed = 0
    @State private var deleting = false
    @StateObject private var transfer = VioletTransfer()

    private var key: Data? { vault.draft != nil ? vault.draft?.key : vault.saved?.key }
    private var profiles: [Data] { vault.draft?.profiles ?? vault.saved?.profiles ?? [] }
    private var parsed: [ALTProvisioningProfile] { profiles.compactMap { try? ALTProvisioningProfile(data: $0) } }

    var body: some View {
        NavigationView {
            Form {
                Group {
                    identity
                    if !manageOnly { application }
                }.disabled(busy || !loaded)
                if busy {
                    Section {
                        Text(status)
                        if let progress = transfer.progress {
                            ProgressView(progress)
                            VioletTransferStats(progress: progress)
                            SwiftUI.Button(transfer.paused ? "Resume" : "Pause") { transfer.pause() }
                        } else if !queue.isEmpty {
                            ProgressView(value: Double(completed), total: Double(queue.count))
                        } else { ProgressView() }
                        SwiftUI.Button("Cancel", role: .cancel) { task?.cancel(); transfer.cancel() }
                    }
                } else if !status.isEmpty { Text(status) }
                if let failure {
                    Section("Couldn’t finish") {
                        Text(failure).foregroundColor(.red)
                        DisclosureGroup("What to check") {
                            Text("Confirm the P12 password and expiration dates. Each retained extension needs coverage from the same team. For a download mismatch, refresh the source before trying again.")
                        }
                    }
                }
                if !busy, let item = mostRecent {
                    Section("Saved in Library") {
                        VioletRecordRow(record: item)
                        SwiftUI.Button("Save to Files") {
                            do {
                                let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
                                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                                let copy = folder.appendingPathComponent(item.filename)
                                try FileManager.default.copyItem(at: item.url, to: copy)
                                exporting = copy
                            } catch { failure = error.localizedDescription }
                        }
                    }
                }
                if !busy && !manageOnly && !queue.isEmpty {
                    SwiftUI.Button(queue.count == 1 ? "Sign & Save to Library" : "Sign \(queue.count) IPAs") { sign() }
                        .disabled(key == nil || profiles.isEmpty)
                }
            }
            .modifier(VioletFormBackground())
            .navigationTitle(manageOnly ? "Certificates" : "Sign IPA")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    SwiftUI.Button("Done") { password = ""; NotificationCenter.default.post(name: .violetLibraryChanged, object: nil); dismiss() }.disabled(busy)
                }
            }
        }
        .navigationViewStyle(.stack)
        .interactiveDismissDisabled()
        .onAppear {
            guard !loaded else { return }
            do {
                try reload()
                loaded = true
                if !records.isEmpty { prepare(records) }
                else if let initialIPA { load([initialIPA], kind: .ipa) }
            } catch { failure = error.localizedDescription }
        }
        .sheet(item: $selection) { input in
            VioletFilePicker(types: input.types, multiple: input == .ipa || input == .extra) { urls in
                selection = nil
                if !urls.isEmpty { load(urls, kind: input) }
            }
        }
        .sheet(isPresented: Binding(get: { exporting != nil }, set: { showing in
            if !showing {
                if let exporting { try? FileManager.default.removeItem(at: exporting) }
                exporting = nil
            }
        })) {
            if let exporting { VioletExport(url: exporting) }
        }
    }

    @ViewBuilder private var identity: some View {
        Section("Signing certificate") {
            if let saved = vault.saved, vault.draft == nil {
                Text(saved.label).font(.subheadline)
                Text(saved.expires <= Date() ? "Certificate expired" : "Verified · expires \(saved.expires.formatted(date: .abbreviated, time: .omitted))")
                    .foregroundColor(saved.expires <= Date() ? .red : .secondary)
            } else if vault.draft != nil { Text("Draft · verify files to make them active") }
            if let key, remembered {
                Label("Password saved on this device", systemImage: "lock.fill")
                SwiftUI.Button("Forget Password", role: .destructive) {
                    do { try VioletSecret.forget(key); remembered = false; remember = false; password = "" }
                    catch { failure = error.localizedDescription }
                }
            } else {
                SecureField("P12 password", text: $password)
                    .textInputAutocapitalization(.never).disableAutocorrection(true)
                Toggle("Remember password", isOn: $remember)
                if remember {
                    Text("Verify or sign once. Unlock future use with Face ID, Touch ID or your device passcode.").font(.footnote)
                    if vault.saved != nil && !manageOnly && !editing && vault.draft == nil {
                        SwiftUI.Button("Verify & Remember") { verify(false) }
                    }
                }
            }
            if !manageOnly && vault.saved != nil && vault.draft == nil {
                SwiftUI.Button(editing ? "Hide Details" : "Manage Certificates") { editing.toggle() }
            }
        }
        if manageOnly || editing || vault.saved == nil || vault.draft != nil {
            Section("Identity files") {
                SwiftUI.Button(key == nil ? "Import P12 or PFX" : "Choose Another Certificate") { selection = .key }
                SwiftUI.Button(profiles.isEmpty ? "Choose Profile" : "Replace Main Profile") { selection = .profile }
                if !profiles.isEmpty { SwiftUI.Button("Add Profiles") { selection = .extra } }
                ForEach(Array(parsed.enumerated()), id: \.offset) { index, profile in
                    VStack(alignment: .leading, spacing: 5) {
                        Text(profile.bundleIdentifier)
                        Text(profile.teamName).font(.caption)
                        Text("Expires \(profile.expirationDate, style: .date)").foregroundColor(profile.expirationDate <= Date() ? .red : .secondary)
                        Text(profile.deviceIDs.isEmpty ? (VioletSigning.supportsInstallation(profile) ? "In-house distribution" : "Store distribution") : "\(profile.deviceIDs.count) registered devices")
                        Text(profile.entitlements["get-task-allow"] as? Bool == true ? "Debugging permitted" : "Debugging unavailable")
                        SwiftUI.Button("Remove Profile", role: .destructive) {
                            var list = profiles
                            list.remove(at: index)
                            draft(key, list)
                        }.buttonStyle(.borderless)
                    }.font(.footnote)
                }
                SwiftUI.Button("Verify & Set Active") { verify(false) }.disabled(key == nil || profiles.isEmpty)
                SwiftUI.Button("Check Revocation Online") { verify(true) }
                    .disabled(key == nil || UserDefaults.standard.bool(forKey: "violet.offline"))
                if vault.draft != nil {
                    SwiftUI.Button("Discard Draft") {
                        var next = vault
                        next.draft = nil
                        commit(next)
                    }
                }
                if let saved = vault.saved {
                    SwiftUI.Button("Remind Me Before Expiration") {
                        let date = parsed.reduce(saved.expires) { min($0, $1.expirationDate) }
                        run("Scheduling…") {
                            try await VioletLibrary.remind(date, name: "Signing identity")
                            return "Reminder scheduled for three days before expiry or now if due sooner."
                        }
                    }.disabled(vault.draft != nil)
                }
            }
            if let others = vault.others, !others.isEmpty {
                Section("Switch certificate") {
                    ForEach(others.indices, id: \.self) { i in
                        SwiftUI.Button(others[i].label) {
                            var next = vault
                            next.select(others[i])
                            commit(next)
                        }.disabled(vault.draft != nil)
                    }
                }
            }
            if manageOnly {
                Section("Encrypted backup") {
                    SecureField("Backup password · 12+ characters", text: $backupPassword)
                    SwiftUI.Button("Export Verified Identities") {
                        let secret = backupPassword
                        backupPassword = ""
                        run("Encrypting…") {
                            exporting = try await Task.detached { try VioletBackup.export(secret) }.value
                            return "Passwords are excluded."
                        }
                    }.disabled(vault.saved == nil || backupPassword.count < 12)
                    SwiftUI.Button("Restore Backup") { selection = .backup }.disabled(backupPassword.count < 12)
                }
                Section {
                    SwiftUI.Button("Remove Active Certificate", role: .destructive) { deleting = true }
                        .disabled(vault.saved == nil || vault.draft != nil)
                        .alert("Delete the active certificate, profiles and saved password?", isPresented: $deleting) {
                            SwiftUI.Button("Delete", role: .destructive) {
                                guard let active = vault.saved else { return }
                                do {
                                    try VioletSecret.forget(active.key)
                                    var next = vault
                                    let replacement = next.others?.popLast()
                                    next.saved = replacement
                                    commit(next)
                                } catch { failure = error.localizedDescription }
                            }
                            SwiftUI.Button("Cancel", role: .cancel) {}
                        }
                }
            }
        }
    }

    @ViewBuilder private var application: some View {
        Section("Application") {
            SwiftUI.Button("Choose IPAs") { selection = .ipa }
            ForEach(queue) { record in
                VioletRecordRow(record: record)
                DisclosureGroup("Inspect IPA") { Text(record.details).font(.footnote).textSelection(.enabled) }
                let id = options.id.isEmpty ? record.bundle : options.id
                let ids = [id] + (options.removeAll ? [] : record.extensions.filter { !options.excluded.contains($0) }.map {
                    VioletPolicy.remap($0, from: record.bundle, to: id)
                })
                ForEach(ids, id: \.self) { item in
                    let found = parsed.contains { VioletPolicy.matches($0.bundleIdentifier, item) && $0.expirationDate > Date() }
                    Label(item, systemImage: found ? "checkmark.circle" : "exclamationmark.triangle")
                        .foregroundColor(found ? .secondary : .orange).font(.footnote)
                }
            }
            if !queue.isEmpty { Text("Checks show profile ID coverage. The certificate is checked when signing.").font(.caption) }
        }
        if let record = queue.first, queue.count == 1 {
            Section("Customize signed copy") {
                TextField("Bundle ID · keep original", text: $options.id).textInputAutocapitalization(.never).disableAutocorrection(true)
                if let first = parsed.first, !first.bundleIdentifier.contains("*") {
                    SwiftUI.Button("Use \(first.bundleIdentifier)") { options.id = first.bundleIdentifier }
                }
                TextField("Display name", text: $options.name)
                TextField("Version", text: $options.version)
                SwiftUI.Button(options.icon == nil ? "Choose Icon" : "Replace Icon") { selection = .icon }
                if options.icon != nil { SwiftUI.Button("Use Original Icon") { options.icon = nil } }
                SwiftUI.Button("Save Preset for \(record.name)") {
                    UserDefaults.standard.set(try? JSONEncoder().encode(options), forKey: "violet.preset." + record.bundle)
                    status = "Preset saved."
                }
                SwiftUI.Button("Restore Original Settings") {
                    options = VioletOptions()
                    UserDefaults.standard.removeObject(forKey: "violet.preset." + record.bundle)
                }
            }
            if !record.extensions.isEmpty {
                Section("Include extensions") {
                    ForEach(record.extensions, id: \.self) { id in
                        Toggle(id, isOn: Binding(get: { !options.excluded.contains(id) }, set: { include in
                            if include { options.excluded.remove(id) } else { options.excluded.insert(id) }
                        }))
                    }
                }
            }
        } else if queue.count > 1 {
            Toggle("Remove extensions from all copies", isOn: $options.removeAll)
        }
    }

    private func prepare(_ items: [VioletRecord]) {
        mostRecent = nil
        queue = items
        options = VioletOptions()
        if items.count == 1, let item = items.first,
           let data = UserDefaults.standard.data(forKey: "violet.preset." + item.bundle),
           let preset = try? JSONDecoder().decode(VioletOptions.self, from: data) { options = preset }
    }

    private func reload() throws {
        vault = try VioletIdentity.load()
        remembered = key.map(VioletSecret.exists) ?? false
        password = ""
        remember = false
        VioletLibrary.widget(vault.saved?.expires)
    }

    private func commit(_ next: VioletIdentity.Vault) {
        do {
            if next.saved == nil && next.draft == nil && (next.others ?? []).isEmpty {
                try VioletIdentity.forget()
            } else { try VioletIdentity.write(next) }
            try reload()
            failure = nil
            status = ""
        } catch { failure = error.localizedDescription }
    }

    private func draft(_ nextKey: Data?, _ list: [Data]) {
        let keep = nextKey == key
        let secret = password
        let wantsSave = remember
        var next = vault
        next.draft = .init(key: nextKey, profiles: list)
        commit(next)
        if keep { password = secret; remember = wantsSave }
    }

    private func load(_ urls: [URL], kind: Input) {
        run("Reading files…") {
            if kind == .ipa {
                var items = [VioletRecord]()
                for url in urls {
                    try Task.checkCancellation()
                    let source = url.isFileURL ? url : try await transfer.fetch(url)
                    defer { if !url.isFileURL { try? FileManager.default.removeItem(at: source) } }
                    let checks = url == initialIPA ? expected : VioletExpected()
                    let item = try await Task.detached { try VioletLibrary.inspect(source, expected: checks) }.value
                    items.append(item)
                }
                try Task.checkCancellation()
                prepare(items)
                return "Saved to Library."
            }
            if kind == .backup {
                let secret = backupPassword
                backupPassword = ""
                let url = urls[0]
                try await Task.detached { try VioletBackup.restore(url, password: secret) }.value
                try reload()
                return "Select a restored certificate and verify it."
            }
            var list = profiles
            for url in urls {
                let size = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
                guard size > 0 && size <= 8388608 else { throw VioletError("Choose a file smaller than 8 MB.") }
                let bytes = try Data(contentsOf: url)
                switch kind {
                case .key:
                    guard ["p12","pfx"].contains(url.pathExtension.lowercased()), bytes.first == 0x30 else { throw VioletError("Choose a P12 or PFX.") }
                    draft(bytes, key == nil || key == bytes ? profiles : [])
                    return "Choose the profiles for this certificate."
                case .profile, .extra:
                    let profile = try ALTProvisioningProfile(data: bytes)
                    guard profile.creationDate <= Date(), profile.expirationDate > Date() else { throw VioletError("This profile is expired or not valid yet.") }
                    if kind == .profile && !list.isEmpty { list.removeFirst() }
                    list.removeAll { $0 == bytes }
                    if kind == .profile { list.insert(bytes, at: 0) } else { list.append(bytes) }
                case .icon:
                    guard let image = UIImage(data: bytes) else { throw VioletError("Choose an image.") }
                    let format = UIGraphicsImageRendererFormat()
                    format.scale = 1
                    format.opaque = true
                    options.icon = UIGraphicsImageRenderer(size: CGSize(width: 180, height: 180), format: format).pngData { _ in
                        image.draw(in: CGRect(x: 0, y: 0, width: 180, height: 180))
                    }
                    return "Custom icon selected."
                default: break
                }
            }
            draft(key, list)
            return "Profiles saved."
        }
    }

    private func credential(checkOnly: Bool = false) async throws -> (Data, String) {
        guard let key else { throw VioletError("Choose a P12 first.") }
        let secret = remembered ? try await VioletSecret.read(key) : password
        if !checkOnly {
            let files = profiles
            let shouldSave = remember && !remembered
            _ = try await Task.detached { try VioletIdentity.save(key: key, password: secret, profiles: files) }.value
            if shouldSave {
                do { try VioletSecret.remember(secret, for: key) }
                catch { try reload(); throw error }
            }
            try reload()
            if !remembered { password = secret }
        }
        return (key, secret)
    }

    private func verify(_ online: Bool) {
        run("Verifying…") {
            let (bytes, secret) = try await credential(checkOnly: online)
            if online {
                return try await Task.detached {
                    guard let data = try ALTCertificate(p12Data: bytes, password: secret).data else { throw VioletError("Missing certificate.") }
                    return try VioletSecret.checkTrust(data)
                }.value
            }
            return "Active signing identity saved."
        }
    }

    private func sign() {
        run("Unlocking identity…") {
            let (bytes, secret) = try await credential()
            defer { password = "" }
            for item in queue {
                try Task.checkCancellation()
                status = "Signing \(item.name) · \(completed + 1) of \(queue.count)"
                let result = try await VioletSigning.sign(ipa: item.url, p12: bytes, password: secret, profiles: profiles, options: options)
                defer { try? FileManager.default.removeItem(at: result.url.deletingLastPathComponent()) }
                try Task.checkCancellation()
                mostRecent = try await Task.detached { try VioletLibrary.inspect(result.url, signed: result) }.value
                UserDefaults.standard.set(result.bundle, forKey: "violet.lastBundle")
                VioletLibrary.widget(storedExpiry, signed: result.name)
                completed += 1
            }
            UINotificationFeedbackGenerator().notificationOccurred(.success)
            return "Saved \(completed) signed IPA(s). Open My Apps to share or export."
        }
    }

    private var storedExpiry: Date? { vault.saved?.expires }

    private func run(_ title: String, _ work: @escaping @MainActor () async throws -> String) {
        busy = true
        completed = 0
        failure = nil
        status = title
        task = Task { @MainActor in
            defer { busy = false; task = nil }
            do { status = try await work() }
            catch {
                status = ""
                if Task.isCancelled { status = "Cancelled. Completed files remain in Library."; return }
                failure = error.localizedDescription
                VioletHistory.log(error.localizedDescription)
                UINotificationFeedbackGenerator().notificationOccurred(.error)
            }
        }
    }
}

struct VioletFilePicker: UIViewControllerRepresentable {
    var types: [UTType] = [.item]
    var multiple = false
    let completion: ([URL]) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(completion) }
    func makeUIViewController(context: Context) -> UIDocumentPickerViewController {
        let controller = UIDocumentPickerViewController(forOpeningContentTypes: types, asCopy: true)
        controller.allowsMultipleSelection = multiple
        controller.delegate = context.coordinator
        return controller
    }
    func updateUIViewController(_ controller: UIDocumentPickerViewController, context: Context) {}

    final class Coordinator: NSObject, UIDocumentPickerDelegate {
        let completion: ([URL]) -> Void
        init(_ completion: @escaping ([URL]) -> Void) { self.completion = completion }
        func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) { completion([]) }
        func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
            completion(urls)
        }
    }
}

struct VioletExport: UIViewControllerRepresentable {
    let url: URL
    func makeUIViewController(context: Context) -> UIDocumentPickerViewController {
        UIDocumentPickerViewController(forExporting: [url], asCopy: true)
    }
    func updateUIViewController(_ controller: UIDocumentPickerViewController, context: Context) {}
}
#endif
