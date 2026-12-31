import SwiftUI

enum AeriTheme: String, CaseIterable, Identifiable, Codable {
    case aeri = "aeri"
    case minimal = "minimal"
    case spotify = "spotify"
    case oled = "oled"
    case light = "light"

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .aeri: return "Aeri (Kawarp)"
        case .minimal: return "Aeri Minimal"
        case .spotify: return "Spotify Dark"
        case .oled: return "Pure OLED"
        case .light: return "Aeri Light"
        }
    }

    var subtitle: String {
        switch self {
        case .aeri: return "Nền ảnh bìa chuyển động dịu mắt chuẩn Aeri Desktop"
        case .minimal: return "Tối giản than chì sắc nét giống giao diện Minimal trên PC"
        case .spotify: return "Tông đen đậm với điểm nhấn xanh ngọc Spotify"
        case .oled: return "Đen tuyệt đối tiết kiệm pin cho màn hình OLED"
        case .light: return "Nền sáng tinh tế giống chế độ Light Mode trên Aeri"
        }
    }

    var accent: Color {
        switch self {
        case .aeri: return Color(red: 1.0, green: 0.188, blue: 0.282)      // Aeri RED #FF3048
        case .minimal: return Color(red: 0.95, green: 0.94, blue: 0.97)  // Crisp off-white accent
        case .spotify: return Color(red: 0.114, green: 0.725, blue: 0.329) // #1DB954
        case .oled: return Color(red: 1.0, green: 0.24, blue: 0.32)
        case .light: return Color(red: 0.96, green: 0.19, blue: 0.29)
        }
    }

    /// Exact Aeri Desktop base surface (`theme.rs`: #0C0A0E dark, #F6F4F8 light)
    var background: Color {
        switch self {
        case .aeri: return Color(red: 0.047, green: 0.039, blue: 0.055)    // #0C0A0E
        case .minimal: return Color(red: 0.067, green: 0.067, blue: 0.075) // #111113
        case .spotify: return Color(red: 0.071, green: 0.071, blue: 0.071) // #121212
        case .oled: return .black
        case .light: return Color(red: 0.965, green: 0.957, blue: 0.973)   // #F6F4F8
        }
    }

    /// Elevated card/panel surface (`theme.rs`: #1C1820 dark, #FCFBFD light)
    var cardBackground: Color {
        switch self {
        case .aeri: return Color(red: 0.110, green: 0.094, blue: 0.125)
        case .minimal: return Color(red: 0.118, green: 0.118, blue: 0.133)
        case .spotify: return Color(red: 0.135, green: 0.135, blue: 0.135)
        case .oled: return Color(red: 0.09, green: 0.09, blue: 0.10)
        case .light: return Color.white
        }
    }

    var hairline: Color {
        self == .light ? Color.black.opacity(0.08) : Color.white.opacity(0.08)
    }

    /// Exact Aeri text hierarchy (`TEXT` #F2F0F5, `TEXT_DIM` #B2ACBA, `TEXT_FAINT` #827C8C)
    var primaryText: Color {
        self == .light ? Color(red: 0.086, green: 0.078, blue: 0.102) : Color(red: 0.949, green: 0.941, blue: 0.961)
    }

    var secondaryText: Color {
        self == .light ? Color(red: 0.337, green: 0.322, blue: 0.369) : Color(red: 0.698, green: 0.675, blue: 0.729)
    }

    var faintText: Color {
        self == .light ? Color(red: 0.486, green: 0.463, blue: 0.518) : Color(red: 0.510, green: 0.486, blue: 0.549)
    }

    var preferredColorScheme: ColorScheme {
        self == .light ? .light : .dark
    }
}

@MainActor
final class ThemeManager: ObservableObject {
    static let shared = ThemeManager()
    private static let themeKey = "aeri_ios_theme_v2"
    private static let motionKey = "aeri_ios_kawarp_motion"
    private static let blurKey = "aeri_ios_lyrics_blur_v2"
    private static let autoMixKey = "aeri_ios_automix_enabled"
    private static let crossfadeKey = "aeri_ios_crossfade_seconds"
    private static let normalizeKey = "aeri_ios_normalize_volume"

    @Published var theme: AeriTheme {
        didSet { UserDefaults.standard.set(theme.rawValue, forKey: Self.themeKey) }
    }

    @Published var animatedBackdrop: Bool {
        didSet { UserDefaults.standard.set(animatedBackdrop, forKey: Self.motionKey) }
    }

    /// OFF by default for crystal-clear Spotify/Apple Music readability.
    @Published var lyricsBlurEnabled: Bool {
        didSet { UserDefaults.standard.set(lyricsBlurEnabled, forKey: Self.blurKey) }
    }

    /// Spotify-style Smart AutoMix dual-deck equal-power crossfade between songs.
    @Published var autoMixEnabled: Bool {
        didSet { UserDefaults.standard.set(autoMixEnabled, forKey: Self.autoMixKey) }
    }

    /// Crossfade overlap length in seconds (3...12s).
    @Published var crossfadeSeconds: Double {
        didSet { UserDefaults.standard.set(crossfadeSeconds, forKey: Self.crossfadeKey) }
    }

    /// Loudness normalization (-14 LUFS target using YouTube loudnessDb metadata).
    @Published var normalizeVolume: Bool {
        didSet { UserDefaults.standard.set(normalizeVolume, forKey: Self.normalizeKey) }
    }

    init() {
        let saved = UserDefaults.standard.string(forKey: Self.themeKey)
        self.theme = saved.flatMap(AeriTheme.init(rawValue:)) ?? .aeri
        self.animatedBackdrop = UserDefaults.standard.object(forKey: Self.motionKey) as? Bool ?? true
        self.lyricsBlurEnabled = UserDefaults.standard.object(forKey: Self.blurKey) as? Bool ?? false
        self.autoMixEnabled = UserDefaults.standard.object(forKey: Self.autoMixKey) as? Bool ?? true
        let savedFade = UserDefaults.standard.double(forKey: Self.crossfadeKey)
        self.crossfadeSeconds = savedFade > 0 ? savedFade : 5.0
        self.normalizeVolume = UserDefaults.standard.object(forKey: Self.normalizeKey) as? Bool ?? true
    }
}
