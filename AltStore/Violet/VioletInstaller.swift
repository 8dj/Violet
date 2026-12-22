#if os(iOS)
import SwiftUI
import SafariServices
import UniformTypeIdentifiers

enum VioletInstallMethod: String {
    case device, web
    static var chosen: VioletInstallMethod? {
        get { UserDefaults.standard.string(forKey: "violet.installMethod").flatMap(Self.init) }
        set { UserDefaults.standard.set(newValue?.rawValue, forKey: "violet.installMethod") }
    }

    @MainActor static func current() async throws -> VioletInstallMethod {
        if chosen == .web { return .web }
        if VioletTrust.isReady { chosen = .device; return .device }
        guard let method = await VioletInstallSetup.present() else { throw CancellationError() }
        chosen = method
        return method
    }
}

/// Asks iOS for a little more time after leaving Violet, and gives it back when that time is up.
@MainActor
final class VioletPatience {
    private var task = UIBackgroundTaskIdentifier.invalid
    init(_ name: String) { task = UIApplication.shared.beginBackgroundTask(withName: name) { [weak self] in MainActor.assumeIsolated { self?.end() } } }
    func end() {
        guard task != .invalid else { return }
        UIApplication.shared.endBackgroundTask(task)
        task = .invalid
    }
}

/// Shows iOS's own install prompt and waits until the app has arrived.
@MainActor
final class VioletInstaller: NSObject, SFSafariViewControllerDelegate {
    private var sink: AsyncStream<VioletServer.Event>.Continuation?
    private var last = Date()
    private var sending = false

    static func install(_ app: VioletSignedApp, progress: @escaping (Double) -> Void) async throws {
        #if targetEnvironment(simulator)
        if UserDefaults.standard.bool(forKey: "violetFakeInstall") { return }
        #endif
        try await VioletInstaller().run(app, progress)
    }

    static func isInstalled(_ bundle: String) -> Bool { UTType(VioletSigning.installedType(bundle))?.isDeclared == true }

    private func run(_ app: VioletSignedApp, _ progress: @escaping (Double) -> Void) async throws {
        guard app.allowsInstallation else {
            throw VioletError("This profile is for the App Store, so iOS won’t install apps signed with it. Use an ad hoc, development or enterprise profile.")
        }
        let method = try await VioletInstallMethod.current()
        guard let presenter = await VioletAlert.presenter() else { throw CancellationError() }
        let already = Self.isInstalled(app.bundle)
        var output: AsyncStream<VioletServer.Event>.Continuation!
        let events = AsyncStream<VioletServer.Event> { output = $0 }
        let sink: AsyncStream<VioletServer.Event>.Continuation = output
        self.sink = sink

        let server = try VioletServer(file: app.url, chain: method == .device ? VioletTrust.chain() : nil) { sink.yield($0) }
        try await server.run()
        let manifest: URL
        if let local = server.localManifest {
            server.setManifest(try VioletServer.manifest(package: server.package, bundle: app.bundle, name: app.name, version: app.version))
            manifest = local
        } else {
            manifest = try VioletServer.manifest(service: "https://api.palera.in/genPlist", package: server.package,
                                                 bundle: app.bundle, name: app.name, version: app.version)
        }
        server.setPrompt(try VioletServer.prompt(manifest))

        let idle = UIApplication.shared.isIdleTimerDisabled
        UIApplication.shared.isIdleTimerDisabled = true
        let patience = VioletPatience("Violet install")
        let page = SFSafariViewController(url: server.start)
        page.delegate = self
        page.preferredControlTintColor = VioletBrand.violet
        page.modalPresentationStyle = .pageSheet
        presenter.present(page, animated: true)

        last = Date()
        let watchdog = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 2_000_000_000)
                guard let self else { return }
                if self.sending, Date().timeIntervalSince(self.last) > 60 { sink.yield(.failed) }
            }
        }
        defer {
            watchdog.cancel()
            server.stop()
            UIApplication.shared.isIdleTimerDisabled = idle
            patience.end()
        }
        var closed = false, arrived = false, asked = method == .web
        loop: for await event in events {
            last = Date()
            switch event {
            case .asked: asked = true
            case .sending(let value):
                sending = true
                progress(value * 0.8)
                if !closed { closed = true; page.dismiss(animated: true) }
            case .sent: arrived = true; break loop
            case .failed: break loop
            case .closed:
                closed = true
                if !sending { break loop }
            }
        }
        if !closed { page.dismiss(animated: true) }
        try Task.checkCancellation()
        guard arrived else {
            if sending { throw VioletError("iOS stopped downloading the app. Try again.") }
            // Closing the page is normal. iOS never fetching the manifest means it didn't trust the connection.
            if !asked { throw VioletError("iOS didn’t accept Violet’s connection. Check that Violet is switched on in Settings → General → About → Certificate Trust Settings, or pick Website under Install Method.") }
            throw CancellationError()
        }
        // iOS checks the signature after it has the file. The app's marker appears once it is really installed.
        if already { try await Task.sleep(nanoseconds: 4_000_000_000); return }
        for step in 0..<45 {
            if Self.isInstalled(app.bundle) { return }
            progress(0.8 + Double(step) / 45 * 0.19)
            try await Task.sleep(nanoseconds: 2_000_000_000)
        }
        throw VioletError("iOS got the app but didn’t install it. Check that your profile includes this iPhone and that your certificate isn’t revoked.")
    }

    nonisolated func safariViewControllerDidFinish(_ controller: SFSafariViewController) {
        Task { @MainActor in self.sink?.yield(.closed) }
    }
}

