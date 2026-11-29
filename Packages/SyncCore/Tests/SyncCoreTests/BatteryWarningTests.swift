import XCTest
@testable import SyncCore

/// The low-battery warning: one per episode, ended only by a valid reading of 15% or above.
final class BatteryWarningTests: XCTestCase {
    let strapA = UUID(uuidString: "00000000-0000-4000-8000-00000000000A")!
    let strapB = UUID(uuidString: "00000000-0000-4000-8000-00000000000B")!

    /// The app around it, as AppModel does it: a warned flag per strap that outlives the warning's state (as
    /// UserDefaults outlives a launch), and iOS taking every request when permission is on.
    struct Host {
        var warning = BatteryWarning()
        var warned: Set<UUID> = []
        var selected: UUID?
        var permission = true
        var shown: [Int] = []

        init(selected: UUID?) { self.selected = selected }

        /// A reading, with iOS answering straight away.
        mutating func read(_ level: Int, from strap: UUID? = nil) {
            let strap = strap ?? selected!
            apply(warning.reading(level, strap: strap, warned: warned.contains(strap)))
        }

        mutating func grant() {
            permission = true
            let warned = self.warned
            apply(warning.permissionGranted(selected: selected) { warned.contains($0) })
        }

        /// A new launch: the warning's state starts over, the flags stay.
        mutating func relaunch() { warning = BatteryWarning() }

        mutating func apply(_ action: BatteryWarning.Action) {
            switch action {
            case .none: break
            case .recovered(let strap): warned.remove(strap)
            case .warn(let a):
                guard warning.isCurrent(a, selected: selected) else { return }
                guard permission else { return _ = warning.finished(a, accepted: false) }
                shown.append(a.level)
                if warning.finished(a, accepted: true) { warned.insert(a.strap) }
            }
        }
    }

    func testFirstLowReadingWarnsOnce() {
        var h = Host(selected: strapA)
        h.read(14)
        h.read(14)
        h.read(9)
        XCTAssertEqual(h.shown, [14])
        XCTAssertEqual(h.warned, [strapA])
    }

    func testFirstReadingAfterConnectingCanAlreadyBeLow() {
        var h = Host(selected: strapA)
        h.read(3)
        XCTAssertEqual(h.shown, [3])
    }

    func testFifteenAndAboveNeverWarn() {
        var h = Host(selected: strapA)
        for level in [100, 76, 16, 15, 15] { h.read(level) }
        XCTAssertEqual(h.shown, [])
        XCTAssertEqual(h.warned, [])
    }

    func testReconnectAndRelaunchDuringTheEpisodeDontWarnAgain() {
        var h = Host(selected: strapA)
        h.read(14)
        h.warning.disconnected()
        h.read(14)
        h.relaunch()
        h.read(13)
        XCTAssertEqual(h.shown, [14])
    }

    func testRecoveryLetsALaterDropWarnAgain() {
        var h = Host(selected: strapA)
        h.read(14)
        h.read(15)
        XCTAssertEqual(h.warned, [])
        h.read(14)
        XCTAssertEqual(h.shown, [14, 14])
    }

    /// The Simulator driver's sequence: 14, 14, reconnect, relaunch, unknown, 15, 14.
    func testTheDriverSequence() {
        var h = Host(selected: strapA)
        h.read(14)
        h.read(14)
        h.warning.disconnected()
        h.read(14)
        h.relaunch()
        h.read(14)
        h.read(255)
        h.read(15)
        h.read(14)
        XCTAssertEqual(h.shown, [14, 14])
    }

    func testInvalidReadingsNeitherWarnNorEndTheEpisode() {
        var h = Host(selected: strapA)
        h.read(-1)
        h.read(101)
        h.read(255)
        XCTAssertEqual(h.shown, [])
        h.read(14)
        for bad in [255, 101, -1] { h.read(bad) }
        XCTAssertEqual(h.warned, [strapA])
        h.read(12)
        XCTAssertEqual(h.shown, [14])
        XCTAssertFalse(BatteryWarning.isValid(101))
        XCTAssertTrue(BatteryWarning.isValid(0))
        XCTAssertTrue(BatteryWarning.isValid(100))
    }

