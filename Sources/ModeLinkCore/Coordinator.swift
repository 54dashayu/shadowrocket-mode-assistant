import Foundation

/// The real implementation of this protocol is deliberately not connected to
/// the UI in this research phase. Tests use MockIO only.
public protocol ModeLinkIO: AnyObject {
    /// Must freshly read both UI values and VPN state. Never return a cached mode.
    func observe() -> Observation
    /// Run the existing official routing sub-shortcut on a serial executor.
    func requestSetRoute(_ target: ModeTarget)
    /// Change proxy type using the chosen adapter; re-read is done by Coordinator.
    func requestSetProxyType(_ target: ModeTarget)
}

public enum RunOutcome: Equatable, Sendable {
    case alreadySatisfied(Observation)
    case success(before: Observation, after: Observation)
    case blocked(StopReason, Observation)
    case failed(StopReason, before: Observation, after: Observation)
    case busy
}

/// Single-flight coordinator. One pass can execute at most:
///   route setter -> fresh read -> proxy-type setter -> fresh read.
/// If the route readback fails, it never proceeds to proxy type.
public final class Coordinator {
    private let io: ModeLinkIO
    private var inFlight = false

    public init(io: ModeLinkIO) {
        self.io = io
    }

    /// Call from a serial queue/actor. The in-flight flag rejects duplicate taps.
    public func request(_ target: ModeTarget) -> RunOutcome {
        guard !inFlight else { return .busy }
        inFlight = true
        defer { inFlight = false }

        let before = io.observe()
        switch Policy.nextAction(target: target, from: before) {
        case .alreadySatisfied:
            return .alreadySatisfied(before)
        case .stop(let reason):
            return .blocked(reason, before)
        case .perform(.runRouteShortcut):
            io.requestSetRoute(target)
            let afterRoute = io.observe()
            let next = Policy.nextAction(target: target, from: afterRoute)
            switch next {
            case .alreadySatisfied:
                return .success(before: before, after: afterRoute)
            case .stop(let reason):
                return .blocked(reason, afterRoute)
            case .perform(.setProxyType):
                return self.requestProxyType(target, before: before)
            case .perform(.runRouteShortcut):
                return .failed(.readbackMismatch, before: before, after: afterRoute)
            }
        case .perform(.setProxyType):
            return self.requestProxyType(target, before: before)
        }
    }

    private func requestProxyType(_ target: ModeTarget, before: Observation) -> RunOutcome {
        io.requestSetProxyType(target)
        let after = io.observe()
        if Policy.isFullyVerified(target: target, in: after) {
            return .success(before: before, after: after)
        }
        switch Policy.nextAction(target: target, from: after) {
        case .stop(let reason):
            return .blocked(reason, after)
        case .alreadySatisfied, .perform:
            return .failed(.readbackMismatch, before: before, after: after)
        }
    }
}
