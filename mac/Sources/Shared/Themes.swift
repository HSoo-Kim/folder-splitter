import Foundation

// Exact Windows Folder Splitter color palettes (15 built-in + OKLCH custom generator),
// tab-group colors, server badge hash colors, and active pane border colors.
// Foundation-only so Core and headless unit tests can verify contrast and palette math.

struct RGBColor: Codable, Hashable, Sendable {
    let r: UInt8
    let g: UInt8
    let b: UInt8

    init(r: UInt8, g: UInt8, b: UInt8) {
        self.r = r
        self.g = g
        self.b = b
    }

    init(_ r: Int, _ g: Int, _ b: Int) {
        self.r = UInt8(min(max(r, 0), 255))
        self.g = UInt8(min(max(g, 0), 255))
        self.b = UInt8(min(max(b, 0), 255))
    }

    init?(hex: String) {
        guard let normalized = Self.normalizeHex(hex) else { return nil }
        let body = normalized.dropFirst()
        guard let value = UInt32(body, radix: 16) else { return nil }
        self.r = UInt8((value >> 16) & 0xFF)
        self.g = UInt8((value >> 8) & 0xFF)
        self.b = UInt8(value & 0xFF)
    }

    var hexString: String {
        String(format: "#%02X%02X%02X", r, g, b)
    }

    static let white = RGBColor(255, 255, 255)
    static let black = RGBColor(0, 0, 0)

    /// Matches Windows `SessionStore.NormalizeColor`: `#RRGGBB` uppercase, nil if invalid.
    static func normalizeHex(_ text: String?) -> String? {
        guard let trimmed = text?.trimmingCharacters(in: .whitespacesAndNewlines),
              trimmed.count == 7, trimmed.first == "#" else { return nil }
        let hexDigits = trimmed.dropFirst()
        guard hexDigits.utf8.allSatisfy({ (48...57).contains($0) || (65...70).contains($0) || (97...102).contains($0) }) else {
            return nil
        }
        return trimmed.uppercased()
    }

    func mixed(with other: RGBColor, amount: Double) -> RGBColor {
        let nr = (Double(r) + (Double(other.r) - Double(r)) * amount).rounded(.toNearestOrEven)
        let ng = (Double(g) + (Double(other.g) - Double(g)) * amount).rounded(.toNearestOrEven)
        let nb = (Double(b) + (Double(other.b) - Double(b)) * amount).rounded(.toNearestOrEven)
        return RGBColor(Int(nr), Int(ng), Int(nb))
    }
}

struct CustomColorPair: Codable, Equatable, Hashable, Sendable {
    var background: String
    var accent: String

    init(background: String, accent: String) {
        self.background = RGBColor.normalizeHex(background) ?? "#FFFFFF"
        self.accent = RGBColor.normalizeHex(accent) ?? "#0078D4"
    }

    init(background: RGBColor, accent: RGBColor) {
        self.background = background.hexString
        self.accent = accent.hexString
    }

    private enum CodingKeys: String, CodingKey {
        case background, accent
        case Background, Accent
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let bg = (try? c.decode(String.self, forKey: .background))
            ?? (try? c.decode(String.self, forKey: .Background))
        let ac = (try? c.decode(String.self, forKey: .accent))
            ?? (try? c.decode(String.self, forKey: .Accent))
        guard let normalizedBg = RGBColor.normalizeHex(bg),
              let normalizedAc = RGBColor.normalizeHex(ac) else {
            throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath, debugDescription: "Invalid #RRGGBB pair"))
        }
        self.background = normalizedBg
        self.accent = normalizedAc
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(background, forKey: .background)
        try c.encode(accent, forKey: .accent)
    }

    static let recentLimit = 6

    /// Prepends `(background, accent)` and deduplicates up to 6 entries, matching Windows `RememberCustomColors`.
    static func remember(_ recent: [CustomColorPair], background: RGBColor, accent: RGBColor) -> [CustomColorPair] {
        normalize(recent, newest: CustomColorPair(background: background, accent: accent))
    }

    static func normalize(_ source: [CustomColorPair], newest: CustomColorPair? = nil) -> [CustomColorPair] {
        var result: [CustomColorPair] = []
        if let newest { result.append(newest) }
        for pair in source {
            guard let bg = RGBColor.normalizeHex(pair.background),
                  let ac = RGBColor.normalizeHex(pair.accent) else { continue }
            let clean = CustomColorPair(background: bg, accent: ac)
            if !result.contains(clean) {
                result.append(clean)
                if result.count == recentLimit { break }
            }
        }
        return result
    }
}

