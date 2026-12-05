import AppKit
import SwiftUI

extension NSColor {
    /// A colour that follows the app's appearance.
    convenience init(light: UInt32, dark: UInt32) {
        self.init(name: nil) { appearance in
            NSColor(hex: appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? dark : light)
        }
    }

    convenience init(hex: UInt32) {
        self.init(srgbRed: CGFloat((hex >> 16) & 0xff) / 255,
                  green: CGFloat((hex >> 8) & 0xff) / 255,
                  blue: CGFloat(hex & 0xff) / 255,
                  alpha: 1)
    }

    /// "#rrggbb", resolved for the given appearance.
    func hexString(for appearance: NSAppearance) -> String {
        var result = "#000000"
        appearance.performAsCurrentDrawingAppearance {
            guard let c = usingColorSpace(.sRGB) else { return }
            result = String(format: "#%02x%02x%02x", Int(round(c.redComponent * 255)),
                            Int(round(c.greenComponent * 255)), Int(round(c.blueComponent * 255)))
        }
        return result
    }
}

/// One palette, one radius family and one spacing scale (multiples of 4) for the whole app.
/// The colours are dark-grey neutrals (not near-black, which glares against light text) with a single
/// accent, the periwinkle of the app's icon. The syntax colours are GitHub's, which is what the code is read against everywhere else;
/// the dark git colours are softer tints of GitHub's hues.
enum Theme {
    // Surfaces
    /// The surface you work on is the lighter one in both appearances, and the sidebar the darker,
    /// so the eye goes to the work. In dark mode the two are 0.07 apart in OKLCH lightness.
    static let backgroundNS = NSColor(light: 0xffffff, dark: 0x252726)
    static let sidebarNS = NSColor(light: 0xf5f6f5, dark: 0x151716)
    /// A raised plate inside the content: code blocks in a preview, the margin round a PDF's pages.
    /// In dark mode a step (OKLCH L +0.025) above the content.
    static let panelNS = NSColor(light: 0xf5f6f5, dark: 0x2b2d2c)
    static let borderNS = NSColor(light: 0xdcdfdd, dark: 0x3a3e3c)
    /// The accent, washed into the surface.
    static let selectionNS = NSColor(light: 0xdfe2fd, dark: 0x343a66)
    /// The plate behind a selected row or tab, and a hovered one: the text colour (`Color.primary`)
    /// at these opacities. Only text and secondary are drawn on them (ThemeTests).
    static let selectedPlate = 0.1
    static let hoverPlate = 0.05
    /// The pill under the chosen one of a set in a capsule track: a tab, a view mode.
    static let pickedPlate = 0.12
    /// The flat track a set of tabs sits in (`tabTrack`): a plate too, so what's drawn on it at
    /// rest is held to a row's plate (ThemeTests).
    static let trackPlate = 0.05

    // Text
    static let textNS = NSColor(light: 0x1f2328, dark: 0xdcdfdd)
    /// Keeps 4.5:1 on a selected row's plate too.
    static let secondaryNS = NSColor(light: 0x59636e, dark: 0xa5aaa7)
    /// Keeps 4.5:1 against the content and the sidebar in both appearances (ThemeTests), but not on
    /// a row's plate: a selected or hovered row uses secondary instead.
    static let tertiaryNS = NSColor(light: 0x68717c, dark: 0x8a8f8c)

    // The accent is the icon's periwinkle (scripts/make-icon.swift), darkened in light mode to stay legible.
    // It marks where you are: the caret, the selection, the project that's open.
    static let accentNS = NSColor(light: 0x4f5bd5, dark: 0xb1b9f9)

    // Git states. In dark mode green and yellow are lifted to one lightness (OKLCH L 0.82),
    // between secondary and primary text, so a changed file never reads dimmer than an unchanged one.
    static let addedNS = NSColor(light: 0x1a7f37, dark: 0x75df8f)
    static let modifiedNS = NSColor(light: 0x9a6700, dark: 0xe8be62)
    static let deletedNS = NSColor(light: 0xcf222e, dark: 0xff7b72)

