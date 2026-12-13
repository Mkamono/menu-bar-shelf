struct MenuBarInteraction {
    enum Mode { case closed, hover, pinned }
    enum Change: Equatable { case open, close, pin }

    private(set) var mode: Mode = .closed
    private var enteredAt: Double?
    private var leftAt: Double?
    private var needsExit = false
    private var resumeHoverAt = 0.0

    mutating func pointer(onTrigger: Bool, inPanel: Bool, buttonDown: Bool, now: Double) -> Change? {
        if !onTrigger {
            enteredAt = nil
            needsExit = false
        }

        switch mode {
        case .closed:
            guard onTrigger, !buttonDown, !needsExit, now >= resumeHoverAt else {
                enteredAt = nil
                return nil
            }
            if let enteredAt, now - enteredAt >= 0.16 {
                mode = .hover
                self.enteredAt = nil
                return .open
            }
            if enteredAt == nil { enteredAt = now }
        case .hover:
            if onTrigger || inPanel {
                leftAt = nil
            } else if let leftAt, now - leftAt >= 0.5 {
                dismiss(at: now)
                return .close
            } else if leftAt == nil {
                leftAt = now
            }
        case .pinned:
            break
        }
        return nil
    }

    mutating func click(at now: Double) -> Change {
        switch mode {
        case .closed:
            pin()
            return .open
        case .hover:
            pin()
            return .pin
        case .pinned:
            dismiss(at: now)
            return .close
        }
    }

    mutating func pin() {
        mode = .pinned
        enteredAt = nil
        leftAt = nil
    }

    mutating func dismiss(at now: Double) {
        mode = .closed
        enteredAt = nil
        leftAt = nil
        needsExit = true
        resumeHoverAt = now + 0.25
    }

    mutating func handOff(at now: Double) {
        dismiss(at: now)
        resumeHoverAt = now + 0.85
    }
}
