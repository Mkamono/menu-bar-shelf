import CoreGraphics

enum ShelfLayout {
    static let expanded: CGFloat = 6

    // Leave room for MenuBarAgent's overflow indicator and the notch margin.
    // A spacer wider than the available region gets folded away itself.
    static func length(rightEdge: CGFloat, leftLimit: CGFloat, padding: CGFloat) -> CGFloat? {
        let length = floor(rightEdge - leftLimit - max(0, padding) - 49)
        return length > expanded ? length : nil
    }

    static func panelFrame(width: CGFloat, anchor: CGRect, visible: CGRect) -> CGRect {
        let w = min(width, visible.width - 16)
        let x = max(visible.minX + 8, min(anchor.midX - w / 2, visible.maxX - w - 8))
        return CGRect(x: x, y: visible.maxY - 51, width: w, height: 46)
    }
}

// On displays without a notch the app menus determine where overflow starts.
// Probe only while folding. A hidden divider means we overshot the limit.
struct FoldSearch {
    private var low = ShelfLayout.expanded
    private var high: CGFloat
    private(set) var length: CGFloat

    init?(rightEdge: CGFloat, screen: CGRect, padding: CGFloat) {
        guard let maximum = ShelfLayout.length(rightEdge: rightEdge, leftLimit: screen.minX, padding: padding) else { return nil }
        high = maximum + 1
        length = ShelfLayout.length(rightEdge: rightEdge, leftLimit: screen.midX, padding: padding)
            ?? floor((low + high) / 2)
    }

    mutating func advance(visible: Bool) -> Bool {
        if visible { low = length } else { high = length }
        guard high - low > 1 else { return false }
        length = floor((low + high) / 2)
        return true
    }
}
