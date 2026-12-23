#if os(iOS)
import SwiftUI

/// One source for Violet's colors and appearance.
enum VioletBrand {
    static let label = "Beta 11"

    /// The icon's violet, lightened in dark mode so text stays readable. Defined once, in the Primary colour asset.
    static let violet = UIColor.defaultAltPrimary
    static let tint = Color(violet)
    static let row = Color(UIColor { $0.userInterfaceStyle == .dark ? UIColor(white: 0.175, alpha: 1) : UIColor(red: 0.95, green: 0.95, blue: 0.97, alpha: 1) })

    /// One appearance for every tab and sheet.
    @MainActor static func apply() {
        let style: UIUserInterfaceStyle
        switch UserDefaults.standard.string(forKey: "violet.theme") ?? "System" {
        case "Light": style = .light
        case "Dark", "OLED": style = .dark
        default: style = .unspecified
        }
        for case let scene as UIWindowScene in UIApplication.shared.connectedScenes {
            for window in scene.windows {
                window.overrideUserInterfaceStyle = style
                window.tintColor = violet
            }
        }
    }
}

/// Gives forms the same background and accent as SideStore's own screens.
struct VioletForm: ViewModifier {
    @ViewBuilder func body(content: Content) -> some View {
        Group {
            if #available(iOS 16, *) {
                content.scrollContentBackground(.hidden).background(Color(UIColor.altBackground).ignoresSafeArea())
            } else { content }
        }.tint(VioletBrand.tint).accentColor(VioletBrand.tint)
    }
}

/// A settings page: a form on Violet's background, with rows that stand out from it.
struct VioletPage<Content: View>: View {
    @ViewBuilder let content: () -> Content
    var body: some View {
        Form { Group(content: content).listRowBackground(VioletBrand.row) }.modifier(VioletForm())
    }
}

struct VioletMainButton: ViewModifier {
    @ViewBuilder func body(content: Content) -> some View {
        if #available(iOS 26, *) {
            content.buttonStyle(.glassProminent).tint(VioletBrand.tint).controlSize(.large)
        } else {
            content.buttonStyle(.borderedProminent).tint(VioletBrand.tint).controlSize(.large).buttonBorderShape(.capsule)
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
#endif
