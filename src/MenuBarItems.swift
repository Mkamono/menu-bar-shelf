import AppKit
import ApplicationServices

struct MenuBarSnapshot: Sendable {
    var visible: [MenuBarItem] = []
    var hidden: [MenuBarItem] = []
    var overflow: MenuBarItem?

    // A disabled status item can still have a frame in MenuBarAgent.
    func shelfItems(applied: Set<String>) -> [MenuBarItem] {
        var result = hidden
        for item in visible where applied.contains(item.owner ?? "") {
            if !result.contains(where: { $0.ownerPID == item.ownerPID && $0.identity.matches(item) }) {
                result.append(item)
            }
        }
        return result
    }
}

struct MenuBarItemIdentity: Codable, Hashable {
    let name: String
    let identifier: String?

    static func loadApplied(from defaults: UserDefaults = .standard) -> [String: [Self]] {
        let items = defaults.data(forKey: "SeparateBarItems")
            .flatMap { try? JSONDecoder().decode([String: [Self]].self, from: $0) } ?? [:]
        guard let legacy = defaults.dictionary(forKey: "AppsInSeparateBar") else { return items }
        var migrated = [String: [Self]]()
        for id in legacy.keys where ShelfSettings.valid(id) { migrated[id] = items[id] ?? [] }
        if let data = try? JSONEncoder().encode(migrated) {
            defaults.set(data, forKey: "SeparateBarItems")
            defaults.removeObject(forKey: "AppsInSeparateBar")
        }
        return migrated
    }

    func matches(_ item: MenuBarItem) -> Bool {
        if let identifier, identifier == item.identifier { return true }
        return name == item.name
    }
}

// The accessibility reference represents a remote element. Scanning and
// actuation happen in separate phases and do not mutate the reference.
struct MenuBarItem: @unchecked Sendable {
    let element: AXUIElement
    let frame: CGRect
    let name: String
    let owner: String?
    let ownerPID: pid_t
    let identifier: String?
    let explicitlyHidden: Bool
    let actions: [String]

    var key: String { "\(ownerPID):\(identifier ?? name)" }
    var identity: MenuBarItemIdentity { MenuBarItemIdentity(name: name, identifier: identifier) }
    var isOverflow: Bool {
        guard owner == "com.apple.MenuBarAgent" else { return false }
        let text = "\(identifier ?? "") \(name)".lowercased()
        return text.contains("overflow") || text.contains("more menu") ||
            text.contains("hidden menu") || text.contains("その他のメニュー") ||
            text.contains("表示されていないメニュー") || ["‹‹", "«", "»"].contains(name)
    }

    static func snapshot(in region: CGRect, excluding pid: pid_t) -> MenuBarSnapshot {
        guard AXIsProcessTrusted() else { return MenuBarSnapshot() }
        let discovered = agentItems()
        let onDisplay = discovered.filter { !$0.frame.isNull && region.intersects($0.frame) }
        let overflow = onDisplay.first(where: \.isOverflow)
        var snapshot = MenuBarSnapshot(overflow: overflow)
        var hiddenByKey: [String: MenuBarItem] = [:]
        for item in onDisplay where item.ownerPID != pid && !item.isOverflow && !item.isDivider {
            guard item.isDrawn(in: region, overflow: overflow),
                  !snapshot.visible.contains(where: { $0.frame.insetBy(dx: 2, dy: 2).intersects(item.frame) }) else {
                if !item.isSystemItem { hiddenByKey[item.key] = item }
                continue
            }
            snapshot.visible.append(item)
        }

        // The app's own extras menu can still expose an item that isn't on this bar.
        let visibleElsewhere = Set(discovered.filter { !$0.explicitlyHidden && !$0.frame.isNull }.map(\.key))
        for item in appItems(excluding: pid) where !item.isDivider && !item.isSystemItem {
            if item.explicitlyHidden || !visibleElsewhere.contains(item.key) ||
                onDisplay.contains(where: { $0.key == item.key }) {
                if hiddenByKey[item.key] == nil { hiddenByKey[item.key] = item }
            }
        }
        let visibleKeys = Set(snapshot.visible.map(\.key))
        let visibleOwners = Set(snapshot.visible.compactMap(\.owner))
        snapshot.visible.sort { $0.frame.minX < $1.frame.minX }
        snapshot.hidden = hiddenByKey.values.filter { item in
            guard !visibleKeys.contains(item.key) else { return false }
            // The host and owner may label the same item differently. When an app
            // has no reported hidden frame, use its bar item rather than a duplicate.
            return item.explicitlyHidden || !visibleOwners.contains(item.owner ?? "")
        }
        .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        return snapshot
    }

