import FettleCore
import SwiftUI

/// Colours are pottery glazes: "fettling" is trimming the rough edges off fresh-cast clay.
enum Glaze {
    static let celadon = Color(light: 0x4F8571, dark: 0x8CC2AB)
    static let cobalt = Color(light: 0x2A4A9C, dark: 0x8DA8F0)
    static let iron = Color(light: 0x96542F, dark: 0xD9986C)
    /// Behind explanations.
    static let slip = Color(light: 0xE9F0EC, dark: 0x212B27)
    /// The main button, dark enough for white text in both appearances.
    static let action = Color(light: 0x2A4A9C, dark: 0x3D5FC4)
}

extension Color {
    init(light: Int, dark: Int) {
        self.init(nsColor: NSColor(name: nil) { appearance in
            let hex = appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? dark : light
            return NSColor(srgbRed: CGFloat(hex >> 16 & 0xFF) / 255, green: CGFloat(hex >> 8 & 0xFF) / 255,
                           blue: CGFloat(hex & 0xFF) / 255, alpha: 1)
        })
    }
}

extension Consequence {
    var title: String {
        switch self {
        case .rebuilds: "Rebuilds itself"
        case .redownloads: "Downloads again when needed"
        case .review: "Check first"
        }
    }

    var hint: String {
        switch self {
        case .rebuilds: "Apps make these again on their own."
        case .redownloads: "You'll need internet and some patience."
        case .review: "Read the note before you remove these."
        }
    }

    var color: Color {
        switch self {
        case .rebuilds: Glaze.celadon
        case .redownloads: Glaze.cobalt
        case .review: Glaze.iron
        }
    }
}

extension Int64 {
    /// One decimal for gigabytes, none below, so columns line up and don't look over-precise.
    var size: String {
        let gigabytes = Double(self) / 1e9
        if gigabytes >= 0.9995 { return gigabytes.formatted(.number.precision(.fractionLength(1))) + " GB" }
        return (Double(self) / 1e6).formatted(.number.precision(.fractionLength(0))) + " MB"
    }
}

extension Font {
    /// The voice that explains things.
    static func note(_ size: CGFloat, _ weight: Font.Weight = .regular) -> Font {
        .system(size: size, weight: weight, design: .serif)
    }
}
