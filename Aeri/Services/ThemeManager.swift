import SwiftUI

enum AeriTheme: String, CaseIterable, Identifiable, Codable {
    case aeriDark = "aeri_dark"
    case appleMusic = "apple_music"
    case oledBlack = "oled_black"
    case midnightGlass = "midnight_glass"
    case warmVinyl = "warm_vinyl"
    case lightFrost = "light_frost"

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .aeriDark: return "Aeri Classic"
        case .appleMusic: return "Apple Music"
        case .oledBlack: return "Pure OLED"
        case .midnightGlass: return "Midnight Glass"
        case .warmVinyl: return "Warm Vinyl"
        case .lightFrost: return "Light Frost"
        }
    }

    var accent: Color {
        switch self {
        case .aeriDark: return Color(red: 1.0, green: 0.306, blue: 0.271)
        case .appleMusic: return Color(red: 0.98, green: 0.18, blue: 0.33)
        case .oledBlack: return Color(red: 1.0, green: 0.35, blue: 0.30)
        case .midnightGlass: return Color(red: 0.42, green: 0.56, blue: 1.0)
        case .warmVinyl: return Color(red: 0.96, green: 0.62, blue: 0.26)
        case .lightFrost: return Color(red: 0.95, green: 0.25, blue: 0.28)
        }
    }

    var background: Color {
        switch self {
        case .aeriDark: return Color(red: 0.043, green: 0.043, blue: 0.063)
        case .appleMusic: return Color(red: 0.07, green: 0.07, blue: 0.09)
        case .oledBlack: return .black
        case .midnightGlass: return Color(red: 0.04, green: 0.06, blue: 0.12)
        case .warmVinyl: return Color(red: 0.08, green: 0.06, blue: 0.05)
        case .lightFrost: return Color(red: 0.96, green: 0.96, blue: 0.98)
        }
    }

    var cardBackground: Color {
        switch self {
        case .lightFrost: return Color.black.opacity(0.05)
        case .oledBlack: return Color.white.opacity(0.07)
        default: return Color.white.opacity(0.08)
        }
    }

    var primaryText: Color {
        self == .lightFrost ? Color(red: 0.08, green: 0.08, blue: 0.12) : .white
    }

    var secondaryText: Color {
        self == .lightFrost ? Color.black.opacity(0.58) : Color.white.opacity(0.62)
    }

    var preferredColorScheme: ColorScheme {
        self == .lightFrost ? .light : .dark
    }
}

@MainActor
final class ThemeManager: ObservableObject {
    static let shared = ThemeManager()
    private static let key = "aeri_ios_selected_theme"

    @Published var theme: AeriTheme {
        didSet { UserDefaults.standard.set(theme.rawValue, forKey: Self.key) }
    }

    init() {
        let saved = UserDefaults.standard.string(forKey: Self.key)
        self.theme = saved.flatMap(AeriTheme.init(rawValue:)) ?? .aeriDark
    }
}