struct ThemePalette: Equatable, Hashable, Sendable {
    let canvas: RGBColor
    let surface: RGBColor
    let border: RGBColor
    let text: RGBColor
    let muted: RGBColor
    let accent: RGBColor
    let selected: RGBColor
    let errorText: RGBColor
    let hover: RGBColor
    let pressed: RGBColor
    let isDark: Bool
    let sidebarColor: RGBColor?
    let listColor: RGBColor?
    let sortColor: RGBColor?

    init(canvas: RGBColor, surface: RGBColor, border: RGBColor, text: RGBColor,
         muted: RGBColor, accent: RGBColor, selected: RGBColor, errorText: RGBColor,
         hover: RGBColor, pressed: RGBColor, isDark: Bool = false,
         sidebarColor: RGBColor? = nil, listColor: RGBColor? = nil, sortColor: RGBColor? = nil) {
        self.canvas = canvas
        self.surface = surface
        self.border = border
        self.text = text
        self.muted = muted
        self.accent = accent
        self.selected = selected
        self.errorText = errorText
        self.hover = hover
        self.pressed = pressed
        self.isDark = isDark
        self.sidebarColor = sidebarColor
        self.listColor = listColor
        self.sortColor = sortColor
    }

    var sidebar: RGBColor { sidebarColor ?? canvas }
    var listBackground: RGBColor { listColor ?? surface }
    var sortColumn: RGBColor { sortColor ?? canvas }
}

/// Exact port of Windows `PaletteGenerator.cs`: OKLCH contrast-enforcing palette generator.
enum PaletteGenerator {
    static let textContrast = 7.0
    static let mutedContrast = 4.5
    static let accentContrast = 4.5
    static let errorContrast = 4.5
    static let pressedContrast = 4.5

    private struct Lch {
        var l: Double
        var c: Double
        var h: Double
    }

    private struct Backgrounds {
        let canvas: RGBColor
        let surface: RGBColor
        let hover: RGBColor
        let selected: RGBColor
        let pressed: RGBColor
    }

    private static let lightSurfaceMix = 0.45
    private static let lightSurfaceStep = 0.004
    private static let darkSurfaceStep = 0.045
    private static let darkSurfaceFloor = 0.12
    private static let hoverStep = 0.025
    private static let selectedStep = 0.055
    private static let pressedStep = 0.095
    private static let hoverMix = 0.10
    private static let selectedMix = 0.22
    private static let pressedMix = 0.34

    static func generate(accent accentSeed: RGBColor, background backgroundSeed: RGBColor) -> ThemePalette {
        // Dark when white text reads better on the chosen background than black text.
        let dark = luminance(backgroundSeed) < sqrt(0.05 * 1.05) - 0.05
        let accent = toLch(accentSeed)
        var backgrounds = backgroundsFor(backgroundSeed, accent: accent, dark: dark)
        if !hasTextRoom(backgrounds, dark: dark) {
            let seed = toLch(backgroundSeed)
            var failing = seed.l
            var passing = dark ? 0.0 : 1.0
            backgrounds = backgroundsFor(dark ? .black : .white, accent: accent, dark: dark)
            for _ in 0..<28 {
                let middle = (failing + passing) / 2.0
                let candidate = backgroundsFor(toColor(Lch(l: middle, c: seed.c, h: seed.h)), accent: accent, dark: dark)
                if hasTextRoom(candidate, dark: dark) {
                    passing = middle
                    backgrounds = candidate
                } else {
                    failing = middle
                }
            }
        }
        let canvas = backgrounds.canvas
        let surface = backgrounds.surface
        let hover = backgrounds.hover
        let selected = backgrounds.selected
        let pressed = backgrounds.pressed
        let background = toLch(canvas)
        let border = toColor(Lch(l: background.l + (dark ? 0.09 : -0.075), c: background.c, h: background.h))
        let text = readable(
            toColor(Lch(l: dark ? 0.93 : 0.27, c: 0, h: background.h)),
            dark: dark,
            needs: [(canvas, textContrast), (surface, textContrast), (hover, textContrast),
                    (selected, textContrast), (pressed, pressedContrast)]
        )
        let muted = readable(
            toColor(Lch(l: dark ? 0.74 : 0.52, c: min(background.c, 0.025), h: background.h)),
            dark: dark,
            needs: [(canvas, mutedContrast), (surface, mutedContrast), (hover, mutedContrast), (selected, mutedContrast)]
        )
        let accentColor = readable(
            accentSeed,
            dark: dark,
            needs: [(canvas, accentContrast), (surface, accentContrast), (hover, accentContrast), (selected, accentContrast)]
        )
        let error = readable(
            toColor(Lch(l: dark ? 0.75 : 0.52, c: dark ? 0.13 : 0.17, h: 27)),
            dark: dark,
            needs: [(canvas, errorContrast), (surface, errorContrast)]
        )
        return ThemePalette(
            canvas: canvas, surface: surface, border: border, text: text, muted: muted,
            accent: accentColor, selected: selected, errorText: error, hover: hover, pressed: pressed,
            isDark: dark
        )
    }

