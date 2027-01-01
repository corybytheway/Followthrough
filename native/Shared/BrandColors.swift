// Created by Cory McCabe
import SwiftUI

/// Brand swatches are shared with widgets. Use the interaction roles below
/// for iOS and macOS controls, independent of the screen that contains them.
extension Color {
    static let followMint = Color(hex: "#35EAB1")
    static let followNavy = Color(hex: "#15243B")
    /// Filled actions invert the brand pair between light and dark surfaces.
    static var followPrimaryFill: Color { followAdaptiveColor(light: 0x15243B, dark: 0x35EAB1) }
    static var followPrimaryText: Color { followAdaptiveColor(light: 0x35EAB1, dark: 0x15243B) }
    // Work-day selection uses the same borderless palette on every platform.
    static var workDaySelectedFill: Color { followAdaptiveColor(light: 0xDCE7FF, dark: 0x253D6E) }
    static var workDaySelectedText: Color { followAdaptiveColor(light: 0x1845AC, dark: 0xD6E5FF) }
    static var workDayOffFill: Color { followAdaptiveColor(light: 0xECEEF1, dark: 0x303236) }
    static var workDayOffText: Color { followAdaptiveColor(light: 0x596478, dark: 0xCFD2D8) }

    static var followBlue: Color { followAdaptiveColor(light: 0x245BDF, dark: 0x7AA2FF) }
    static let followHighPriority = Color(hex: "#FFAE00")

    // One leading action per surface. Navy text stays readable on mint in both appearances.
    static var followActionFill: Color { followMint }
    static var followActionLabel: Color { followNavy }
    // Use blue for navigation and selected controls.
    static var followLink: Color { followBlue }
    static var followLinkOnNavy: Color { Color(hex: "#A7C2FF") }
    static var followSwitchOn: Color { followMint }
    static var followSelection: Color { followBlue }
    static var followSelectionSurface: Color { followSelection.opacity(0.075) }
    // The track lives on navy in both appearances. Both joins exceed 3:1.
    static var followProgressTrack: Color { Color(hex: "#5C7088") }
    // Keep passive symbols and notices neutral.
    static var followSupporting: Color { followAdaptiveColor(light: 0x526073, dark: 0xB9C2CF) }
    static var followNoticeSurface: Color { followAdaptiveColor(light: 0xE7EAF0, dark: 0x303339) }
    // Fixed blue keeps the white savings text legible even in dark mode.
    static let followSavingsFill = Color(hex: "#245BDF")
    static var followWarning: Color { followAdaptiveColor(light: 0x8B5700, dark: 0xFFCA70) }
    static var followError: Color { followAdaptiveColor(light: 0xB3262C, dark: 0xFF979B) }
    static var followSelectionLabel: Color { followAdaptiveColor(light: 0xFFFFFF, dark: 0x15243B) }

    // On iPhone, handoff is the only purple action. Calendar checkmarks
    // keep their green affordance independently of selection elsewhere.
    #if os(iOS)
    static let followHandoffFill = Color(hex: "#7948CF")
    static let followHandoffLabel = Color.white
    static var followCalendarCheckFill: Color { followMint }
    static var followCalendarCheckLabel: Color { followNavy }
    static var followCalendarCheck: Color { followAdaptiveColor(light: 0x00865E, dark: 0x35EAB1) }
    static var followTrialEndedSurface: Color { followAdaptiveColor(light: 0xE3EBFF, dark: 0x1D2C49) }
    #else
    static var followHandoffFill: Color { followActionFill }
    static var followHandoffLabel: Color { followActionLabel }
    static var followCalendarCheckFill: Color { followSelection }
    static var followCalendarCheckLabel: Color { followSelectionLabel }
    static var followCalendarCheck: Color { followSelection }
    static var followTrialEndedSurface: Color { followNoticeSurface }
    #endif

    private static func followAdaptiveColor(light: UInt32, dark: UInt32) -> Color {
        #if os(iOS)
        Color(uiColor: UIColor { traits in
            let value = traits.userInterfaceStyle == .dark ? dark : light
            return UIColor(red: CGFloat((value >> 16) & 255) / 255, green: CGFloat((value >> 8) & 255) / 255, blue: CGFloat(value & 255) / 255, alpha: 1)
        })
        #else
        Color(nsColor: NSColor(name: nil) { appearance in
            let value = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? dark : light
            return NSColor(srgbRed: CGFloat((value >> 16) & 255) / 255, green: CGFloat((value >> 8) & 255) / 255, blue: CGFloat(value & 255) / 255, alpha: 1)
        })
        #endif
    }

    init(hex: String) {
        let value = UInt64(hex.trimmingCharacters(in: CharacterSet(charactersIn: "#")), radix: 16) ?? 0x4266d5
        self.init(red: Double((value >> 16) & 255) / 255, green: Double((value >> 8) & 255) / 255, blue: Double(value & 255) / 255)
    }
}
