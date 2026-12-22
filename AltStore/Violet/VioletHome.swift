#if os(iOS)
import SwiftUI
import UniformTypeIdentifiers
import CoreImage
import LocalAuthentication
import SideSign

enum VioletHistory {
    static var entries: [String] { UserDefaults.standard.stringArray(forKey: "violet.history") ?? [] }
    static func log(_ message: String) {
        let safe = message.contains("://") ? "Download failed. Check your connection and source." : message
        let line = Date().formatted(date: .abbreviated, time: .shortened) + " · " + safe
        UserDefaults.standard.set(Array(([line] + entries).prefix(50)), forKey: "violet.history")
    }
}

struct VioletFormBackground: ViewModifier {
    @AppStorage("violet.theme") var theme = "System"
    @AppStorage("violet.tint") var tint = "Violet"
    @ViewBuilder func body(content: Content) -> some View {
        Group {
            if #available(iOS 16, *), theme == "OLED" {
                content.scrollContentBackground(.hidden).background(Color.black.ignoresSafeArea())
            } else { content }
        }
        .preferredColorScheme(theme == "System" ? nil : theme == "Light" ? .light : .dark)
        .tint(Color(VioletBrand.color(tint)))
        .accentColor(Color(VioletBrand.color(tint)))
    }
}

struct VioletTransferStats: View {
    let progress: Progress
    @State private var start = Date()
    var body: some View {
        TimelineView(.periodic(from: .now, by: 1)) { moment in
            let rate = Double(progress.completedUnitCount) / max(1, moment.date.timeIntervalSince(start))
            let remaining = Double(progress.totalUnitCount - progress.completedUnitCount)
            Text(ByteCountFormatter.string(fromByteCount: Int64(rate), countStyle: .file) + "/s" +
                 (rate > 0 && remaining > 0 ? " · ~\(Int(remaining / rate)) s left" : ""))
                .font(.caption).foregroundColor(.secondary)
        }
    }
}

struct VioletRecordRow: View {
    let record: VioletRecord
    var update: String? = nil
    private var tag: (String, Color) {
        guard let expiry = record.expiry else { return ("Not signed", .secondary) }
        let days = Calendar.current.dateComponents([.day], from: Date(), to: expiry).day ?? 0
        if expiry <= Date() { return ("Expired", .red) }
        return days < 14 ? ("\(max(days, 1)) day\(days > 1 ? "s" : "") left", .orange) : ("Signed", .green)
    }
    var body: some View {
        HStack(spacing: 14) {
            Group {
                if let image = UIImage(contentsOfFile: record.icon.path) {
                    Image(uiImage: image).resizable().scaledToFit()
                } else {
                    Image(systemName: "app.dashed").font(.title).foregroundColor(.secondary)
                        .frame(maxWidth: .infinity, maxHeight: .infinity).background(Color.secondary.opacity(0.12))
                }
            }
            .frame(width: 54, height: 54).clipShape(RoundedRectangle(cornerRadius: 12.5, style: .continuous)).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 5) {
                    Text(record.name).font(.headline).foregroundColor(.primary).lineLimit(1)
                    if record.favorite { Image(systemName: "star.fill").font(.caption2).foregroundColor(.yellow).accessibilityLabel("Starred") }
                }
                Text(record.version + " · " + ByteCountFormatter.string(fromByteCount: Int64(record.size), countStyle: .file))
                    .font(.subheadline).foregroundColor(.secondary).lineLimit(1)
                if let update { VioletChip(text: "Update to " + update, color: .blue) }
                else { VioletChip(text: tag.0, color: tag.1) }
            }
            Spacer(minLength: 0)
        }.contentShape(Rectangle()).accessibilityElement(children: .combine)
    }
}

