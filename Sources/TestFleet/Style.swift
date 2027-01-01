import AppKit
import SwiftUI

/// Every color, size and spacing token the app uses.
enum Style {
    // Surfaces
    static let canvas = adaptive(light: 0xFFFFFF, dark: 0x1C1C1C)
    static let inset = adaptive(light: 0xF6F6F5, dark: 0x252525)
    static let hover = adaptive(light: 0xEDEDEB, dark: 0x262626)
    static let selected = adaptive(light: 0xE4E4E1, dark: 0x333331)
    static let well = adaptive(light: 0xF6F6F5, dark: 0x161616)

    // Ink and grays. Faint is for glyph outlines only, never text.
    static let ink = adaptive(light: 0x141414, dark: 0xF2F2F2)
    static let secondary = adaptive(light: 0x5E5E5B, dark: 0xA8A8A4)
    static let tertiary = adaptive(light: 0x6A6A66, dark: 0x94948F)
    static let faint = adaptive(light: 0xC9C9C5, dark: 0x4A4A48)
    static let line = adaptive(light: 0xE8E8E5, dark: 0x2C2C2C)

    // Primary action: ink on canvas, inverted in dark
    static let action = adaptive(light: 0x141414, dark: 0xF2F2F2)
    static let actionInk = adaptive(light: 0xFFFFFF, dark: 0x141414)

    // Semantic state colors
    static let accent = Color.accentColor // fills and glyphs
    static let accentText = adaptive(light: 0x0066D6, dark: 0x4DA3FF)
    static let good = adaptive(light: 0x16794B, dark: 0x5AD090)
    static let bad = adaptive(light: 0xC4281C, dark: 0xFF6B5E)
    static let warn = adaptive(light: 0x9A5B00, dark: 0xFFB340)

    // Tinted badge backgrounds
    static let accentTint = adaptive(light: 0x007AFF, dark: 0x0A84FF, lightAlpha: 0.10, darkAlpha: 0.16)
    static let goodTint = adaptive(light: 0x16794B, dark: 0x5AD090, lightAlpha: 0.10, darkAlpha: 0.16)
    static let badTint = adaptive(light: 0xC4281C, dark: 0xFF6B5E, lightAlpha: 0.10, darkAlpha: 0.16)
    static let warnTint = adaptive(light: 0x9A5B00, dark: 0xFFB340, lightAlpha: 0.10, darkAlpha: 0.16)

    // Type
    static let detailTitle = Font.system(size: 20, weight: .bold)
    static let detailTitleTracking: CGFloat = -0.3
    static let quietEmptyTitle = Font.system(size: 20, weight: .regular)
    static let body = Font.system(size: 13)
    static let bodyStrong = Font.system(size: 13, weight: .semibold)
    static let subbody = Font.system(size: 12)
    static let subbodyStrong = Font.system(size: 12, weight: .semibold)
    static let subbodyMono = Font.system(size: 12, design: .monospaced)
    static let caption = Font.system(size: 11)
    static let captionStrong = Font.system(size: 11, weight: .semibold)
    static let mono = Font.system(size: 11, design: .monospaced)
    static let glyph = Font.system(size: 13, weight: .medium)
    static let toolbarIcon = Font.system(size: 13, weight: .medium)
    static let glyphSmall = Font.system(size: 9, weight: .semibold)
    static let statusMark = Font.system(size: 11, weight: .semibold)
    static let welcomeTitle = Font.system(size: 20, weight: .semibold)

    // 4 pt spacing scale
    static let spaceXS: CGFloat = 4
    static let spaceSM: CGFloat = 8
    static let spaceMD: CGFloat = 12
    static let spaceLG: CGFloat = 16
    static let spaceXL: CGFloat = 24
    static let space2XL: CGFloat = 32

    // Radii: small, medium, capsule
    static let radiusSM: CGFloat = 6
    static let radiusMD: CGFloat = 10

    // Window & 3-column split widths
    static let minWindowWidth: CGFloat = 860
    static let minWindowHeight: CGFloat = 560
    static let detailMinWidth: CGFloat = 320
    /// Below this the sidebar gives way to the ship settings, as in Mail.
    static let fourColumnWidth: CGFloat = 1060
    static let defaultWindowWidth: CGFloat = 1120
    static let defaultWindowHeight: CGFloat = 700
    static let sidebarMinWidth: CGFloat = 192
    static let sidebarWidth: CGFloat = 212
    static let sidebarMaxWidth: CGFloat = 264
    static let listMinWidth: CGFloat = 252
    static let listWidth: CGFloat = 288
    static let listMaxWidth: CGFloat = 352

    // Detail layout
    static let gutter: CGFloat = 24
    static let sectionGap: CGFloat = 24
    static let hairline: CGFloat = 1
    static let keyline: CGFloat = 28 // glyph + spaceMD

    // Rows & controls
    static let rowHeight: CGFloat = 32
    static let stepRowHeight: CGFloat = 36
    static let stepNameWidth: CGFloat = 88
    static let stepTimeMinRow: CGFloat = 300
    static let glyphSize: CGFloat = 16
    static let ringSize: CGFloat = 11
    static let ringStroke: CGFloat = 1.5
    static let progressHeight: CGFloat = 3
    static let waitingBarShare: CGFloat = 0.25 // of the track, sliding while there is no percent
    static let waitingBarSeconds: Double = 1.8
    static let consoleHeight: CGFloat = 148
    static let commitPadV: CGFloat = 6
    static let commitsShown = 20
    static let appIconSize: CGFloat = 20
    static let statusMarkSize: CGFloat = 14
    /// Every sidebar row ends in a slot as wide as the icon it starts with, and what's in it is centered.
    static let sidebarSlotWidth: CGFloat = appIconSize
    /// macOS runs a sidebar section's header this much closer to the edge than its rows.
    static let sidebarHeaderOutset: CGFloat = 14
    static let leadMarkTopPad: CGFloat = 1
    static let pillPadH: CGFloat = 8
    static let pillPadV: CGFloat = 2

    // Setup, ship settings and Settings
    static let setupNameWidth: CGFloat = 104
    static let setupDetailMinWidth: CGFloat = 144
    static let welcomeWidth: CGFloat = 440
    static let welcomeRowHeight: CGFloat = 48
    static let welcomeIconSize: CGFloat = 96
    static let sheetWidth: CGFloat = 480
    static let dropHeight: CGFloat = 64
    static let inspectorMinWidth: CGFloat = 240
    static let inspectorWidth: CGFloat = 264
    static let inspectorMaxWidth: CGFloat = 320
    static let settingsWidth: CGFloat = 520
    static let settingsHeight: CGFloat = 320

    static let focusSeconds: Double = 0.22
    static let noteRefreshSeconds: TimeInterval = 15

    private static func adaptive(light: UInt32, dark: UInt32, lightAlpha: CGFloat = 1, darkAlpha: CGFloat = 1) -> Color {
        Color(nsColor: NSColor(name: nil) { appearance in
            let isDark = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            let hex = isDark ? dark : light
            return NSColor(
                srgbRed: CGFloat((hex >> 16) & 0xFF) / 255,
                green: CGFloat((hex >> 8) & 0xFF) / 255,
                blue: CGFloat(hex & 0xFF) / 255,
                alpha: isDark ? darkAlpha : lightAlpha
            )
        })
    }
}
