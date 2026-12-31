import SwiftUI

/// Authentic Aeri typography powered by bundled Inter static weights (full Vietnamese glyph coverage).
enum AeriFont {
    static func regular(_ size: CGFloat) -> Font {
        .custom("Inter-Regular", size: size)
    }

    static func medium(_ size: CGFloat) -> Font {
        .custom("Inter-Medium", size: size)
    }

    static func semibold(_ size: CGFloat) -> Font {
        .custom("Inter-SemiBold", size: size)
    }

    static func bold(_ size: CGFloat) -> Font {
        .custom("Inter-ExtraBold", size: size)
    }

    static func mono(_ size: CGFloat) -> Font {
        .custom("Inter-Medium", size: size).monospacedDigit()
    }
}
