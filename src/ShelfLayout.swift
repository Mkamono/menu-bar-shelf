import CoreGraphics

enum ShelfLayout {
    static let expanded: CGFloat = 6

    // Leave room for MenuBarAgent's overflow indicator and the notch margin.
    // A spacer wider than the available region gets folded away itself.
    static func length(rightEdge: CGFloat, leftLimit: CGFloat, padding: CGFloat) -> CGFloat? {
        let length = floor(rightEdge - leftLimit - max(0, padding) - 49)
        return length > expanded ? length : nil
    }

    // MenuBarAgent can drop a single item wider than half the display
    // while its NSWindow still reports visible. Share excess space with the trigger.
    static func dividerLimit(screen: CGRect, padding: CGFloat) -> CGFloat {
        max(expanded, floor(screen.width / 2 - max(0, padding)))
    }

    static func triggerFrame(_ frame: CGRect) -> CGRect {
        // The symbol stays centered when the button shares the spacer width.
        frame.insetBy(dx: max(0, (frame.width - frame.height) / 2), dy: 0)
    }

    static func panelFrame(width: CGFloat, anchor: CGRect, visible: CGRect) -> CGRect {
        let w = min(width, visible.width - 16)
        let x = max(visible.minX + 8, min(anchor.midX - w / 2, visible.maxX - w - 8))
        return CGRect(x: x, y: visible.maxY - 51, width: w, height: 46)
    }
}

// A notch gives a known left edge. Otherwise start near the middle to
// leave room for app menus. A hidden divider means we overshot the limit.
struct FoldSearch {
    private var low = ShelfLayout.expanded
    private var high: CGFloat
    private(set) var length: CGFloat

    init?(rightEdge: CGFloat, screen: CGRect, padding: CGFloat, notchEdge: CGFloat? = nil) {
        guard let maximum = ShelfLayout.length(rightEdge: rightEdge, leftLimit: notchEdge ?? screen.minX, padding: padding) else { return nil }
        high = maximum + 1
        length = maximum
        if notchEdge == nil {
            length = min(maximum, ShelfLayout.dividerLimit(screen: screen, padding: padding))
        }
    }

    mutating func advance(visible: Bool, remaining: CGFloat? = nil) -> Bool {
        if visible { low = length } else { high = length }
        guard high - low > 1 else { return false }
        if visible, let remaining, remaining > 0 {
            length = min(high - 1, low + ceil(remaining))
        } else {
            length = floor((low + high) / 2)
        }
        return true
    }
}