struct VioletHome: View {
    private enum Panel: Identifiable {
        case importFiles, certificates, jit, links
        case sign([VioletRecord]), detail(VioletRecord), install(VioletRecord), update(URL, VioletExpected), share(URL)
        var id: String {
            switch self {
            case .importFiles: return "import"
            case .certificates: return "certificates"
            case .jit: return "jit"
            case .links: return "links"
            case .sign(let items): return "sign" + items.map(\.id.uuidString).joined()
            case .detail(let item): return "detail" + item.id.uuidString
            case .install(let item): return "install" + item.id.uuidString
            case .update(let url, _): return "update" + url.absoluteString
            case .share(let url): return "share" + url.path
            }
        }
    }
    @State private var items = [VioletRecord]()
    @State private var updates = [UUID: VioletUpdates.App]()
    @State private var release: VioletUpdates.Release?
    @State private var panel: Panel?
    @State private var filter = 0
    @State private var search = ""
    @State private var vault = VioletIdentity.Vault()
    @State private var chosen = Set<UUID>()
    @State private var choosing = false
    @State private var deleting: VioletRecord?
    @State private var error = ""

    private var visible: [VioletRecord] {
        items.filter {
            (filter == 0 || (filter == 1 && $0.expiry == nil) || (filter == 2 && $0.expiry != nil) || (filter == 3 && $0.favorite))
            && (search.isEmpty || $0.name.localizedCaseInsensitiveContains(search) || $0.bundle.localizedCaseInsensitiveContains(search))
        }
    }

