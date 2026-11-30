//
//  AccentDerivation.swift
//  RelayMac
//
//  The theme-colour algorithm of the design board "主题色算法", step for step
//  and Foundation-only, so it can be checked against the board's script
//  outside the app. Like the board, every candidate colour is rounded to an
//  8-bit sRGB hex before its contrast is measured, so the 4.5:1 loops stop on
//  the same step and produce the same hex values.
//

import Foundation

/// The hex values one appearance needs, derived from a single theme colour.
struct AccentDerivation: Equatable {
    /// Fill: selected rows, prominent buttons, switches.
    let fill: OKLCH.RGB8
    /// Text on `fill` is white (dark theme colours) or `OKLCH.ink` (light ones).
    let onFillIsWhite: Bool
    /// Accent text and icons on the window / sidebar surface.
    let text: OKLCH.RGB8
    /// Low-chroma tint behind badges and pressed toolbar buttons.
    let soft: OKLCH.RGB8
    /// Text on `soft`.
    let softText: OKLCH.RGB8
    /// Lightness and chroma the fill ended up with.
    let fillL: Double
    let fillC: Double

    /// Surface accent text is checked against (board: `#F1F1F4` / `#2B2B2F`).
    static func surface(dark: Bool) -> OKLCH.RGB8 {
        dark ? OKLCH.RGB8(0x2B, 0x2B, 0x2F) : OKLCH.RGB8(0xF1, 0xF1, 0xF4)
    }

    /// `nil` for an unparseable hex.
    init?(hex: String, dark: Bool) {
        guard let input = OKLCH.RGB8(hex: hex) else { return nil }
        let base = OKLCH(input)
        let ink = OKLCH.RGB8.ink
        let white = OKLCH.RGB8.white

        // 2. Text on the fill: black when the colour contrasts more with near-black.
        let lightBase = input.contrast(ink) > input.contrast(white)
        var fillL = base.l
        let fillC = dark ? base.c * 0.94 : base.c
        if !lightBase {
            // 3. Light mode keeps the colour; dark mode lifts L by 0.06 (at least 0.5).
            //    Either way L drops until white text reaches 4.5:1.
            fillL = dark ? max(base.l + 0.06, 0.5) : base.l
            var n = 0
            while n < 40 && OKLCH(l: fillL, c: fillC, h: base.h).rgb8.contrast(white) < 4.5 {
                fillL -= 0.015
                n += 1
            }
        } else {
            fillL = min(base.l, 0.9)
        }
        let fill = OKLCH(l: fillL, c: fillC, h: base.h).rgb8

        // 4. Accent text: from the fill, light mode lowers L, dark mode raises L and
        //    trims chroma, until the text reaches 4.5:1 on the background.
        func readable(on background: OKLCH.RGB8) -> OKLCH.RGB8 {
            var l = fillL
            var c = fillC
            var out = fill
            var n = 0
            while n < 60 && out.contrast(background) < 4.5 {
                l += dark ? 0.015 : -0.015
                if dark { c *= 0.97 }
                out = OKLCH(l: l, c: c, h: base.h).rgb8
                n += 1
            }
            return out
        }

        // 5. Soft tint: same hue, L 0.95 (dark 0.33), chroma capped at 0.05 (dark 0.08).
        let soft = OKLCH(l: dark ? 0.33 : 0.95, c: min(base.c, dark ? 0.08 : 0.05), h: base.h).rgb8

        self.fill = fill
        self.onFillIsWhite = !lightBase
        self.text = readable(on: Self.surface(dark: dark))
        self.soft = soft
        self.softText = readable(on: soft)
        self.fillL = fillL
        self.fillC = fillC
    }

    /// Contrast of the text on the fill, of accent text on the surface, and of soft text on soft.
    func contrasts(dark: Bool) -> (fill: Double, text: Double, soft: Double) {
        (fill.contrast(onFillIsWhite ? OKLCH.RGB8.white : OKLCH.RGB8.ink),
         text.contrast(Self.surface(dark: dark)),
         softText.contrast(soft))
    }
}

// MARK: - OKLCH maths

/// Björn Ottosson's OKLab in polar form, with sRGB gamut mapping that only
/// lowers chroma (6. hue and lightness stay put, so colours never change "taste").
struct OKLCH {
    /// Gamma-encoded sRGB components in 0…1.
    typealias RGB = (Double, Double, Double)

    var l: Double
    var c: Double
    var h: Double

    static let white: RGB = RGB8.white.components
    /// `#111114`, the near-black used for text on light fills.
    static let ink: RGB = RGB8.ink.components

    init(l: Double, c: Double, h: Double) {
        self.l = l
        self.c = c
        self.h = h
    }

    init(_ rgb: RGB8) {
        self.init(rgb: rgb.components)
    }

