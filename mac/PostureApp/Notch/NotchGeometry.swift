import AppKit

/// Sizes for the pop-up on one display. Without a notch, it drops from the top edge instead.
nonisolated struct NotchGeometry: Equatable {
    enum Presentation {
        case hidden, compact, expanded
        /// Expanded, with your calendar above the session.
        case scheduled
        /// Expanded, with room for a photo.
        case photo

        var isOpen: Bool { self == .expanded || self == .scheduled || self == .photo }
        /// What hangs below the notch.
        var rowHeight: CGFloat {
            switch self {
            case .photo: 108
            case .scheduled: 68 + NotchGeometry.scheduleHeight
            case .hidden, .compact, .expanded: 68
            }
        }
    }

    /// Your calendar's row, above the session.
    static let scheduleHeight: CGFloat = 52

    /// Clear space around the shape, so the spring can overshoot without being cut off.
    static let margin: CGFloat = 24

    /// What the island is drawn on, big enough for every size on every display. It never changes size.
    static let canvas = CGSize(width: 720, height: 240)

    /// Room beside the notch for the figure on one side, and text as long as "22m left" on the other.
    static let sides: CGFloat = 140

    var hasNotch: Bool
    /// The notch, or the strip of menu bar the pop-up covers when there isn't one.
    var top: CGSize

    /// - Parameter sideAreas: widths of the menu bar on each side of the notch, nil without a notch.
    init(screenWidth: CGFloat, notchHeight: CGFloat, sideAreas: (CGFloat, CGFloat)?, menuBarHeight: CGFloat) {
        if notchHeight > 0, let sideAreas {
            hasNotch = true
            top = CGSize(width: screenWidth - sideAreas.0 - sideAreas.1, height: notchHeight)
        } else {
            hasNotch = false
            // The menu bar has no height while it's hidden.
            top = CGSize(width: 60, height: max(24, menuBarHeight))
        }
    }

    init(screen: NSScreen) {
        let left = screen.auxiliaryTopLeftArea?.width, right = screen.auxiliaryTopRightArea?.width
        self.init(
            screenWidth: screen.frame.width,
            notchHeight: screen.safeAreaInsets.top,
            sideAreas: left.flatMap { left in right.map { (left, $0) } },
            menuBarHeight: screen.frame.maxY - screen.visibleFrame.maxY
        )
    }

    func size(_ presentation: Presentation) -> CGSize {
        switch presentation {
        case .hidden: hasNotch ? top : CGSize(width: top.width, height: 0)
        case .compact: CGSize(width: top.width + Self.sides, height: top.height)
        case .expanded, .scheduled, .photo: CGSize(width: max(520, top.width + Self.sides), height: (hasNotch ? top.height : 8) + presentation.rowHeight)
        }
    }

    func panelFrame(_ presentation: Presentation, in screen: CGRect) -> CGRect {
        let size = size(presentation)
        let width = size.width + Self.margin * 2, height = size.height + Self.margin
        return CGRect(x: screen.midX - width / 2, y: screen.maxY - height, width: width, height: height)
    }
}