    static let background = Color(nsColor: backgroundNS)
    static let sidebar = Color(nsColor: sidebarNS)
    static let border = Color(nsColor: borderNS)
    static let text = Color(nsColor: textNS)
    static let secondary = Color(nsColor: secondaryNS)
    static let tertiary = Color(nsColor: tertiaryNS)
    /// Tertiary, or secondary on a selected or hovered row's plate, where tertiary is too faint to read.
    static func tertiary(lit: Bool) -> Color { lit ? secondary : tertiary }
    static let accent = Color(nsColor: accentNS)
    /// The accent as a fill behind white, for the system's switches and pickers.
    static let accentFill = Color(nsColor: NSColor(light: 0x4f5bd5, dark: 0x6f7ae8))
    static let added = Color(nsColor: addedNS)
    static let modified = Color(nsColor: modifiedNS)
    static let deleted = Color(nsColor: deletedNS)

    static let radius: CGFloat = 8
    static let smallRadius: CGFloat = 6
    /// The height of the bar at the top of the sidebar and of the content, and of the terminal's bar.
    /// 4 more than the system's own 52, for a fuller bar; the window's buttons are moved to its
    /// middle to match (`WorkspaceWindowController.centreSystemButtons`).
    static let barHeight: CGFloat = 56
    /// The height of the glass controls in the top bars: the system's full toolbar size (the unified
    /// toolbar's), not the compact one's 28.
    static let barControlHeight: CGFloat = 36
    /// The terminal's bar, with its tabs' track in the middle.
    static let terminalBarHeight: CGFloat = 40
    /// The room above the sidebar's go-to-file field: below the sidebar's bar in a window, and below
    /// the title bar strip in full screen. With the room above the terminal's bar when it heads the
    /// content (`terminalBarTop`), the field and the terminal's tabs beside it share a centre line.
    static func filterTop(fullScreen: Bool) -> CGFloat {
        // In a window the terminal's bar starts below the top bar and the line under it.
        fullScreen ? 12 : 1 + (terminalBarHeight - barControlHeight) / 2
    }
    static func terminalBarTop(fullScreen: Bool) -> CGFloat {
        fullScreen ? filterTop(fullScreen: true) + (barControlHeight - terminalBarHeight) / 2 : 0
    }
    static let rowHeight: CGFloat = 28
    /// The sidebar sliding in or out, on Cleared's curve for its sidebar (its `Motion.strip`): quick
    /// to start, long to settle. None under Reduce Motion.
    static func sidebarSlide(reduceMotion: Bool = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion) -> Animation? {
        reduceMotion ? nil : .timingCurve(0.32, 0.72, 0, 1, duration: sidebarSlideDuration)
    }
    static let sidebarSlideDuration: TimeInterval = 0.42
    /// The least width of the content beside the sidebar: what the top bar needs at its fullest (a
    /// LaTeX file whose build failed), with the folder's name and the agent's button at their
    /// smallest (TopBarTests). The sidebar can't be dragged, nor the window narrowed, past it.
    static let minContentWidth: CGFloat = 460

    // Syntax colours (GitHub light and dark).
    static func syntaxColor(_ token: Token) -> NSColor {
        switch token {
        case .plain: return textNS
        case .comment: return syntaxComment
        case .string: return syntaxString
        case .number, .constant: return syntaxConstant
        case .keyword: return syntaxKeyword
        case .type: return syntaxType
        case .function: return syntaxFunction
        case .tag: return syntaxTag
        case .attribute: return syntaxConstant
        case .heading: return syntaxConstant
        case .emphasis: return syntaxType
        case .link: return syntaxString
        }
    }

    static let syntaxComment = NSColor(light: 0x59636e, dark: 0x8b949e)
    static let syntaxString = NSColor(light: 0x0a3069, dark: 0xa5d6ff)
    static let syntaxConstant = NSColor(light: 0x0550ae, dark: 0x79c0ff)
    static let syntaxKeyword = NSColor(light: 0xcf222e, dark: 0xff7b72)
    static let syntaxType = NSColor(light: 0x953800, dark: 0xffa657)
    static let syntaxFunction = NSColor(light: 0x8250df, dark: 0xd2a8ff)
    static let syntaxTag = NSColor(light: 0x116329, dark: 0x7ee787)

