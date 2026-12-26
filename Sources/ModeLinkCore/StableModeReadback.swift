import Foundation

/// Require two consecutive fresh observations of the requested field(s).
/// A mismatch/unknown/disconnect resets the streak. This is a read-only
/// acknowledgement, never permission to replay a write.
public struct StableModeReadback {
    private var previousRoute: Route?
    private var previousType: ProxyType?
    private var consecutive = 0

    public init() {}

    public mutating func observe(_ state: Observation, target: ModeTarget,
                                 routeOnly: Bool) -> Bool {
        let matches = state.targetAppRunning && state.accessibilityTrusted &&
            state.uiRecognized && state.vpnConnected == true &&
            state.route == target.route && state.proxyType != nil &&
            (routeOnly || state.proxyType == target.proxyType)
        guard matches else {
            reset()
            return false
        }
        if previousRoute == state.route && previousType == state.proxyType {
            consecutive += 1
        } else {
            previousRoute = state.route
            previousType = state.proxyType
            consecutive = 1
        }
        return consecutive >= 2
    }
    public mutating func reset() {
        previousRoute = nil; previousType = nil; consecutive = 0
    }
}
