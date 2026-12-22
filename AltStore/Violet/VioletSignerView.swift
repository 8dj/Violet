#if os(iOS)
import SwiftUI
import UniformTypeIdentifiers
import SideSign

struct VioletHome: View {
    @AppStorage("violet.lastBundle") private var lastBundle = ""
    @State private var target = ""
    @State private var signing = false
    @State private var unavailable = false
    @Environment(\.openURL) private var openURL

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                VStack(alignment: .leading, spacing: 14) {
                    Label("Certificate signing", systemImage: "signature").font(.title2.bold())
                    Text("Choose an IPA, sign it with your P12 and provisioning profile, then save it to Files for installation.")
                    SwiftUI.Button("Sign an IPA") { signing = true }
                        .buttonStyle(.borderedProminent)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(20).background(.white.opacity(0.14), in: RoundedRectangle(cornerRadius: 20))

                VStack(alignment: .leading, spacing: 14) {
                    Label("JIT", systemImage: "bolt.fill").font(.title2.bold())
                    Text("Enter the bundle ID of an installed, debuggable app. StikDebug handles JIT and requires its own device setup.")
                    TextField("com.example.app", text: $target)
                        .textInputAutocapitalization(.never).disableAutocorrection(true)
                        .keyboardType(.asciiCapable).textFieldStyle(.roundedBorder)
                    if !lastBundle.isEmpty {
                        SwiftUI.Button("Use last signed ID · " + lastBundle) { target = lastBundle }
                            .foregroundColor(.white)
                    }
                    SwiftUI.Button("Enable JIT via StikDebug") {
                        guard let url = VioletJIT.request(for: target) else { return }
                        openURL(url) { accepted in unavailable = !accepted }
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(VioletJIT.request(for: target) == nil)
                    if unavailable {
                        Text("Couldn’t open StikDebug. Check that it’s installed and configured.")
                    }
                }
                .padding(20).background(.white.opacity(0.14), in: RoundedRectangle(cornerRadius: 20))
            }.padding()
        }
        .background(Color(uiColor: UIColor(resource: .settingsBackground)).ignoresSafeArea())
        .foregroundColor(.white).tint(.purple).preferredColorScheme(.dark)
        .sheet(isPresented: $signing) { VioletSignerView() }
    }
}

struct VioletSignerView: View {
    private enum Input: String, Identifiable {
        case ipa, key, profiles, additional
        var id: String { rawValue }
    }

    static let usesCertificate = true
    @State private var bundleID = ""
    @State private var removeExtensions = false
    @State private var editingIdentity = false
    var initialIPA: URL? = nil
    @Environment(\.dismiss) private var dismiss
    @State private var selection: Input?
    @State private var draft = false
    @State private var canEdit = false
    @State private var ipa: URL?
    @State private var key: Data?
    @State private var keyName = ""
    @State private var profiles = [Data]()
    @State private var profileName = ""
    @State private var password = ""
    @State private var signed: VioletSignedApp?
    @State private var busy = false
    @State private var sharing = false
    @State private var failure: String?
    @State private var status = ""
    @State private var stored: VioletIdentity?
    @State private var loaded = false
    @State private var deleting = false