/// One-time setup, so installs never need a website.
struct VioletInstallSetup: View {
    let finish: (VioletInstallMethod?) -> Void
    @State private var server: VioletServer?
    @State private var ready = false
    @State private var downloaded = false
    @State private var failure: String?
    private let timer = Timer.publish(every: 1.5, on: .main, in: .common).autoconnect()

    @MainActor static func present() async -> VioletInstallMethod? {
        await VioletAlert.sheet { VioletInstallSetup(finish: $0) }
    }

    private func step(_ number: Int, _ title: String, _ detail: String, done: Bool) -> some View {
        HStack(alignment: .top, spacing: 14) {
            Image(systemName: done ? "checkmark.circle.fill" : "\(number).circle.fill").font(.title2)
                .foregroundColor(done ? .green : VioletBrand.tint).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(.headline)
                Text(detail).font(.subheadline).foregroundColor(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    var body: some View {
        NavigationView {
            ScrollView {
                VStack(alignment: .leading, spacing: 24) {
                    Text("iOS only installs apps from a connection it trusts. Set this up once and every install stays on your iPhone.")
                        .foregroundColor(.secondary)
                    step(1, "Download the profile", "Safari opens. Tap Allow, then come back here.", done: downloaded || ready)
                    step(2, "Install it", "Open Settings, tap Profile Downloaded at the top, then Install.", done: ready)
                    step(3, "Turn it on", "In Settings, go to General → About → Certificate Trust Settings and switch on Violet.", done: ready)
                    if let failure { Text(failure).foregroundColor(.red) }
                    Text("The profile only works for this iPhone talking to itself. Violet deletes its signing key right after making it, so nobody can reuse it.")
                        .font(.footnote).foregroundColor(.secondary)
                }.padding(24).frame(maxWidth: 560, alignment: .leading)
            }
            .safeAreaInset(edge: .bottom) {
                VStack(spacing: 14) {
                    SwiftUI.Button { ready ? finish(.device) : downloaded ? settings() : download() } label: {
                        Text(ready ? "Continue" : downloaded ? "Open Settings" : "Download Profile").font(.headline).frame(maxWidth: .infinity)
                    }.modifier(VioletMainButton())
                    if !ready {
                        SwiftUI.Button("Use a website instead") { finish(.web) }.font(.subheadline)
                        Text("Skips setup. Sends each app’s name, ID and version to api.palera.in. Never the app itself.")
                            .font(.caption).foregroundColor(.secondary).multilineTextAlignment(.center)
                    }
                }.padding(.horizontal, 24).padding(.vertical, 12).frame(maxWidth: 560).background(.bar)
            }
            .navigationTitle("Set Up Installing").navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { SwiftUI.Button("Cancel") { finish(nil) } } }
        }
        .navigationViewStyle(.stack).tint(VioletBrand.tint)
        .onReceive(timer) { _ in check() }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.didBecomeActiveNotification)) { _ in check() }
        .onAppear { check() }
        .onDisappear { server?.stop(); finish(nil) }
    }

    private func check() {
        guard !ready, UIApplication.shared.applicationState == .active else { return }
        if VioletTrust.isReady { ready = true; UINotificationFeedbackGenerator().notificationOccurred(.success) }
    }

    private func settings() {
        guard let url = URL(string: "App-prefs:") else { return }
        UIApplication.shared.open(url) { opened in
            if !opened, let own = URL(string: UIApplication.openSettingsURLString) { UIApplication.shared.open(own) }
        }
    }

    private func download() {
        Task { @MainActor in
            do {
                let next = try VioletServer(file: nil)
                next.setProfile(try VioletTrust.profile(for: VioletTrust.chain()))
                try await next.run()
                server?.stop()
                server = next
                // Safari takes over the screen, so keep answering for a moment.
                let patience = VioletPatience("Violet profile")
                DispatchQueue.main.asyncAfter(deadline: .now() + 25) { patience.end() }
                // Only Safari can hand a profile to Settings, whatever the default browser is.
                var opened = false
                if #available(iOS 17, *), let safari = URL(string: "x-safari-" + next.profile.absoluteString) { opened = await UIApplication.shared.open(safari) }
                if !opened { await UIApplication.shared.open(next.profile) }
                downloaded = true
                failure = nil
            } catch { failure = error.localizedDescription }
        }
    }
}
#endif
