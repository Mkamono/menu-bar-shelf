import Foundation

let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
let url = dir.appendingPathComponent("config.json")
defer { try? FileManager.default.removeItem(at: dir) }
let ids: Set<String> = ["org.example.beta", "org.example.alpha"]
try ShelfSettings.save(ids, to: url)
let original = try Data(contentsOf: url)
let restored = try ShelfSettings.load(from: url)
precondition(restored == ids)
let decoded = try JSONDecoder().decode(ShelfSettings.self, from: original)
precondition(decoded.separateBar == ids.sorted())
for invalid in ["com.apple.finder", "bad id", "/tmp/file", ""] {
    do {
        try ShelfSettings.save([invalid], to: url)
        fatalError("invalid identifier saved")
    } catch {}
}
let unchanged = try Data(contentsOf: url)
precondition(unchanged == original)
try Data("{}".utf8).write(to: url)
precondition((try? ShelfSettings.load(from: url)) == nil)
try ShelfSettings.save([], to: url)
precondition((try? ShelfSettings.load(from: url)) == [])
var bar = MenuBarInteraction()
precondition(bar.pointer(onTrigger: true, inPanel: false, buttonDown: false, now: 0) == nil)
precondition(bar.pointer(onTrigger: true, inPanel: false, buttonDown: false, now: 0.2) == .open)
precondition(bar.click(at: 0.3) == .pin)
precondition(bar.click(at: 0.4) == .close)
print("Settings and interaction tests passed")

import AppKit
let suite = "ShelfTests." + UUID().uuidString
let defaults = UserDefaults(suiteName: suite)!
defer { defaults.removePersistentDomain(forName: suite) }
defaults.set(["org.example.gone": "Gone", "org.example.live": "Live"], forKey: "AppsInSeparateBar")
let identity = MenuBarItemIdentity(name: "Menu", identifier: "item")
defaults.set(try JSONEncoder().encode(["org.example.live": [identity]]), forKey: "SeparateBarItems")
let applied = MenuBarItemIdentity.loadApplied(from: defaults)
precondition(applied["org.example.live"] == [identity] && applied["org.example.gone"] == [])
precondition(MenuBarItemIdentity.loadApplied(from: defaults) == applied)
precondition(MenuBarApp.active(applied: Set(applied.keys), running: []).isEmpty)
let item = MenuBarItem(element: AXUIElementCreateApplication(123), frame: CGRect(x: 20, y: 0, width: 24, height: 24),
                       name: "Menu", owner: "org.example.live", ownerPID: 123,
                       identifier: "item", explicitlyHidden: false, actions: [])
var snapshot = MenuBarSnapshot(visible: [item])
precondition(snapshot.shelfItems(applied: []).isEmpty)
precondition(snapshot.shelfItems(applied: Set(applied.keys)).map(\.identity) == [identity])
snapshot.hidden = [item]
precondition(snapshot.shelfItems(applied: Set(applied.keys)).count == 1)
precondition(snapshot.shelfItems(applied: []).count == 1)
print("Migration, inactive apps, pending visibility and overflow tests passed")
