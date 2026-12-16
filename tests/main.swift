import AppKit

func item(_ name: String, x: CGFloat, pid: pid_t = 42, system: Bool = false) -> MenuBarItem {
    MenuBarItem(element: AXUIElementCreateApplication(pid), frame: CGRect(x: x, y: 0, width: 32, height: 38),
                name: name, owner: system ? "com.apple.MenuBarAgent" : "org.example.Test",
                ownerPID: pid, identifier: name, explicitlyHidden: false, actions: [])
}

let overflow = item("menu-bar-overflow-indicator", x: 970, system: true)
precondition(overflow.isOverflow)
let hidden = item("a", x: 952)
let another = item("b", x: 988)
let kept = item("c", x: 1150)
let clock = item("clock", x: 980, system: true)
var snapshot = MenuBarSnapshot(visible: [hidden, another, clock, kept], hidden: [hidden], overflow: overflow)
precondition(snapshot.shelfItems(boundary: 1100).map(\.name) == ["a", "b"])
precondition(snapshot.shelfItems(boundary: nil).map(\.name) == ["a"])
snapshot.overflow = nil
precondition(snapshot.shelfItems(boundary: 1100).map(\.name) == ["a"])
snapshot = MenuBarSnapshot()
precondition(snapshot.shelfItems(boundary: 1100).isEmpty)
precondition(MenuBarItem.stopAfter(.success))
precondition(MenuBarItem.stopAfter(.cannotComplete))
precondition(!MenuBarItem.stopAfter(.actionUnsupported))
print("Live entries, stale positions, overflow, duplicates and AX replies passed")

precondition(ShelfLayout.length(rightEdge: 1093, leftLimit: 959, padding: 16) == 69)
precondition(ShelfLayout.length(rightEdge: 1020, leftLimit: 959, padding: 16) == nil)
precondition(ShelfLayout.length(rightEdge: -617, leftLimit: -751, padding: 16) == 69)
let screen = CGRect(x: -1710, y: 0, width: 1710, height: 1074)
for x in [-1710, -800, -20] {
    let anchor = CGRect(x: x, y: 1074, width: 36, height: 38)
    for width in [100, 2000] {
        let frame = ShelfLayout.panelFrame(width: CGFloat(width), anchor: anchor, visible: screen)
        precondition(screen.contains(frame) && frame.maxY == 1069)
    }
}
print("Spacer and panel geometry passed")

var bar = MenuBarInteraction()
func move(_ time: Double, over: Bool = true, inside: Bool = false, down: Bool = false) -> MenuBarInteraction.Change? {
    bar.pointer(onTrigger: over, inPanel: inside, buttonDown: down, now: time)
}
precondition(move(0, down: true) == nil)
precondition(move(0.4) == nil)
precondition(move(0.6) == .open)
precondition(move(1.0, over: false, inside: true) == nil)
precondition(move(1.1, over: false) == nil)
precondition(move(1.7, over: false) == .close)
precondition(move(1.8) == nil)
precondition(move(2, over: false) == nil)
precondition(move(2.1) == nil)
precondition(move(2.3) == .open)
precondition(bar.click(at: 2.4) == .pin)
precondition(move(4, over: false) == nil)
precondition(bar.click(at: 4.1) == .close)
bar.handOff(at: 5)
precondition(move(5.1, over: false) == nil)
precondition(move(5.2) == nil)
precondition(move(5.6) == nil)
print("Hover, drag, pinning, dismissal and handoff passed")

let twins = MenuBarItem.numbered([item("same", x: 920), item("same", x: 952)])
precondition(twins[0].key != twins[1].key)
let both = MenuBarSnapshot(visible:twins, hidden:[twins[0]], overflow:overflow)
precondition(both.shelfItems(boundary:1100).count == 2)

for origin in [-3840, 0, 1920] {
    let display = CGRect(x: origin, y: 0, width: 3840, height: 2160)
    for target in [1100, 2780, 3240] {
        var search = FoldSearch(rightEdge: display.maxX - 300, screen: display, padding: 16)!
        var attempts = 1
        while search.length != CGFloat(target) {
            precondition(search.advance(visible: search.length < CGFloat(target)))
            attempts += 1
            precondition(attempts <= 16)
        }
    }
    var impossible = FoldSearch(rightEdge: display.maxX - 300, screen: display, padding: 16)!
    var count = 0
    while impossible.advance(visible: true) { count += 1; precondition(count < 16) }
}
print("Notchless fold search passed")

let notched = CGRect(x: 0, y: 0, width: 1800, height: 1100)
var probe = FoldSearch(rightEdge: 1700, screen: notched, padding: 16, notchEdge: 960)!
precondition(probe.length == 675)
while probe.length != 640 {
    precondition(probe.advance(visible: probe.length < 640))
    precondition(probe.length <= 675)
}
precondition(FoldSearch(rightEdge: 1010, screen: notched, padding: 16, notchEdge: 960) == nil)
print("Notch boundary and recovery passed")

let external = CGRect(x: 0, y: 0, width: 1920, height: 1080)
let limit = ShelfLayout.dividerLimit(screen: external, padding: 16)
var externalSearch = FoldSearch(rightEdge: 1485, screen: external, padding: 16)!
precondition(externalSearch.length == limit && limit == 944)
precondition(externalSearch.advance(visible: true, remaining: 71))
precondition(externalSearch.length - limit == 71)
precondition(externalSearch.advance(visible: false))
precondition(externalSearch.length > limit && externalSearch.length < limit + 71)
let single = ShelfLayout.spacers(length: limit, limit: limit, padding: 16)
precondition(single.divider == limit && single.extra == nil)
for length in [limit + 1, 983, 1015, 1420] {
    let split = ShelfLayout.spacers(length: length, limit: limit, padding: 16)
    guard let extra = split.extra else { fatalError("Missing second spacer") }
    precondition(split.divider <= limit && extra <= limit && extra > 0)
    precondition(split.divider + extra + 16 == length)
}
print("Single and split spacers passed")

// A fold must leave more room than the expanded chevron already occupies.
let minimumEdge = ShelfLayout.expanded + 16 + 49
precondition(ShelfLayout.length(rightEdge: minimumEdge, leftLimit: 0, padding: 16) == nil)
precondition(ShelfLayout.length(rightEdge: minimumEdge + 1, leftLimit: 0, padding: 16) == ShelfLayout.expanded + 1)