    var body: some View {
        List {
            Section {
                certificate.listRowInsets(EdgeInsets()).listRowBackground(Color.clear).listRowSeparator(.hidden)
                actions.listRowInsets(EdgeInsets(top: 12, leading: 0, bottom: 0, trailing: 0)).listRowBackground(Color.clear).listRowSeparator(.hidden)
            }
            if let release {
                Section {
                    SwiftUI.Button { panel = .update(release.url, release.expected) } label: {
                        Label("Violet Beta \(release.number) is available", systemImage: "sparkles").font(.headline)
                    }
                }
            }
            if !error.isEmpty { Section { Text(error).foregroundColor(.red) } }
            if items.isEmpty { empty } else { library }
        }
        .modifier(VioletFormBackground())
        .safeAreaInset(edge: .bottom) {
            if choosing && !chosen.isEmpty {
                SwiftUI.Button { panel = .sign(items.filter { chosen.contains($0.id) }) } label: {
                    Text("Sign \(chosen.count) App\(chosen.count == 1 ? "" : "s")").frame(maxWidth: .infinity)
                }.modifier(VioletMainButton()).padding()
            }
        }
        .onAppear { reload() }
        .task { release = await VioletUpdates.violet() }
        .onReceive(NotificationCenter.default.publisher(for: .violetLibraryChanged)) { _ in reload() }
        .onReceive(NotificationCenter.default.publisher(for: .violetMenu)) { note in
            switch note.object as? String {
            case "link": panel = .links
            case "jit": panel = .jit
            case "select": withAnimation { choosing.toggle(); chosen = [] }
            default: panel = .importFiles
            }
        }
        .sheet(item: $panel, onDismiss: { choosing = false; chosen = []; reload() }) { page in
            switch page {
            case .importFiles: VioletSignerView()
            case .certificates: VioletSignerView(manageOnly: true)
            case .jit: VioletJITView(items: items)
            case .links: VioletDownloads()
            case .sign(let list): VioletSignerView(records: list)
            case .detail(let item): VioletDetails(record: item)
            case .install(let item): VioletInstallView(record: item)
            case .update(let url, let expected): VioletSignerView(initialIPA: url, expected: expected)
            case .share(let url): VioletShare(url: url)
            }
        }
        .alert("Delete \(deleting?.name ?? "this app")?", isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } })) {
            SwiftUI.Button("Delete", role: .destructive) {
                guard let item = deleting else { return }
                do { try FileManager.default.removeItem(at: item.folder) } catch { self.error = error.localizedDescription }
                deleting = nil
                reload()
            }
            SwiftUI.Button("Cancel", role: .cancel) { deleting = nil }
        } message: { Text("This removes the IPA from Violet. An installed app stays on your iPhone.") }
    }

    private var certificate: some View {
        SwiftUI.Button { panel = .certificates } label: {
            HStack(spacing: 14) {
                Image(systemName: vault.saved == nil ? "key.fill" : "checkmark.seal.fill").font(.title2)
                    .frame(width: 46, height: 46).background(Color.white.opacity(0.18), in: Circle()).accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 3) {
                    if let identity = vault.saved {
                        let until = identity.usableUntil
                        let days = Calendar.current.dateComponents([.day], from: Date(), to: until).day ?? 0
                        Text(identity.name).font(.headline).lineLimit(1)
                        Text(!identity.isVerified ? "Enter its password to verify" : until <= Date() ? "Expired. Replace it to keep signing"
                             : days < 60 ? "\(max(days, 1)) day\(days > 1 ? "s" : "") left" : "Valid until \(until.formatted(date: .abbreviated, time: .omitted))")
                            .font(.subheadline).opacity(0.85)
                    } else {
                        Text(vault.others == nil ? "Add your certificate" : "Choose a certificate").font(.headline)
                        Text("P12 or PFX with its profile").font(.subheadline).opacity(0.85)
                    }
                }
                Spacer(minLength: 0)
                Image(systemName: "chevron.right").font(.footnote.weight(.semibold)).opacity(0.7).accessibilityHidden(true)
            }
            .foregroundColor(.white).padding(16)
            .background(VioletBrand.hero, in: RoundedRectangle(cornerRadius: 24, style: .continuous))
        }.buttonStyle(.plain)
    }

    private var actions: some View {
        SwiftUI.Button { panel = .importFiles } label: {
            Label("Import & Sign IPA", systemImage: "plus").font(.headline).frame(maxWidth: .infinity)
        }.modifier(VioletMainButton())
    }

    private var empty: some View {
        Section {
            VStack(spacing: 10) {
                Image(systemName: "square.stack.3d.up").font(.system(size: 40)).foregroundColor(.secondary).accessibilityHidden(true)
                Text("No apps yet").font(.headline)
                Text("Import an IPA, or pick an app in Browse.").font(.subheadline).foregroundColor(.secondary).multilineTextAlignment(.center)
            }.frame(maxWidth: .infinity).padding(.vertical, 36)
        }
    }

    @ViewBuilder private var library: some View {
        if items.count > 3 {
            Section {
                HStack {
                    Image(systemName: "magnifyingglass").foregroundColor(.secondary).accessibilityHidden(true)
                    TextField("Search apps", text: $search).disableAutocorrection(true)
                }
                Picker("Show", selection: $filter) {
                    Text("All").tag(0); Text("Unsigned").tag(1); Text("Signed").tag(2); Text("Starred").tag(3)
                }.pickerStyle(.segmented).listRowSeparator(.hidden)
            }
        }
        Section {
            if visible.isEmpty { Text("No matching apps").foregroundColor(.secondary) }
            ForEach(visible) { item in row(item) }
        } header: { Text("Library") } footer: {
            Text("\(items.count) app\(items.count == 1 ? "" : "s") · " + ByteCountFormatter.string(fromByteCount: Int64(items.reduce(0) { $0 + $1.size }), countStyle: .file))
        }
    }

    private func row(_ item: VioletRecord) -> some View {
        HStack(spacing: 8) {
            if choosing {
                Image(systemName: chosen.contains(item.id) ? "checkmark.circle.fill" : "circle").font(.title3).foregroundColor(.accentColor)
                    .accessibilityLabel(chosen.contains(item.id) ? "Selected" : "Not selected")
            }
            SwiftUI.Button {
                if choosing { if !chosen.insert(item.id).inserted { chosen.remove(item.id) } } else { panel = .detail(item) }
            } label: { VioletRecordRow(record: item, update: updates[item.id]?.version) }.buttonStyle(.plain)
            if !choosing {
                SwiftUI.Button(updates[item.id] != nil ? "Update" : item.expiry == nil || item.expiry! <= Date() ? "Sign" : item.install == false ? "Share" : "Install") { act(item) }
                    .font(.subheadline.weight(.semibold)).buttonStyle(.bordered).buttonBorderShape(.capsule)
            }
        }
        .padding(.vertical, 4)
        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
            SwiftUI.Button(role: .destructive) { deleting = item } label: { Label("Delete", systemImage: "trash") }
        }
        .swipeActions(edge: .leading) {
            SwiftUI.Button { star(item) } label: { Label("Star", systemImage: "star") }.tint(.orange)
        }
        .contextMenu {
            SwiftUI.Button { panel = .sign([item]) } label: { Label(item.expiry == nil ? "Sign" : "Sign Again", systemImage: "signature") }
            if item.expiry != nil { SwiftUI.Button { panel = .install(item) } label: { Label("Install", systemImage: "arrow.down.app") } }
            SwiftUI.Button { share(item) } label: { Label("Share IPA", systemImage: "square.and.arrow.up") }
            SwiftUI.Button { star(item) } label: { Label(item.favorite ? "Remove Star" : "Star", systemImage: "star") }
            SwiftUI.Button(role: .destructive) { deleting = item } label: { Label("Delete", systemImage: "trash") }
        }
    }

    private func act(_ item: VioletRecord) {
        if let update = updates[item.id] { panel = .update(update.url, update.expected) }
        else if item.expiry == nil || item.expiry! <= Date() { panel = .sign([item]) }
        else if item.install == false { share(item) }
        else { panel = .install(item) }
    }

    private func star(_ item: VioletRecord) {
        var changed = item
        changed.favorite.toggle()
        do { try changed.persist(); reload() } catch { self.error = error.localizedDescription }
    }

    private func share(_ item: VioletRecord) {
        do { panel = .share(try item.copyForSharing()) } catch { self.error = error.localizedDescription }
    }

    private func reload() {
        do { vault = try VioletIdentity.load() } catch { self.error = error.localizedDescription }
        Task { @MainActor in
            items = await Task.detached(priority: .userInitiated) { VioletLibrary.list() }.value
            updates = VioletUpdates.apps(items)
            #if targetEnvironment(simulator)
            demo()
            #endif
        }
    }
}