    private static func backgroundsFor(_ canvas: RGBColor, accent: Lch, dark: Bool) -> Backgrounds {
        let background = toLch(canvas)
        let gap = 1.0 - background.l
        let mix = gap <= 0 ? 1.0 : min(1.0, max(lightSurfaceMix, lightSurfaceStep / gap))
        let surface = toColor(
            dark
                ? Lch(l: max(background.l + darkSurfaceStep, darkSurfaceFloor), c: background.c * 0.9, h: background.h)
                : Lch(l: background.l + gap * mix, c: background.c * (1.0 - mix), h: background.h)
        )
        let nearer = dark ? toLch(surface) : background
        return Backgrounds(
            canvas: canvas,
            surface: surface,
            hover: wash(nearer, accent: accent, dark: dark, step: hoverStep, mix: hoverMix),
            selected: wash(nearer, accent: accent, dark: dark, step: selectedStep, mix: selectedMix),
            pressed: wash(nearer, accent: accent, dark: dark, step: pressedStep, mix: pressedMix)
        )
    }

    private static func wash(_ background: Lch, accent: Lch, dark: Bool, step: Double, mix: Double) -> RGBColor {
        let a = background.c * cos(background.h * .pi / 180.0) * (1.0 - mix)
            + accent.c * cos(accent.h * .pi / 180.0) * mix
        let b = background.c * sin(background.h * .pi / 180.0) * (1.0 - mix)
            + accent.c * sin(accent.h * .pi / 180.0) * mix
        return toColor(Lch(l: background.l + (dark ? step : -step), c: sqrt(a * a + b * b), h: atan2(b, a) * 180.0 / .pi))
    }

    private static func hasTextRoom(_ backgrounds: Backgrounds, dark: Bool) -> Bool {
        let text: RGBColor = dark ? .white : .black
        return contrast(text, backgrounds.canvas) >= textContrast
            && contrast(text, backgrounds.surface) >= textContrast
            && contrast(text, backgrounds.hover) >= textContrast
            && contrast(text, backgrounds.selected) >= textContrast
            && contrast(text, backgrounds.pressed) >= pressedContrast
    }

    private static func readable(_ seed: RGBColor, dark: Bool, needs: [(RGBColor, Double)]) -> RGBColor {
        var limit = dark ? 0.0 : 1.0
        for (backColor, ratio) in needs {
            let back = luminance(backColor)
            let required = dark ? ratio * (back + 0.05) - 0.05 : (back + 0.05) / ratio - 0.05
            limit = dark ? max(limit, required) : min(limit, required)
        }
        var lum = luminance(seed)
        if dark ? lum >= limit : lum <= limit { return seed }
        let color = toLch(seed)
        var failing = color.l
        var passing = dark ? 1.0 : 0.0
        var result: RGBColor = dark ? .white : .black
        for _ in 0..<28 {
            let middle = (failing + passing) / 2.0
            let candidate = toColor(Lch(l: middle, c: color.c, h: color.h))
            lum = luminance(candidate)
            if dark ? lum >= limit : lum <= limit {
                passing = middle
                result = candidate
            } else {
                failing = middle
            }
        }
        return result
    }

    static func luminance(_ color: RGBColor) -> Double {
        0.2126 * toLinear(color.r) + 0.7152 * toLinear(color.g) + 0.0722 * toLinear(color.b)
    }

    static func contrast(_ a: RGBColor, _ b: RGBColor) -> Double {
        let x = luminance(a), y = luminance(b)
        return (max(x, y) + 0.05) / (min(x, y) + 0.05)
    }

    private static func toLinear(_ channel: UInt8) -> Double {
        let value = Double(channel) / 255.0
        return value <= 0.04045 ? value / 12.92 : pow((value + 0.055) / 1.055, 2.4)
    }

    private static func toChannel(_ linear: Double) -> UInt8 {
        let clamped = min(max(linear, 0.0), 1.0)
        let value = clamped <= 0.0031308 ? 12.92 * clamped : 1.055 * pow(clamped, 1.0 / 2.4) - 0.055
        let scaled = (min(max(value, 0.0), 1.0) * 255.0).rounded(.toNearestOrEven)
        return UInt8(min(max(Int(scaled), 0), 255))
    }

