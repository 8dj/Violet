#if os(iOS)
import SwiftUI
import CoreData
import LocalAuthentication
import Nuke

/// Violet's settings: certificates first, then how apps install, how Violet looks, and help.
struct VioletSettings: View {
    let push: (UIViewController) -> Void
    @AppStorage("violet.theme") private var theme = "System"
    @AppStorage("violet.askOptions") private var askOptions = false
    @AppStorage("violet.askFace") private var askFace = false
    @AppStorage("violet.lock") private var lock = false
    @AppStorage("violet.installMethod") private var method = ""
    @State private var certificate = ""
    @State private var saved = [VioletRecord]()
    @State private var failure = ""
    @State private var cleared = false

    @MainActor static func controller() -> UIViewController {
        weak var owner: UIViewController?
        let host = VioletHost(rootView: VioletSettings { owner?.navigationController?.pushViewController($0, animated: true) })
        host.title = "Settings"
        host.navigationItem.largeTitleDisplayMode = .always
        owner = host
        return host
    }

    static func page<Content: View>(_ title: String, _ content: Content) -> UIViewController {
        let host = VioletHost(rootView: content)
        host.title = title
        host.navigationItem.largeTitleDisplayMode = .never
        return host
    }

    var body: some View {
        VioletPage {
            Section {
                row("Certificates", "checkmark.seal", certificate) { VioletSettings.page("Certificates", VioletCertificatesView()) }
            } footer: { if certificate == "None" { Text("Add your P12 and provisioning profile to start installing apps.") } }

            Section("Installing") {
                row("Install Method", "arrow.down.app", method == "web" ? "Website" : method == "device" ? "On Device" : "Not set up") {
                    VioletSettings.page("Install Method", VioletMethodView())
                }
                Toggle(isOn: $askOptions) { Label("Show Options Before Installing", systemImage: "slider.horizontal.3") }
            }

            Section("Appearance") {
                Picker(selection: $theme) {
                    ForEach(["System", "Light", "Dark"], id: \.self) { Text($0) }
                } label: { Label("Theme", systemImage: "circle.lefthalf.filled") }.pickerStyle(.menu)
                row("App Icon", "app", "") { VioletSettings.page("App Icon", VioletIconsView()) }
            }

            Section {
                Toggle(isOn: Binding(get: { askFace }, set: setFace)) { Label("Use Face ID to Sign", systemImage: "faceid") }
                Toggle(isOn: Binding(get: { lock }, set: setLock)) { Label("Lock Violet", systemImage: "lock") }
            } header: { Text("Security") } footer: { if !failure.isEmpty { Text(failure).foregroundColor(.red) } }

            Section("Storage") {
                SwiftUI.Button(action: clear) {
                    HStack { Label("Clear Cache", systemImage: "trash"); Spacer(); if cleared { Text("Cleared").foregroundColor(.secondary) } }
                }.foregroundColor(.primary)
                if !saved.isEmpty {
                    row("Older Saved Apps", "archivebox", "\(saved.count)") { VioletSettings.page("Older Saved Apps", VioletSavedView()) }
                }
            }

            Section {
                row("Error Log", "exclamationmark.bubble", "") { VioletErrorLog.controller() }
                SwiftUI.Button { UIApplication.shared.open(URL(string: "https://github.com/8dj/Violet")!) } label: { chevron("Violet on GitHub", "chevron.left.forwardslash.chevron.right", "", "arrow.up.right") }
                row("Acknowledgements", "heart", "") { VioletSettings.page("Acknowledgements", VioletCreditsView()) }
            } header: { Text("About") } footer: {
                Text("Violet \(Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "") \(VioletBrand.label) (\(Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? ""))")
                    .frame(maxWidth: .infinity).padding(.top, 12)
            }
        }
        .onAppear(perform: reload)
        .onReceive(NotificationCenter.default.publisher(for: .violetIdentityChanged)) { _ in reload() }
        .onChange(of: theme) { _ in VioletBrand.apply() }
    }

    private func row(_ title: String, _ symbol: String, _ detail: String, _ next: @escaping () -> UIViewController) -> some View {
        SwiftUI.Button { push(next()) } label: { chevron(title, symbol, detail, "chevron.right") }
    }

    private func chevron(_ title: String, _ symbol: String, _ detail: String, _ end: String) -> some View {
        HStack {
            Label { Text(title).foregroundColor(.primary) } icon: { Image(systemName: symbol).foregroundColor(VioletBrand.tint) }
            Spacer()
            Text(detail).foregroundColor(.secondary).lineLimit(1)
            Image(systemName: end).font(.footnote.weight(.semibold)).foregroundColor(Color(UIColor.tertiaryLabel)).accessibilityHidden(true)
        }.contentShape(Rectangle())
    }

    private func reload() {
        certificate = (try? VioletIdentity.load().saved?.name) ?? "None"
        saved = VioletLibrary.list()
        if theme == "OLED" { theme = "Dark" }
    }