    func testWithPermissionOffNothingIsShownOrRecorded() {
        var h = Host(selected: strapA)
        h.permission = false
        h.read(14)
        h.read(13)
        XCTAssertEqual(h.shown, [])
        XCTAssertEqual(h.warned, [])
    }

    func testGrantingPermissionWarnsAboutTheLatestLowReading() {
        var h = Host(selected: strapA)
        h.permission = false
        h.read(14)
        h.read(12)
        h.grant()
        XCTAssertEqual(h.shown, [12])
        h.grant()
        XCTAssertEqual(h.shown, [12])
    }

    func testGrantingPermissionAfterRecoveryOrDisconnectWarnsAboutNothing() {
        var h = Host(selected: strapA)
        h.permission = false
        h.read(14)
        h.read(40)
        h.grant()
        h.permission = false
        h.read(14)
        h.warning.disconnected()
        h.grant()
        XCTAssertEqual(h.shown, [])
    }

    func testOnlyOneAttemptInFlight() {
        var w = BatteryWarning()
        guard case .warn(let first) = w.reading(14, strap: strapA, warned: false) else { return XCTFail() }
        XCTAssertEqual(w.reading(13, strap: strapA, warned: false), .none)
        XCTAssertEqual(w.permissionGranted(selected: strapA) { _ in false }, .none)
        XCTAssertTrue(w.isCurrent(first, selected: strapA))
        // Refused: the next low reading tries again.
        XCTAssertFalse(w.finished(first, accepted: false))
        guard case .warn(let second) = w.reading(13, strap: strapA, warned: false) else { return XCTFail() }
        XCTAssertEqual(second.level, 13)
        XCTAssertTrue(w.finished(second, accepted: true))
    }

    /// The prompt is answered while a try made before it is still waiting on iOS's (older) answer.
    func testAGrantWhileATryIsWaitingIsRetried() {
        var w = BatteryWarning()
        guard case .warn(let a) = w.reading(14, strap: strapA, warned: false) else { return XCTFail() }
        XCTAssertEqual(w.permissionGranted(selected: strapA) { _ in false }, .none)
        XCTAssertFalse(w.finished(a, accepted: false))  // not determined, when iOS looked
        XCTAssertTrue(w.retryAfterGrant(for: strapA))
        XCTAssertFalse(w.retryAfterGrant(for: strapA))
        guard case .warn(let b) = w.permissionGranted(selected: strapA, warned: { _ in false }) else { return XCTFail() }
        XCTAssertTrue(w.finished(b, accepted: true))
        XCTAssertFalse(w.retryAfterGrant(for: strapA))
    }

    func testNoRetryWithoutAGrant() {
        var w = BatteryWarning()
        guard case .warn(let a) = w.reading(14, strap: strapA, warned: false) else { return XCTFail() }
        XCTAssertFalse(w.finished(a, accepted: false))
        XCTAssertFalse(w.retryAfterGrant(for: strapA))
    }

    func testRecoveryWhileWaitingOnIOSDropsTheAttempt() {
        var w = BatteryWarning()
        guard case .warn(let a) = w.reading(14, strap: strapA, warned: false) else { return XCTFail() }
        XCTAssertEqual(w.reading(15, strap: strapA, warned: false), .none)
        XCTAssertFalse(w.isCurrent(a, selected: strapA))
        XCTAssertFalse(w.finished(a, accepted: true))
        // A new episode warns with an attempt of its own.
        guard case .warn(let b) = w.reading(14, strap: strapA, warned: false) else { return XCTFail() }
        XCTAssertNotEqual(a, b)
        // A late answer for the old one changes nothing.
        XCTAssertFalse(w.finished(a, accepted: true))
        XCTAssertTrue(w.isCurrent(b, selected: strapA))
    }

    /// Another strap is chosen before the request goes to iOS: it isn't submitted, and A tries again when chosen again.
    func testStrapChangeBeforeSubmittingSkipsTheRequest() {
        var w = BatteryWarning()
        guard case .warn(let a) = w.reading(14, strap: strapA, warned: false) else { return XCTFail() }
        w.strapChanged()
        XCTAssertNil(w.latestLow)
        XCTAssertFalse(w.isCurrent(a, selected: strapB))  // checked after iOS reports the settings
        XCTAssertFalse(w.finished(a, accepted: false))
        guard case .warn(let b) = w.reading(10, strap: strapB, warned: false) else { return XCTFail() }
        XCTAssertEqual(b.strap, strapB)
        w.strapChanged()
        guard case .warn(let again) = w.reading(14, strap: strapA, warned: false) else { return XCTFail() }
        XCTAssertEqual(again.strap, strapA)
    }