    private static func toLch(_ color: RGBColor) -> Lch {
        let r = toLinear(color.r), g = toLinear(color.g), b = toLinear(color.b)
        let l = cbrt(0.4122214708 * r + 0.5363325363 * g + 0.0514459929 * b)
        let m = cbrt(0.2119034982 * r + 0.6806995451 * g + 0.1073969566 * b)
        let s = cbrt(0.0883024619 * r + 0.2817188376 * g + 0.6299787005 * b)
        let lightness = 0.2104542553 * l + 0.7936177850 * m - 0.0040720468 * s
        let a = 1.9779984951 * l - 2.4285922050 * m + 0.4505937099 * s
        let bb = 0.0259040371 * l + 0.7827717662 * m - 0.8086757660 * s
        let hue = atan2(bb, a) * 180.0 / .pi
        return Lch(l: lightness, c: sqrt(a * a + bb * bb), h: hue < 0 ? hue + 360.0 : hue)
    }

    private static func toLinearRgb(lightness: Double, chroma: Double, hue: Double) -> (r: Double, g: Double, b: Double) {
        let a = chroma * cos(hue * .pi / 180.0)
        let b = chroma * sin(hue * .pi / 180.0)
        var l = lightness + 0.3963377774 * a + 0.2158037573 * b
        var m = lightness - 0.1055613458 * a - 0.0638541728 * b
        var s = lightness - 0.0894841775 * a - 1.2914855480 * b
        l = l * l * l; m = m * m * m; s = s * s * s
        return (
            4.0767416621 * l - 3.3077115913 * m + 0.2309699292 * s,
            -1.2684380046 * l + 2.6097574011 * m - 0.3413193965 * s,
            -0.0041960863 * l - 0.7034186147 * m + 1.7076147010 * s
        )
    }

    private static func toColor(_ color: Lch) -> RGBColor {
        let lightness = min(max(color.l, 0.0), 1.0)
        var rgb = toLinearRgb(lightness: lightness, chroma: color.c, hue: color.h)
        if !inGamut(rgb) {
            var low = 0.0
            var high = color.c
            for _ in 0..<24 {
                let middle = (low + high) / 2.0
                if inGamut(toLinearRgb(lightness: lightness, chroma: middle, hue: color.h)) { low = middle }
                else { high = middle }
            }
            rgb = toLinearRgb(lightness: lightness, chroma: low, hue: color.h)
        }
        return RGBColor(r: toChannel(rgb.r), g: toChannel(rgb.g), b: toChannel(rgb.b))
    }

    private static func inGamut(_ rgb: (r: Double, g: Double, b: Double)) -> Bool {
        let lo = -1e-4, hi = 1.0 + 1e-4
        return rgb.r >= lo && rgb.r <= hi && rgb.g >= lo && rgb.g <= hi && rgb.b >= lo && rgb.b <= hi
    }
}

/// All 15 built-in Windows themes + "system" + "custom", with exact RGB values from `Theme.cs`.
enum ThemeCatalog {
    static let systemID = "system"
    static let customID = "custom"

    static let builtInIDs: [String] = [
        "light", "dark", "beige", "green", "sky", "pastel", "dim",
        "solarized", "everforest", "gruvbox", "rosepine", "latte",
        "everforest-dark", "nord", "mocha"
    ]

    /// Groups for menu separators matching Windows Theme dropdown.
    static let menuSections: [[String]] = [
        ["light", "dark", "beige", "green", "sky", "pastel", "dim"],
        ["solarized", "everforest", "gruvbox", "rosepine", "latte"],
        ["everforest-dark", "nord", "mocha"]
    ]

    static let backgroundSwatches: [RGBColor] = [
        "#FFFFFF", "#F7F3E8", "#E6E5E1", "#E6F2EA", "#E8F1F8", "#EEEAF7",
        "#F8E9ED", "#EEDFC4", "#25282D", "#182638", "#1D3028", "#302336"
    ].compactMap(RGBColor.init(hex:))

    static let accentSwatches: [RGBColor] = [
        "#0078D4", "#008B8B", "#278349", "#7C8530", "#D97818",
        "#CC4545", "#CA4D8C", "#8F57B5", "#5966C7", "#64748B"
    ].compactMap(RGBColor.init(hex:))