    init(rgb: RGB) {
        let r = Self.linear(rgb.0), g = Self.linear(rgb.1), b = Self.linear(rgb.2)
        let l_ = cbrt(0.4122214708 * r + 0.5363325363 * g + 0.0514459929 * b)
        let m_ = cbrt(0.2119034982 * r + 0.6806995451 * g + 0.1073969566 * b)
        let s_ = cbrt(0.0883024619 * r + 0.2817188376 * g + 0.6299787005 * b)
        let a = 1.9779984951 * l_ - 2.4285922050 * m_ + 0.4505937099 * s_
        let bb = 0.0259040371 * l_ + 0.7827717662 * m_ - 0.8086757660 * s_
        l = 0.2104542553 * l_ + 0.7936177850 * m_ - 0.0040720468 * s_
        c = (a * a + bb * bb).squareRoot()
        h = atan2(bb, a)
    }

    /// Gamma-encoded sRGB, chroma reduced (×0.92 per step) until the colour fits.
    var rgb: RGB {
        var chroma = c
        var out: RGB = (0, 0, 0)
        for _ in 0..<48 {
            let a = chroma * cos(h), b = chroma * sin(h)
            let l3 = pow(l + 0.3963377774 * a + 0.2158037573 * b, 3)
            let m3 = pow(l - 0.1055613458 * a - 0.0638541728 * b, 3)
            let s3 = pow(l - 0.0894841775 * a - 1.2914855480 * b, 3)
            out = (
                4.0767416621 * l3 - 3.3077115913 * m3 + 0.2309699292 * s3,
                -1.2684380046 * l3 + 2.6097574011 * m3 - 0.3413193965 * s3,
                -0.0041960863 * l3 - 0.7034186147 * m3 + 1.7076147010 * s3
            )
            if [out.0, out.1, out.2].allSatisfy({ $0 >= -0.001 && $0 <= 1.001 }) { break }
            chroma *= 0.92
        }
        return (Self.encode(out.0), Self.encode(out.1), Self.encode(out.2))
    }

    /// `rgb` rounded to 8 bits, as the board's `toHex` does.
    var rgb8: RGB8 { RGB8(rgb) }

    static func linear(_ c: Double) -> Double {
        c <= 0.04045 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4)
    }

    static func encode(_ c: Double) -> Double {
        let v = min(1, max(0, c))
        return v <= 0.0031308 ? 12.92 * v : 1.055 * pow(v, 1 / 2.4) - 0.055
    }

    static func luminance(_ rgb: RGB) -> Double {
        0.2126 * linear(rgb.0) + 0.7152 * linear(rgb.1) + 0.0722 * linear(rgb.2)
    }

    /// WCAG contrast ratio.
    static func contrast(_ a: RGB, _ b: RGB) -> Double {
        let x = luminance(a), y = luminance(b)
        return (max(x, y) + 0.05) / (min(x, y) + 0.05)
    }

    /// `#RGB`, `#RRGGBB` or `#RRGGBBAA` (alpha ignored).
    static func parse(_ hex: String) -> RGB? {
        RGB8(hex: hex)?.components
    }

    static func hex(_ rgb: RGB) -> String {
        RGB8(rgb).hex
    }

    /// An 8-bit sRGB colour: what a hex string holds.
    struct RGB8: Equatable, Hashable {
        var r: UInt8
        var g: UInt8
        var b: UInt8

        static let white = RGB8(0xFF, 0xFF, 0xFF)
        /// `#111114`, the near-black used for text on light fills.
        static let ink = RGB8(0x11, 0x11, 0x14)

        init(_ r: UInt8, _ g: UInt8, _ b: UInt8) {
            self.r = r
            self.g = g
            self.b = b
        }

        init(_ rgb: RGB) {
            func byte(_ v: Double) -> UInt8 { UInt8((min(1, max(0, v)) * 255).rounded()) }
            self.init(byte(rgb.0), byte(rgb.1), byte(rgb.2))
        }

        /// `#RGB`, `#RRGGBB` or `#RRGGBBAA` (alpha ignored).
        init?(hex: String) {
            var s = hex.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
            if s.hasPrefix("#") { s.removeFirst() }
            guard s.allSatisfy(\.isHexDigit) else { return nil }
            if s.count == 3 { s = s.map { "\($0)\($0)" }.joined() }
            guard s.count == 6 || s.count == 8 else { return nil }
            let chars = Array(s)
            func byte(_ i: Int) -> UInt8 { UInt8(String(chars[i..<(i + 2)]), radix: 16) ?? 0 }
            self.init(byte(0), byte(2), byte(4))
        }

        var components: RGB { (Double(r) / 255, Double(g) / 255, Double(b) / 255) }

        var hex: String { String(format: "#%02X%02X%02X", r, g, b) }

        func contrast(_ other: RGB8) -> Double { OKLCH.contrast(components, other.components) }
    }
}
