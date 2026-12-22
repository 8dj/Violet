#if os(iOS)
import SwiftUI
import CoreImage

struct VioletDownloads: View {
    struct Asset: Decodable, Identifiable {
        let id: Int
        let name: String
        let browser_download_url: URL
        let size: Int64
        let digest: String?
    }
    struct Release: Decodable, Identifiable {
        let id: Int
        let tag_name: String
        let body: String?
        let assets: [Asset]
        let draft: Bool
    }
    private struct Request: Identifiable {
        let id = UUID()
        let url: URL
        var expected = VioletExpected()
    }
    @Environment(\.dismiss) private var dismiss
    @State private var address = ""
    @State private var repo = "8dj/Violet"
    @AppStorage("violet.starredSources") private var sources = ""
    @State private var releases: [Release] = []
    @State private var pending: Request?
    @State private var qr = false
    @State private var loading = false
    @State private var error = ""
    @State private var manifest = false
    @AppStorage("violet.offline") private var offline = false
    @AppStorage("violet.repositories") private var favorites = ""
    private var link: URL? {
        guard let url = URL(string: address.trimmingCharacters(in: .whitespacesAndNewlines)),
              url.scheme?.lowercased() == "https", url.host != nil else { return nil }
        return url
    }

    var body: some View {
        NavigationView {
            Form {
                if offline { Text("Offline signing is on. Change it in Tools to download.") }
                if !error.isEmpty { Text(error).foregroundColor(.red) }
                Section("Import") {
                    TextField("https://…", text: $address).keyboardType(.URL).textInputAutocapitalization(.never).disableAutocorrection(true)
                    SwiftUI.Button("Read QR Image from Files") { qr = true }
                    SwiftUI.Button("Download IPA") { if let link { pending = Request(url: link) } }.disabled(offline || link == nil)
                    SwiftUI.Button("Star or Unstar Source URL") {
                        guard let link else { return }
                        var values = Set(sources.split(separator: "\n").map(String.init))
                        if !values.insert(link.absoluteString).inserted { values.remove(link.absoluteString) }
                        sources = values.sorted().joined(separator: "\n")
                    }.disabled(link == nil || link?.query != nil || link?.user != nil)
                    ForEach(sources.split(separator: "\n").map(String.init), id: \.self) { source in
                        SwiftUI.Button("★ " + source) { address = source }
                    }
                    SwiftUI.Button("Add as Source") {
                        if let link {
                            dismiss()
                            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
                                NotificationCenter.default.post(name: AppDelegate.addSourceDeepLinkNotification, object: nil, userInfo: [AppDelegate.addSourceDeepLinkURLKey: link])
                            }
                        }
                    }.disabled(offline || link == nil)
                }
                Section("Violet updates & GitHub releases") {
                    Text(Bundle.Info.activeBundleVersion)
                    SwiftUI.Button("Check Violet Releases") { repo = "8dj/Violet"; fetch() }
                    TextField("owner/repository", text: $repo).textInputAutocapitalization(.never).disableAutocorrection(true)
                    SwiftUI.Button("Browse Releases") { fetch() }
                    SwiftUI.Button("Star or Unstar Repository") {
                        guard validRepo else { return }
                        var set = Set(favorites.split(separator: "\n").map(String.init))
                        if !set.insert(repo).inserted { set.remove(repo) }
                        favorites = set.sorted().joined(separator: "\n")
                    }
                    ForEach(favorites.split(separator: "\n").map(String.init), id: \.self) { name in
                        SwiftUI.Button("★ " + name) { repo = name; fetch() }
                    }
                    if loading { ProgressView() }
                }.disabled(offline || loading)
                ForEach(releases) { release in
                    Section(release.tag_name) {
                        if let body = release.body { DisclosureGroup("Release notes") { Text(body).font(.footnote) } }
                        ForEach(release.assets.filter { $0.name.lowercased().hasSuffix(".ipa") }) { asset in
                            SwiftUI.Button(asset.name) {
                                pending = Request(url: asset.browser_download_url,
                                                  expected: VioletExpected(size: asset.size, digest: asset.digest?.replacingOccurrences(of: "sha256:", with: "")))
                            }
                        }
                    }
                }
                Section("Managed distribution") {
                    Text("For eligible deployments, paste your organization’s hosted HTTPS manifest URL above. Violet does not host or upload your IPA.")
                    SwiftUI.Button("Open OTA Manifest") { manifest = true }
                        .disabled(offline || link?.pathExtension.lowercased() != "plist")
                        .alert("Open this installation manifest in iOS?", isPresented: $manifest) {
                            SwiftUI.Button("Cancel", role: .cancel) {}
                            SwiftUI.Button("Open") {
                                guard let link else { return }
                                var request = URLComponents(string: "itms-services://")
                                request?.queryItems = [.init(name: "action", value: "download-manifest"), .init(name: "url", value: link.absoluteString)]
                                if let url = request?.url {
                                    UIApplication.shared.open(url) { accepted in
                                        if !accepted { error = "iOS could not open this manifest." }
                                    }
                                }
                            }
                        } message: { Text(address) }
                }
            }.modifier(VioletFormBackground())
                .navigationTitle("Downloads").navigationBarTitleDisplayMode(.inline)
                .toolbar { SwiftUI.Button("Done") { dismiss() } }
                .sheet(item: $pending) { request in VioletSignerView(initialIPA: request.url, expected: request.expected) }
                .sheet(isPresented: $qr) {
                    VioletFilePicker(types: [.image]) { urls in
                        qr = false
                        guard let url = urls.first else { return }
                        guard let image = CIImage(contentsOf: url),
                              let code = CIDetector(ofType: CIDetectorTypeQRCode, context: nil)?.features(in: image).first as? CIQRCodeFeature,
                              let value = code.messageString else { error = "No QR code found."; return }
                        address = value
                        error = link == nil ? "Choose a QR code containing an HTTPS link." : ""
                    }
                }
        }.navigationViewStyle(.stack)
    }

    private var validRepo: Bool {
        repo.range(of: #"^[A-Za-z0-9_-]+/[A-Za-z0-9_-][A-Za-z0-9_.-]*$"#, options: .regularExpression) != nil
    }
    private func fetch() {
        guard !offline, validRepo, let url = URL(string: "https://api.github.com/repos/\(repo)/releases") else {
            error = "Enter owner/repository."; return
        }
        releases = []
        loading = true
        error = ""
        Task {
            defer { loading = false }
            do {
                let (data, response) = try await URLSession.shared.data(from: url)
                guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw VioletError("Cannot load releases. Check the public repository name or try again later.") }
                releases = try JSONDecoder().decode([Release].self, from: data).filter { !$0.draft && $0.assets.contains { $0.name.lowercased().hasSuffix(".ipa") } }
                if releases.isEmpty { error = "No IPA assets in the latest releases." }
            } catch { self.error = error.localizedDescription }
        }
    }
}
#endif

#if os(iOS)
extension UIViewController {
    func violetDownload(_ app: StoreApp, version: AppVersion? = nil) {
        let release = version ?? app.latestSupportedVersion
        guard let source = release?.downloadURL ?? app.downloadURL else {
            let alert = UIAlertController(title: "No compatible download", message: "Check the app requirements and refresh the source.", preferredStyle: .alert)
            alert.addAction(UIAlertAction(title: "OK", style: .default))
            present(alert, animated: true)
            return
        }
        let expected = VioletExpected(id: app.bundleIdentifier, version: release?.version, build: release?.buildVersion,
                                      size: release?.size, digest: release?.sha256)
        present(UIHostingController(rootView: VioletSignerView(initialIPA: source, expected: expected)), animated: true)
    }
}
#endif
