#if os(iOS)
import SwiftUI
import SafariServices

struct VioletInstallView: View {
    static let defaultService = "https://api.palera.in/genPlist"
    let record: VioletRecord
    @Environment(\.dismiss) private var dismiss
    @AppStorage("violet.installService") private var service = VioletInstallView.defaultService
    @AppStorage("violet.installNotice") private var accepted = false
    @State private var server: VioletServer?
    @State private var page: Page?
    @State private var progress = 0.0
    @State private var status = "Ready to install"
    @State private var failure: String?
    @State private var background = UIBackgroundTaskIdentifier.invalid

    private struct Page: Identifiable { let id = UUID(); let url: URL }
    private var host: String { URL(string: service)?.host ?? "the install service" }

    var body: some View {
        NavigationView {
            Form {
                Section { VioletRecordRow(record: record) }
                if record.install == false {
                    Section { Text("This copy uses an App Store profile, so iOS won’t install it directly. Sign it again with an ad hoc, development or enterprise profile.") }
                } else {
                    Section {
                        if !accepted {
                            Text("Your IPA stays on this iPhone. iOS also needs a small web page to show its install prompt, so Violet sends this app’s name, bundle ID and version to \(host).")
                        }
                        SwiftUI.Button { accepted = true; begin() } label: {
                            Label(server == nil ? (accepted ? "Install" : "Agree & Install") : "Show Install Prompt Again", systemImage: "arrow.down.app.fill")
                                .font(.headline).frame(maxWidth: .infinity)
                        }.modifier(VioletMainButton()).listRowBackground(Color.clear).listRowInsets(EdgeInsets())
                    }
                    Section("Status") {
                        Text(status)
                        if progress > 0 && progress < 1 { ProgressView(value: progress) }
                        if let failure { Text(failure).foregroundColor(.red) }
                    }
                    Section {
                        DisclosureGroup("If it doesn’t install") {
                            VStack(alignment: .leading, spacing: 10) {
                                Text("• Keep Violet open until the app appears on your Home Screen.")
                                Text("• An ad hoc profile must include this iPhone’s UDID.")
                                Text("• A revoked certificate can’t install apps. Use Check Revocation Online in Certificates.")
                                Text("• If a copy signed by another team is installed, delete it first.")
                            }.font(.footnote).padding(.vertical, 6)
                        }
                        DisclosureGroup("Install service") {
                            TextField("https://…", text: $service).keyboardType(.URL).textInputAutocapitalization(.never).disableAutocorrection(true)
                            SwiftUI.Button("Use Default") { service = Self.defaultService }.disabled(service == Self.defaultService)
                        }
                    }
                }
            }
            .modifier(VioletFormBackground())
            .navigationTitle("Install").navigationBarTitleDisplayMode(.inline)
            .toolbar { SwiftUI.Button("Done") { dismiss() } }
            .sheet(item: $page) { VioletSafari(url: $0.url).ignoresSafeArea() }
            .onDisappear { finish() }
        }.navigationViewStyle(.stack)
    }

    private func begin() {
        failure = nil
        if let server { page = Page(url: server.start); return }
        status = "Preparing…"
        Task { @MainActor in
            do {
                let manifest: URL
                let next = try VioletServer(file: record.url) { event in
                    Task { @MainActor in
                        switch event {
                        case .sending(let value): progress = value; status = "Sending to iOS…"
                        case .sent:
                            progress = 1
                            status = "iOS has the app and is installing it. Check your Home Screen."
                            page = nil
                        case .failed: failure = "The transfer stopped. Try again."
                        }
                    }
                }
                try await next.run()
                manifest = try VioletServer.manifest(service: service, package: next.package, bundle: record.bundle,
                                                     name: record.name, version: record.version)
                next.setPrompt(try VioletServer.prompt(manifest))
                server = next
                if background == .invalid {
                    background = UIApplication.shared.beginBackgroundTask(withName: "Violet install") { finish() }
                }
                status = "Tap Install when iOS asks."
                page = Page(url: next.start)
            } catch {
                status = "Not installed"
                failure = error.localizedDescription
            }
        }
    }

    private func finish() {
        server?.stop()
        server = nil
        if background != .invalid { UIApplication.shared.endBackgroundTask(background); background = .invalid }
    }
}

struct VioletSafari: UIViewControllerRepresentable {
    let url: URL
    func makeUIViewController(context: Context) -> SFSafariViewController { SFSafariViewController(url: url) }
    func updateUIViewController(_ controller: SFSafariViewController, context: Context) {}
}
#endif