    static let light = ThemePalette(
        canvas: RGBColor(246, 247, 249), surface: .white, border: RGBColor(222, 226, 232),
        text: RGBColor(32, 37, 44), muted: RGBColor(96, 104, 116), accent: RGBColor(0, 95, 184),
        selected: RGBColor(229, 241, 253), errorText: RGBColor(150, 45, 35),
        hover: RGBColor(235, 243, 252), pressed: RGBColor(212, 231, 250)
    )
    static let dark = ThemePalette(
        canvas: RGBColor(27, 30, 35), surface: RGBColor(35, 39, 45), border: RGBColor(66, 73, 83),
        text: RGBColor(237, 240, 245), muted: RGBColor(172, 181, 194), accent: RGBColor(112, 183, 255),
        selected: RGBColor(39, 65, 92), errorText: RGBColor(255, 154, 143),
        hover: RGBColor(44, 53, 64), pressed: RGBColor(49, 79, 110), isDark: true
    )
    static let beige = ThemePalette(
        canvas: RGBColor(240, 234, 222), surface: RGBColor(250, 246, 238), border: RGBColor(222, 212, 194),
        text: RGBColor(58, 50, 40), muted: RGBColor(118, 106, 90), accent: RGBColor(150, 92, 36),
        selected: RGBColor(238, 226, 204), errorText: RGBColor(150, 45, 35),
        hover: RGBColor(244, 236, 222), pressed: RGBColor(232, 220, 198)
    )
    static let green = ThemePalette(
        canvas: RGBColor(230, 238, 230), surface: RGBColor(242, 247, 241), border: RGBColor(205, 220, 204),
        text: RGBColor(36, 52, 40), muted: RGBColor(92, 112, 96), accent: RGBColor(40, 118, 74),
        selected: RGBColor(220, 236, 222), errorText: RGBColor(150, 45, 35),
        hover: RGBColor(230, 242, 231), pressed: RGBColor(210, 230, 212)
    )
    static let sky = ThemePalette(
        canvas: RGBColor(230, 238, 245), surface: .white, border: RGBColor(205, 221, 234),
        text: RGBColor(29, 50, 69), muted: RGBColor(93, 116, 136), accent: RGBColor(58, 124, 184),
        selected: RGBColor(210, 227, 242), errorText: RGBColor(179, 38, 30),
        hover: RGBColor(223, 233, 243), pressed: RGBColor(207, 223, 238),
        sidebarColor: RGBColor(219, 231, 241), listColor: RGBColor(248, 251, 253), sortColor: RGBColor(238, 244, 249)
    )
    static let pastel = ThemePalette(
        canvas: RGBColor(233, 237, 252), surface: .white, border: RGBColor(211, 218, 246),
        text: RGBColor(31, 36, 64), muted: RGBColor(95, 102, 136), accent: RGBColor(91, 111, 214),
        selected: RGBColor(207, 216, 251), errorText: RGBColor(179, 38, 30),
        hover: RGBColor(228, 233, 252), pressed: RGBColor(211, 219, 248),
        sidebarColor: RGBColor(223, 229, 251), listColor: RGBColor(247, 248, 255), sortColor: RGBColor(238, 241, 253)
    )
    static let dim = ThemePalette(
        canvas: RGBColor(40, 42, 46), surface: RGBColor(48, 51, 56), border: RGBColor(70, 74, 80),
        text: RGBColor(200, 203, 208), muted: RGBColor(150, 155, 162), accent: RGBColor(125, 170, 215),
        selected: RGBColor(58, 72, 88), errorText: RGBColor(230, 150, 140),
        hover: RGBColor(56, 62, 70), pressed: RGBColor(64, 80, 98), isDark: true
    )
    static let solarized = ThemePalette(
        canvas: RGBColor(238, 232, 213), surface: RGBColor(253, 246, 227), border: RGBColor(221, 214, 193),
        text: RGBColor(88, 110, 117), muted: RGBColor(123, 138, 139), accent: RGBColor(38, 139, 210),
        selected: RGBColor(228, 220, 195), errorText: RGBColor(220, 50, 47),
        hover: RGBColor(230, 223, 200), pressed: RGBColor(221, 213, 188), isDark: false,
        sidebarColor: RGBColor(238, 232, 213), listColor: RGBColor(253, 246, 227), sortColor: RGBColor(245, 238, 216)
    )
    static let everforest = ThemePalette(
        canvas: RGBColor(239, 235, 212), surface: RGBColor(244, 240, 217), border: RGBColor(224, 220, 199),
        text: RGBColor(92, 106, 114), muted: RGBColor(130, 145, 129), accent: RGBColor(53, 167, 124),
        selected: RGBColor(223, 229, 189), errorText: RGBColor(208, 62, 58),
        hover: RGBColor(232, 229, 201), pressed: RGBColor(223, 229, 189), isDark: false,
        sidebarColor: RGBColor(230, 233, 200), listColor: RGBColor(253, 246, 227), sortColor: RGBColor(244, 240, 217)
    )
    static let gruvbox = ThemePalette(
        canvas: RGBColor(235, 219, 178), surface: RGBColor(249, 245, 215), border: RGBColor(213, 196, 161),
        text: RGBColor(60, 56, 54), muted: RGBColor(124, 111, 100), accent: RGBColor(175, 58, 3),
        selected: RGBColor(230, 213, 168), errorText: RGBColor(157, 0, 6),
        hover: RGBColor(227, 210, 166), pressed: RGBColor(213, 196, 161), isDark: false,
        sidebarColor: RGBColor(242, 229, 188), listColor: RGBColor(251, 241, 199), sortColor: RGBColor(242, 229, 188)
    )
    static let rosepine = ThemePalette(
        canvas: RGBColor(242, 233, 225), surface: RGBColor(250, 244, 237), border: RGBColor(223, 218, 217),
        text: RGBColor(87, 82, 121), muted: RGBColor(121, 117, 147), accent: RGBColor(180, 99, 122),
        selected: RGBColor(235, 224, 214), errorText: RGBColor(180, 99, 122),
        hover: RGBColor(235, 224, 214), pressed: RGBColor(223, 212, 203), isDark: false,
        sidebarColor: RGBColor(242, 233, 225), listColor: RGBColor(255, 250, 243), sortColor: RGBColor(250, 244, 237)
    )
    static let latte = ThemePalette(
        canvas: RGBColor(230, 233, 239), surface: RGBColor(246, 247, 250), border: RGBColor(204, 208, 218),
        text: RGBColor(76, 79, 105), muted: RGBColor(124, 127, 147), accent: RGBColor(136, 57, 239),
        selected: RGBColor(204, 208, 218), errorText: RGBColor(210, 15, 57),
        hover: RGBColor(221, 225, 234), pressed: RGBColor(204, 208, 218), isDark: false,
        sidebarColor: RGBColor(220, 224, 232), listColor: RGBColor(239, 241, 245), sortColor: RGBColor(233, 235, 241)
    )
    static let everforestDark = ThemePalette(
        canvas: RGBColor(39, 46, 51), surface: RGBColor(58, 70, 76), border: RGBColor(71, 82, 88),
        text: RGBColor(211, 198, 170), muted: RGBColor(157, 169, 160), accent: RGBColor(167, 192, 128),
        selected: RGBColor(66, 80, 71), errorText: RGBColor(230, 126, 128),
        hover: RGBColor(61, 72, 77), pressed: RGBColor(71, 82, 88), isDark: true,
        sidebarColor: RGBColor(52, 63, 68), listColor: RGBColor(45, 53, 59), sortColor: RGBColor(52, 63, 68)
    )
    static let nord = ThemePalette(
        canvas: RGBColor(46, 52, 64), surface: RGBColor(59, 66, 82), border: RGBColor(67, 76, 94),
        text: RGBColor(216, 222, 233), muted: RGBColor(154, 165, 184), accent: RGBColor(136, 192, 208),
        selected: RGBColor(67, 76, 94), errorText: RGBColor(229, 147, 155),
        hover: RGBColor(59, 66, 82), pressed: RGBColor(76, 86, 106), isDark: true,
        sidebarColor: RGBColor(59, 66, 82), listColor: RGBColor(46, 52, 64), sortColor: RGBColor(53, 60, 74)
    )
    static let mocha = ThemePalette(
        canvas: RGBColor(24, 24, 37), surface: RGBColor(49, 50, 68), border: RGBColor(69, 71, 90),
        text: RGBColor(205, 214, 244), muted: RGBColor(166, 173, 200), accent: RGBColor(203, 166, 247),
        selected: RGBColor(49, 50, 68), errorText: RGBColor(243, 139, 168),
        hover: RGBColor(49, 50, 68), pressed: RGBColor(69, 71, 90), isDark: true,
        sidebarColor: RGBColor(30, 30, 46), listColor: RGBColor(30, 30, 46), sortColor: RGBColor(36, 36, 58)
    )

