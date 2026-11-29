import Foundation

/// When to tell the owner to charge the strap (docs/SPEC.md, Phase 2): a local notification once the strap's
/// battery (`2A19`) reads below 15%, once per low-battery episode.
///
/// An episode starts with the first valid reading below the threshold and ends only with a valid reading of 15% or
/// above: that's the only evidence the strap was charged. Missing or out-of-range readings change nothing. Whether a
/// strap has been warned is kept by the app, per strap, so reconnecting or relaunching during the episode doesn't
/// warn again; a recharge that happens entirely out of range can't be seen, and the next low reading after it is
/// still the same episode.
///
/// Warning takes a round trip to iOS (notification settings, then the request), and a reading, a strap change or a
/// permission answer can come in the meantime. So each try is an `Attempt` tied to a strap and that strap's episode,
/// only one is in flight per strap, and it's submitted only while that strap is still the selected one. Once iOS has
/// taken the request, it counts as long as that strap's episode is still the current one, even if another strap has
/// been chosen since: the owner has been told, so choosing the strap again while it's still low mustn't warn again.
public struct BatteryWarning: Sendable {
    public static let threshold = 15
    /// What `2A19` can report: a percentage. Anything else is a bad read.
    public static let validLevels = 0...100

    /// One try at warning: the strap it's for and the episode of that strap it belongs to.
    public struct Attempt: Equatable, Sendable {
        public let strap: UUID
        public let episode: Int
        public let level: Int
    }

    public enum Action: Equatable, Sendable {
        case none
        /// Check notification permission, then ask iOS to show the warning.
        case warn(Attempt)
        /// The strap has been charged: forget that it was warned.
        case recovered(UUID)
    }

    public static func isValid(_ level: Int) -> Bool { validLevels.contains(level) }

    /// Each strap's current episode. Only that strap's own reading of 15% or more moves it on.
    private var episodes: [UUID: Int] = [:]
    /// The try waiting on iOS, per strap, until iOS answers it or its episode ends.
    private var inFlight: [UUID: Attempt] = [:]
    /// Straps for which permission was granted while a try was waiting on iOS, so its answer may predate the grant.
    private var grantedInFlight: Set<UUID> = []
    /// The current connection's latest valid reading, when it's low: what's warned about if permission is granted later.
    public private(set) var latestLow: (strap: UUID, level: Int)?

    public init() {}

    /// A battery reading from the selected strap. `warned`: whether that strap has been warned this episode.
    public mutating func reading(_ level: Int, strap: UUID, warned: Bool) -> Action {
        guard Self.isValid(level) else { return .none }
        guard level < Self.threshold else {
            latestLow = nil
            grantedInFlight.remove(strap)
            // The episode is over: a try still waiting on iOS no longer counts.
            if inFlight.removeValue(forKey: strap) != nil || warned {
                episodes[strap, default: 0] += 1
            }
            return warned ? .recovered(strap) : .none
        }
        latestLow = (strap, level)
        return attempt(strap: strap, level: level, warned: warned)
    }

    /// Notification permission was just granted: warn about the current connection's latest low reading, unless that
    /// strap was warned already.
    public mutating func permissionGranted(selected: UUID?, warned: (UUID) -> Bool) -> Action {
        guard let low = latestLow, low.strap == selected else { return .none }
        if inFlight[low.strap] != nil { grantedInFlight.insert(low.strap) }
        return attempt(strap: low.strap, level: low.level, warned: warned(low.strap))
    }

    /// The link dropped: its readings no longer stand for the strap's charge. The episode goes on.
    public mutating func disconnected() { latestLow = nil }

    /// Another strap was chosen, or the strap forgotten: the latest reading was the old strap's. Its episode goes on,
    /// and so does a try for it that iOS hasn't answered yet: if iOS takes it, the old strap has been warned.
    public mutating func strapChanged() { latestLow = nil }

    /// Whether to submit `attempt` now: it's the try in flight for its strap, and that strap is the selected one.
    public func isCurrent(_ attempt: Attempt, selected: UUID?) -> Bool {
        inFlight[attempt.strap] == attempt && attempt.strap == selected
    }

    /// iOS has answered `attempt` (`accepted`: it took the request). Returns whether to record its strap as warned: when
    /// iOS took it and that strap's episode hasn't ended since, whichever strap is selected now. If it didn't, the next
    /// low reading may try again, and so may a permission grant that came in while this one was waiting
    /// (`retryAfterGrant`).
    public mutating func finished(_ attempt: Attempt, accepted: Bool) -> Bool {
        guard inFlight[attempt.strap] == attempt else { return false }
        inFlight[attempt.strap] = nil
        if accepted { grantedInFlight.remove(attempt.strap) }
        return accepted
    }

    /// Whether a permission grant arrived while a try for `strap` that has since failed was waiting on iOS: if so,
    /// call `permissionGranted` again. Asking clears it.
    public mutating func retryAfterGrant(for strap: UUID) -> Bool {
        guard inFlight[strap] == nil else { return false }
        return grantedInFlight.remove(strap) != nil
    }

    private mutating func attempt(strap: UUID, level: Int, warned: Bool) -> Action {
        guard !warned, inFlight[strap] == nil else { return .none }
        let a = Attempt(strap: strap, episode: episodes[strap, default: 0], level: level)
        inFlight[strap] = a
        return .warn(a)
    }
}
