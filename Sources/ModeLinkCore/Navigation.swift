import Foundation

public enum FieldGoal: Equatable, Sendable {
    case route
    case proxyType
}

public enum NavigationStop: Equatable, Sendable {
    case missingControl(RecognizedControl)
    case ambiguousControl(RecognizedControl)
    case noProgress
    case stepLimit
}

public enum NavigationDecision: Equatable, Sendable {
    case goalVisible
    case press(RecognizedControl)
    case stop(NavigationStop)
}

/// Pure, deliberately boring policy for read-only navigation.
/// It can only choose one of the exact, allow-listed AX control labels.
public enum NavigationPolicy {
    public static func decision(goal: FieldGoal, context: ScreenContext) -> NavigationDecision {
        switch goal {
        case .route:
            if context.state.route != nil { return .goalVisible }
            return chooseRequiredControl(.home, context: context)

        case .proxyType:
            if context.state.proxyType != nil { return .goalVisible }

            // From settings, an exact "代理" control must exist. On the home
            // page we first go to "设置". The same bounded navigation session
            // records loops so a control that does nothing cannot repeat forever.
            if context.uniqueControls.contains(.proxy) {
                return .press(.proxy)
            }
            if context.ambiguousControls.contains(.proxy) {
                return .stop(.ambiguousControl(.proxy))
            }
            if context.uniqueControls.contains(.settings) {
                return .press(.settings)
            }
            if context.ambiguousControls.contains(.settings) {
                return .stop(.ambiguousControl(.settings))
            }
            return chooseRequiredControl(.home, context: context)
        }
    }

    private static func chooseRequiredControl(_ control: RecognizedControl,
                                              context: ScreenContext) -> NavigationDecision {
        if context.uniqueControls.contains(control) { return .press(control) }
        if context.ambiguousControls.contains(control) {
            return .stop(.ambiguousControl(control))
        }
        return .stop(.missingControl(control))
    }
}

private struct ScreenSignature: Hashable {
    let route: Route?
    let proxyType: ProxyType?
    let uniqueControls: Set<RecognizedControl>
    let ambiguousControls: Set<RecognizedControl>

    init(_ context: ScreenContext) {
        route = context.state.route
        proxyType = context.state.proxyType
        uniqueControls = context.uniqueControls
        ambiguousControls = context.ambiguousControls
    }
}

/// After a press, an AXSelected flag can flip before the page content renders.
/// A navigation decision must wait until the changed context is stable for a
/// short interval. This pure state machine lets the offline suite cover that
/// timing behavior without any Accessibility call.
public struct ScreenChangeSettler {
    private let previous: ScreenContext
    private let settleDuration: TimeInterval
    private var changed: ScreenContext?
    private var stableSince: Date?

    public init(previous: ScreenContext, settleDuration: TimeInterval) {
        self.previous = previous
        self.settleDuration = settleDuration
    }

    /// Returns true only once a changed screen has been unchanged for
    /// `settleDuration`. Repeatedly observing the old screen returns false.
    public mutating func observe(_ context: ScreenContext, at now: Date) -> Bool {
        if let changed {
            guard changed.sameActionableState(as: context) else {
                self.changed = context
                self.stableSince = now
                return false
            }
            guard let stableSince else { return false }
            return now.timeIntervalSince(stableSince) >= settleDuration
        }
        if !previous.sameActionableState(as: context) {
            changed = context
            stableSince = now
        }
        return false
    }
}

/// A bounded navigation session for one goal. The caller performs at most
/// `pressCount` presses; every next decision comes from a fresh context.
/// Repeating the same screen context, or exceeding the bound, stops.
public final class NavigationSession {
    public let goal: FieldGoal
    public let maxPresses: Int
    private var seen = Set<ScreenSignature>()
    public private(set) var pressCount = 0

    public init(goal: FieldGoal, maxPresses: Int = 4) {
        self.goal = goal
        self.maxPresses = maxPresses
    }

    public func decide(on context: ScreenContext) -> NavigationDecision {
        if case .goalVisible = NavigationPolicy.decision(goal: goal, context: context) {
            return .goalVisible
        }
        let signature = ScreenSignature(context)
        if seen.contains(signature) { return .stop(.noProgress) }
        seen.insert(signature)
        if pressCount >= maxPresses { return .stop(.stepLimit) }

        let decision = NavigationPolicy.decision(goal: goal, context: context)
        if case .press = decision { pressCount += 1 }
        return decision
    }
}