    static let builtInPalettes: [String: ThemePalette] = [
        "light": light, "dark": dark, "beige": beige, "green": green, "sky": sky,
        "pastel": pastel, "dim": dim, "solarized": solarized, "everforest": everforest,
        "gruvbox": gruvbox, "rosepine": rosepine, "latte": latte,
        "everforest-dark": everforestDark, "nord": nord, "mocha": mocha
    ]

    static func normalizeThemeID(_ raw: String?, hasCustomColors: Bool = false) -> String {
        let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() ?? ""
        if trimmed == systemID { return systemID }
        if trimmed == customID && hasCustomColors { return customID }
        if builtInPalettes[trimmed] != nil { return trimmed }
        return systemID
    }

    static func palette(for themeID: String, customAccentHex: String? = nil, customBackgroundHex: String? = nil,
                        systemIsDark: Bool = false) -> ThemePalette {
        let key = themeID.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if key == customID,
           let accent = customAccentHex.flatMap(RGBColor.init(hex:)),
           let background = customBackgroundHex.flatMap(RGBColor.init(hex:)) {
            return PaletteGenerator.generate(accent: accent, background: background)
        }
        if key == systemID { return systemIsDark ? dark : light }
        return builtInPalettes[key] ?? (systemIsDark ? dark : light)
    }

