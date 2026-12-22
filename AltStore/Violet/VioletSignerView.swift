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
    var files: [URL] = []

    private enum Input: String, Identifiable {
        case ipa, identity, key, profile, extra, icon, backup, tweak
        var id: String { rawValue }
        var types: [UTType] {
            switch self {
            case .icon: return [.image]
            case .identity: return ["p12", "pfx", "mobileprovision"].map { UTType(filenameExtension: $0) ?? .data }
            case .tweak: return ["dylib", "deb"].map { UTType(filenameExtension: $0) ?? .data } + [.data]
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
    @State private var tweaks = [URL]()
    @State private var installing: VioletRecord?
    @StateObject private var transfer = VioletTransfer()

    private var key: Data? { vault.draft != nil ? vault.draft?.key : vault.saved?.key }
    private var profiles: [Data] { vault.draft?.profiles ?? vault.saved?.profiles ?? [] }
    private var parsed: [ALTProvisioningProfile] { profiles.compactMap { try? ALTProvisioningProfile(data: $0) } }

    var body: some View {
        NavigationView {
            Form {
                if busy {
                    Section {
                        Text(status)
                        if let progress = transfer.progress {
                            ProgressView(progress)
                            VioletTransferStats(progress: progress)
                            SwiftUI.Button(transfer.paused ? "Resume" : "Pause") { transfer.pause() }
                        } else if queue.count > 1 {
                            ProgressView(value: Double(completed), total: Double(queue.count))
                        } else { ProgressView() }
                        SwiftUI.Button("Cancel", role: .cancel) { task?.cancel(); transfer.cancel() }
                    }
                } else if !status.isEmpty { Section { Text(status) } }
                if let failure { Section("Couldn’t finish") { Text(failure).foregroundColor(.red) } }
                if !busy, let item = mostRecent {
                    Section("Signed") {
                        VioletRecordRow(record: item)
                        ForEach(item.notes ?? [], id: \.self) { Text($0).font(.footnote).foregroundColor(.secondary) }
                        if item.install != false {
                            SwiftUI.Button { installing = item } label: { Label("Install", systemImage: "arrow.down.app.fill").font(.headline) }
                        }
                        SwiftUI.Button {
                            do { exporting = try item.copyForSharing() } catch { failure = error.localizedDescription }
                        } label: { Label("Save to Files", systemImage: "folder") }
                    }
                }
                Group {
                    if !manageOnly { application }
                    identity
                }.disabled(busy || !loaded)
            }
            .safeAreaInset(edge: .bottom) {
                if !busy && !manageOnly && !queue.isEmpty {
                    SwiftUI.Button { sign() } label: {
                        Text(mostRecent != nil ? "Sign Again" : queue.count == 1 ? "Sign" : "Sign \(queue.count) Apps").font(.headline).frame(maxWidth: .infinity)
                    }.modifier(VioletMainButton()).disabled(key == nil || profiles.isEmpty).padding(.horizontal, 20).padding(.bottom, 8)
                }
            }
            .modifier(VioletFormBackground())
            .navigationTitle(manageOnly ? "Certificates" : "Sign App")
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
                if !files.isEmpty { load(files, kind: .identity) }
                else if !records.isEmpty { prepare(records) }
                else if let initialIPA { load([initialIPA], kind: .ipa) }
            } catch { failure = error.localizedDescription }
        }
        .sheet(item: $selection) { input in
            VioletFilePicker(types: input.types, multiple: [.ipa, .extra, .identity, .tweak].contains(input)) { urls in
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
        .sheet(item: $installing) { VioletInstallView(record: $0) }
    }

    @ViewBuilder private var identity: some View {
        Section("Signing certificate") {
            if let saved = vault.saved, vault.draft == nil {
                Text(saved.label).font(.subheadline)
                Text(!saved.isVerified ? "Enter the password, then verify to use it" : saved.expires <= Date() ? "Certificate expired" : "Verified · expires \(saved.expires.formatted(date: .abbreviated, time: .omitted))")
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
                SwiftUI.Button { selection = .identity } label: { Label("Import P12 and Profiles", systemImage: "square.and.arrow.down").font(.headline) }
                Text("Select your .p12 and .mobileprovision together.").font(.footnote).foregroundColor(.secondary)
                if key != nil { SwiftUI.Button("Add Profiles") { selection = .extra } }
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
                        SwiftUI.Button(others[i].label + (others[i].isVerified ? "" : "\nNot verified on this device")) {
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
                                    next.saved = nil
                                    commit(next)
                                } catch { failure = error.localizedDescription }
                            }
                            SwiftUI.Button("Cancel", role: .cancel) {}
                        }
                }
            }
        }
    }

    /// Profile coverage for the bundle ID that would be signed.
    private func covered(_ id: String) -> Bool {
        parsed.contains { VioletPolicy.matches($0.bundleIdentifier, id) && $0.expirationDate > Date() }
    }

    @ViewBuilder private var application: some View {
        Section("App") {
            ForEach(queue) { record in
                VioletRecordRow(record: record)
                let id = options.id.isEmpty ? record.bundle : options.id
                if !parsed.isEmpty && !covered(id) {
                    Label("Your profile doesn’t cover \(id)", systemImage: "exclamationmark.triangle.fill").foregroundColor(.orange).font(.footnote)
                }
            }
            SwiftUI.Button(queue.isEmpty ? "Choose IPA" : "Choose Another IPA") { selection = .ipa }
        }
        if let record = queue.first, queue.count == 1 {
            Section("Customize") {
                TextField("Name · \(record.name)", text: $options.name)
                TextField("Bundle ID · \(record.bundle)", text: $options.id).textInputAutocapitalization(.never).disableAutocorrection(true)
                if let profile = parsed.first, !profile.bundleIdentifier.contains("*"), options.id != profile.bundleIdentifier, record.bundle != profile.bundleIdentifier {
                    SwiftUI.Button("Use \(profile.bundleIdentifier)") { options.id = profile.bundleIdentifier }
                }
                TextField("Version · \(record.version)", text: $options.version).keyboardType(.numbersAndPunctuation)
                HStack {
                    SwiftUI.Button(options.icon == nil ? "Choose Icon" : "Change Icon") { selection = .icon }
                    Spacer()
                    if let data = options.icon, let image = UIImage(data: data) {
                        Image(uiImage: image).resizable().frame(width: 34, height: 34).cornerRadius(8)
                        SwiftUI.Button("Reset") { options.icon = nil }
                    }
                }.buttonStyle(.borderless)
            }
        }
        if !queue.isEmpty {
            Section {
                ForEach(tweaks, id: \.self) { file in
                    HStack {
                        Label(file.lastPathComponent, systemImage: "puzzlepiece.extension")
                        Spacer()
                        SwiftUI.Button("Remove") { VioletLibrary.discard(file); tweaks.removeAll { $0 == file } }.buttonStyle(.borderless)
                    }
                }
                SwiftUI.Button("Add Tweaks (.dylib or .deb)") { selection = .tweak }
            } header: { Text("Tweaks") } footer: {
                Text("Tweaks run inside the app with full access to its data. Only add ones you trust. Many also need ellekit.dylib.")
            }
            Section {
                DisclosureGroup("Advanced") {
                    Toggle("Remove all extensions", isOn: $options.removeAll)
                    Toggle("Remove extensions my profile doesn’t cover", isOn: $options.dropUncovered).disabled(options.removeAll)
                    Toggle("Remove device model limits", isOn: $options.anyDevice)
                    Toggle("Show the app’s files in Files", isOn: $options.fileSharing)
                    Toggle("Remove custom URL links", isOn: $options.removeSchemes)
                    TextField("Minimum iOS · keep original", text: $options.minimum).keyboardType(.numbersAndPunctuation)
                    if let record = queue.first, queue.count == 1 {
                        ForEach(record.extensions, id: \.self) { id in
                            Toggle(id, isOn: Binding(get: { !options.excluded.contains(id) }, set: { include in
                                if include { options.excluded.remove(id) } else { options.excluded.insert(id) }
                            })).font(.footnote).disabled(options.removeAll)
                        }
                        SwiftUI.Button("Save These Settings for \(record.name)") {
                            UserDefaults.standard.set(try? JSONEncoder().encode(options), forKey: "violet.preset." + record.bundle)
                            status = "Settings saved."
                        }
                        SwiftUI.Button("Reset All Settings", role: .destructive) {
                            options = VioletOptions()
                            UserDefaults.standard.removeObject(forKey: "violet.preset." + record.bundle)
                        }
                    }
                }.buttonStyle(.borderless)
            } footer: { Text("Apple Watch apps are always removed, because they need separate profiles. Lowering the minimum iOS version doesn’t guarantee the app will run.") }
        }
    }

    private func prepare(_ items: [VioletRecord]) {
        mostRecent = nil
        queue = items
        options = VioletOptions()
        if items.count == 1, let item = items.first,
           let data = UserDefaults.standard.data(forKey: "violet.preset." + item.bundle),
           let preset = try? JSONDecoder().decode(VioletOptions.self, from: data) { options = preset }
        else if items.count == 1, let item = items.first {
            let running = Bundle.main.bundleIdentifier ?? ""
            // Sign a Violet update over the installed copy, so its data and certificates carry over.
            if item.bundle == VioletSigning.violetID, covered(running) { options.id = running }
            else if !parsed.isEmpty, !covered(item.bundle), let exact = parsed.first(where: { !$0.bundleIdentifier.contains("*") }),
                    exact.bundleIdentifier != running { options.id = exact.bundleIdentifier }
        }
    }

    private func reload() throws {
        vault = try VioletIdentity.load()
        remembered = key.map(VioletSecret.exists) ?? false
        password = ""
        remember = false
        VioletLibrary.widget(vault.saved?.usableUntil)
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
        if kind == .tweak {
            for url in urls where !tweaks.contains(url) {
                if ["dylib", "deb"].contains(url.pathExtension.lowercased()) { tweaks.append(url) }
                else { VioletLibrary.discard(url); failure = "Choose .dylib or .deb files." }
            }
            return
        }
        run("Reading files…") {
            defer { urls.forEach(VioletLibrary.discard) }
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
            if kind == .identity {
                var newKey: Data?, added = [Data]()
                for url in urls {
                    let access = url.startAccessingSecurityScopedResource()
                    defer { if access { url.stopAccessingSecurityScopedResource() } }
                    let size = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
                    guard size > 0 && size <= 8388608 else { throw VioletError("\(url.lastPathComponent) isn’t a certificate or profile.") }
                    let bytes = try Data(contentsOf: url)
                    switch url.pathExtension.lowercased() {
                    case "p12", "pfx":
                        guard newKey == nil, bytes.first == 0x30 else { throw VioletError("Choose one valid P12 or PFX at a time.") }
                        newKey = bytes
                    case "mobileprovision":
                        guard let profile = try? ALTProvisioningProfile(data: bytes) else { throw VioletError("\(url.lastPathComponent) isn’t a valid profile.") }
                        guard profile.expirationDate > Date() else { throw VioletError("\(url.lastPathComponent) has expired.") }
                        added.append(bytes)
                    default: throw VioletError("Choose .p12, .pfx or .mobileprovision files.")
                    }
                }
                let target = newKey ?? key
                let kept = target == key ? profiles.filter { !added.contains($0) } : []
                draft(target, added + kept)
                if target == nil { return "Now import the P12 for this profile." }
                return profiles.isEmpty ? "Now import the profile that came with this P12." : "Enter the P12 password, then tap Verify & Set Active."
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
                let result = try await VioletSigning.sign(ipa: item.url, p12: bytes, password: secret, profiles: profiles, options: options, tweaks: tweaks)
                defer { try? FileManager.default.removeItem(at: result.url.deletingLastPathComponent()) }
                try Task.checkCancellation()
                mostRecent = try await Task.detached { try VioletLibrary.inspect(result.url, signed: result) }.value
                UserDefaults.standard.set(result.bundle, forKey: "violet.lastBundle")
                VioletLibrary.widget(storedExpiry, signed: result.name)
                completed += 1
            }
            UINotificationFeedbackGenerator().notificationOccurred(.success)
            return completed == 1 ? "" : "\(completed) apps signed. Install them from My Apps."
        }
    }

    private var storedExpiry: Date? { vault.saved?.usableUntil }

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