    private func setFace(_ on: Bool) {
        failure = ""
        let before = askFace
        askFace = on
        Task { @MainActor in
            // Save the password again, now with or without the Face ID step. Turning it off asks for Face ID one last time.
            guard let saved = try? VioletIdentity.load().saved, VioletSecret.exists(saved.key) else { return }
            do { try VioletSecret.remember(try await VioletSecret.read(saved.key), for: saved.key) }
            catch { askFace = before; if !(error is CancellationError) { failure = error.localizedDescription } }
        }
    }

    private func setLock(_ on: Bool) {
        failure = ""
        Task { @MainActor in
            let context = LAContext()
            guard context.canEvaluatePolicy(.deviceOwnerAuthentication, error: nil) else {
                if on { failure = "Set a passcode on this device first." } else { lock = false }
                return
            }
            if (try? await context.evaluatePolicy(.deviceOwnerAuthentication, localizedReason: on ? "Turn on Violet’s lock" : "Turn off Violet’s lock")) == true { lock = on }
        }
    }

    private func clear() {
        guard !AppManager.shared.isActivelyManagingAnyApp else { failure = ""; return }
        (ImagePipeline.shared.configuration.dataCache as? DataCache)?.removeAll()
        ImagePipeline.shared.cache.removeAll()
        URLCache.shared.removeAllCachedResponses()
        let files = FileManager.default
        for item in (try? files.contentsOfDirectory(at: files.temporaryDirectory, includingPropertiesForKeys: nil)) ?? [] { try? files.removeItem(at: item) }
        cleared = true
        UINotificationFeedbackGenerator().notificationOccurred(.success)
    }
}

/// Hosts a settings page on the same background as the rest of Violet.
final class VioletHost<Content: View>: UIHostingController<Content> {
    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .altBackground
        view.tintColor = VioletBrand.violet
    }
}

struct VioletMethodView: View {
    @AppStorage("violet.installMethod") private var method = ""
    @State private var ready = VioletTrust.isReady

    var body: some View {
        VioletPage {
            Section {
                choice("On Device", "Violet hosts the install itself. Nothing leaves your iPhone.", selected: method == "device") {
                    Task { @MainActor in
                        if ready { method = "device"; return }
                        if let answer = await VioletInstallSetup.present() { method = answer.rawValue }
                        ready = VioletTrust.isReady
                    }
                }
                choice("Website", "No setup. Sends each app’s name, ID and version to api.palera.in, but never the app.", selected: method == "web") { method = "web" }
            } footer: {
                Text(ready ? "The on-device profile is installed and trusted." : "On Device needs a one-time profile, because iOS only installs from connections it trusts.")
            }
            if ready {
                Section {} footer: { Text("To undo the setup, remove Violet Installer in Settings → General → VPN & Device Management.") }
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.didBecomeActiveNotification)) { _ in ready = VioletTrust.isReady }
    }

    private func choice(_ title: String, _ detail: String, selected: Bool, _ action: @escaping () -> Void) -> some View {
        SwiftUI.Button(action: action) {
            HStack {
                VStack(alignment: .leading, spacing: 3) {
                    Text(title).foregroundColor(.primary)
                    Text(detail).font(.footnote).foregroundColor(.secondary)
                }
                Spacer()
                if selected { Image(systemName: "checkmark").font(.body.weight(.semibold)).foregroundColor(VioletBrand.tint) }
            }.contentShape(Rectangle())
        }.accessibilityAddTraits(selected ? .isSelected : [])
    }
}

struct VioletIconsView: View {
    private struct Icon: Decodable, Hashable { let name: String; let imageName: String; let iconName: String }
    @State private var icons = [Icon]()
    @State private var current = UIApplication.shared.alternateIconName
    @State private var failure = ""

    var body: some View {
        ScrollView {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 84), spacing: 18)], spacing: 22) {
                ForEach(icons, id: \.self) { icon in
                    let selected = current == icon.iconName || (current == nil && icon.name == "Original")
                    SwiftUI.Button { choose(icon) } label: {
                        VStack(spacing: 8) {
                            Image(uiImage: UIImage(named: icon.imageName) ?? UIImage()).resizable().aspectRatio(1, contentMode: .fit)
                                .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
                                .padding(4)
                                .overlay(RoundedRectangle(cornerRadius: 21, style: .continuous).stroke(selected ? VioletBrand.tint : .clear, lineWidth: 3))
                            Text(icon.name).font(.caption).foregroundColor(selected ? VioletBrand.tint : .primary).lineLimit(1)
                        }
                    }.buttonStyle(.plain).accessibilityAddTraits(selected ? .isSelected : [])
                }
            }.padding(20)
            if !failure.isEmpty { Text(failure).foregroundColor(.red).padding() }
        }
        .background(Color(UIColor.altBackground).ignoresSafeArea())
        .onAppear {
            guard let url = Bundle.main.url(forResource: "AltIcons", withExtension: "plist"), let data = try? Data(contentsOf: url),
                  let groups = try? PropertyListDecoder().decode([String: [Icon]].self, from: data) else { return }
            icons = (groups["classic"] ?? []) + (groups["modern"] ?? [])
        }
    }

    private func choose(_ icon: Icon) {
        let name = icon.name == "Original" ? nil : icon.iconName
        UIApplication.shared.setAlternateIconName(name) { error in
            DispatchQueue.main.async {
                failure = error?.localizedDescription ?? ""
                current = UIApplication.shared.alternateIconName
                NotificationCenter.default.post(name: UIApplication.didChangeAppIconNotification, object: nil)
            }
        }
    }
}

