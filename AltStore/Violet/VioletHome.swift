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
    private var accent: Color {
        switch tint {
        case "Mint": return .mint
        case "Blue": return .blue
        case "Pink": return .pink
        default: return .purple
        }
    }
    @ViewBuilder func body(content: Content) -> some View {
        Group {
            if #available(iOS 16, *), theme == "OLED" {
                content.scrollContentBackground(.hidden).background(Color.black.ignoresSafeArea())
            } else { content }
        }
        .preferredColorScheme(theme == "System" ? nil : theme == "Light" ? .light : .dark)
        .tint(accent)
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
    var body: some View {
        HStack(spacing: 12) {
            if let image = UIImage(contentsOfFile: record.icon.path) {
                Image(uiImage: image).resizable().scaledToFit().frame(width: 46, height: 46).cornerRadius(11)
            } else {
                Image(systemName: record.expiry == nil ? "shippingbox" : "checkmark.seal.fill")
                    .font(.title2).foregroundColor(.accentColor).frame(width: 46, height: 46)
                    .background(Color.accentColor.opacity(0.12), in: RoundedRectangle(cornerRadius: 11))
            }
            VStack(alignment: .leading, spacing: 4) {
                Text(record.name).font(.headline)
                Text(record.bundle).lineLimit(1).truncationMode(.middle)
                Text(record.version + " · " + ByteCountFormatter.string(fromByteCount: Int64(record.size), countStyle: .file))
                if let expiry = record.expiry {
                    Text("Expires \(expiry, style: .date)").foregroundColor(expiry <= Date() ? .red : .secondary)
                }
            }.font(.caption).foregroundColor(.primary)
            Spacer()
            if record.favorite { Image(systemName: "star.fill").foregroundColor(.yellow) }
        }.contentShape(Rectangle())
    }
}

struct VioletHome: View {
    private enum Panel: String, Identifiable {
        case sign, vault, jit, links, settings, detail
        var id: String { rawValue }
    }
    @State private var items = [VioletRecord]()
    @State private var panel: Panel?
    @State private var selected = [VioletRecord]()
    @State private var filter = 0
    @State private var search = ""
    @State private var identity: VioletIdentity?
    @State private var error = ""
    @AppStorage("violet.intro") private var intro = false

    private var visible: [VioletRecord] {
        items.filter {
            (filter == 0 || (filter == 1 && $0.expiry == nil) || (filter == 2 && $0.expiry != nil) || (filter == 3 && $0.favorite))
            && (search.isEmpty || $0.name.localizedCaseInsensitiveContains(search) || $0.bundle.localizedCaseInsensitiveContains(search))
        }
    }

    var body: some View {
        List {
            if !intro {
                Section("Welcome to Violet") {
                    Text("Import your P12 and provisioning profile in Certificates. Choose Sign to review an IPA. Find completed copies under Signed, then share or export them for installation.")
                    SwiftUI.Button("Got it") { withAnimation { intro = true } }
                }
            }
            Section {
                SwiftUI.Button { panel = .vault } label: {
                    HStack {
                        Image(systemName: "person.badge.shield.checkmark").font(.title2)
                        VStack(alignment: .leading) {
                            Text(identity?.label.components(separatedBy: "\n").first ?? "Add a signing certificate").font(.headline)
                            if let identity {
                                Text("Expires \(identity.expires, style: .date)").font(.caption)
                                    .foregroundColor(identity.expires <= Date() ? .red : .secondary)
                            } else { Text("P12 or PFX · provisioning profiles").font(.caption) }
                        }
                        Spacer()
                        Image(systemName: "chevron.right")
                    }
                }
                HStack {
                    action("Sign", "signature", .sign)
                    action("Download", "arrow.down.circle", .links)
                    action("JIT", "bolt.fill", .jit)
                    action("More", "ellipsis.circle", .settings)
                }.buttonStyle(.borderless)
            }
            Section("IPA Library") {
                Picker("Show", selection: $filter) {
                    Text("All").tag(0)
                    Text("Originals").tag(1)
                    Text("Signed").tag(2)
                    Text("Stars").tag(3)
                }.pickerStyle(.segmented)
                TextField("Search apps or bundle IDs", text: $search)
                if visible.isEmpty { Text("No matching IPAs. Tap Sign to import from Files.").foregroundColor(.secondary) }
                ForEach(visible) { item in
                    SwiftUI.Button { selected = [item]; panel = .detail } label: { VioletRecordRow(record: item) }
                        .swipeActions(edge: .leading) {
                            SwiftUI.Button("Star") {
                                var changed = item
                                changed.favorite.toggle()
                                do { try changed.persist(); reload() } catch { self.error = error.localizedDescription }
                            }.tint(.orange)
                        }
                }
                Text("Library · " + ByteCountFormatter.string(fromByteCount: Int64(items.reduce(0) { $0 + $1.size }), countStyle: .file))
                    .font(.footnote).foregroundColor(.secondary)
            }
            if !error.isEmpty { Text(error).foregroundColor(.red) }
        }
        .modifier(VioletFormBackground())
        .onAppear { reload() }
        .onReceive(NotificationCenter.default.publisher(for: .violetLibraryChanged)) { _ in reload() }
        .sheet(item: $panel, onDismiss: {
            reload()
        }) { page in
            switch page {
            case .sign: VioletSignerView(records: selected)
            case .vault: VioletSignerView(manageOnly: true)
            case .jit: VioletJITView(items: items)
            case .links: VioletDownloads()
            case .settings: VioletTools()
            case .detail:
                if let item = selected.first { VioletDetails(record: item) }

            }
        }
    }

