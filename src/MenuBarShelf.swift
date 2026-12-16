import AppKit
import ApplicationServices
import ScreenCaptureKit

@main @MainActor
final class MenuBarShelf: NSObject, NSApplicationDelegate {
    private let trigger = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
    private let divider = NSStatusBar.system.statusItem(withLength: ShelfLayout.expanded)
    private let spacer = NSStatusBar.system.statusItem(withLength: ShelfLayout.expanded)
    private let panel = ShelfPanel()
    private let check = CommandLine.arguments.contains("--check")
    private var cache = [String: NSImage]()
    private var order = [String: Int]()
    private var waitingForDesktop = false
    private var folded = false
    private var adjusting = false
    private let foldIcon = NSImage(systemSymbolName: "chevron.left", accessibilityDescription: "折りたたむ")
    private let highlightedFoldIcon = NSImage(systemSymbolName: "chevron.left.circle.fill", accessibilityDescription: "折りたたむ")
    private var generation = 0
    private var interaction = MenuBarInteraction()
    private var outside: Any?
    private var lastEdge: CGFloat?
    private var layoutChangedAt: TimeInterval?
    private var now: TimeInterval { ProcessInfo.processInfo.systemUptime }

    static func main() {
        let app = NSApplication.shared
        let delegate = MenuBarShelf()
        app.setActivationPolicy(.accessory)
        app.delegate = delegate
        withExtendedLifetime(delegate) { app.run() }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        if check {
            Task {
                try? await Task.sleep(for: .milliseconds(700))
                print("accessibility=\(AXIsProcessTrusted()) capture=\(CGPreflightScreenCaptureAccess())")
                if let screen = trigger.button?.window?.screen {
                    let snapshot = await scan(screen)
                    print("visible=\(snapshot.visible.count) hidden=\(snapshot.hidden.count)")
                }
                fflush(stdout)
                NSApp.terminate(nil)
            }
            return
        }
        trigger.autosaveName = "PreviewTrigger"
        divider.autosaveName = "ShelfBoundary"
        spacer.autosaveName = "ShelfSpacer"
        spacer.isVisible = false
        spacer.button?.setAccessibilityLabel("補助スペーサー")
        trigger.button?.target = self
        trigger.button?.action = #selector(press)
        trigger.button?.sendAction(on: [.leftMouseUp, .rightMouseUp])
        divider.button?.target = self
        divider.button?.action = #selector(toggle)
        updateButtons()

        let timer = Timer.scheduledTimer(withTimeInterval: 0.1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
        timer.tolerance = 0.025
        outside = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.interaction.mode != .closed else { return }
                self.dismiss()
            }
        }
        NotificationCenter.default.addObserver(self, selector: #selector(screenChanged),
            name: NSApplication.didChangeScreenParametersNotification, object: nil)
        if UserDefaults.standard.bool(forKey: "ShelfFolded") {
            Task {
                try? await Task.sleep(for: .seconds(1))
                if !folded && generation == 0 && AXIsProcessTrusted() { await fold() }
            }
        }
    }

    private func updateButtons() {
        divider.button?.image = folded ? nil : foldIcon
        divider.button?.toolTip = folded ? nil : "左側のアイコンを折りたたむ"
        divider.button?.setAccessibilityLabel(folded ? "別バーの境界" : "左側のアイコンを折りたたむ")
        trigger.button?.image = NSImage(systemSymbolName: folded ? "rectangle.stack.fill" : "rectangle.stack",
                                        accessibilityDescription: "Menu Bar Shelf")
        trigger.button?.toolTip = folded ? "クリックで別バーを開閉 ・ 右クリックで展開して並べ替え" : "「‹」で折りたたむ ・ 右クリックで設定"
    }

    @objc private func press() {
        guard !adjusting else { return }
        if NSApp.currentEvent?.type == .rightMouseUp, let button = trigger.button {
            dismiss()
            let menu = NSMenu()
            func add(_ title: String, _ action: Selector) {
                menu.addItem(withTitle: title, action: action, keyEquivalent: "").target = self
            }
            add(folded ? "展開して並べ替える" : "左側のアイコンを折りたたむ", #selector(toggle))
            menu.addItem(.separator())
            menu.addItem(withTitle: "⌘ドラッグで「‹」の左に移動", action: nil, keyEquivalent: "")
            add("メニューバー設定を開く…", #selector(menuBarSettings))
            if !AXIsProcessTrusted() { add("アクセシビリティを許可…", #selector(accessibility)) }
            if !CGPreflightScreenCaptureAccess() { add("画面収録を許可…", #selector(capture)) }
            menu.addItem(.separator())
            menu.addItem(withTitle: "Menu Bar Shelf を終了", action: #selector(NSApplication.terminate(_:)),
                         keyEquivalent: "q").target = NSApp
            menu.popUp(positioning: nil, at: .zero, in: button)
            return
        }
        switch interaction.click(at: now) {
        case .open: show()
        case .close: dismiss()
        case .pin: break
        }
    }

    @objc private func menuBarSettings() {
        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.ControlCenter-Settings.extension")!)
    }

    @objc private func accessibility() {
        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")!)
    }

    @objc private func capture() {
        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture")!)
    }

    // No AX scans, screenshots or process enumeration on the idle path.
    private func tick() {
        guard !adjusting, let win = trigger.button?.window else { return }
        if waitingForDesktop {
            guard let front = NSWorkspace.shared.frontmostApplication,
                  front.bundleIdentifier != "com.apple.loginwindow" else { return }
            waitingForDesktop = false
            screenChanged()
            return
        }
        let down = NSEvent.pressedMouseButtons != 0
        if folded, let boundary = divider.button?.window, let lastEdge,
           abs(boundary.frame.maxX - lastEdge) > 1, !down, !panel.isVisible {
            if let changed = layoutChangedAt {
                if now - changed > 0.6 { screenChanged() }
            } else { layoutChangedAt = now }
            return
        }
        layoutChangedAt = nil
        let point = NSEvent.mouseLocation
        if !folded, let button = divider.button, let window = button.window {
            let hovered = !down && window.occlusionState.contains(.visible) && window.frame.contains(point)
            let icon = hovered ? highlightedFoldIcon : foldIcon
            if button.image !== icon { button.image = icon }
        }
        let over = win.occlusionState.contains(.visible) && win.frame.insetBy(dx: 0, dy: -6).contains(point)
        switch interaction.pointer(onTrigger: over, inPanel: panel.contains(point), buttonDown: down, now: now) {
        case .open: show()
        case .close: dismiss()
        default: break
        }
    }

    private func dismiss() {
        generation += 1
        interaction.dismiss(at: now)
        panel.hide()
    }

    private func expand() {
        dismiss()
        waitingForDesktop = false
        folded = false
        cache.removeAll()
        order.removeAll()
        lastEdge = nil
        layoutChangedAt = nil
        divider.length = ShelfLayout.expanded
        spacer.isVisible = false
        updateButtons()
    }

    @objc private func screenChanged() {
        let restore = UserDefaults.standard.bool(forKey: "ShelfFolded")
        expand()
        let g = generation
        if restore {
            Task {
                try? await Task.sleep(for: .milliseconds(800))
                while generation == g && adjusting {
                    try? await Task.sleep(for: .milliseconds(100))
                }
                if generation == g && UserDefaults.standard.bool(forKey: "ShelfFolded") { await fold() }
            }
        }
    }

    @objc private func toggle() {
        guard !adjusting else { return }
        if folded {
            expand()
            UserDefaults.standard.set(false, forKey: "ShelfFolded")
        } else {
            Task { await fold() }
        }
    }

    private func display(_ screen: NSScreen) -> CGRect {
        let id = (screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value
        return CGDisplayBounds(id ?? CGMainDisplayID())
    }

    private func scan(_ screen: NSScreen, saveIcons: Bool = false, includeExtras: Bool = true) async -> MenuBarSnapshot {
        let bounds = display(screen)
        let width = screen.auxiliaryTopRightArea?.width ?? bounds.width
        let height = min(48, max(NSStatusBar.system.thickness, screen.frame.maxY - screen.visibleFrame.maxY))
        let area = CGRect(x: bounds.maxX - width, y: bounds.minY, width: width, height: height)
        let pid = ProcessInfo.processInfo.processIdentifier
        let task = Task.detached {
            MenuBarItem.snapshot(in: area, excluding: pid, display: bounds, includeExtras: includeExtras && !saveIcons)
        }
        // A locked or changing display can return neither image nor error.
        // The imported async overload traps in that case.
        var capture: CGImage?
        if saveIcons && CGPreflightScreenCaptureAccess() {
            capture = await withCheckedContinuation { continuation in
                SCScreenshotManager.captureImage(in: area) { image, _ in
                    continuation.resume(returning: image)
                }
            }
        }
        let result = await task.value
        if saveIcons {
            cache.removeAll()
            if let capture, let glyphs = MenuBarGlyphs(capture: capture) {
                let scale = CGAffineTransform(scaleX: CGFloat(capture.width) / width, y: CGFloat(capture.height) / height)
                for item in result.visible where !(item.owner?.hasPrefix("com.apple.") ?? true) {
                    let rect = item.frame.intersection(area)
                    guard !rect.isEmpty else { continue }
                    let pixels = rect.offsetBy(dx: -area.minX, dy: -area.minY).applying(scale)
                    if let icon = glyphs.image(in: pixels) {
                        cache[item.key] = NSImage(cgImage: icon, size: rect.size)
                    }
                }
            }
        }
        return result
    }

    private func fold() async {
        guard !adjusting, !folded else { return }
        if NSWorkspace.shared.frontmostApplication?.bundleIdentifier == "com.apple.loginwindow" {
            waitingForDesktop = true
            return
        }
        adjusting = true
        defer { adjusting = false }
        dismiss()
        guard AXIsProcessTrusted() else {
            hint("右クリックでアクセシビリティを許可してください")
            return
        }
        guard let win = divider.button?.window, let screen = win.screen,
              let anchor = trigger.button?.window, win.occlusionState.contains(.visible),
              win.frame.maxX <= anchor.frame.minX + 1 else {
            hint("⌘ドラッグで「‹」を Shelf ボタンのすぐ左に置いてください")
            return
        }
        // The placement marker may still be visible after the user moved it.
        if spacer.isVisible {
            spacer.isVisible = false
            let placement = generation
            try? await Task.sleep(for: .milliseconds(250))
            guard generation == placement else { return }
        }
        let padding = win.frame.width - divider.length
        guard var search = FoldSearch(rightEdge: win.frame.maxX, screen: screen.frame, padding: padding,
                                      notchEdge: screen.auxiliaryTopRightArea?.minX) else {
            hint("空きが足りません。⌘ドラッグで「‹」と Shelf を右に移動してください")
            return
        }
        let g = generation
        let before = await scan(screen, saveIcons: true)
        guard generation == g else { return }
        for (index, item) in before.visible.enumerated() { order[item.key] = index }
        folded = true
        updateButtons()
        let limit = ShelfLayout.dividerLimit(screen: screen.frame, padding: padding)
        var settling = Duration.milliseconds(650)
        while true {
            let widths = ShelfLayout.spacers(length: search.length, limit: limit, padding: padding)
            if let extra = widths.extra {
                spacer.button?.title = ""
                spacer.length = extra
            }
            spacer.isVisible = widths.extra != nil
            divider.length = widths.divider
            try? await Task.sleep(for: settling)
            settling = .milliseconds(250)
            guard generation == g else { return }
            if widths.extra != nil, let second = spacer.button?.window,
               second.frame.maxX <= win.frame.minX || second.frame.minX >= anchor.frame.maxX {
                expand()
                spacer.length = NSStatusItem.squareLength
                spacer.button?.title = "＋"
                spacer.isVisible = true
                hint("⌘ドラッグで「＋」を「‹」のすぐ右に置き、もう一度折りたたんでください")
                return
            }
            // A displaced spacer can keep its old origin even after disappearing.
            let visible = win.occlusionState.contains(.visible) && anchor.occlusionState.contains(.visible)
                && win.frame.maxX <= anchor.frame.minX + 1
            var remaining: CGFloat?
            if visible {
                let snapshot = await scan(screen, includeExtras: false)
                guard generation == g else { return }
                let edge = display(screen).minX + win.frame.minX - screen.frame.minX
                if let overflow = snapshot.overflow {
                    let gap = edge - overflow.frame.maxX
                    if gap >= 0 && !snapshot.visible.contains(where: {
                        $0.frame.midX > overflow.frame.maxX && $0.frame.midX < edge
                    }) {
                        lastEdge = win.frame.maxX
                        UserDefaults.standard.set(true, forKey: "ShelfFolded")
                        return
                    }
                    remaining = gap
                }
            }
            guard search.advance(visible: visible, remaining: remaining) else { break }
        }
        expand()
        hint("折りたためませんでした。⌘ドラッグで「‹」の左に項目を置いてください")
    }

    private func hint(_ message: String) {
        trigger.button?.toolTip = message
        guard let win = trigger.button?.window, let screen = win.screen else { return }
        interaction.pin()
        panel.show([], images: [:], message: message, anchor: win.frame, screen: screen) { _ in }
        let g = generation
        Task {
            try? await Task.sleep(for: .seconds(4))
            if generation == g { dismiss() }
        }
    }

    private func show() {
        let g = generation
        Task { [self] in
            guard let win = trigger.button?.window, let screen = win.screen else { return }
            let snapshot = await scan(screen)
            guard generation == g else { return }
            let boundary = folded ? divider.button?.window.map {
                display(screen).minX + $0.frame.maxX - screen.frame.minX
            } : nil
            let items = snapshot.shelfItems(boundary: boundary).sorted {
                (order[$0.key] ?? .max) < (order[$1.key] ?? .max)
            }
            if items.isEmpty && interaction.mode == .hover { dismiss(); return }
            let message = AXIsProcessTrusted()
                ? "⌘ドラッグで「‹」の左に移動し、「‹」をクリック"
                : "右クリックでアクセシビリティを許可してください"
            panel.show(items, images: cache, message: message, anchor: win.frame, screen: screen) { [weak self] item in
                self?.open(item)
            }
        }
    }

    private func open(_ item: MenuBarItem) {
        dismiss()
        interaction.handOff(at: now)
        let g = generation
        Task {
            let result = await Task.detached { item.openMenu() }.value
            // A tracking menu can block the AX reply despite opening successfully.
            guard generation == g, !MenuBarItem.stopAfter(result) else { return }
            expand()
            hint("メニューを開けないため展開しました。上のアイコンをクリックしてください")
        }
    }
}