    /// The sixteen ANSI colours for the terminal, normal then bright. The greys that agents write their
    /// secondary text in (bright black in dark, the whites in light) keep 4.5:1 against the background.
    /// Black in dark stays dark, since it's mostly used as a background.
    static func ansiColors(dark: Bool) -> [UInt32] {
        dark
            ? [0x484f58, 0xff7b72, 0x3fb950, 0xd29922, 0x58a6ff, 0xbc8cff, 0x39c5cf, 0xb1bac4,
               0x8b949e, 0xffa198, 0x56d364, 0xe3b341, 0x79c0ff, 0xd2a8ff, 0x56d4dd, 0xffffff]
            : [0x24292f, 0xcf222e, 0x116329, 0x7d4e00, 0x0969da, 0x8250df, 0x1b7c83, 0x656d76,
               0x57606a, 0xa40e26, 0x1a7f37, 0x633c01, 0x218bff, 0xa475f9, 0x3192aa, 0x6e7781]
    }
}

extension GitState {
    var color: Color {
        switch self {
        case .modified, .renamed: return Theme.modified
        case .added, .untracked: return Theme.added
        case .deleted, .conflicted: return Theme.deleted
        case .ignored: return Theme.tertiary
        }
    }
}

// MARK: Controls

/// A borderless icon button that shows a soft plate on hover, as in the bars.
struct IconButtonStyle: ButtonStyle {
    var active = false
    /// A round glass button, for the bar across the top of the window, as the system's own
    /// toolbar buttons are. Buttons in the content stay flat.
    var glass = false

    func makeBody(configuration: Configuration) -> some View {
        Styled(configuration: configuration, active: active, glass: glass)
    }

    struct Styled: View {
        let configuration: Configuration
        let active: Bool
        let glass: Bool
        @State private var hovering = false
        @Environment(\.isEnabled) private var enabled

        var body: some View {
            let size = glass ? Theme.barControlHeight : 28
            let label = configuration.label
                .font(.system(size: glass ? 15 : 13, weight: .medium))
                .foregroundStyle(active || hovering ? Theme.text : Theme.secondary)
                .frame(width: size, height: size)
            Group {
                if glass {
                    label.glassEffect(.regular.tint(active ? Color.primary.opacity(0.12) : nil).interactive(enabled), in: Circle())
                } else {
                    label.background(Color.primary.opacity(configuration.isPressed ? 0.14 : (active ? 0.1 : (hovering ? 0.07 : 0))),
                                     in: RoundedRectangle(cornerRadius: Theme.smallRadius))
                }
            }
            .contentShape(Rectangle())
            .opacity(enabled ? 1 : 0.4)
            .onHover { hovering = $0 }
        }
    }
}

extension View {
    /// The flat capsule track that holds a set of tabs, as Finder's and Safari's do: the files and
    /// terminals in their bars, Files and Changes in the sidebar. Only the chosen tab in it is glass
    /// (`tabPill`).
    func tabTrack() -> some View {
        padding(2).background {
            Capsule().fill(Color.primary.opacity(Theme.trackPlate))
                .overlay(Capsule().strokeBorder(Color.primary.opacity(0.06)))
        }
    }

    /// A tab in a `tabTrack`: a raised glass pill when chosen, a faint plate when pointed at.
    func tabPill(selected: Bool, hovering: Bool) -> some View {
        background(Color.primary.opacity(!selected && hovering ? Theme.hoverPlate : 0), in: Capsule())
            .glassEffect(selected ? .regular : .identity, in: Capsule())
    }
}

/// A draggable hairline between two panes.
struct Divider1: View {
    enum Axis { case horizontal, vertical }
    /// `.vertical` is a vertical line (between side-by-side panes).
    /// A line that resizes the panes beside it gets a `SplitHandle` laid over it.
    let axis: Axis

    var body: some View {
        let line = Rectangle().fill(Theme.border)
        if axis == .vertical { line.frame(width: 1) } else { line.frame(height: 1) }
    }
}
