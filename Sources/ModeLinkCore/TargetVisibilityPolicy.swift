import Foundation

/// Hiding is cosmetic and must not interrupt an active recovery or obscure
/// a partial/unverified result. A fresh read must refer to the same process.
public enum TargetVisibilityPolicy {
    public static func mayReveal(hidden: Bool, exactTarget: Bool,
                                 permissionAllowed: Bool, vpn: VPNConnectionState,
                                 userPreflight: Bool) -> Bool {
        hidden && exactTarget && permissionAllowed && vpn == .connected && userPreflight
    }

    public static func mayHide(exactSameProcess: Bool, fullyVerified: Bool,
                               pendingRecovery: Bool, permissionAllowed: Bool) -> Bool {
        exactSameProcess && fullyVerified && !pendingRecovery && permissionAllowed
    }
}
