import Foundation

/// Turns one key's presses into the style they add up to. Pure: its owner supplies time and timers.
struct PressCounter: Sendable {
    static let holdDelay: TimeInterval = 0.4
    static let maxGap = DoubleTapDetector.maxGap

    /// What its owner does next. `wait` asks for `timeout(at:)` once that moment has come.
    enum Outcome: Equatable, Sendable {
        case none
        case fire(PressStyle)
        case wait(until: TimeInterval)
    }

    let styles: Set<PressStyle>
    /// False for a modifier, which only its release proves was pressed alone.
    let firesOnPress: Bool
    private var taps = 0
    private var isDown = false
    private var deadline: TimeInterval?

    init(styles: Set<PressStyle>, firesOnPress: Bool) {
        self.styles = styles
        self.firesOnPress = firesOnPress
    }

    private var canHold: Bool { styles.contains(PressStyle(taps: taps, holds: true)) }
    private var canContinue: Bool { styles.contains { $0.taps > taps } }

    mutating func press(at now: TimeInterval) -> Outcome {
        // A second press means the release was missed, so the count starts over.
        if isDown || deadline.map({ now > $0 }) == true { reset() }
        isDown = true
        taps += 1
        deadline = nil
        if canHold { return wait(until: now + Self.holdDelay) }
        return firesOnPress && !canContinue ? finish() : .none
    }

    mutating func release(at now: TimeInterval) -> Outcome {
        guard isDown else { return .none }
        if let deadline, now >= deadline { return timeout(at: now) }
        isDown = false
        return canContinue ? wait(until: now + Self.maxGap) : finish()
    }

    /// The wait ran out: a press still down is held, and a pause after a release ends the count.
    mutating func timeout(at now: TimeInterval) -> Outcome {
        guard let deadline, now >= deadline else { return .none }
        return finish(holds: isDown)
    }

    mutating func reset() {
        taps = 0
        isDown = false
        deadline = nil
    }

    private mutating func wait(until moment: TimeInterval) -> Outcome {
        deadline = moment
        return .wait(until: moment)
    }

    private mutating func finish(holds: Bool = false) -> Outcome {
        let style = PressStyle(taps: taps, holds: holds)
        reset()
        return styles.contains(style) ? .fire(style) : .none
    }
}

let kitshnCheckMustFail: Int = "not a number"
