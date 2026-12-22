#if os(iOS)
import SwiftUI

/// One source for Violet's colors and appearance.
enum VioletBrand {
    static let release = 9
    static let label = "Beta 9"

    static let violet = UIColor { $0.userInterfaceStyle == .dark
        ? UIColor(red: 0.655, green: 0.545, blue: 0.98, alpha: 1)
        : UIColor(red: 0.443, green: 0.169, blue: 0.953, alpha: 1)
    }
    static let hero = LinearGradient(colors: [Color(red: 0.50, green: 0.24, blue: 0.99), Color(red: 0.33, green: 0.09, blue: 0.78)],
                                     startPoint: .topLeading, endPoint: .bottomTrailing)

    static func color(_ name: String) -> UIColor {
        switch name {
        case "Blue": return .systemBlue
        case "Pink": return .systemPink
        case "Mint": return UIColor { $0.userInterfaceStyle == .dark ? .systemMint : UIColor(red: 0, green: 0.45, blue: 0.42, alpha: 1) }
        default: return violet
        }
    }

    /// Applies the chosen look to every screen, including Browse and Sources.
    @MainActor static func apply() {
        let defaults = UserDefaults.standard
        let style: UIUserInterfaceStyle
        switch defaults.string(forKey: "violet.theme") ?? "System" {
        case "System": style = .unspecified
        case "Light": style = .light
        default: style = .dark
        }
        let tint = color(defaults.string(forKey: "violet.tint") ?? "Violet")
        if ThemeManager.shared.primaryColor != tint { ThemeManager.shared.primaryColor = tint }
        for case let scene as UIWindowScene in UIApplication.shared.connectedScenes {
            for window in scene.windows {
                window.overrideUserInterfaceStyle = style
                window.tintColor = tint
            }
        }
    }
}

struct VioletMainButton: ViewModifier {
    @ViewBuilder func body(content: Content) -> some View {
        if #available(iOS 26, *) {
            content.buttonStyle(.glassProminent).controlSize(.large)
        } else {
            content.buttonStyle(.borderedProminent).controlSize(.large).buttonBorderShape(.capsule)
        }
    }
}

struct VioletChip: View {
    let text: String
    let color: Color
    var body: some View {
        Text(text).font(.caption2.weight(.semibold)).foregroundColor(color)
            .padding(.horizontal, 8).padding(.vertical, 3)
            .background(color.opacity(0.15), in: Capsule())
    }
}

struct VioletWelcome: View {
    let finish: () -> Void
    @State private var importing = false

    private func row(_ symbol: String, _ title: String, _ detail: String) -> some View {
        HStack(alignment: .top, spacing: 16) {
            Image(systemName: symbol).font(.title2).foregroundColor(Color(VioletBrand.violet)).frame(width: 34)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(.headline)
                Text(detail).font(.subheadline).foregroundColor(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            ScrollView {
                VStack(spacing: 32) {
                    if let icon = UIImage(named: "SideStore") {
                        Image(uiImage: icon).resizable().frame(width: 96, height: 96)
                            .clipShape(RoundedRectangle(cornerRadius: 22, style: .continuous)).accessibilityHidden(true)
                    }
                    Text("Welcome to Violet").font(.largeTitle.bold()).multilineTextAlignment(.center)
                    VStack(alignment: .leading, spacing: 24) {
                        row("key.fill", "Bring your certificate", "Import your P12 and provisioning profile. No Apple ID needed.")
                        row("signature", "Sign any IPA", "Rename apps, change bundle IDs, add tweaks and remove extensions.")
                        row("arrow.down.app.fill", "Install from your iPhone", "No computer or pairing file.")
                    }.frame(maxWidth: 420)
                }.padding(.horizontal, 28).padding(.top, 64).padding(.bottom, 24).frame(maxWidth: .infinity)
            }
            VStack(spacing: 14) {
                SwiftUI.Button { importing = true } label: { Text("Add Certificate").frame(maxWidth: .infinity) }
                    .modifier(VioletMainButton())
                SwiftUI.Button("Not Now", action: complete)
            }.frame(maxWidth: 420).padding(.horizontal, 28).padding(.vertical, 16)
        }
        .tint(Color(VioletBrand.violet))
        .background(Color(.systemBackground).ignoresSafeArea())
        .sheet(isPresented: $importing, onDismiss: {
            if (try? VioletIdentity.load().saved) != nil { complete() }
        }) { VioletSignerView(manageOnly: true) }
    }

    private func complete() {
        UserDefaults.standard.hasCompletedOnboarding = true
        finish()
    }
}
#endif
