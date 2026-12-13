import AppKit
import ApplicationServices
import CoreGraphics
import ScreenCaptureKit

@MainActor
final class MenuBarShelf: NSObject, NSApplicationDelegate {
    private let statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
    private let panel = NSPanel(
        contentRect: NSRect(x: 0, y: 0, width: 280, height: 46),
        styleMask: [.borderless, .nonactivatingPanel],
        backing: .buffered,
        defer: false
    )
    private let message = NSTextField(labelWithString: "")
    private let scroll = NSScrollView()
    private let canvas = NSView()
    private let itemRow = NSStackView()
    private var items: [MenuBarItem] = []
    private var glyphCache: [String: NSImage] = [:]
    private var currentRegion = CGRect.null
    private var overflowItem: MenuBarItem?
    private var hoverTracker: HoverTracker?
    private var pendingCapture: Task<Void, Never>?
    private var presentationGeneration = 0
    private var interaction = MenuBarInteraction()
    private var outsideClicks: Any?
    private var anchor = NSRect.zero
    private var hoverTargets: [NSRect] = []
    private var hoverTimer: Timer?
    private var lastAnchorRefresh: TimeInterval = 0
    private var settingsWindow: NSPanel?
    private var settingsStatus: NSTextField?
    private var managedApps = UserDefaults.standard.dictionary(forKey: "AppsInSeparateBar") as? [String: String] ?? [:]
    private var savedItems = UserDefaults.standard.data(forKey: "SeparateBarItems")
        .flatMap { try? JSONDecoder().decode([String: [MenuBarItemIdentity]].self, from: $0) } ?? [:]
    private var changing = false
    private var attempted = [String: pid_t]()
    private var lastConfig: Set<String>?
    private var restoringApp: MenuBarApp?
    private var finishingRestore = false
    private var restoreTimer: Timer?
    private var restoreClick: Any?
    private let check = CommandLine.arguments.contains("--check")
    private let checkHover = CommandLine.arguments.contains("--check-hover")