/// IPAs from Beta 9's library. Nothing new is added here.
struct VioletSavedView: View {
    @State private var items = VioletLibrary.list()

    var body: some View {
        VioletPage {
            Section {
                ForEach(items) { item in
                    HStack {
                        VStack(alignment: .leading, spacing: 3) {
                            Text(item.name)
                            Text("\(item.version) · \(ByteCountFormatter.string(fromByteCount: Int64(item.size), countStyle: .file))").font(.footnote).foregroundColor(.secondary)
                        }
                        Spacer()
                        SwiftUI.Button("Install") { install(item) }.buttonStyle(.borderless)
                    }
                    .swipeActions { SwiftUI.Button("Delete", role: .destructive) { try? FileManager.default.removeItem(at: item.folder); items = VioletLibrary.list() } }
                    .contextMenu { SwiftUI.Button { Task { await VioletAlert.share(item.url) } } label: { Label("Share IPA", systemImage: "square.and.arrow.up") } }
                }
            } footer: { Text("Saved by an earlier beta. New installs don’t keep an IPA here. Swipe to delete, hold to share.") }
        }
    }

    private func install(_ item: VioletRecord) {
        let copy = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".ipa")
        guard (try? FileManager.default.copyItem(at: item.url, to: copy)) != nil else { return }
        NotificationCenter.default.post(name: AppDelegate.importAppDeepLinkNotification, object: nil, userInfo: [AppDelegate.importAppDeepLinkURLKey: copy])
    }
}

struct VioletErrorLog: View {
    private struct Entry: Identifiable { let id: NSManagedObjectID; let title: String; let detail: String; let date: Date }
    @State private var entries = [Entry]()
    @State private var loaded = false

    @MainActor static func controller() -> UIViewController { VioletSettings.page("Error Log", VioletErrorLog()) }

    var body: some View {
        VioletPage {
            if entries.isEmpty {
                if loaded { Section { Text("No errors").foregroundColor(.secondary) } }
            } else {
                Section {
                    ForEach(entries) { entry in
                        VStack(alignment: .leading, spacing: 4) {
                            Text(entry.title).font(.headline)
                            Text(entry.detail).font(.subheadline).foregroundColor(.secondary).textSelection(.enabled)
                            Text(entry.date.formatted(date: .abbreviated, time: .shortened)).font(.caption).foregroundColor(.secondary)
                        }.padding(.vertical, 2)
                    }
                }
                Section {
                    SwiftUI.Button("Copy All") {
                        UIPasteboard.general.string = entries.map { "\($0.date.formatted())  \($0.title)\n\($0.detail)" }.joined(separator: "\n\n")
                        UINotificationFeedbackGenerator().notificationOccurred(.success)
                    }
                    SwiftUI.Button("Clear Log", role: .destructive, action: clear)
                }
            }
        }
        .onAppear(perform: load)
    }

    private func load() {
        let request = LoggedError.fetchRequest() as NSFetchRequest<LoggedError>
        request.sortDescriptors = [NSSortDescriptor(key: "date", ascending: false)]
        request.fetchLimit = 100
        entries = ((try? DatabaseManager.shared.viewContext.fetch(request)) ?? []).map {
            Entry(id: $0.objectID, title: $0.localizedFailure ?? $0.appName, detail: $0.error.localizedDescription, date: $0.date)
        }
        loaded = true
    }

    private func clear() {
        let ids = entries.map(\.id)
        DatabaseManager.shared.persistentContainer.performBackgroundTask { context in
            for id in ids { if let item = try? context.existingObject(with: id) { context.delete(item) } }
            try? context.save()
        }
        entries = []
    }
}

struct VioletCreditsView: View {
    private let text = Bundle.main.url(forResource: "Acknowledgements", withExtension: "txt").flatMap { try? String(contentsOf: $0, encoding: .utf8) } ?? ""
    var body: some View {
        ScrollView { Text(text).font(.footnote).textSelection(.enabled).frame(maxWidth: 680, alignment: .leading).padding(20).frame(maxWidth: .infinity) }
            .background(Color(UIColor.altBackground).ignoresSafeArea())
    }
}
#endif
