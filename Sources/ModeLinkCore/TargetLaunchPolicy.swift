import Foundation

/// A missing UI process is not evidence that the VPN has disconnected.
/// Only explicit user-facing preflight may open the exact verified target
/// while its system VPN is already connected. No recovery timer uses this.
public enum TargetLaunchPolicy {
    public static func mayLaunch(targetNotRunning: Bool,
                                 installedIdentityMatches: Bool,
                                 signatureValid: Bool,
                                 targetPermissionAllowed: Bool,
                                 vpn: VPNConnectionState,
                                 userPreflight: Bool) -> Bool {
        targetNotRunning && installedIdentityMatches && signatureValid &&
            targetPermissionAllowed && vpn == .connected && userPreflight
    }
}