    var body: some View {
        NavigationView {
            Form {
                if let identity = stored, !draft {
                    SwiftUI.Button(editingIdentity ? "Hide Identity Details" : "Manage Signing Identity") {
                        editingIdentity.toggle()
                    }
                    if editingIdentity {
                        identitySection.disabled(!canEdit)
                    } else {
                        Text(identity.label).font(.subheadline)
                        passwordField
                    }
                } else {
                    identitySection.disabled(!canEdit)
                }
                Section("Application") {
                    picker(.ipa, "Choose IPA", "square.and.arrow.down", ipa?.lastPathComponent ?? "")
                    if ipa != nil {
                        TextField("Bundle ID (keep original)", text: $bundleID)
                            .textInputAutocapitalization(.never).disableAutocorrection(true)
                        if let first = profiles.first, let profile = try? ALTProvisioningProfile(data: first),
                           !profile.bundleIdentifier.contains("*") {
                            SwiftUI.Button("Use \(profile.bundleIdentifier)") { bundleID = profile.bundleIdentifier }
                        }
                        Toggle("Remove App Extensions", isOn: $removeExtensions)
                        if removeExtensions {
                            Text("Widgets and other extensions will be removed from the signed copy.").font(.footnote)
                        }
                    }
                }
                if busy { ProgressView(status) }
                else if !status.isEmpty { Text(status) }
                if let failure { Text(failure).foregroundColor(.red) }
                if signed == nil {
                    Section {
                        SwiftUI.Button("Sign for Export") { sign() }
                            .disabled(ipa == nil || key == nil || profiles.isEmpty)
                    } footer: {
                        Text("Signing checks the app and extension IDs. Save the signed IPA to Files and install it separately.")
                    }
                }
                if let result = signed {
                    Section {
                        VStack(alignment: .leading) {
                            Text(result.name).font(.headline)
                            Text(result.bundle).font(.caption).foregroundColor(.secondary)
                            Text("Expires \(result.expires, style: .relative)").font(.caption)
                        }
                        SwiftUI.Button("Save to Files") { sharing = true }
                    } header: {
                        Text("Signed App")
                    }
                    .sheet(isPresented: $sharing) { VioletExport(url: result.url) }
                }
            }
            .modifier(VioletFormBackground())
            .font(.body)
            .disabled(busy)
            .navigationTitle("Certificate Manager")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    SwiftUI.Button("Done") { cleanUp(); dismiss() }.disabled(busy)
                }
            }
        }
        .navigationViewStyle(.stack)
        .preferredColorScheme(.dark)
        .tint(Color(red: 0.87, green: 0.69, blue: 1))
        .onChange(of: bundleID) { _ in invalidateSignature() }
        .onChange(of: removeExtensions) { _ in invalidateSignature() }
        .interactiveDismissDisabled()
        .onAppear {
            guard !loaded else { return }
            loaded = true
            do {
                let vault = try VioletIdentity.load()
                stored = vault.saved
                try showFiles(vault.draft, saved: vault.saved)
                canEdit = true
            } catch { failure = error.localizedDescription }
            if canEdit, let initialIPA { load([initialIPA], as: .ipa) }
        }
        .sheet(item: $selection) { input in
            VioletFilePicker { urls in
                selection = nil
                if !urls.isEmpty { load(urls, as: input) }
            }
        }
    }

    private var passwordField: some View {
        SecureField("P12 password", text: $password)
            .textInputAutocapitalization(.never).disableAutocorrection(true)
    }

    private func invalidateSignature() {
        remove(signed?.url)
        signed = nil
        failure = nil
        status = ""
    }

    @ViewBuilder private var identitySection: some View {
        Section {
            picker(.key, "Certificate", "person.crop.rectangle", keyName)
            passwordField
            picker(.profiles, "Profile", "doc.badge.gearshape", profileName)
            ForEach(profiles.indices, id: \.self) { index in
                if let profile = try? ALTProvisioningProfile(data: profiles[index]) {
                    Text("\(profile.teamName) · \(profile.bundleIdentifier)\nProfile expires \(profile.expirationDate, style: .date)").font(.footnote)
                }
            }
            if !profiles.isEmpty {
                picker(.additional, "Add Extension Profile", "plus", "")
            }
        } header: {
            Text("Violet signing identity")
        } footer: {
            Text("Violet saves selected files in this device’s Keychain. Your password is never saved. Choose a P12 or PFX and a matching mobileprovision file.")
        }
        Section {
            if draft {
                Label("Files saved · Verification pending", systemImage: "clock")
                if key == nil { Text("Choose a certificate to continue.") }
                else if profiles.isEmpty { Text("Choose a provisioning profile to continue.") }
                else { Text("Enter the P12 password, then verify the identity.") }
            } else if let identity = stored {
                Text(identity.label).font(.subheadline)
                Label("Identity verified · IPA checked separately", systemImage: "checkmark.seal.fill")
                Text("Certificate expires \(identity.expires, style: .date)")
                    .foregroundColor(identity.expires <= Date() ? .red : .secondary)
            }
            SwiftUI.Button(stored == nil ? "Verify & Save Identity" : (draft ? "Verify & Replace Identity" : "Verify Identity")) { save() }
                .disabled(key == nil || profiles.isEmpty)
            if draft, let stored {
                SwiftUI.Button("Restore Previous Identity") {
                    run("Restoring…") {
                        try VioletIdentity.write(.init(saved: stored))
                        try showFiles(nil, saved: stored)
                        return "Previous identity restored."
                    }
                }
            }
            if stored != nil || draft {
                SwiftUI.Button("Remove Signing Files", role: .destructive) { deleting = true }
                    .alert("Remove the saved identity and pending files?", isPresented: $deleting) {
                        SwiftUI.Button("Cancel", role: .cancel) {}
                        SwiftUI.Button("Remove", role: .destructive) {
                            run("Removing…") {
                                try VioletIdentity.forget()
                                stored = nil
                                try showFiles(nil, saved: nil)
                                return "Signing files removed."
                            }
                        }
                    }
            }
        }
    }

    private func showFiles(_ pending: VioletIdentity.Draft?, saved: VioletIdentity?) throws {
        let input = pending ?? VioletIdentity.Draft(key: saved?.key, profiles: saved?.profiles ?? [])
        let names = try input.profiles.map { try ALTProvisioningProfile(data: $0).bundleIdentifier }
        key = input.key
        keyName = input.key == nil ? "" : "P12 imported"
        profiles = input.profiles
        profileName = names.joined(separator: ", ")
        password = ""
        draft = pending != nil
        remove(signed?.url)
        signed = nil
    }

    private func picker(_ kind: Input, _ title: String, _ icon: String, _ detail: String) -> some View {
        SwiftUI.Button {
            selection = kind
        } label: {
            HStack {
                Label(title, systemImage: icon)
                Spacer()
                Text(detail).font(.caption).foregroundColor(.secondary).lineLimit(2)
            }
        }
    }

    private func load(_ urls: [URL], as kind: Input) {
        run("Reading files…") {
            let first = urls[0]
            switch kind {
            case .ipa:
                if !first.isFileURL {
                    guard first.scheme?.lowercased() == "https" else { throw VioletError("Use an HTTPS link or a local IPA.") }
                    let (download, response) = try await URLSession.shared.download(from: first)
                    defer { try? FileManager.default.removeItem(at: download) }
                    guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
                        throw VioletError("Unable to download the IPA.")
                    }
                    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
                    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                    let local = folder.appendingPathComponent("Download.ipa")
                    try FileManager.default.moveItem(at: download, to: local)
                    remove(ipa)
                    ipa = local
                    bundleID = ""
                    removeExtensions = false
                    break
                }
                guard first.pathExtension.lowercased() == "ipa" else { throw VioletError("Select an IPA.") }
                let copy = try await Task.detached {
                    try Self.read(first) { source in
                        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
                        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                        let target = folder.appendingPathComponent(source.lastPathComponent)
                        try FileManager.default.copyItem(at: source, to: target)
                        return target
                    }
                }.value
                remove(ipa)
                ipa = copy
                bundleID = ""
                removeExtensions = false
            case .key, .profiles, .additional:
                var next = VioletIdentity.Draft(key: key, profiles: profiles)
                let bytes = try Self.read(first) { url -> Data in
                    let size = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
                    guard size > 0, size <= 8 * 1024 * 1024 else { throw VioletError("Choose a nonempty signing file under 8 MB.") }
                    return try Data(contentsOf: url)
                }
                if kind == .key {
                    guard ["p12", "pfx"].contains(first.pathExtension.lowercased()), bytes.first == 0x30 else {
                        throw VioletError("Select a P12 or PFX containing a private key.")
                    }
                    next.key = bytes
                } else {
                    guard let profile = try? ALTProvisioningProfile(data: bytes) else {
                        throw VioletError("Choose an Apple .mobileprovision file.")
                    }
                    guard profile.creationDate <= Date(), profile.expirationDate > Date() else {
                        throw VioletError("This profile is expired or not yet valid.")
                    }
                    if kind == .additional {
                        if !next.profiles.contains(bytes) { next.profiles.append(bytes) }
                    } else { next.profiles = [bytes] }
                }
                let secret = password
                try VioletIdentity.write(.init(saved: stored, draft: next))
                try showFiles(next, saved: stored)
                if kind != .key { password = secret }
                return kind == .key ? "Certificate file imported." : "Provisioning profile imported."
            }
            remove(signed?.url)
            signed = nil
            return ""
        }
    }

    nonisolated private static func read<T>(_ url: URL, _ body: (URL) throws -> T) rethrows -> T {
        let access = url.startAccessingSecurityScopedResource()
        defer { if access { url.stopAccessingSecurityScopedResource() } }
        return try body(url)
    }

    private func save() {
        guard let key else { return }
        let secret = password
        let data = profiles
        run("Validating…") {
            stored = try await Task.detached {
                try VioletIdentity.save(key: key, password: secret, profiles: data)
            }.value
            draft = false
            return "Identity saved on this device."
        }
    }

    private func sign() {
        guard let ipa, let key else { return }
        run("Signing locally…") {
            defer { password = "" }
            remove(signed?.url)
            signed = nil

            signed = try await VioletSigning.sign(ipa: ipa, p12: key, password: password, profiles: profiles, bundleID: bundleID.trimmingCharacters(in: .whitespacesAndNewlines), removeExtensions: removeExtensions)
            UserDefaults.standard.set(signed?.bundle, forKey: "violet.lastBundle")
            return ""
        }
    }

    private func run(_ label: String, _ work: @escaping @MainActor () async throws -> String) {
        busy = true
        status = label
        failure = nil
        Task { @MainActor in
            defer { busy = false }
            do { status = try await work() }
            catch { status = ""; failure = error.localizedDescription }
        }
    }

    private func remove(_ url: URL?) {
        if let url { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
    }

    private func cleanUp() {
        remove(ipa)
        remove(signed?.url)
        key = nil
        password = ""
        profiles = []
    }
}

// Bind the picker to one immutable input. Import a private copy while Files
// still owns the provider URL, including for iCloud and third-party providers.
private struct VioletFormBackground: ViewModifier {
    @ViewBuilder func body(content: Content) -> some View {
        if #available(iOS 16, *) {
            content.scrollContentBackground(.hidden).background(Color(uiColor: UIColor(resource: .settingsBackground)))
        } else {
            content
        }
    }
}

private struct VioletFilePicker: UIViewControllerRepresentable {
    let completion: ([URL]) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(completion) }
    func makeUIViewController(context: Context) -> UIDocumentPickerViewController {
        let controller = UIDocumentPickerViewController(forOpeningContentTypes: [.item], asCopy: true)
        controller.allowsMultipleSelection = false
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

private struct VioletExport: UIViewControllerRepresentable {
    let url: URL
    func makeUIViewController(context: Context) -> UIDocumentPickerViewController {
        UIDocumentPickerViewController(forExporting: [url], asCopy: true)
    }
    func updateUIViewController(_ controller: UIDocumentPickerViewController, context: Context) {}
}
#endif