    private func action(_ title: String, _ symbol: String, _ page: Panel) -> some View {
        SwiftUI.Button {
            selected = []
            UISelectionFeedbackGenerator().selectionChanged()
            panel = page
        } label: {
            VStack(spacing: 7) { Image(systemName: symbol).font(.title2); Text(title).font(.caption) }
                .frame(maxWidth: .infinity).padding(.vertical, 6)
        }
    }

    private func reload() {
        items = VioletLibrary.list()
        do { identity = try VioletIdentity.load().saved }
        catch { self.error = error.localizedDescription }
    }
}

extension Notification.Name {
    static let violetLibraryChanged = Notification.Name("violet.library.changed")
}

private struct VioletDetails: View {
    let record: VioletRecord
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @State private var deleting = false
    @State private var signing = false
    @State private var sharing = false
    @State private var shared: URL?
    @State private var message = ""
    var body: some View {
        NavigationView {
            Form {
                VioletRecordRow(record: record)
                Section {
                    SwiftUI.Button("Sign a Copy") { signing = true }
                    SwiftUI.Button("Share or Save to Files") {
                        do {
                            let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
                            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                            let url = folder.appendingPathComponent(record.filename)
                            try FileManager.default.copyItem(at: record.url, to: url)
                            shared = url
                            sharing = true
                        } catch { message = error.localizedDescription }
                    }
                    if let date = record.expiry {
                        SwiftUI.Button("Add Expiration Reminder") {
                            Task {
                                do { try await VioletLibrary.remind(date, name: record.name); message = "Reminder scheduled." }
                                catch { message = error.localizedDescription }
                            }
                        }
                    }
                }
                if !message.isEmpty { Text(message) }
                Section("Inspector") {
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
            .navigationTitle("IPA Details").navigationBarTitleDisplayMode(.inline)
            .toolbar { SwiftUI.Button("Done") { dismiss() } }
            .sheet(isPresented: $signing) { VioletSignerView(records: [record]) }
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
                Section("Violet Beta 8 · 8dj") {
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

#if os(iOS)
struct VioletSigningDesk: View {
    @State private var records: [VioletRecord] = []
    @State private var chosen = Set<UUID>()
    @State private var presented = false
    @State private var manage = false
    @State private var files = false

    var body: some View {
        List {
            Section {
                SwiftUI.Button { files = true } label: { Label("Sign from Files", systemImage: "doc.badge.plus") }
                SwiftUI.Button { manage = true } label: { Label("Certificates & Backups", systemImage: "key.fill") }
            }
            Section("Sign from library") {
                if records.isEmpty {
                    Text("Import a file to start a signing queue. Your original IPA stays in the library.")
                }
                ForEach(records) { record in
                    SwiftUI.Button {
                        if !chosen.insert(record.id).inserted { chosen.remove(record.id) }
                    } label: {
                        HStack {
                            Image(systemName: chosen.contains(record.id) ? "checkmark.circle.fill" : "circle")
                            VioletRecordRow(record: record)
                        }
                    }
                }
            }
        }
        .safeAreaInset(edge: .bottom) {
            if !chosen.isEmpty {
                SwiftUI.Button("Review and sign \(chosen.count) IPA(s)") { presented = true }
                    .buttonStyle(.borderedProminent).padding()
            }
        }
        .modifier(VioletFormBackground())
        .onAppear { reload() }
        .onReceive(NotificationCenter.default.publisher(for: .violetLibraryChanged)) { _ in reload() }
        .sheet(isPresented: $presented, onDismiss: { chosen.removeAll(); reload() }) {
            VioletSignerView(records: records.filter { chosen.contains($0.id) })
        }
        .sheet(isPresented: $manage) { VioletSignerView(manageOnly: true) }
        .sheet(isPresented: $files, onDismiss: { reload() }) { VioletSignerView() }
    }

    private func reload() {
        records = VioletLibrary.list()
        chosen.formIntersection(Set(records.map(\.id)))
    }
}
#endif
