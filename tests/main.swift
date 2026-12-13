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
