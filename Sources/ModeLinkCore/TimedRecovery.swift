import Foundation

public enum TimedRecoveryKind: String, Codable, Equatable, Sendable {
    case safeSelfTest
    case directTrial
}

public enum TimedRecoveryPhase: String, Codable, Equatable, Sendable {
    case armed
    case awaitingTimer
    case recovering
}

public enum TimedRecoveryTimerOutcome: Equatable, Sendable {
    case notAwaitingTimer
    case notDue(TimeInterval)
    case automatic
    case windowClosed
}

public enum TimedRecoveryRelaunch: Equatable, Sendable {
    case interrupted
    case expired
}

/// Persisted state of a time-limited validation. It is created and written
/// BEFORE the first write of a first-time direct (or safe blue) trial.
///
/// Only an attempt that reached `.recovering` because its own timer fired
/// within [recoveryDueAt, recoveryWindowEndsAt] has `automaticEligible=true`.
/// A manual recovery, a switch failure, a late timer after sleep, or an app
/// relaunch sets eligibility to false. The app must not set its "verified"
/// defaults unless `canAwardAutomaticRecovery` was true after a fresh
/// successful readback of 配置+HTTP+VPN.
public struct TimedRecoveryAttempt: Codable, Equatable, Sendable {
    public let id: UUID
    public let kind: TimedRecoveryKind
    public let armedAt: Date
    public let expiresAt: Date
    public private(set) var phase: TimedRecoveryPhase
    public private(set) var recoveryDueAt: Date?
    public private(set) var recoveryWindowEndsAt: Date?
    public private(set) var recoveryAttempts: Int
    public private(set) var automaticEligible: Bool

    public static let recoveryDelay: TimeInterval = 8.0
    public static let timerGrace: TimeInterval = 3.0
    public static let defaultBudget: TimeInterval = 90.0
    public static let maxRecoveryAttempts: Int = 2

    public init(kind: TimedRecoveryKind, now: Date,
                budget: TimeInterval = TimedRecoveryAttempt.defaultBudget) {
        self.id = UUID()
        self.kind = kind
        self.armedAt = now
        self.expiresAt = now.addingTimeInterval(budget)
        self.phase = .armed
        self.recoveryDueAt = nil
        self.recoveryWindowEndsAt = nil
        self.recoveryAttempts = 0
        self.automaticEligible = false
    }

    /// Called only after the trial switch has been confirmed by a fresh
    /// two-field+VPN readback. It arms the 8-second return window.
    public mutating func recordSwitchVerified(at now: Date) -> Bool {
        guard phase == .armed, now <= expiresAt else { return false }
        let due = now.addingTimeInterval(Self.recoveryDelay)
        guard due.addingTimeInterval(Self.timerGrace) <= expiresAt else { return false }
        phase = .awaitingTimer
        recoveryDueAt = due
        recoveryWindowEndsAt = due.addingTimeInterval(Self.timerGrace)
        automaticEligible = true
        return true
    }

    /// The initial switch hit a blocked/failed/unknown/timeout outcome. The
    /// recovery obligation remains, but this attempt can never be awarded.
    public mutating func recordSwitchFailed() {
        phase = .recovering
        automaticEligible = false
        recoveryDueAt = nil
        recoveryWindowEndsAt = nil
    }

    /// A late/early timer must not be mistaken for the automatic path.
    public mutating func timerFired(at now: Date) -> TimedRecoveryTimerOutcome {
        guard phase == .awaitingTimer,
              let due = recoveryDueAt,
              let end = recoveryWindowEndsAt else {
            return .notAwaitingTimer
        }
        if now < due {
            return .notDue(due.timeIntervalSince(now))
        }
        phase = .recovering
        if now > end {
            automaticEligible = false
            return .windowClosed
        }
        return .automatic
    }

    /// The user clicked 恢复日常 (本机) before/while the timer. This is always
    /// a manual intervention and cannot earn an automatic-recovery credit.
    public mutating func manualRecoveryStarted() {
        phase = .recovering
        automaticEligible = false
    }

    public mutating func beginRecoveryAttempt() {
        recoveryAttempts += 1
    }

    /// Must be captured before clearing the attempt after a successful fresh
    /// daily readback.
    public var canAwardAutomaticRecovery: Bool {
        phase == .recovering && automaticEligible
    }

    /// An attempt still persisted at launch never continues its timer. Both
    /// outcomes are non-awardable; `expired` is only diagnostic wording.
    public mutating func noteRelaunch(now: Date) -> TimedRecoveryRelaunch {
        automaticEligible = false
        phase = .recovering
        return now > expiresAt ? .expired : .interrupted
    }
}