#if targetEnvironment(simulator)
private extension VioletHome {
    /// Opens a chosen screen for automated screenshots. Not compiled into device builds.
    func demo() {
        guard let screen = UserDefaults.standard.string(forKey: "violetScreen"), panel == nil else { return }
        error = ""
        vault = .init(saved: VioletIdentity(key: Data([1]), profiles: [], label: "Apple Distribution: Example Developer (TEAM123456)",
                                            expires: Date().addingTimeInterval(200 * 86400)))
        switch screen {
        case "sign": if let item = items.first(where: { $0.expiry == nil }) { panel = .sign([item]) }
        case "install": if let item = items.first(where: { $0.expiry != nil }) { panel = .install(item) }
        case "detail": if let item = items.first(where: { $0.expiry != nil }) { panel = .detail(item) }
        case "certificates": panel = .certificates
        default: break
        }
        UserDefaults.standard.removeObject(forKey: "violetScreen")
    }
}
#endif

extension VioletRecord {
    /// A named copy, so other apps see the app's name instead of App.ipa.
    func copyForSharing() throws -> URL {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let copy = folder.appendingPathComponent(filename)
        try FileManager.default.copyItem(at: url, to: copy)
        return copy
    }
}

extension Notification.Name {
    static let violetLibraryChanged = Notification.Name("violet.library.changed")
    static let violetMenu = Notification.Name("violet.menu")
    static let violetFiles = Notification.Name("violet.files")
}

