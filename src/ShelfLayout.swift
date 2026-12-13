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
