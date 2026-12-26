import Foundation

/// Pure policy. No I/O, no AX, no Shortcuts, no persistence.
/// It only chooses one next action from a fully-observed state.
public enum Policy {
    public static func nextAction(target: ModeTarget, from observation: Observation) -> Decision {
        if !observation.accessibilityTrusted { return .stop(.accessibilityDenied) }
        if !observation.targetAppRunning { return .stop(.targetAppNotRunning) }
        if !observation.uiRecognized { return .stop(.uiNotRecognized) }
        guard let vpn = observation.vpnConnected else { return .stop(.vpnUnknown) }
        if !vpn { return .stop(.vpnDisconnected) }
        guard let route = observation.route else { return .stop(.routeUnknown) }
        guard let proxyType = observation.proxyType else { return .stop(.proxyTypeUnknown) }

        if route == target.route && proxyType == target.proxyType {
            return .alreadySatisfied
        }

        // Route first: call the existing official routing sub-shortcut.
        // Never touch proxy type until the route was read back successfully.
        if route != target.route {
            return .perform(.runRouteShortcut(target))
        }

        // The proxy type differs. The concrete adapter may use a deterministic
        // UI selection, or the official ToggleTUN only after this exact read.
        return .perform(.setProxyType(target, target.proxyType))
    }

    public static func isFullyVerified(target: ModeTarget, in observation: Observation) -> Bool {
        observation.accessibilityTrusted &&
            observation.targetAppRunning &&
            observation.uiRecognized &&
            observation.vpnConnected == true &&
            observation.route == target.route &&
            observation.proxyType == target.proxyType
    }
}
