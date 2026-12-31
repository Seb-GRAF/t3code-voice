import SwiftUI
import UIKit

/// The colours of the app. Only two say something, and they say the same thing everywhere: warm
/// is the user (their voice, their messages, what waits for them), cool is T3 (its voice, its
/// work). The rest is ink on a neutral ground.
extension Color {
    static let ground = Color(light: 0xF1F1EF, dark: 0x0B0C0D)
    static let surface = Color(light: 0xFFFFFF, dark: 0x17191A)
    static let ink = Color(light: 0x191A1B, dark: 0xF2F0EB)
    static let inkSoft = Color(light: 0x5E6062, dark: 0xA3A29D)
    static let hairline = Color(light: 0xDBDBD7, dark: 0x2A2C2D)

    static let yours = Color(light: 0xB04A08, dark: 0xFF9D45)
    static let yoursFill = Color(light: 0xFBE7D3, dark: 0x33200F)
    static let theirs = Color(light: 0x0A726D, dark: 0x55DDCC)
    static let theirsFill = Color(light: 0xD5ECE8, dark: 0x0E2B2A)
    static let broken = Color(light: 0xB3123E, dark: 0xFF7088)
    static let brokenFill = Color(light: 0xC41C40, dark: 0xD42F4E)

    private init(light: UInt32, dark: UInt32) {
        self.init(uiColor: UIColor { $0.userInterfaceStyle == .dark ? UIColor(hex: dark) : UIColor(hex: light) })
    }
}

private extension UIColor {
    convenience init(hex: UInt32) {
        self.init(
            red: CGFloat(hex >> 16 & 0xFF) / 255,
            green: CGFloat(hex >> 8 & 0xFF) / 255,
            blue: CGFloat(hex & 0xFF) / 255,
            alpha: 1
        )
    }
}
