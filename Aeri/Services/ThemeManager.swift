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

/// 10-band studio mastering EQ + dynamics profile running on Aeri's `AVAudioEngine` bus.
enum SoundProfile: String, CaseIterable, Identifiable, Codable {
    case studioHiFi = "studio_hifi"
    case bassBoost = "bass_boost"
    case vocal = "vocal"
    case spotifyWarm = "spotify_warm"
    case flat = "flat"

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .studioHiFi: return "Aeri Hi-Fi (Khuyên dùng)"
        case .bassBoost: return "Bass Sâu (Rap / EDM)"
        case .vocal: return "Giọng Hát & Acoustic"
        case .spotifyWarm: return "Spotify Warmth"
        case .flat: return "Nguyên Bản (Flat)"
        }
    }

    var shortName: String {
        switch self {
        case .studioHiFi: return "Aeri Hi-Fi"
        case .bassBoost: return "Bass Sâu"
        case .vocal: return "Giọng Hát"
        case .spotifyWarm: return "Spotify Warm"
        case .flat: return "Nguyên Bản"
        }
    }

    var subtitle: String {
        switch self {
        case .studioHiFi: return "Âm trường rộng, bass gọn chắc, treble tơi sáng chuẩn Hi-Fi"
        case .bassBoost: return "Đẩy dải sub-bass sâu và lực hơn cho Rap Việt, Remix & EDM"
        case .vocal: return "Làm nổi giọng ca sĩ, rõ lời, ấm áp với nhạc Ballad & Acoustic"
        case .spotifyWarm: return "Chất âm ấm dày gần giống EQ mặc định trên Spotify"
        case .flat: return "Giữ nguyên tín hiệu gốc từ nhà phát hành, không can thiệp EQ"
        }
    }

    var isFlat: Bool { self == .flat }

    /// 10-band gains (dB) at [32, 64, 125, 250, 500, 1k, 2k, 4k, 8k, 16k] Hz.
    var bandGains: [Float] {
        switch self {
        case .studioHiFi:  return [+2.2, +1.8, +0.8, -0.8, -0.3, +0.4, +1.2, +1.8, +2.2, +2.5]
        case .bassBoost:   return [+4.5, +4.0, +2.2, -0.6, -0.5, +0.2, +0.8, +1.5, +1.8, +2.0]
        case .vocal:       return [-0.5,  0.0, +0.4, -0.5, +1.2, +2.4, +2.8, +2.0, +1.2, +1.0]
        case .spotifyWarm: return [+1.8, +2.0, +1.2, +0.2, -0.4,  0.0, +0.8, +1.4, +1.6, +1.4]
        case .flat:        return [ 0.0,  0.0,  0.0,  0.0,  0.0,  0.0,  0.0,  0.0,  0.0,  0.0]
        }
    }

    var makeupGainDb: Float {
        switch self {
        case .studioHiFi: return 1.5
        case .bassBoost: return 1.2
        case .vocal: return 1.2
        case .spotifyWarm: return 1.4
        case .flat: return 0.0
        }
    }

    var limiterThresholdDb: Float {
        switch self {
        case .bassBoost: return -3.0
        case .flat: return -1.0
        default: return -2.5
        }
    }
}

/// Mixing style between consecutive tracks on `StudioAudioEngine`.
enum AutoMixStyle: String, CaseIterable, Identifiable, Codable {
    case smartDJ = "smart_dj"
    case smoothFade = "smooth_fade"
    case quickCut = "quick_cut"

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .smartDJ: return "DJ Bass-Swap Thông minh"
        case .smoothFade: return "Hòa âm mượt (Classic)"
        case .quickCut: return "Chuyển nhanh (2.5s)"
        }
    }

    var subtitle: String {
        switch self {
        case .smartDJ: return "Cắt khoảng lặng + đổi dải bass + khớp nhịp ±6% giống Apple Music / Spotify DJ"
        case .smoothFade: return "Tự cắt khoảng lặng đầu/cuối bài và hòa âm đều tay"
        case .quickCut: return "Nối nhanh 2.5 giây không chồng âm quá dài"
        }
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
    private static let soundProfileKey = "aeri_ios_sound_profile_v1"
    private static let autoMixStyleKey = "aeri_ios_automix_style_v1"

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

    /// Spotify/Apple Music AutoMix dual-deck DJ crossfade between songs.
    @Published var autoMixEnabled: Bool {
        didSet { UserDefaults.standard.set(autoMixEnabled, forKey: Self.autoMixKey) }
    }

    /// Crossfade overlap length in seconds (3...12s).
    @Published var crossfadeSeconds: Double {
        didSet { UserDefaults.standard.set(crossfadeSeconds, forKey: Self.crossfadeKey) }
    }

    /// Gentle -11.5 LUFS loudness normalization using YouTube loudnessDb metadata.
    @Published var normalizeVolume: Bool {
        didSet { UserDefaults.standard.set(normalizeVolume, forKey: Self.normalizeKey) }
    }

    /// Studio 10-band EQ & Dynamics profile (default: Aeri Hi-Fi).
    @Published var soundProfile: SoundProfile {
        didSet { UserDefaults.standard.set(soundProfile.rawValue, forKey: Self.soundProfileKey) }
    }

    /// Transition style during AutoMix (default: Smart DJ Bass-Swap).
    @Published var autoMixStyle: AutoMixStyle {
        didSet { UserDefaults.standard.set(autoMixStyle.rawValue, forKey: Self.autoMixStyleKey) }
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
        let savedProfile = UserDefaults.standard.string(forKey: Self.soundProfileKey)
        self.soundProfile = savedProfile.flatMap(SoundProfile.init(rawValue:)) ?? .studioHiFi
        let savedMixStyle = UserDefaults.standard.string(forKey: Self.autoMixStyleKey)
        self.autoMixStyle = savedMixStyle.flatMap(AutoMixStyle.init(rawValue:)) ?? .smartDJ
    }
}