private struct VioletDetails: View {
    let record: VioletRecord
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @State private var deleting = false
    @State private var signing = false
    @State private var installing = false
    @State private var sharing = false
    @State private var shared: URL?
    @State private var message = ""
    var body: some View {
        NavigationView {
            Form {
                VioletRecordRow(record: record)
                Section {
                    if record.expiry != nil {
                        SwiftUI.Button { installing = true } label: { Label("Install", systemImage: "arrow.down.app") }
                    }
                    SwiftUI.Button { signing = true } label: { Label(record.expiry == nil ? "Sign" : "Sign Again", systemImage: "signature") }
                    SwiftUI.Button {
                        do { shared = try record.copyForSharing(); sharing = true } catch { message = error.localizedDescription }
                    } label: { Label("Share or Save to Files", systemImage: "square.and.arrow.up") }
                    if let date = record.expiry {
                        SwiftUI.Button {
                            Task {
                                do { try await VioletLibrary.remind(date, name: record.name); message = "Reminder scheduled." }
                                catch { message = error.localizedDescription }
                            }
                        } label: { Label("Remind Me Before It Expires", systemImage: "bell") }
                    }
                }
                if !message.isEmpty { Text(message) }
                if let notes = record.notes, !notes.isEmpty {
                    Section("Changes in this copy") { ForEach(notes, id: \.self) { Text($0).font(.subheadline) } }
                }
                Section("App details") {
                    Text(record.bundle).font(.subheadline).textSelection(.enabled)
                    Text(record.details).font(.footnote).textSelection(.enabled)
                    ForEach(record.extensions, id: \.self) { Text($0).font(.caption) }
                    if let debug = record.debug { Text(debug ? "Debug entitlement present" : "Debug entitlement absent") }
                }
                Section("Library name") {
                    TextField(record.name, text: $name)
                    SwiftUI.Button("Rename") {
                        var item = record
                        item.name = name
                        do { try item.persist(); dismiss() } catch { message = error.localizedDescription }
                    }.disabled(name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    SwiftUI.Button("Delete IPA", role: .destructive) { deleting = true }
                        .alert("Remove this copy from your library?", isPresented: $deleting) {
                            SwiftUI.Button("Delete", role: .destructive) {
                                do { try FileManager.default.removeItem(at: record.folder); dismiss() }
                                catch { message = error.localizedDescription }
                            }
                            SwiftUI.Button("Cancel", role: .cancel) {}
                        }
                }
            }
            .modifier(VioletFormBackground())
            .navigationTitle(record.name).navigationBarTitleDisplayMode(.inline)
            .toolbar { SwiftUI.Button("Done") { dismiss() } }
            .sheet(isPresented: $signing) { VioletSignerView(records: [record]) }
            .sheet(isPresented: $installing) { VioletInstallView(record: record) }
            .sheet(isPresented: $sharing, onDismiss: {
                if let shared { try? FileManager.default.removeItem(at: shared.deletingLastPathComponent()); self.shared = nil }
            }) { if let shared { VioletShare(url: shared) } }
        }.navigationViewStyle(.stack)
    }
}

private struct VioletShare: UIViewControllerRepresentable {
    let url: URL
    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: [url], applicationActivities: nil)
    }
    func updateUIViewController(_ controller: UIActivityViewController, context: Context) {}
}