    static func displayName(for themeID: String) -> String {
        switch themeID.lowercased() {
        case systemID: return tr("System", "시스템 설정 사용", "跟随系统", "システム設定に従う")
        case "light": return tr("Light mode", "낮", "浅色", "ライト")
        case "dark": return tr("Dark mode", "밤", "深色", "ダーク")
        case "beige": return tr("Beige", "베이지", "米色", "ベージュ")
        case "green": return tr("Soft green", "연녹색", "浅绿色", "ライトグリーン")
        case "sky": return tr("Sky blue", "하늘색", "天蓝色", "スカイブルー")
        case "pastel": return tr("Pastel blue", "파스텔 블루", "粉蓝色", "パステルブルー")
        case "dim": return tr("Soft dark", "은은한 밤", "柔和深色", "ソフトダーク")
        case "solarized": return "Solarized Light"
        case "everforest": return "Everforest Light"
        case "gruvbox": return "Gruvbox Light"
        case "rosepine": return "Rosé Pine Dawn"
        case "latte": return "Catppuccin Latte"
        case "everforest-dark": return "Everforest Dark"
        case "nord": return "Nord"
        case "mocha": return "Catppuccin Mocha"
        case customID: return tr("Custom colors", "사용자 지정 색", "自定义颜色", "カスタムカラー")
        default: return themeID
        }
    }
}

/// Nine exact Windows tab-group colors with automatic WCAG contrast adjustment per theme.
enum TabGroupColor: String, Codable, CaseIterable, Hashable, Sendable {
    case grey = "Grey"
    case blue = "Blue"
    case red = "Red"
    case yellow = "Yellow"
    case green = "Green"
    case pink = "Pink"
    case purple = "Purple"
    case cyan = "Cyan"
    case orange = "Orange"

    init(normalizing raw: String?) {
        switch raw?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "blue": self = .blue
        case "red": self = .red
        case "yellow": self = .yellow
        case "green": self = .green
        case "pink": self = .pink
        case "purple": self = .purple
        case "cyan": self = .cyan
        case "orange": self = .orange
        default: self = .grey
        }
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.singleValueContainer()
        let raw = try? c.decode(String.self)
        self = TabGroupColor(normalizing: raw)
    }

    var title: String {
        switch self {
        case .grey: return tr("Grey", "회색", "灰色", "グレー")
        case .blue: return tr("Blue", "파란색", "蓝色", "青")
        case .red: return tr("Red", "빨간색", "红色", "赤")
        case .yellow: return tr("Yellow", "노란색", "黄色", "黄")
        case .green: return tr("Green", "초록색", "绿色", "緑")
        case .pink: return tr("Pink", "분홍색", "粉色", "ピンク")
        case .purple: return tr("Purple", "보라색", "紫色", "紫")
        case .cyan: return tr("Cyan", "청록색", "青色", "シアン")
        case .orange: return tr("Orange", "주황색", "橙色", "オレンジ")
        }
    }
}

struct TabGroupSwatch: Equatable, Hashable, Sendable {
    let fill: RGBColor
    let text: RGBColor
    let pill: RGBColor
    let hover: RGBColor
    let pressed: RGBColor
    let border: RGBColor
}

/// Exact port of Windows `Theme.BuildGroupColors`.
enum TabGroupPalette {
    static let lightSeeds: [TabGroupColor: RGBColor] = [
        .grey: RGBColor(95, 99, 104),
        .blue: RGBColor(26, 115, 232),
        .red: RGBColor(197, 34, 31),
        .yellow: RGBColor(155, 101, 0),
        .green: RGBColor(19, 115, 51),
        .pink: RGBColor(181, 38, 109),
        .purple: RGBColor(132, 48, 206),
        .cyan: RGBColor(0, 111, 122),
        .orange: RGBColor(185, 78, 0)
    ]