    func applicationDidFinishLaunching(_ notification: Notification) {
        configureStatusItem()
        configurePanel()
        resumeInterruptedRestore()
        if !check && !checkHover {
            syncSettings()
            Timer.scheduledTimer(withTimeInterval: 5, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated { self?.syncSettings() }
            }
        }

        if CommandLine.arguments.contains("--request-access") {
            requestAccessibility()
        }
        if check || checkHover {
            reportCheck("Launched; Accessibility: \(AXIsProcessTrusted()); Screen Capture: \(CGPreflightScreenCaptureAccess())")
        }
        if CommandLine.arguments.contains("--settings") {
            showSettings()
        }
        if check {
            // Use the same capture and presentation path without driving macOS input.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
                self.interaction.pin()
                self.showPanel(reason: "check")
            }
        } else {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.7) {
                self.refreshHoverTargets()
            }
            hoverTimer = Timer.scheduledTimer(withTimeInterval: 0.08, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated { self?.watchHover() }
            }
        }
    }

    private func configureStatusItem() {
        guard let button = statusItem.button else { return }
        statusItem.autosaveName = "PreviewTrigger"
        button.image = NSImage(
            systemSymbolName: "rectangle.split.3x1",
            accessibilityDescription: "メニューバーシェルフ"
        )
        button.toolTip = "メニューバーシェルフ"
        button.target = self
        button.action = #selector(statusItemPressed(_:))
        button.sendAction(on: [.leftMouseUp, .rightMouseUp])

        let tracker = HoverTracker { [weak self] in self?.watchHover() }
        let area = NSTrackingArea(
            rect: .zero,
            options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
            owner: tracker,
            userInfo: nil
        )
        button.addTrackingArea(area)
        hoverTracker = tracker
    }

    private func configurePanel() {
        panel.title = "メニューバーシェルフ"
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.level = .statusBar
        panel.collectionBehavior = [.transient, .moveToActiveSpace, .fullScreenAuxiliary]
        panel.isReleasedWhenClosed = false

        let backdrop = NSVisualEffectView()
        backdrop.material = .popover
        backdrop.state = .active
        backdrop.blendingMode = .behindWindow
        backdrop.wantsLayer = true
        backdrop.layer?.cornerRadius = 13
        backdrop.layer?.masksToBounds = true
        backdrop.layer?.borderWidth = 1
        backdrop.layer?.borderColor = NSColor.separatorColor.cgColor
        panel.contentView = backdrop

        message.font = .systemFont(ofSize: 12)
        message.textColor = .secondaryLabelColor
        message.translatesAutoresizingMaskIntoConstraints = false
        backdrop.addSubview(message)
        NSLayoutConstraint.activate([
            message.centerXAnchor.constraint(equalTo: backdrop.centerXAnchor),
            message.centerYAnchor.constraint(equalTo: backdrop.centerYAnchor),
        ])

        itemRow.orientation = .horizontal
        itemRow.spacing = 3
        itemRow.alignment = .centerY
        itemRow.setAccessibilityLabel("非表示のメニューバー項目")
        canvas.addSubview(itemRow)
        scroll.drawsBackground = false
        scroll.scrollerStyle = .overlay
        scroll.autohidesScrollers = true
        scroll.documentView = canvas
        scroll.translatesAutoresizingMaskIntoConstraints = false
        backdrop.addSubview(scroll)
        NSLayoutConstraint.activate([
            scroll.leadingAnchor.constraint(equalTo: backdrop.leadingAnchor, constant: 8),
            scroll.trailingAnchor.constraint(equalTo: backdrop.trailingAnchor, constant: -8),
            scroll.topAnchor.constraint(equalTo: backdrop.topAnchor, constant: 4),
            scroll.bottomAnchor.constraint(equalTo: backdrop.bottomAnchor, constant: -4),
        ])
    }

    @objc private func statusItemPressed(_ button: NSStatusBarButton) {
        if NSApp.currentEvent?.type == .rightMouseUp {
            let menu = NSMenu()
            let show = menu.addItem(withTitle: "非表示の項目を開く", action: #selector(showFromMenu), keyEquivalent: "")
            show.target = self
            let settings = menu.addItem(withTitle: "表示するアプリを設定…", action: #selector(showSettings), keyEquivalent: ",")
            settings.target = self
            let sync = menu.addItem(withTitle: "同期した設定を再適用", action: #selector(retrySync), keyEquivalent: "")
            sync.target = self
            if !AXIsProcessTrusted() {
                let allow = menu.addItem(withTitle: "アクセシビリティ設定を開く", action: #selector(requestAccessibility), keyEquivalent: "")
                allow.target = self
            }
            if !CGPreflightScreenCaptureAccess() {
                let allow = menu.addItem(withTitle: "画面収録設定を開く", action: #selector(requestScreenCapture), keyEquivalent: "")
                allow.target = self
            }
            let quit = menu.addItem(withTitle: "終了", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
            quit.target = NSApp
            menu.popUp(positioning: nil, at: NSPoint(x: 0, y: 0), in: button)
        } else {
            switch interaction.click(at: ProcessInfo.processInfo.systemUptime) {
            case .open: showPanel(reason: "click", reportErrors: true)
            case .pin:
                if checkHover { reportCheck("Panel pinned by click") }
            case .close: hidePanel()
            }
        }
    }

    @objc private func showFromMenu() {
        interaction.pin()
        showPanel(reason: "menu", reportErrors: true)
    }

    @objc private func requestAccessibility() {
        let prompt = kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String
        AXIsProcessTrustedWithOptions([prompt: true] as CFDictionary)
    }

    @objc private func requestScreenCapture() {
        CGRequestScreenCaptureAccess()
    }

    private func showPanel(reason: String, hoveredAnchor: CGRect? = nil, reportErrors: Bool = false) {
        guard !panel.isVisible, pendingCapture == nil else { return }
        let pointer = NSEvent.mouseLocation
        let screen = NSScreen.screens.first { $0.frame.contains(pointer) } ?? NSScreen.main
        guard let screen, let region = captureRegion(on: screen) else {
            interaction.dismiss(at: ProcessInfo.processInfo.systemUptime)
            reportError("表示中のメニューバーが見つかりません。", interactive: reportErrors)
            return
        }
        let canCapture = CGPreflightScreenCaptureAccess()
        if !canCapture && CommandLine.arguments.contains("--request-screen") {
            requestScreenCapture()
        }
        guard AXIsProcessTrusted() else {
            interaction.dismiss(at: ProcessInfo.processInfo.systemUptime)
            if CommandLine.arguments.contains("--request-screen") {
                return
            }
            reportError("非表示の項目を調べるにはアクセシビリティの許可が必要です。", interactive: reportErrors)
            return
        }

        let button = statusItem.button
        let buttonFrame = button.flatMap { $0.window?.convertToScreen($0.convert($0.bounds, to: nil)) }
        let menuBounds = NSRect(
            x: screen.frame.minX,
            y: screen.visibleFrame.maxY,
            width: screen.frame.width,
            height: screen.frame.maxY - screen.visibleFrame.maxY
        )
        if let hoveredAnchor {
            anchor = hoveredAnchor
        } else if let buttonFrame, menuBounds.intersects(buttonFrame) {
            anchor = buttonFrame
        } else {
            anchor = NSRect(x: min(pointer.x, screen.frame.maxX - 12),
                            y: screen.visibleFrame.maxY,
                            width: 20, height: menuBounds.height)
        }

        let generation = presentationGeneration
        let pid = ProcessInfo.processInfo.processIdentifier
        pendingCapture = Task { [weak self] in
            guard let self else { return }
            let scan = Task.detached { MenuBarItem.snapshot(in: region, excluding: pid) }
            let image = canCapture ? try? await SCScreenshotManager.captureImage(in: region) : nil
            let snapshot = await scan.value
            guard generation == self.presentationGeneration, !Task.isCancelled else { return }
            self.pendingCapture = nil
            if self.interaction.mode == .hover && !self.anchor.insetBy(dx: -8, dy: -12).contains(NSEvent.mouseLocation) {
                self.interaction.dismiss(at: ProcessInfo.processInfo.systemUptime)
                if self.checkHover { self.reportCheck("Stale hover presentation discarded") }
                return
            }
            self.present(snapshot, capture: image, from: region, on: screen, reason: reason)
        }
    }

    // Quartz screen coordinates start at the upper edge of the primary display.
    // Capture only the right side of the visible menu bar and keep it in memory.
    private func captureRegion(on screen: NSScreen) -> CGRect? {
        let menuHeight = screen.frame.maxY - screen.visibleFrame.maxY
        guard (18...48).contains(menuHeight),
              let displayNumber = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber else {
            return nil
        }
        let display = CGDisplayBounds(displayNumber.uint32Value)
        let rightAreaWidth = screen.auxiliaryTopRightArea?.width ?? screen.frame.width
        let width = min(720, rightAreaWidth - 12)
        guard width >= 80 else { return nil }
        return CGRect(x: display.maxX - width - 6, y: display.minY + 2,
                      width: width, height: menuHeight - 4).integral
    }

    private func present(_ snapshot: MenuBarSnapshot, capture: CGImage?, from region: CGRect, on screen: NSScreen, reason: String) {
        let contentWidth = updateItems(snapshot, capture: capture, region: region)
        if items.isEmpty && interaction.mode == .hover {
            interaction.dismiss(at: ProcessInfo.processInfo.systemUptime)
            if checkHover { reportCheck("Empty hover left closed") }
            return
        }
        let width = items.isEmpty ? 226 : min(contentWidth + 16, screen.visibleFrame.width - 12)
        message.isHidden = !items.isEmpty
        message.stringValue = "非表示の項目はありません"
        scroll.isHidden = items.isEmpty
        scroll.hasHorizontalScroller = contentWidth > width - 16
        scroll.contentView.scroll(to: .zero)
        let x = max(screen.visibleFrame.minX + 6,
                    min(anchor.midX - width / 2, screen.visibleFrame.maxX - width - 6))
        panel.setFrame(NSRect(x: x, y: screen.visibleFrame.maxY - 51, width: width, height: 46),
                       display: true)
        panel.orderFrontRegardless()
        observeOutsideClicks()

        if check || checkHover {
            reportCheck("Visible on the native bar: \(snapshot.visible.count); shown in the separate bar: \(items.count)")
            for item in snapshot.visible {
                reportCheck("Visible: \(item.name) [\(item.owner ?? "?")]")
            }
            for item in items {
                reportCheck("Hidden: \(item.name) [\(item.owner ?? "?")]")
            }
            reportCheck("Panel shown by \(reason): \(panel.isVisible)")
        }
        if check {
            DispatchQueue.main.asyncAfter(deadline: .now() + 130) {
                self.hidePanel()
                self.reportCheck("Panel dismissed: \(!self.panel.isVisible)")
                NSApp.terminate(nil)
            }
            return
        }

    }

    private func cacheGlyphs(for items: [MenuBarItem], capture: CGImage?, region: CGRect) {
        guard let capture, let glyphs = MenuBarGlyphs(capture: capture) else { return }
        let scaleX = CGFloat(capture.width) / region.width
        let scaleY = CGFloat(capture.height) / region.height
        for item in items {
            let frame = item.frame.intersection(region)
            guard !frame.isNull, frame.width >= 8, frame.height >= 8 else { continue }
            let pixels = CGRect(x: (frame.minX - region.minX) * scaleX,
                                y: (frame.minY - region.minY) * scaleY,
                                width: frame.width * scaleX, height: frame.height * scaleY).integral
            if let glyph = glyphs.image(in: pixels) {
                glyphCache[item.key] = NSImage(cgImage: glyph, size: frame.size)
            }
        }
    }

    private func updateItems(_ snapshot: MenuBarSnapshot, capture: CGImage?, region: CGRect) -> CGFloat {
        removeItems()
        currentRegion = region
        overflowItem = snapshot.overflow
        cacheGlyphs(for: snapshot.visible, capture: capture, region: region)
        var hiddenItems = snapshot.hidden
        for (id, name) in managedApps where !hiddenItems.contains(where: { $0.owner == id }) {
            let app = MenuBarApp(id: id, name: name)
            let live = MenuBarItem.items(for: id)
            if !live.isEmpty { hiddenItems.append(contentsOf: live) }
            else {
                let identities = savedItems[id] ?? [MenuBarItemIdentity(name: name, identifier: nil)]
                hiddenItems.append(contentsOf: identities.compactMap { MenuBarItem.placeholder(for: app, identity: $0) })
            }
        }
        let visibleItems = Dictionary(grouping: snapshot.visible, by: \.owner)
        hiddenItems.removeAll { item in
            visibleItems[item.owner]?.contains { item.identity.matches($0) } == true
        }
        let liveKeys = Set((snapshot.visible + hiddenItems).map(\.key))
        glyphCache = glyphCache.filter { liveKeys.contains($0.key) }
        var width: CGFloat = 0
        var added = Set<String>()
        for item in hiddenItems where added.insert(item.key).inserted {
            let appIcon = NSRunningApplication(processIdentifier: item.ownerPID)?.icon
            let icon = glyphCache[item.key] ?? appIcon.flatMap {
                $0.copy() as? NSImage
            } ?? NSImage(systemSymbolName: "ellipsis", accessibilityDescription: nil)
            guard let icon else { continue }
            if glyphCache[item.key] == nil { icon.size = NSSize(width: 19, height: 19) }
            let button = NSButton(image: icon, target: self, action: #selector(openItem(_:)))
            button.isBordered = false
            button.imageScaling = .scaleProportionallyDown
            let app = manageableApp(for: item)
            let label = item.name == app?.name ? app?.displayName ?? item.name : item.name
            button.toolTip = label
            button.setAccessibilityLabel(label)
            button.tag = items.count
            if let app {
                let menu = NSMenu()
                let show = menu.addItem(withTitle: "上に残す", action: #selector(showInNativeBar(_:)), keyEquivalent: "")
                show.target = self
                show.representedObject = app
                button.menu = menu
            }
            let buttonWidth = max(33, icon.size.width + 8)
            button.widthAnchor.constraint(equalToConstant: buttonWidth).isActive = true
            button.heightAnchor.constraint(equalToConstant: 32).isActive = true
            itemRow.addArrangedSubview(button)
            items.append(item)
            width += buttonWidth + itemRow.spacing
        }
        width = max(0, width - itemRow.spacing)
        canvas.setFrameSize(NSSize(width: width, height: 38))
        itemRow.frame = NSRect(x: 0, y: 3, width: width, height: 32)
        return width
    }

    @objc private func openItem(_ sender: NSButton) {
        guard items.indices.contains(sender.tag) else { return }
        let item = items[sender.tag]
        let overflow = overflowItem
        let region = currentRegion
        interaction.handOff(at: ProcessInfo.processInfo.systemUptime)
        hidePanel()
        let generation = presentationGeneration
        let result = item.openMenu()
        if check || checkHover {
            reportCheck("Menu action for \(item.name); hidden: true; result: \(result.rawValue)")
        }
        guard result != .success else { return }
        if let id = item.owner, managedApps[id] != nil {
            restoreForOpening(item, originalRegion: region)
        } else if let overflow, overflow.openMenu() == .success {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { [weak self] in
                guard let self, generation == self.presentationGeneration else { return }
                let result = MenuBarItem.overflowItem(matching: item, originalRegion: region)?.openMenu()
                if self.check || self.checkHover {
                    self.reportCheck("Overflow action for \(item.name): \(result?.rawValue.description ?? "not exposed")")
                }
            }
        } else {
            reportError("\(item.name)のメニューを開けませんでした。", interactive: true)
        }
    }

    private func manageableApp(for item: MenuBarItem) -> MenuBarApp? {
        guard let id = item.owner, !id.hasPrefix("com.apple."),
              id != Bundle.main.bundleIdentifier,
              let name = NSRunningApplication(processIdentifier: item.ownerPID)?.localizedName else { return nil }
        return MenuBarApp(id: id, name: name)
    }

    @objc private func showSettings() {
        guard AXIsProcessTrusted() else { requestAccessibility(); return }
        let screen = NSScreen.screens.first { $0.frame.contains(NSEvent.mouseLocation) } ?? NSScreen.main
        guard let screen, let region = captureRegion(on: screen) else { return }
        interaction.dismiss(at: ProcessInfo.processInfo.systemUptime)
        hidePanel()
        let pid = ProcessInfo.processInfo.processIdentifier
        Task {
            let scan = Task.detached { MenuBarItem.snapshot(in: region, excluding: pid) }
            let capture = CGPreflightScreenCaptureAccess() ? try? await SCScreenshotManager.captureImage(in: region) : nil
            let snapshot = await scan.value
            cacheGlyphs(for: snapshot.visible, capture: capture, region: region)
            var rows = Dictionary(uniqueKeysWithValues: managedApps.map { ($0.key, MenuBarApp(id: $0.key, name: $0.value)) })
            var icons: [String: NSImage] = [:]
            for item in snapshot.visible + snapshot.hidden {
                guard let app = manageableApp(for: item) else { continue }
                rows[app.id] = app
                if icons[app.id] == nil { icons[app.id] = glyphCache[item.key] }
            }
            if check || checkHover {
                for item in snapshot.visible {
                    reportCheck("Settings native item: \(item.name) [\(item.owner ?? "?")]; glyph: \(glyphCache[item.key] != nil)")
                }
            }
            presentSettings(rows.values.sorted { $0.displayName.localizedStandardCompare($1.displayName) == .orderedAscending },
                            icons: icons)
        }
    }

    private func presentSettings(_ entries: [MenuBarApp], icons: [String: NSImage]) {
        settingsWindow?.close()
        let width: CGFloat = 420
        let listHeight = min(380, max(42, CGFloat(entries.count) * 34))
        let panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: width, height: listHeight + 74),
                            styleMask: [.titled, .closable], backing: .buffered, defer: false)
        panel.title = "メニューバーの表示設定"
        panel.isReleasedWhenClosed = false
        panel.hidesOnDeactivate = false
        let rows = NSView(frame: NSRect(x: 0, y: 0, width: width - 36, height: CGFloat(entries.count) * 34))
        for (index, app) in entries.enumerated() {
            let y = CGFloat(entries.count - index - 1) * 34
            let icon = NSImageView(frame: NSRect(x: 3, y: y + 6, width: 23, height: 22))
            icon.imageScaling = .scaleProportionallyDown
            icon.image = icons[app.id] ?? NSRunningApplication.runningApplications(withBundleIdentifier: app.id).first?.icon
            icon.setAccessibilityElement(false)
            rows.addSubview(icon)
            let title = NSTextField(labelWithString: app.displayName)
            title.lineBreakMode = .byTruncatingTail
            title.frame = NSRect(x: 34, y: y + 8, width: width - 211, height: 19)
            rows.addSubview(title)
            let choice = NSPopUpButton(frame: NSRect(x: width - 172, y: y + 3, width: 130, height: 28), pullsDown: false)
            choice.addItems(withTitles: ["上に残す", "別バーに移す"])
            choice.selectItem(at: managedApps[app.id] == nil ? 0 : 1)
            for item in choice.itemArray { item.representedObject = app }
            choice.target = self
            choice.action = #selector(visibilityChanged(_:))
            choice.setAccessibilityLabel("\(app.displayName)の表示先")
            rows.addSubview(choice)
        }
        let list = NSScrollView(frame: NSRect(x: 16, y: 52, width: width - 32, height: listHeight))
        list.drawsBackground = false
        list.hasVerticalScroller = rows.frame.height > listHeight
        list.autohidesScrollers = true
        list.documentView = rows
        list.contentView.scroll(to: CGPoint(x: 0, y: max(0, rows.frame.height - listHeight)))
        let status = NSTextField(wrappingLabelWithString: "上に残す項目も、メニューバーの空きが少ない場合はmacOSが折りたたみます。")
        status.textColor = .secondaryLabelColor
        status.font = .systemFont(ofSize: 11)
        status.frame = NSRect(x: 18, y: 10, width: width - 36, height: 33)
        panel.contentView?.addSubview(list)
        panel.contentView?.addSubview(status)
        settingsStatus = status
        settingsWindow = panel
        panel.center()
        NSApp.activate()
        panel.makeKeyAndOrderFront(nil)
    }

    @objc private func visibilityChanged(_ sender: NSPopUpButton) {
        guard let app = sender.selectedItem?.representedObject as? MenuBarApp else { return }
        let shown = sender.indexOfSelectedItem == 0
        sender.isEnabled = false
        changeVisibility(shown, for: app) { [weak self, weak sender] in
            sender?.selectItem(at: self?.managedApps[app.id] == nil ? 0 : 1)
            sender?.isEnabled = true
        }
    }

    @objc private func showInNativeBar(_ sender: NSMenuItem) {
        guard let app = sender.representedObject as? MenuBarApp else { return }
        interaction.dismiss(at: ProcessInfo.processInfo.systemUptime)
        hidePanel()
        changeVisibility(true, for: app)
    }

    // Apply only differences on this Mac. A missing application is retried
    // when it launches. Never toggle controls while a menu is being restored.
    private func syncSettings() {
        guard !changing, restoringApp == nil, !panel.isVisible,
              settingsWindow?.isVisible != true, AXIsProcessTrusted(),
              let desired = try? ShelfSettings.load() else { return }
        if desired != lastConfig {
            attempted.removeAll()
            lastConfig = desired
        }
        let changes = desired.symmetricDifference(managedApps.keys)
        for id in changes.sorted() {
            guard let running = NSRunningApplication.runningApplications(withBundleIdentifier: id).first,
                  let name = running.localizedName, attempted[id] != running.processIdentifier else { continue }
            attempted[id] = running.processIdentifier
            changeVisibility(!desired.contains(id), for: MenuBarApp(id: id, name: name), incoming: true)
            return
        }
    }

    @objc private func retrySync() {
        attempted.removeAll()
        syncSettings()
    }

    private func changeVisibility(_ shown: Bool, for app: MenuBarApp, incoming: Bool = false,
                                  completion: (() -> Void)? = nil) {
        guard !changing else { completion?(); return }
        changing = true
        Task {
            defer {
                changing = false
                completion?()
                if settingsWindow?.isVisible == true {
                    NSApp.activate()
                    settingsWindow?.makeKeyAndOrderFront(nil)
                }
            }
            do {
                if restoringApp?.id == app.id {
                    settingsStatus?.stringValue = "開いたメニューを閉じてから、表示先を切り替えてください。"
                    return
                }
                settingsStatus?.stringValue = "\(app.displayName)の表示を切り替えています…"
                if !incoming && FileManager.default.fileExists(atPath: ShelfSettings.url.path) {
                    _ = try ShelfSettings.load()
                }
                let discovered = shown ? [] : await Task.detached { MenuBarItem.items(for: app.id) }.value
                if shown {
                    try await MenuBarVisibility.setShown(true, for: app)
                } else {
                    try await hideInNativeBar(app)
                }
                managedApps[app.id] = shown ? nil : app.name
                if shown {
                    savedItems[app.id] = nil
                } else if !discovered.isEmpty {
                    var seen = Set<String>()
                    savedItems[app.id] = discovered.map(\.identity).filter { seen.insert($0.name).inserted }
                }
                UserDefaults.standard.set(managedApps, forKey: "AppsInSeparateBar")
                UserDefaults.standard.set(try? JSONEncoder().encode(savedItems), forKey: "SeparateBarItems")
                if !incoming {
                    var ids = Set(managedApps.keys)
                    if FileManager.default.fileExists(atPath: ShelfSettings.url.path) {
                        ids = try ShelfSettings.load()
                        if shown { ids.remove(app.id) } else { ids.insert(app.id) }
                    }
                    try ShelfSettings.save(ids)
                }
                settingsStatus?.stringValue = shown ? "\(app.displayName)をメニューバーに戻しました。" : "\(app.displayName)を別バーに移しました。"
            } catch {
                if incoming {
                    statusItem.button?.toolTip = "同期できませんでした。右クリックで再試行できます。"
                    return
                }
                settingsStatus?.stringValue = error.localizedDescription
                if settingsWindow?.isVisible != true { reportError(error.localizedDescription, interactive: true) }
            }
        }
    }

    private func hideInNativeBar(_ app: MenuBarApp) async throws {
        let regions = NSScreen.screens.compactMap(captureRegion(on:))
        let previous = try await MenuBarVisibility.setShown(false, for: app)
        for _ in 0..<8 {
            try await Task.sleep(for: .milliseconds(150))
            if await Task.detached(operation: { !MenuBarItem.isVisible(app.id, in: regions) }).value {
                return
            }
        }
        do {
            if previous { try await MenuBarVisibility.setShown(true, for: app) }
        } catch {
            throw MenuBarVisibility.Failure.rollbackFailed
        }
        throw MenuBarVisibility.Failure.itemStillVisible
    }

    private func restoreForOpening(_ item: MenuBarItem, originalRegion: CGRect) {
        guard let id = item.owner, let name = managedApps[id], restoringApp == nil else { return }
        let app = MenuBarApp(id: id, name: name)
        let identity = item.identity
        let allowFirst = item.actions.isEmpty && savedItems[id] == nil
        restoringApp = app
        UserDefaults.standard.set(id, forKey: "TemporarilyShownApp")
        Task {
            do {
                try await MenuBarVisibility.setShown(true, for: app)
                for _ in 0..<12 {
                    try await Task.sleep(for: .milliseconds(125))
                    let refreshed = await Task.detached { MenuBarItem.items(for: id) }.value
                    let matches = refreshed.filter(identity.matches)
                    let targets = matches.isEmpty && allowFirst ? Array(refreshed.prefix(1)) : matches
                    if targets.contains(where: { $0.openMenu() == .success }) {
                        if check || checkHover { reportCheck("Opened temporarily shown item: \(item.name)") }
                        scheduleRestore()
                        return
                    }
                    if let target = targets.first, !originalRegion.isNull {
                        let pid = ProcessInfo.processInfo.processIdentifier
                        let snapshot = await Task.detached {
                            MenuBarItem.snapshot(in: originalRegion, excluding: pid)
                        }.value
                        if snapshot.overflow?.openMenu() == .success {
                            try await Task.sleep(for: .milliseconds(350))
                            if MenuBarItem.overflowItem(matching: target, originalRegion: originalRegion)?.openMenu() == .success {
                                if check || checkHover { reportCheck("Opened temporarily shown item through overflow: \(item.name)") }
                                scheduleRestore()
                                return
                            }
                        }
                    }
                }
            } catch {
                if check || checkHover { reportCheck(error.localizedDescription) }
            }
            await finishRestore()
            reportError("\(name)のメニューを開けませんでした。", interactive: true)
        }
    }

    private func scheduleRestore() {
        restoreClick = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in
            Task { @MainActor in
                self?.cancelScheduledRestore()
                try? await Task.sleep(for: .milliseconds(400))
                await self?.finishRestore()
            }
        }
        restoreTimer = Timer.scheduledTimer(withTimeInterval: 20, repeats: false) { [weak self] _ in
            Task { @MainActor in await self?.finishRestore() }
        }
    }

    private func cancelScheduledRestore() {
        restoreTimer?.invalidate()
        restoreTimer = nil
        if let restoreClick { NSEvent.removeMonitor(restoreClick) }
        restoreClick = nil
    }

    private func finishRestore() async {
        guard let app = restoringApp, !finishingRestore else { return }
        finishingRestore = true
        defer { finishingRestore = false }
        cancelScheduledRestore()
        do {
            try await MenuBarVisibility.setShown(false, for: app)
            clearRestore()
            if check || checkHover { reportCheck("Returned to separate bar: \(app.name)") }
        } catch {
            clearRestore(keepRecovery: true)
            reportError("\(app.name)を別バーに戻せませんでした。表示先を選び直してください。", interactive: true)
        }
    }

    private func clearRestore(keepRecovery: Bool = false) {
        cancelScheduledRestore()
        restoringApp = nil
        if !keepRecovery { UserDefaults.standard.removeObject(forKey: "TemporarilyShownApp") }
    }

    private func resumeInterruptedRestore() {
        guard let id = UserDefaults.standard.string(forKey: "TemporarilyShownApp"),
              let name = managedApps[id], AXIsProcessTrusted() else { return }
        restoringApp = MenuBarApp(id: id, name: name)
        Task { await finishRestore() }
    }

    private func removeItems() {
        for view in itemRow.arrangedSubviews {
            itemRow.removeArrangedSubview(view)
            view.removeFromSuperview()
        }
        items.removeAll()
    }

    private func observeOutsideClicks() {
        guard outsideClicks == nil else { return }
        outsideClicks = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown]) {
            [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.panel.isVisible else { return }
                let point = NSEvent.mouseLocation
                guard !self.panel.frame.contains(point), !self.anchor.contains(point) else { return }
                self.interaction.dismiss(at: ProcessInfo.processInfo.systemUptime)
                self.hidePanel()
            }
        }
    }

    private func refreshHoverTargets() {
        lastAnchorRefresh = ProcessInfo.processInfo.systemUptime
        let frames = MenuBarItem.triggerFrames(for: ProcessInfo.processInfo.processIdentifier)
        hoverTargets = NSScreen.screens.flatMap { screen -> [CGRect] in
            guard let number = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber else {
                return []
            }
            let display = CGDisplayBounds(number.uint32Value)
            return frames.filter { display.contains(CGPoint(x: $0.midX, y: $0.midY)) }
                .map { frame in
                    CGRect(x: screen.frame.minX + frame.minX - display.minX,
                           y: screen.frame.maxY - (frame.maxY - display.minY),
                           width: frame.width, height: frame.height)
                }
                .filter { $0.midY >= screen.visibleFrame.maxY && $0.width <= 120 }
        }
        if hoverTargets.isEmpty, !AXIsProcessTrusted(),
           let button = statusItem.button,
           let frame = button.window?.convertToScreen(button.convert(button.bounds, to: nil)),
           NSScreen.screens.contains(where: { $0.frame.contains(CGPoint(x: frame.midX, y: frame.midY)) &&
               frame.midY >= $0.visibleFrame.maxY }) {
            hoverTargets = [frame]
        }
        if checkHover {
            reportCheck("Hover targets: \(hoverTargets.map(NSStringFromRect).joined(separator: ", "))")
        }
    }

    private func watchHover() {
        let pointer = NSEvent.mouseLocation
        let now = ProcessInfo.processInfo.systemUptime
        let atMenuBar = NSScreen.screens.contains { $0.frame.contains(pointer) && pointer.y >= $0.frame.maxY - 48 }
        if atMenuBar && interaction.mode == .closed && now - lastAnchorRefresh >= 1.2 {
            refreshHoverTargets()
        }
        let target = hoverTargets.first { $0.insetBy(dx: -2, dy: -1).contains(pointer) }
        let nearAnchor = interaction.mode != .closed && anchor.insetBy(dx: -5, dy: -10).contains(pointer)
        let inPanel = panel.isVisible && panel.frame.insetBy(dx: -4, dy: -10).contains(pointer)
        switch interaction.pointer(onTrigger: target != nil || nearAnchor, inPanel: inPanel,
                                   buttonDown: NSEvent.pressedMouseButtons != 0, now: now) {
        case .open: showPanel(reason: "hover", hoveredAnchor: target)
        case .close:
            hidePanel()
            if checkHover { reportCheck("Panel automatically closed: \(!panel.isVisible)") }
        default: break
        }
    }

    private func hidePanel() {
        presentationGeneration += 1
        pendingCapture?.cancel()
        pendingCapture = nil
        if let outsideClicks {
            NSEvent.removeMonitor(outsideClicks)
            self.outsideClicks = nil
        }
        panel.orderOut(nil)
        removeItems()
    }

    private func reportError(_ message: String, interactive: Bool) {
        if check {
            reportCheck(message)
            exit(1)
        }
        statusItem.button?.toolTip = message
        if interactive {
            let alert = NSAlert()
            alert.messageText = message
            alert.runModal()
        }
    }

    private func reportCheck(_ message: String) {
        let directory = URL.cachesDirectory.appendingPathComponent(Bundle.main.bundleIdentifier ?? "local.macos.MenuBarShelf",
                                                                  isDirectory: true)
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let log = directory.appendingPathComponent("verification.log")
        let data = Data((message + "\n").utf8)
        if let handle = try? FileHandle(forWritingTo: log) {
            _ = try? handle.seekToEnd()
            try? handle.write(contentsOf: data)
            try? handle.close()
        } else {
            try? data.write(to: log, options: .atomic)
        }
        print(message)
        fflush(stdout)
    }
}

@MainActor
private final class HoverTracker: NSResponder {
    private let onHover: () -> Void

    init(onHover: @escaping () -> Void) {
        self.onHover = onHover
        super.init()
    }

    required init?(coder: NSCoder) { nil }

    override func mouseEntered(with event: NSEvent) { onHover() }
}

@main
struct MenuBarShelfApp {
    @MainActor
    static func main() {
        let app = NSApplication.shared
        let delegate = MenuBarShelf()
        app.setActivationPolicy(.accessory)
        app.delegate = delegate
        withExtendedLifetime(delegate) { app.run() }
    }
}
