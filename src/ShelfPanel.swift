import AppKit

@MainActor
final class ShelfPanel: NSObject {
    private let window = NSPanel(contentRect: .zero, styleMask: [.nonactivatingPanel, .borderless],
                                 backing: .buffered, defer: false)
    private var items = [MenuBarItem]()
    private var select: ((MenuBarItem) -> Void)?
    var isVisible: Bool { window.isVisible }

    override init() {
        super.init()
        window.title = "Menu Bar Shelf"
        window.isOpaque = false
        window.backgroundColor = .clear
        window.hasShadow = true
        window.level = .statusBar
        window.collectionBehavior = [.transient, .moveToActiveSpace, .fullScreenAuxiliary]
        window.isReleasedWhenClosed = false
    }

    func contains(_ point: CGPoint) -> Bool {
        isVisible && window.frame.insetBy(dx: -4, dy: -10).contains(point)
    }

    func hide() {
        window.orderOut(nil)
        items.removeAll()
        select = nil
    }

    @objc private func click(_ button: NSButton) {
        guard items.indices.contains(button.tag) else { return }
        select?(items[button.tag])
    }

    func show(_ entries: [MenuBarItem], images: [String: NSImage], message: String,
              anchor: CGRect, screen: NSScreen, select: @escaping (MenuBarItem) -> Void) {
        items = entries
        self.select = select
        let backdrop = NSVisualEffectView()
        backdrop.material = .popover
        backdrop.state = .active
        backdrop.wantsLayer = true
        backdrop.layer?.cornerRadius = 13
        backdrop.layer?.masksToBounds = true
        backdrop.layer?.borderWidth = 1
        backdrop.layer?.borderColor = NSColor.separatorColor.cgColor
        let scroll = NSScrollView()
        scroll.drawsBackground = false
        scroll.autohidesScrollers = true
        scroll.scrollerStyle = .overlay
        let row = NSView()
        row.setAccessibilityLabel("折りたたまれたメニューバー項目")
        var x: CGFloat = 0
        for (index, item) in items.enumerated() {
            let glyph = images[item.key]
            let icon = glyph ?? NSRunningApplication(processIdentifier: item.ownerPID)?.icon?.copy() as? NSImage
                ?? NSImage(systemSymbolName: "app", accessibilityDescription: nil) ?? NSImage()
            if glyph == nil { icon.size = NSSize(width: 20, height: 20) }
            let button = NSButton(image: icon, target: self, action: #selector(click(_:)))
            let width = min(168, max(36, icon.size.width + 6))
            button.isBordered = false
            button.imageScaling = .scaleProportionallyDown
            button.frame = NSRect(x: x, y: 2, width: width, height: 30)
            button.tag = index
            button.toolTip = item.name
            button.setAccessibilityLabel(item.name)
            row.addSubview(button)
            x += width
        }
        if items.isEmpty {
            let label = NSTextField(labelWithString: message)
            label.font = .systemFont(ofSize: 12)
            label.sizeToFit()
            label.setFrameOrigin(NSPoint(x: 6, y: (34 - label.frame.height) / 2))
            x = label.frame.width + 12
            row.addSubview(label)
        }
        row.frame = NSRect(x: 0, y: 0, width: x, height: 34)
        let frame = ShelfLayout.panelFrame(width: x + 16, anchor: anchor, visible: screen.visibleFrame)
        scroll.frame = NSRect(x: 8, y: 6, width: frame.width - 16, height: 34)
        scroll.documentView = row
        scroll.hasHorizontalScroller = x > frame.width - 16
        backdrop.addSubview(scroll)
        window.contentView = backdrop
        window.setFrame(frame, display: true)
        window.orderFrontRegardless()
    }
}
