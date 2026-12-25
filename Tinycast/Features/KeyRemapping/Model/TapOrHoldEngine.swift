import CoreGraphics
import Foundation

/// Decides tap or hold. `Event` is what the tap forwards, so a suite can use plain values.
struct TapOrHoldEngine<Event> {
    enum KeyPhase: Sendable {
        case down, autorepeat, up
    }

    enum Kind: Equatable, Sendable {
        case key(Int, KeyPhase)
        case click
        /// Drags, scrolls and button releases: they carry a held modifier but decide nothing.
        case pointer

        var isKey: Bool {
            if case .key = self { return true }
            return false
        }
    }

    struct Input {
        let kind: Kind
        let flags: UInt64
        let time: TimeInterval
        let event: Event
    }

    enum Output {
        case send(RemapKey, KeyPhase, flags: UInt64)
        case forward(Event, addingFlags: UInt64)
    }

    private enum Phase {
        case undecided, tapping, holding
    }

    private struct Press {
        let code: Int
        let key: TapOrHoldKey
        let input: Input
        var phase: Phase
    }

    /// How long a key can be down and still count as a tap.
    static var tappingTerm: TimeInterval { 0.2 }

    /// By the carrier's virtual key code.
    private(set) var routes: [Int: TapOrHoldKey] = [:]
    /// At most one is undecided: the next key press settles it or waits behind it.
    private var presses: [Press] = []
    /// Everything typed after an undecided typing key, in order.
    private var waiting: [Input] = []
    private var lastTap: (code: Int, releasedAt: TimeInterval)?
    private var hardwareFlags: UInt64 = 0

    /// When an undecided press becomes a hold on its own. Nil while a waiting key decides instead.
    var deadline: TimeInterval? {
        guard let undecided, !waitingHasPress() else { return nil }
        return presses[undecided].input.time + Self.tappingTerm
    }

    var isHoldingBackKeys: Bool { undecided.map { presses[$0].key.source.isTypingKey } ?? false }

    /// Unchanged routes keep a hold in progress.
    mutating func configure(_ routes: [Int: TapOrHoldKey]) -> [Output] {
        guard routes != self.routes else { return [] }
        let outputs = reset()
        self.routes = routes
        return outputs
    }

    mutating func handle(_ input: Input) -> [Output] {
        expire(at: input.time) + accept(input)
    }

    mutating func expire(at time: TimeInterval) -> [Output] {
        guard let deadline, time >= deadline else { return [] }
        return settleAsHold()
    }

    /// Lets go of every key this engine holds down and hands back the keys still waiting.
    mutating func reset() -> [Output] {
        var outputs: [Output] = []
        var typed: [Output] = []
        while let press = presses.popLast() {
            switch press.phase {
            case .undecided: typed = typedKey(press.key, press.input)
            case .tapping: outputs.append(send(press.key.tap, .up, flags: hardwareFlags))
            case .holding: outputs.append(send(press.key.hold, .up, flags: hardwareFlags))
            }
        }
        outputs += typed
        for input in waiting {
            if case .key(let code, let phase) = input.kind, let key = routes[code] {
                if phase == .down { outputs += typedKey(key, input) }
                continue
            }
            outputs.append(.forward(input.event, addingFlags: 0))
        }
        waiting = []
        lastTap = nil
        return outputs
    }

    /// A letter typed before a reset must not vanish; an Escape nobody finished pressing may.
    private func typedKey(_ key: TapOrHoldKey, _ input: Input) -> [Output] {
        guard key.source.isTypingKey else { return [] }
        return [.down, .up].map { send(key.tap, $0, flags: input.flags) }
    }

    // MARK: - Transitions

    private var undecided: Int? { presses.firstIndex { $0.phase == .undecided } }

    private func waitingHasPress(of code: Int? = nil) -> Bool {
        waiting.contains {
            guard case .key(let waitingCode, .down) = $0.kind else { return false }
            return code == nil || code == waitingCode
        }
    }

