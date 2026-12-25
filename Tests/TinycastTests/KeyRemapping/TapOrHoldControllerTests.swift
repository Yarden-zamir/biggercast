import Carbon.HIToolbox
import Foundation
import Synchronization
import Testing

@testable import Tinycast

@MainActor
struct TapOrHoldControllerTests {
    private let carriers = [
        RemapKey.named("f20")!.usage: TapOrHoldKey(
            source: .capsLock, tap: RemapKey.named("escape")!, hold: RemapKey.named("leftControl")!)
    ]

    @Test func aLiveTapTakesTheCarriersByKeyCode() {
        let rig = Rig()
        #expect(rig.controller.activate(carriers))
        #expect(rig.controller.blocker == nil)
        #expect(rig.taps.last?.log.withLock { $0.codes } == [kVK_F20])
        #expect(rig.controller.activate(carriers))
        #expect(rig.taps.count == 1)
    }

    @Test func withoutAccessibilityItFallsBackUntilTheGrantArrives() {
        let rig = Rig()
        rig.isTrusted = false
        #expect(!rig.controller.activate(carriers))
        #expect(rig.controller.blocker == .needsAccessibility)
        #expect(rig.taps.isEmpty)
        rig.controller.healthCheck()
        #expect(rig.changes == 0)
        rig.isTrusted = true
        rig.controller.healthCheck()
        #expect(rig.changes == 1)
        #expect(rig.controller.activate(carriers))
    }

    @Test func secureInputReleasesTheHoldAndGivesCarriersBackAfterwards() {
        let rig = Rig()
        _ = rig.controller.activate(carriers)
        rig.controller.secureInputChanged(true)
        #expect(rig.changes == 1)
        #expect(!rig.controller.activate(carriers))
        #expect(rig.controller.blocker == .secureInput)
        #expect(rig.taps[0].log.withLock { $0.cancels } == 1)
        rig.controller.secureInputChanged(false)
        #expect(rig.changes == 2)
        #expect(rig.controller.activate(carriers))
        #expect(rig.taps.count == 1)
    }

    @Test func sleepAndLockPauseUntilBothEnd() {
        let rig = Rig()
        _ = rig.controller.activate(carriers)
        rig.controller.setPaused(true, .asleep)
        rig.controller.setPaused(true, .screenLocked)
        #expect(!rig.controller.activate(carriers))
        #expect(rig.controller.blocker == .paused)
        rig.controller.setPaused(false, .asleep)
        #expect(!rig.controller.activate(carriers))
        rig.controller.setPaused(false, .screenLocked)
        #expect(rig.controller.activate(carriers))
    }

    @Test func aTapMacOSRemovedIsNoticedAndReplaced() {
        let rig = Rig()
        _ = rig.controller.activate(carriers)
        rig.controller.healthCheck()
        #expect(rig.changes == 0)
        rig.taps[0].log.withLock { $0.isEnabled = false }
        rig.controller.healthCheck()
        #expect(rig.changes == 1)
        #expect(rig.taps[0].log.withLock { $0.stops } == 1)
        #expect(rig.controller.activate(carriers))
        #expect(rig.taps.count == 2)
    }

    @Test func deactivatingStopsTheTapOnce() {
        let rig = Rig()
        rig.controller.deactivate()
        _ = rig.controller.activate(carriers)
        rig.controller.deactivate()
        rig.controller.deactivate()
        #expect(rig.taps[0].log.withLock { $0.stops } == 1)
        #expect(rig.controller.blocker == nil)
    }

    private final class FakeTap: TapOrHoldTapping {
        struct Log {
            var isEnabled = true
            var codes: [Int] = []
            var cancels = 0
            var stops = 0
        }

        let log = Mutex(Log())
        var isEnabled: Bool { log.withLock { $0.isEnabled } }
        func configure(_ routes: [Int: TapOrHoldKey]) { log.withLock { $0.codes = Array(routes.keys) } }
        func cancelHolds() { log.withLock { $0.cancels += 1 } }
        func stop() { log.withLock { $0.stops += 1 } }
    }

    @MainActor
    private final class Rig {
        var isTrusted = true
        var changes = 0
        private(set) var taps: [FakeTap] = []
        lazy var controller = makeController()

        private func makeController() -> TapOrHoldController {
            let controller = TapOrHoldController(
                system: .init(
                    isTrusted: { [unowned self] in isTrusted },
                    installTap: { [unowned self] in
                        taps.append(FakeTap())
                        return taps.last
                    },
                    secureInput: { nil }))
            controller.onAvailabilityChange = { [unowned self] in changes += 1 }
            return controller
        }
    }
}