struct VioletJITView: View {
    let items: [VioletRecord]
    @State private var target = ""
    @State private var status = ""
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL
    var body: some View {
        NavigationView {
            Form {
                Section("StikDebug") {
                    Text(UIApplication.shared.canOpenURL(URL(string: "stikdebug://enable-jit")!) ? "StikDebug available" : "Install and configure StikDebug first.")
                    TextField("Installed app bundle ID", text: $target).textInputAutocapitalization(.never).disableAutocorrection(true)
                    SwiftUI.Button("Request JIT") {
                        if let url = VioletJIT.request(for: target) {
                            openURL(url) { success in status = success ? "Request sent. Check StikDebug for the result." : "Couldn’t open StikDebug." }
                        }
                    }.disabled(VioletJIT.request(for: target) == nil)
                    Text(status)
                }
                Section("Signed copies · starred first") {
                    ForEach(items.filter { $0.expiry != nil }.sorted { $0.favorite && !$1.favorite }) { item in
                        SwiftUI.Button { target = item.bundle } label: {
                            VStack(alignment: .leading) {
                                Text(item.name)
                                Text(item.debug == true ? item.bundle : "Debug entitlement missing").font(.caption)
                            }
                        }.disabled(item.debug != true)
                    }
                }
                Text("Install the signed app separately. JIT requires an installed, debuggable app and a working StikDebug setup. Check the device connection there if the request fails.")
            }.modifier(VioletFormBackground()).navigationTitle("JIT")
                .toolbar { SwiftUI.Button("Done") { dismiss() } }
        }.navigationViewStyle(.stack)
    }
}

struct VioletTools: View {
    @AppStorage("violet.theme") private var theme = "System"
    @AppStorage("violet.tint") private var tint = "Violet"
    @AppStorage("violet.offline") private var offline = false
    @AppStorage("violet.lock") private var lock = false
    @Environment(\.dismiss) private var dismiss
    @State private var message = ""
    @State private var logs = VioletHistory.entries
    var body: some View {
        NavigationView {
            Form {
                Section("Violet \(VioletBrand.label) · 8dj") {
                    Text("Certificate signing, IPA inspection and local exports. Based on SideStore.")
                    Link("GitHub", destination: URL(string: "https://github.com/8dj/Violet")!)
                    Link("Release notes", destination: URL(string: "https://github.com/8dj/Violet/releases")!)
                }
                Section("Signing preferences") {
                    Picker("Appearance", selection: $theme) {
                        ForEach(["System", "Light", "Dark", "OLED"], id: \.self) { Text($0) }
                    }
                    Picker("Accent", selection: $tint) {
                        ForEach(["Violet", "Blue", "Pink", "Mint"], id: \.self) { Text($0) }
                    }
                    .onChange(of: theme) { _ in VioletBrand.apply() }
                    .onChange(of: tint) { _ in VioletBrand.apply() }
                    Toggle("Offline signing", isOn: $offline)
                    Text("Blocks signing downloads, GitHub checks and online revocation checks. Sources and Browse use their own connections.").font(.footnote)
                    Toggle("Lock Violet", isOn: Binding(get: { lock }, set: { enabled in
                        Task {
                            do {
                                if try await LAContext().evaluatePolicy(.deviceOwnerAuthentication, localizedReason: "Change Violet lock") { lock = enabled }
                            } catch { message = error.localizedDescription }
                        }
                    }))
                    if !message.isEmpty { Text(message) }
                }
                Section("Signing health") {
                    Text(FileManager.default.isWritableFile(atPath: FileManager.default.temporaryDirectory.path) ? "Temporary storage writable" : "Check storage permissions")
                    if let identity = try? VioletIdentity.load().saved {
                        Text(identity.expires > Date() ? "Certificate within validity period" : "Certificate expired")
                        ForEach(identity.profiles.indices, id: \.self) { i in
                            if let profile = try? ALTProvisioningProfile(data: identity.profiles[i]) {
                                Text("\(profile.bundleIdentifier) · \(profile.expirationDate, style: .date)")
                            }
                        }
                    } else { Text("No verified certificate selected.") }
                }
                Section("Signing errors") {
                    if logs.isEmpty { Text("No recent errors.") }
                    ForEach(logs.indices, id: \.self) { i in Text(logs[i]).font(.footnote).textSelection(.enabled) }
                    SwiftUI.Button("Clear Log") { UserDefaults.standard.removeObject(forKey: "violet.history"); logs = [] }
                }
            }.modifier(VioletFormBackground()).navigationTitle("Tools")
                .toolbar { SwiftUI.Button("Done") { dismiss() } }
        }.navigationViewStyle(.stack)
    }
}
#endif
