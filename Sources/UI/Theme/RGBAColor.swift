import Foundation

/// Цвет палитры темы в sRGB, 8 бит на канал. В цвета AppKit/SwiftUI его переводит `Theme.swift`.
public struct RGBAColor: Hashable, Sendable {
    public let red: UInt8
    public let green: UInt8
    public let blue: UInt8
    public let alpha: UInt8

    public init(red: UInt8, green: UInt8, blue: UInt8, alpha: UInt8 = 255) {
        self.red = red
        self.green = green
        self.blue = blue
        self.alpha = alpha
    }

    /// `#RRGGBB` или `#RRGGBBAA`, решётка необязательна. Иное — `nil`.
    public init?(hex: String) {
        let digits = hex.hasPrefix("#") ? hex.dropFirst() : Substring(hex)
        guard digits.count == 6 || digits.count == 8,
              digits.allSatisfy(\.isHexDigit),
              let value = UInt32(digits, radix: 16)
        else { return nil }
        if digits.count == 6 {
            self.init(red: UInt8(value >> 16 & 0xFF), green: UInt8(value >> 8 & 0xFF), blue: UInt8(value & 0xFF))
        } else {
            self.init(
                red: UInt8(value >> 24 & 0xFF), green: UInt8(value >> 16 & 0xFF),
                blue: UInt8(value >> 8 & 0xFF), alpha: UInt8(value & 0xFF)
            )
        }
    }

    /// `#RRGGBB` для непрозрачного цвета, иначе `#RRGGBBAA`.
    public var hex: String {
        let channels = alpha == 255 ? [red, green, blue] : [red, green, blue, alpha]
        return "#" + channels.map { byte in
            let text = String(byte, radix: 16, uppercase: true)
            return byte < 16 ? "0" + text : text
        }.joined()
    }

    public var redComponent: Double { Double(red) / 255 }
    public var greenComponent: Double { Double(green) / 255 }
    public var blueComponent: Double { Double(blue) / 255 }
    public var alphaComponent: Double { Double(alpha) / 255 }

    /// Относительная яркость по WCAG 2.x (альфа не учитывается).
    var relativeLuminance: Double {
        0.2126 * Self.linearized(redComponent)
            + 0.7152 * Self.linearized(greenComponent)
            + 0.0722 * Self.linearized(blueComponent)
    }

    /// Контраст по WCAG 2.x: от 1 (одинаковые) до 21 (чёрный на белом).
    func contrastRatio(with other: RGBAColor) -> Double {
        let (a, b) = (relativeLuminance, other.relativeLuminance)
        return (max(a, b) + 0.05) / (min(a, b) + 0.05)
    }

    private static func linearized(_ channel: Double) -> Double {
        channel <= 0.04045 ? channel / 12.92 : pow((channel + 0.055) / 1.055, 2.4)
    }
}
