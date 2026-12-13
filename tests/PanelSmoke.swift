import AppKit

@main @MainActor
struct PanelSmoke {
    static func main() {
        let application = NSApplication.shared
        application.setActivationPolicy(.accessory)
        let screen = NSScreen.main!
        let panel = ShelfPanel()
        let anchor = CGRect(x: screen.frame.midX, y: screen.visibleFrame.maxY, width: 36, height: 32)
        let item = MenuBarItem(element: AXUIElementCreateApplication(getpid()), frame: anchor,
                               name: "Menu test", owner: "org.example.test", ownerPID: getpid(),
                               identifier: "one", explicitlyHidden: false, actions: [])
        var clicks = 0
        panel.show([item], images: [:], message: "", anchor: anchor, screen: screen) { entry in
            precondition(entry.key == item.key)
            panel.hide()
            clicks += 1
        }
        let window = application.windows.first { $0.title == "Menu Bar Shelf" }!
        precondition(panel.isVisible && screen.visibleFrame.contains(window.frame))
        let scroll = window.contentView!.subviews.compactMap { $0 as? NSScrollView }.first!
        let button = scroll.documentView!.subviews.first as! NSButton
        precondition(button.toolTip == item.name)
        button.performClick(nil)
        precondition(clicks == 1 && !panel.isVisible)
        panel.show([], images: [:], message: "No items", anchor: anchor, screen: screen) { _ in fatalError() }
        precondition(panel.isVisible)
        panel.hide()
        print("AppKit panel, button dispatch, dismissal and empty state passed")
    }
}