    static let darkSeeds: [TabGroupColor: RGBColor] = [
        .grey: RGBColor(154, 160, 166),
        .blue: RGBColor(138, 180, 248),
        .red: RGBColor(242, 139, 130),
        .yellow: RGBColor(253, 214, 99),
        .green: RGBColor(129, 201, 149),
        .pink: RGBColor(244, 139, 193),
        .purple: RGBColor(197, 138, 249),
        .cyan: RGBColor(120, 217, 236),
        .orange: RGBColor(252, 173, 112)
    ]

    static func swatch(for color: TabGroupColor, in palette: ThemePalette) -> TabGroupSwatch {
        let seed = (palette.isDark ? darkSeeds[color] : lightSeeds[color]) ?? RGBColor(95, 99, 104)
        func readable(_ candidate: RGBColor) -> Bool {
            PaletteGenerator.contrast(candidate, palette.canvas) >= 3.0
                && PaletteGenerator.contrast(candidate, palette.surface) >= 3.0
                && PaletteGenerator.contrast(candidate, palette.hover) >= 3.0
                && PaletteGenerator.contrast(candidate, palette.selected) >= 3.0
                && PaletteGenerator.contrast(candidate, palette.pressed) >= 3.0
        }
        var fill = seed
        if !readable(fill) {
            let endpoint: RGBColor = palette.isDark ? .white : .black
            var failing = 0.0, passing = 1.0
            fill = endpoint
            for _ in 0..<24 {
                let middle = (failing + passing) / 2.0
                let candidate = seed.mixed(with: endpoint, amount: middle)
                if readable(candidate) {
                    passing = middle
                    fill = candidate
                } else {
                    failing = middle
                }
            }
        }
        let pill = palette.canvas.mixed(with: seed, amount: palette.isDark ? 0.23 : 0.14)
        let hover = palette.canvas.mixed(with: seed, amount: palette.isDark ? 0.26 : 0.17)
        let pressed = palette.canvas.mixed(with: seed, amount: palette.isDark ? 0.29 : 0.20)
        let whiteMin = min(PaletteGenerator.contrast(.white, pill), PaletteGenerator.contrast(.white, pressed))
        let blackMin = min(PaletteGenerator.contrast(.black, pill), PaletteGenerator.contrast(.black, pressed))
        let textEndpoint: RGBColor = whiteMin >= blackMin ? .white : .black
        var text = seed
        for step in 0...100 {
            text = seed.mixed(with: textEndpoint, amount: Double(step) / 100.0)
            if PaletteGenerator.contrast(text, pill) >= 4.5
                && PaletteGenerator.contrast(text, hover) >= 4.5
                && PaletteGenerator.contrast(text, pressed) >= 4.5 {
                break
            }
        }
        var border = palette.canvas.mixed(with: fill, amount: 0.5)
        for step in 50...100 where PaletteGenerator.contrast(border, palette.canvas) < 1.5 {
            border = palette.canvas.mixed(with: fill, amount: Double(step) / 100.0)
        }
        return TabGroupSwatch(fill: fill, text: text, pill: pill, hover: hover, pressed: pressed, border: border)
    }
}

/// Deterministic 6-color server icon palette matching Windows `Theme.ServerIcons`.
enum ServerBadgePalette {
    static let colors: [RGBColor] = [
        RGBColor(34, 105, 200),  // #2269C8
        RGBColor(29, 128, 157),  // #1D809D
        RGBColor(27, 133, 99),   // #1B8563
        RGBColor(131, 89, 190),  // #8359BE
        RGBColor(169, 91, 42),   // #A95B2A
        RGBColor(175, 65, 119)   // #AF4177
    ]

    static func slot(for alias: String) -> Int {
        var hash: UInt32 = 0
        for scalar in alias.uppercased().utf16 {
            hash = hash &* 31 &+ UInt32(scalar)
        }
        return Int(hash % UInt32(colors.count))
    }

    static func color(for alias: String) -> RGBColor {
        colors[slot(for: alias)]
    }
}

/// Exact active pane border colors matching Windows `ExplorerPane.ActiveBorderColor`.
enum ActiveBorderPalette {
    static func color(for choice: PaneHighlight, in palette: ThemePalette) -> RGBColor {
        switch choice {
        case .accent: return palette.accent
        case .blue: return palette.isDark ? RGBColor(112, 183, 255) : RGBColor(0, 95, 184)
        case .green: return palette.isDark ? RGBColor(167, 192, 128) : RGBColor(40, 118, 74)
        case .amber: return palette.isDark ? RGBColor(245, 192, 66) : RGBColor(150, 92, 36)
        }
    }
}
