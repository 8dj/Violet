#if os(iOS)
import SwiftUI
import UniformTypeIdentifiers
import SideSign

struct VioletSignerView: View {
    private enum Input { case ipa, key, profiles }

    var initialIPA: URL? = nil
    @Environment(\.dismiss) private var dismiss
    @State private var selection = Input.ipa
    @State private var picking = false
    @State private var ipa: URL?
    @State private var key: Data?
    @State private var keyName = ""
    @State private var profiles = [Data]()
    @State private var profileName = ""
    @State private var password = ""
    @State private var signed: VioletSignedApp?
    @State private var busy = false
    @State private var sharing = false
    @State private var confirm = false
    @State private var pairing = false
    @State private var failure: String?
    @State private var status = ""
    @State private var stored: VioletIdentity?
    @State private var loaded = false
    @State private var deleting = false

    var body: some View {
        NavigationView {
            Form {
                Section {
                    picker(.key, "Certificate", "person.crop.rectangle", keyName)
                    SecureField("P12 password", text: $password)
                    picker(.profiles, "Profiles", "doc.badge.gearshape", profileName)
                } header: {
                    Text("Violet signing identity")
                } footer: {
                    Text("Choose a P12 and matching mobileprovision files for the app and its extensions. Signing and saving work without pairing.")
                }
                Section {
                    SwiftUI.Button(stored == nil ? "Save Identity" : "Replace Saved Identity") { save() }
                        .disabled(key == nil || profiles.isEmpty)
                    if let identity = stored {
                        Text(identity.label).font(.headline)
                        Text("Certificate expires \(identity.expires, style: .date)")
                            .foregroundColor(identity.expires <= Date() ? .red : .secondary)
                        SwiftUI.Button("Remove Saved Identity", role: .destructive) { deleting = true }
                            .alert("Remove saved identity?", isPresented: $deleting) {
                                SwiftUI.Button("Cancel", role: .cancel) {}
                                SwiftUI.Button("Remove", role: .destructive) {
                                    run("Removing…") {
                                        try VioletIdentity.forget()
                                        stored = nil
                                        key = nil
                                        keyName = ""
                                        profiles = []
                                        profileName = ""
                                        password = ""
                                        return "Saved identity removed."
                                    }
                                }
                            }
                    }
                } footer: {
                    Text("Optional. Save the P12 and profiles in this device’s Keychain. Your password is never saved.")
                }
                Section("Application") {
                    picker(.ipa, "Choose IPA", "square.and.arrow.down", ipa?.lastPathComponent ?? "")
                }
                SwiftUI.Button("Sign App") { sign() }
                    .disabled(ipa == nil || key == nil || profiles.isEmpty)
                if busy { ProgressView(status) }
                else if !status.isEmpty { Text(status) }
                if let failure { Text(failure).foregroundColor(.red) }
                if let result = signed {
                    Section {
                        VStack(alignment: .leading) {
                            Text(result.name).font(.headline)
                            Text(result.bundle).font(.caption).foregroundColor(.secondary)
                            Text("Expires \(result.expires, style: .relative)").font(.caption)
                        }
                        SwiftUI.Button("Save to Files") { sharing = true }
                        if !result.allowsInstallation {
                            Text("This profile does not allow direct installation. Export the IPA instead.")
                        } else if result.bundle == Bundle.main.bundleIdentifier {
                            Text("Use the normal refresh flow to update Violet itself.")
                        } else {
                            SwiftUI.Button("Install on This Device") {
                                if PairingFileManager.shared.fetchPairingFile() == nil {
                                    pairing = true
                                } else {
                                    confirm = true
                                }
                            }
                            .sheet(isPresented: $pairing) {
                                NavigationView {
                                    PairingFileManagementView().toolbar {
                                        ToolbarItem(placement: .cancellationAction) {
                                            SwiftUI.Button("Done") { pairing = false }
                                        }
                                    }
                                }.navigationViewStyle(.stack)
                            }
                        }
                    } header: {
                        Text("Signed App")
                    } footer: {
                        Text("Install uses Violet pairing and a local VPN. The profile must allow this device. Save a copy before closing.")
                    }
                    .sheet(isPresented: $sharing) { VioletExport(url: result.url) }
                    .alert("Install \(result.name)?", isPresented: $confirm) {
                        SwiftUI.Button("Cancel", role: .cancel) {}
                        SwiftUI.Button("Install") { install(result) }
                    } message: {
                        Text("This can replace an existing app with ID \(result.bundle). Only install apps you trust.")
                    }
                }
            }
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
        .interactiveDismissDisabled()
        .onAppear {
            guard !loaded else { return }
            loaded = true
            if let initialIPA { load([initialIPA], as: .ipa) }
            do {
                if let identity = try VioletIdentity.load() {
                    let parsed = try identity.profiles.map { try ALTProvisioningProfile(data: $0) }
                    stored = identity
                    key = identity.key
                    keyName = identity.label
                    profiles = identity.profiles
                    profileName = parsed.map { $0.bundleIdentifier }.joined(separator: ", ")
                }
            } catch { failure = error.localizedDescription }
        }
        .fileImporter(isPresented: $picking, allowedContentTypes: [.data], allowsMultipleSelection: selection == .profiles) { result in
            do {
                let urls = try result.get()
                guard !urls.isEmpty else { return }
                load(urls, as: selection)
            } catch { failure = error.localizedDescription }
        }
    }

    private func picker(_ kind: Input, _ title: String, _ icon: String, _ detail: String) -> some View {
        SwiftUI.Button {
            selection = kind
            picking = true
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
            case .key:
                guard ["p12", "pfx"].contains(first.pathExtension.lowercased()) else {
                    throw VioletError("Select a P12 or PFX file.")
                }
                key = try Self.read(first) { try Data(contentsOf: $0) }
                keyName = first.lastPathComponent
                password = ""
            case .profiles:
                let data = try urls.map { url in
                    try Self.read(url) { try Data(contentsOf: $0) }
                }
                let parsed = try data.map { try ALTProvisioningProfile(data: $0) }
                profiles = data
                profileName = parsed.map { $0.bundleIdentifier }.joined(separator: ", ")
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
            return "Identity saved on this device."
        }
    }

    private func sign() {
        guard let ipa, let key else { return }
        run("Signing locally…") {
            defer { password = "" }
            remove(signed?.url)
            signed = nil
            signed = try await VioletSigning.sign(ipa: ipa, p12: key, password: password, profiles: profiles)
            return ""
        }
    }

    private func install(_ result: VioletSignedApp) {
        run("Installing…") {
            #if targetEnvironment(simulator)
            throw VioletError("Install requires a physical device.")
            #else
            guard result.expires > Date() else { throw VioletError("Signing identity expired.") }
            guard PairingFileManager.shared.fetchPairingFile() != nil else {
                throw VioletError("To install, open Settings → Pairing File Management and connect your local VPN. You can save the signed IPA without pairing.")
            }
            try await ensureMinimuxerReady()
            let device = try await fetchUDID(forceLive: true)
            guard result.devices.allSatisfy({ $0.isEmpty || $0.contains(device) }) else {
                throw VioletError("A selected profile does not include this device.")
            }
            let bytes = try Data(contentsOf: result.url, options: .mappedIfSafe)
            try await sendIpaAfc(result.bundle, bytes)
            try await installIPA(result.bundle)
            return "Installed \(result.name)."
            #endif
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

private struct VioletExport: UIViewControllerRepresentable {
    let url: URL
    func makeUIViewController(context: Context) -> UIDocumentPickerViewController {
        UIDocumentPickerViewController(forExporting: [url], asCopy: true)
    }
    func updateUIViewController(_ controller: UIDocumentPickerViewController, context: Context) {}
}
#endif
