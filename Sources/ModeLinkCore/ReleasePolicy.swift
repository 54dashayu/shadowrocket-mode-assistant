import Foundation

public enum SwitchAvailability: Equatable, Sendable {
    case available
    case unavailableDirectNeedsLocalFallback
}

/// Release-only policy. The verified core remains in `Policy`/`Coordinator`;
/// these rules only decide which choices the normal UI offers and when a
/// successful window may collapse.
public enum ReleasePolicy {
    public static let recoveryTarget: ModeTarget = .daily

    /// Global direct is enabled only after this app's own verified local
    /// recovery self-test passed (a safe green→blue→green timed roundtrip).
    /// Before that it stays visible but disabled.
    public static func availability(of target: ModeTarget,
                                    recoveryVerified: Bool = false) -> SwitchAvailability {
        if target == .globalDirect && !recoveryVerified {
            return .unavailableDirectNeedsLocalFallback
        }
        return .available
    }

    public static func canBeginSwitch(_ target: ModeTarget, inFlight: Bool,
                                      recoveryVerified: Bool = false) -> Bool {
        !inFlight && availability(of: target, recoveryVerified: recoveryVerified) == .available
    }

    /// Only a fully read-back success (or a freshly verified already-at-target)
    /// may collapse the window. Stopped/failed/busy outcomes stay visible.
    public static func shouldCollapseWindow(_ outcome: RunOutcome) -> Bool {
        switch outcome {
        case .success, .alreadySatisfied:
            return true
        case .blocked, .failed, .busy:
            return false
        }
    }

    public static let directUnavailableText =
        "全局直连在独立可靠的本机回退验证完成前禁用；未执行任何切换。"

    public static let manualRecoveryText =
        "如「恢复日常（本机）」仍失败：打开 Shadowrocket 窗口，在首页把「全局路由」选为「配置」，到 设置→代理→代理类型 选为「HTTP」，再回到本 App 重新读取。此过程不需要 Harness 或网络。"
}