    static func triggerFrames(for pid: pid_t) -> [CGRect] {
        guard AXIsProcessTrusted() else { return [] }
        let items = agentItems()
        let triggers = items.filter { $0.ownerPID == pid && !$0.frame.isNull }
        let overflow = items.filter { $0.isOverflow && !$0.frame.isNull }
        let visible = triggers.filter { item in
            !item.explicitlyHidden && !overflow.contains { $0.frame.insetBy(dx: 2, dy: 2).intersects(item.frame) }
        }
        // When macOS folds away our trigger, the real overflow button remains
        // an available hover target. Ignore the folded item's stale frame.
        return visible.isEmpty ? overflow.map(\.frame) : visible.map(\.frame)
    }

    static func overflowItem(matching item: MenuBarItem, originalRegion: CGRect) -> MenuBarItem? {
        agentItems().first { candidate in
            !candidate.isOverflow && !candidate.frame.isNull &&
            !originalRegion.intersects(candidate.frame) &&
            (candidate.key == item.key || candidate.ownerPID == item.ownerPID && candidate.name == item.name)
        }
    }

    static func items(for bundleID: String) -> [MenuBarItem] {
        let agent = agentItems().filter { $0.owner == bundleID && !$0.isDivider }
        guard let owner = NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).first else { return agent }
        return extras(for: owner) + agent
    }

    static func placeholder(for app: MenuBarApp, identity: MenuBarItemIdentity) -> MenuBarItem? {
        guard let running = NSRunningApplication.runningApplications(withBundleIdentifier: app.id).first else { return nil }
        return MenuBarItem(element: AXUIElementCreateApplication(running.processIdentifier), frame: .null,
                           name: identity.name, owner: app.id, ownerPID: running.processIdentifier,
                           identifier: identity.identifier, explicitlyHidden: true, actions: [])
    }

    func openMenu() -> AXError {
        var result = AXError.actionUnsupported
        for action in actions {
            result = AXUIElementPerformAction(element, action as CFString)
            if result == .success { return result }
        }
        return result
    }

    private var isSystemItem: Bool {
        owner?.hasPrefix("com.apple.") ?? true
    }

    private var isDivider: Bool {
        owner == "com.jordanbaird.Ice" && ["back", "separator", "divider"].contains(name.lowercased())
    }

    private func isDrawn(in region: CGRect, overflow: MenuBarItem?) -> Bool {
        guard !explicitlyHidden, region.contains(CGPoint(x: frame.midX, y: frame.midY)),
              frame.width >= 8, frame.height >= 8, frame.height <= region.height + 14 else { return false }
        return !(overflow.map { $0.frame.insetBy(dx: 2, dy: 2).intersects(frame) } ?? false)
    }

    private static func agentItems() -> [MenuBarItem] {
        guard let agent = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.MenuBarAgent").first else {
            return []
        }
        let app = AXUIElementCreateApplication(agent.processIdentifier)
        AXUIElementSetMessagingTimeout(app, 0.15)
        return collect(elements(app, kAXWindowsAttribute) + elements(app, kAXChildrenAttribute))
    }

    private static func appItems(excluding pid: pid_t) -> [MenuBarItem] {
        let apps = NSWorkspace.shared.runningApplications.filter {
            $0.processIdentifier != pid && $0.activationPolicy != .prohibited &&
                $0.bundleURL?.pathExtension == "app" && !($0.bundleIdentifier?.hasPrefix("com.apple.") ?? true)
        }
        return apps.flatMap(extras(for:))
    }

    private static func extras(for owner: NSRunningApplication) -> [MenuBarItem] {
        let app = AXUIElementCreateApplication(owner.processIdentifier)
        AXUIElementSetMessagingTimeout(app, 0.08)
        guard let extras = value(app, kAXExtrasMenuBarAttribute),
              CFGetTypeID(extras) == AXUIElementGetTypeID() else { return [] }
        let bar = extras as! AXUIElement
        return collect(elements(bar, kAXChildrenAttribute))
    }

    private static func collect(_ roots: [AXUIElement]) -> [MenuBarItem] {
        var items: [MenuBarItem] = []
        var seen: Set<AXUIElement> = []
        func visit(_ element: AXUIElement, depth: Int, container: CGRect?) {
            guard depth < 7, seen.insert(element).inserted else { return }
            let role = string(element, kAXRoleAttribute)
            // MenuBarAgent can expose the foreground app and its application
            // menus alongside the status items. Only scan the status branches.
            guard role != (kAXApplicationRole as String), role != (kAXMenuBarRole as String) else { return }
            let children = elements(element, kAXChildrenAttribute)
            if role == (kAXMenuBarItemRole as String) || role == (kAXButtonRole as String) ||
                role == (kAXMenuButtonRole as String) || children.isEmpty {
                if let item = item(element, container: container) {
                    items.append(item)
                    return
                }
            }
            let frame = bounds(element)
            let next = frame.flatMap { $0.width < 260 && $0.height <= 55 ? $0 : nil } ?? container
            for child in children { visit(child, depth: depth + 1, container: next) }
        }
        for root in roots { visit(root, depth: 0, container: nil) }
        return items
    }

    private static func item(_ element: AXUIElement, container: CGRect?) -> Self? {
        let actions = actionNames(element)
        guard !actions.isEmpty else { return nil }
        var pid: pid_t = 0
        guard AXUIElementGetPid(element, &pid) == .success else { return nil }
        let owner = NSRunningApplication(processIdentifier: pid)
        let name = [kAXDescriptionAttribute, kAXTitleAttribute, kAXHelpAttribute]
            .compactMap { string(element, $0) }
            .first { !$0.isEmpty } ?? owner?.localizedName ?? "メニューバー項目"
        let frame = bounds(element) ?? container ?? .null
        // In macOS 27, the host container can reflect a moved item while the
        // owning application's child still carries a stale position.
        let resolvedFrame = container.flatMap {
            !$0.intersects(frame) && !frame.isNull && abs($0.midY - frame.midY) < 10 ? $0 : nil
        } ?? frame
        let hidden = (value(element, "AXHidden") as? Bool) == true ||
            (value(element, "AXVisible") as? Bool) == false
        return Self(element: element, frame: resolvedFrame, name: name, owner: owner?.bundleIdentifier,
                    ownerPID: pid, identifier: string(element, kAXIdentifierAttribute),
                    explicitlyHidden: hidden, actions: actions)
    }

    private static func actionNames(_ element: AXUIElement) -> [String] {
        var raw: CFArray?
        guard AXUIElementCopyActionNames(element, &raw) == .success else { return [] }
        let available = raw as? [String] ?? []
        return [kAXPressAction as String, kAXShowMenuAction as String].filter(available.contains)
    }

    private static func bounds(_ element: AXUIElement) -> CGRect? {
        guard let position = value(element, kAXPositionAttribute), CFGetTypeID(position) == AXValueGetTypeID(),
              let size = value(element, kAXSizeAttribute), CFGetTypeID(size) == AXValueGetTypeID() else { return nil }
        var point: CGPoint = .zero
        var dimensions: CGSize = .zero
        guard AXValueGetValue(position as! AXValue, .cgPoint, &point),
              AXValueGetValue(size as! AXValue, .cgSize, &dimensions) else { return nil }
        return CGRect(origin: point, size: dimensions)
    }

    private static func elements(_ element: AXUIElement, _ attribute: String) -> [AXUIElement] {
        value(element, attribute) as? [AXUIElement] ?? []
    }

    private static func string(_ element: AXUIElement, _ attribute: String) -> String? {
        value(element, attribute) as? String
    }

    private static func value(_ element: AXUIElement, _ attribute: String) -> CFTypeRef? {
        var raw: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attribute as CFString, &raw) == .success else { return nil }
        return raw
    }
}