    /// Another strap is chosen after the request went to iOS but before iOS answered: iOS took it, so A has been
    /// warned, and choosing A again while it's still low doesn't warn again.
    func testStrapChangeAfterSubmittingStillRecordsTheWarning() {
        var w = BatteryWarning()
        var warned: Set<UUID> = []
        var accepted: [UUID: Int] = [:]
        guard case .warn(let a) = w.reading(14, strap: strapA, warned: false) else { return XCTFail() }
        XCTAssertTrue(w.isCurrent(a, selected: strapA))  // submitted
        w.strapChanged()  // B chosen while iOS is answering
        // B's own episode isn't held up by A's request.
        guard case .warn(let b) = w.reading(9, strap: strapB, warned: false) else { return XCTFail() }
        XCTAssertTrue(w.isCurrent(b, selected: strapB))
        if w.finished(a, accepted: true) { warned.insert(a.strap); accepted[a.strap, default: 0] += 1 }
        XCTAssertEqual(warned, [strapA], "A's accepted request wasn't recorded")
        if w.finished(b, accepted: true) { warned.insert(b.strap); accepted[b.strap, default: 0] += 1 }
        // A again, still low: no second request without a recovery reading.
        w.strapChanged()
        XCTAssertEqual(w.reading(14, strap: strapA, warned: warned.contains(strapA)), .none)
        XCTAssertEqual(accepted, [strapA: 1, strapB: 1])
    }

    /// A is chosen again, still low, before iOS has answered A's request: there's one request, not two.
    func testChoosingTheStrapAgainWhileItsRequestIsWaitingDoesntRepeatIt() {
        var w = BatteryWarning()
        guard case .warn(let a) = w.reading(14, strap: strapA, warned: false) else { return XCTFail() }
        w.strapChanged()
        w.strapChanged()
        XCTAssertEqual(w.reading(14, strap: strapA, warned: false), .none)
        XCTAssertTrue(w.finished(a, accepted: true))
    }

    /// A's episode ended (A was charged and read 15% or more) before iOS answered: the old answer doesn't mark it.
    func testAnAnswerForAnEndedEpisodeIsIgnoredAfterAStrapChange() {
        var w = BatteryWarning()
        guard case .warn(let a) = w.reading(14, strap: strapA, warned: false) else { return XCTFail() }
        w.strapChanged()
        w.strapChanged()
        XCTAssertEqual(w.reading(60, strap: strapA, warned: false), .none)
        XCTAssertFalse(w.finished(a, accepted: true))
        guard case .warn(let next) = w.reading(14, strap: strapA, warned: false) else { return XCTFail() }
        XCTAssertNotEqual(next.episode, a.episode)
    }

    /// A grant that came in while A's try was waiting is retried for A, and doesn't leak to B.
    func testAGrantWhileWaitingIsKeptPerStrap() {
        var w = BatteryWarning()
        guard case .warn(let a) = w.reading(14, strap: strapA, warned: false) else { return XCTFail() }
        XCTAssertEqual(w.permissionGranted(selected: strapA) { _ in false }, .none)
        XCTAssertFalse(w.finished(a, accepted: false))
        XCTAssertFalse(w.retryAfterGrant(for: strapB))
        XCTAssertTrue(w.retryAfterGrant(for: strapA))
    }

    func testFlagsArePerStrap() {
        var h = Host(selected: strapA)
        h.read(14)
        h.selected = strapB
        h.warning.strapChanged()
        h.read(14)
        XCTAssertEqual(h.shown, [14, 14])
        XCTAssertEqual(h.warned, [strapA, strapB])
        // A's flag stays until A itself reads 15% or more.
        h.read(50)
        XCTAssertEqual(h.warned, [strapA])
    }

    func testRecoveryIsReportedOnlyForAWarnedStrap() {
        var w = BatteryWarning()
        XCTAssertEqual(w.reading(80, strap: strapA, warned: false), .none)
        XCTAssertEqual(w.reading(80, strap: strapA, warned: true), .recovered(strapA))
    }
}