    private mutating func accept(_ input: Input) -> [Output] {
        switch input.kind {
        case .click:
            return settleAsHold() + [forward(input)]
        case .pointer:
            return [forward(input)]
        case .key(let code, let phase):
            if isHoldingBackKeys { return holdBack(input, code, phase) }
            hardwareFlags = input.flags
            if let key = routes[code] { return carrier(key, input, code, phase) }
            guard phase == .down else { return [forward(input)] }
            lastTap = nil
            return settleAsHold() + [forward(input)]
        }
    }

    /// Behind an undecided typing key: only a key pressed and released inside it makes it a hold.
    private mutating func holdBack(_ input: Input, _ code: Int, _ phase: KeyPhase) -> [Output] {
        // A fresh press of the same key means its release was missed, so it starts over.
        if let index = undecided, presses[index].code == code, phase != .autorepeat {
            let press = presses.remove(at: index)
            if phase == .down { return drain() + accept(input) }
            hardwareFlags = input.flags
            lastTap = waitingHasPress() ? nil : (code, input.time)
            return tap(press) + drain()
        }
        guard phase != .autorepeat else { return [] }
        let completesPress = phase == .up && waitingHasPress(of: code)
        waiting.append(input)
        return completesPress ? settleAsHold() : []
    }

    private mutating func carrier(
        _ key: TapOrHoldKey, _ input: Input, _ code: Int, _ phase: KeyPhase
    ) -> [Output] {
        let index = presses.firstIndex { $0.code == code }
        switch phase {
        case .down:
            // A second press means the release was missed, so nothing stays down from the first.
            var outputs = index.map { release($0, input) } ?? []
            outputs += settleAsHold()
            let isRepeatedTap = lastTap.map {
                $0.code == code && input.time - $0.releasedAt <= Self.tappingTerm
            }
            lastTap = nil
            let startsTapping = isRepeatedTap == true
            presses.append(
                Press(code: code, key: key, input: input, phase: startsTapping ? .tapping : .undecided))
            if startsTapping { outputs.append(send(key.tap, .down, flags: input.flags)) }
            return outputs
        case .autorepeat:
            guard let index, presses[index].phase == .tapping, key.tap.modifierFlags == 0 else { return [] }
            return [send(key.tap, .autorepeat, flags: input.flags)]
        case .up:
            guard let index else { return [] }
            if presses[index].phase == .undecided {
                lastTap = (code, input.time)
                return tap(presses.remove(at: index))
            }
            if presses[index].phase == .tapping { lastTap = (code, input.time) }
            return release(index, input)
        }
    }

    private mutating func release(_ index: Int, _ input: Input) -> [Output] {
        let press = presses.remove(at: index)
        switch press.phase {
        case .undecided: return []
        case .tapping: return [send(press.key.tap, .up, flags: input.flags)]
        case .holding: return [send(press.key.hold, .up, flags: input.flags)]
        }
    }

    private func tap(_ press: Press) -> [Output] {
        [.down, .up].map { send(press.key.tap, $0, flags: press.input.flags) }
    }

    private mutating func settleAsHold() -> [Output] {
        guard let undecided else { return [] }
        let press = presses[undecided]
        let down = send(press.key.hold, .down, flags: press.input.flags)
        presses[undecided].phase = .holding
        return [down] + drain()
    }

    /// Replays the waiting keys at their own times; one of them may start waiting in turn.
    private mutating func drain() -> [Output] {
        let inputs = waiting
        waiting = []
        return inputs.flatMap { handle($0) }
    }

    // MARK: - Flags

    private var heldFlags: UInt64 {
        presses.reduce(0) { flags, press in
            switch press.phase {
            case .undecided: flags
            case .tapping: flags | press.key.tap.modifierFlags
            case .holding: flags | press.key.hold.modifierFlags
            }
        }
    }

    private func forward(_ input: Input) -> Output {
        .forward(input.event, addingFlags: heldFlags)
    }

    private func send(_ key: RemapKey, _ phase: KeyPhase, flags: UInt64) -> Output {
        // The carrier is a function key, so its own event claims fn is down.
        let carrierFlags = CGEventFlags([.maskSecondaryFn, .maskNumericPad]).rawValue
        let own = phase == .up ? 0 : key.modifierFlags
        return .send(key, phase, flags: flags & ~carrierFlags | heldFlags | own)
    }
}
