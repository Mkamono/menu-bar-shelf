import AppKit
import ApplicationServices
import OSLog

struct MenuBarApp: Codable {
    let id: String
    let name: String

    static func active(applied: Set<String>, running: [NSRunningApplication]) -> [String: Self] {
        var apps = [String: Self]()
        for app in running {
            guard let id = app.bundleIdentifier, applied.contains(id),
                  !app.isTerminated, let name = app.localizedName else { continue }
            apps[id] = Self(id: id, name: name)
        }
        return apps
    }

    var displayName: String {
        id == "com.openai.codex" && name == "ChatGPT" ? "ChatGPT（Codex）" : name
    }
}

@MainActor
enum MenuBarVisibility {
    private static let log = Logger(subsystem: Bundle.main.bundleIdentifier ?? "local.macos.MenuBarShelf", category: "Visibility")
    enum Failure: LocalizedError {
        case unavailable, switchMissing, rejected, rollbackFailed

        var errorDescription: String? {
            switch self {
            case .unavailable: return "macOSのメニューバー設定を開けませんでした。"
            case .switchMissing: return "macOSの設定にこのアプリの表示スイッチが見つかりません。"
            case .rejected: return "macOSで表示状態が切り替わりませんでした。"
            case .rollbackFailed: return "保存に失敗し、macOSの表示設定も元に戻せませんでした。"
            }
        }
    }

    @discardableResult
    static func setShown(_ shown: Bool, for app: MenuBarApp) async throws -> Bool {
        guard AXIsProcessTrusted() else { throw Failure.unavailable }
        var element = visibilitySwitch(for: app)
        if element == nil {
            let url = URL(string: "x-apple.systempreferences:com.apple.ControlCenter-Settings.extension")!
            guard NSWorkspace.shared.open(url) else { throw Failure.unavailable }
            for _ in 0..<20 {
                try await Task.sleep(for: .milliseconds(125))
                element = visibilitySwitch(for: app)
                if element != nil { break }
            }
        }
        guard let element, let current = value(element, kAXValueAttribute) as? NSNumber else {
            throw Failure.switchMissing
        }
        let previous = current.boolValue
        if previous == shown { return previous }
        let press = AXUIElementPerformAction(element, kAXPressAction as CFString)
        guard press == .success ||
              AXUIElementSetAttributeValue(element, kAXValueAttribute as CFString, shown ? kCFBooleanTrue : kCFBooleanFalse) == .success else {
            throw Failure.rejected
        }
        for _ in 0..<12 {
            try await Task.sleep(for: .milliseconds(120))
            if (value(element, kAXValueAttribute) as? NSNumber)?.boolValue == shown { return previous }
            if let button = visibilitySwitch(for: app),
               (value(button, kAXValueAttribute) as? NSNumber)?.boolValue == shown { return previous }
        }
        throw Failure.rejected
    }

    private static func visibilitySwitch(for app: MenuBarApp) -> AXUIElement? {
        guard let settings = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.systempreferences").first else {
            return nil
        }
        let root = AXUIElementCreateApplication(settings.processIdentifier)
        AXUIElementSetMessagingTimeout(root, 0.15)
        let windows = value(root, kAXWindowsAttribute) as? [AXUIElement] ?? []
        let pageTitles = ["メニューバー", "Menu Bar"]
        let titleMarkers = ["メニューバーに追加することを許可", "Allow in the Menu Bar"]
        let name = app.name.trimmingCharacters(in: .whitespacesAndNewlines)
        for window in windows {
            var foundSection = false
            var candidates: [AXUIElement] = []
            var visited = Set<AXUIElement>()
            var matchingRoles: [String] = []
            func visit(_ element: AXUIElement) {
                guard visited.count < 900, visited.insert(element).inserted else { return }
                let role = value(element, kAXRoleAttribute) as? String
                let labels = [kAXTitleAttribute, kAXDescriptionAttribute, kAXValueAttribute, "AXLabel", kAXIdentifierAttribute]
                    .compactMap { value(element, $0) as? String }
                if labels.contains(where: titleMarkers.contains) { foundSection = true }
                let titleElement = value(element, kAXTitleUIElementAttribute)
                let associatedTitle = titleElement.flatMap { label -> String? in
                    guard CFGetTypeID(label) == AXUIElementGetTypeID() else { return nil }
                    return value(label as! AXUIElement, kAXValueAttribute) as? String
                }
                let names = labels + (associatedTitle.map { [$0] } ?? [])
                if names.contains(where: { $0 == name || $0 == name + ".app" || $0 == app.id }) {
                    matchingRoles.append(role ?? "?")
                    if ["AXCheckBox", "AXSwitch", "AXToggle", "AXButton"].contains(role ?? ""),
                       value(element, kAXValueAttribute) is NSNumber {
                        candidates.append(element)
                    }
                }
                for child in value(element, kAXChildrenAttribute) as? [AXUIElement] ?? [] {
                    visit(child)
                }
            }
            visit(window)
            let title = value(window, kAXTitleAttribute) as? String ?? ""
            if candidates.count == 1 && (foundSection || pageTitles.contains(title)) {
                return candidates[0]
            }
            log.debug("Settings lookup: nodes=\(visited.count) section=\(foundSection) page=\(pageTitles.contains(title)) roles=\(matchingRoles.joined(separator: ","), privacy: .public) switches=\(candidates.count)")
        }
        return nil
    }

    private static func value(_ item: AXUIElement, _ attribute: String) -> CFTypeRef? {
        var result: CFTypeRef?
        guard AXUIElementCopyAttributeValue(item, attribute as CFString, &result) == .success else {
            return nil
        }
        return result
    }
}
