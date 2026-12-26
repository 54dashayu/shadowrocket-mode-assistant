import Foundation
import AppKit
import ModeLinkCore

public enum ProxyTypeActionFailure: Equatable, Sendable {
    case scanFailed(AXProbeError)
    case scanTruncated
    case proxyTypeFieldMissing
    case alreadyAtTarget
    case preflightNotNeeded
    case pressField(AXControlPressOutcome)
    case pressChoice(AXControlPressOutcome)
    case timeout
}

/// One live operation adapter. Its deadline starts at construction; all reads
/// and sub-actions use the same remaining budget. The Coordinator still decides
/// whether an action is needed after every fresh observation.
public final class ShadowrocketLiveIO: ModeLinkIO {
    public let processIdentifier: pid_t
    public let operationDeadline: Date
    public private(set) var lastReadFailure: ReadbackFailure?
    public private(set) var lastShortcutOutcome: ShortcutRunOutcome?
    public private(set) var lastTypeFailure: ProxyTypeActionFailure?
    private var actionFailureLatch: String?

    public init(processIdentifier: pid_t, operationTimeout: TimeInterval = 45.0) {
        self.processIdentifier = processIdentifier
        self.operationDeadline = Date().addingTimeInterval(operationTimeout)
    }

    private var remaining: TimeInterval { operationDeadline.timeIntervalSinceNow }

    public func observe() -> Observation {
        if let latched = actionFailureLatch {
            let failure = ReadbackFailure.actionFailed(latched)
            lastReadFailure = failure
            return failureObservation(for: failure)
        }
        guard let (_, state) = preflight() else {
            return failureObservation(for: lastReadFailure ?? .operationTimedOut)
        }
        lastReadFailure = nil
        return state.observation
    }

    /// Fresh permission check, exact app identity/locate, and a real readback
    /// happen immediately before each action. Nothing is accepted from cache.
    private func preflight() -> (NSRunningApplication, ReadbackState)? {
        let timeLeft = remaining
        guard timeLeft > 0.05 else {
            lastReadFailure = .operationTimedOut
            return nil
        }

        switch ShadowrocketAXTarget.locate() {
        case .failure(let error):
            lastReadFailure = .targetUnavailable(error)
            return nil
        case .success(let app):
            let readback = ShadowrocketReadback(processIdentifier: app.processIdentifier)
            switch readback.readFullState(within: min(6.0, timeLeft)) {
            case .success(let state):
                lastReadFailure = nil
                return (app, state)
            case .failure(let failure):
                lastReadFailure = failure
                return nil
            }
        }
    }

    private func failureObservation(for failure: ReadbackFailure) -> Observation {
        let trustDenied: Bool
        if case .targetTrustNotAllowed = failure { trustDenied = true } else { trustDenied = false }
        let appMissing: Bool
        if case .targetUnavailable = failure { appMissing = true } else { appMissing = false }
        return Observation(accessibilityTrusted: !trustDenied,
                           targetAppRunning: !appMissing,
                           uiRecognized: false,
                           vpnConnected: nil,
                           route: nil,
                           proxyType: nil)
    }

    public func requestSetRoute(_ target: ModeTarget) {
        lastShortcutOutcome = nil
        guard actionFailureLatch == nil else { return }
        guard let (app, state) = preflight() else { return }
        guard Policy.nextAction(target: target, from: state.observation) ==
                .perform(.runRouteShortcut(target)) else {
            // State may have changed since Coordinator's observation. Do not act.
            return
        }

        let timeLeft = remaining
        guard timeLeft > 0.05 else {
            actionFailureLatch = "总操作时间预算耗尽，未打开全局路由选择页"
            return
        }

        // The native chooser replaces the previously unreliable shortcut-only
        // route setter. It is read-only navigation until the single exact
        // target AXStaticText option is pressed. No coordinates, no blind
        // controls, and no auto-retry of an uncertain press.
        let reader = ShadowrocketAXReader(processIdentifier: app.processIdentifier)
        let routingReadback = ShadowrocketReadback(processIdentifier: app.processIdentifier)
        let homeDeadline = min(operationDeadline, Date().addingTimeInterval(6.0))
        if let failure = routingReadback.bringRouteFieldIntoView(deadline: homeDeadline) {
            lastReadFailure = failure
            actionFailureLatch = "未能把首页的全局路由控件带入可读界面：\(failure.message)"
            return
        }
        let fieldOutcome = reader.pressGlobalRouteControl()
        guard fieldOutcome == .pressed else {
            actionFailureLatch = "无法按下唯一的全局路由控件：\(fieldOutcome)"
            return
        }

        let chooserDeadline = min(operationDeadline, Date().addingTimeInterval(4.0))
        var pending: NativeRouteChooserDecision?
        var chosen: NativeRouteChooserDecision?
        var lastInvalid: String?
        while Date() < chooserDeadline {
            let decision = reader.routeChooserDecision(for: target.route)
            switch decision {
            case .waiting:
                pending = nil
                lastInvalid = nil
            case .invalid(let why):
                pending = nil
                lastInvalid = why
            case .select, .alreadySelected:
                if let pending, pending == decision {
                    chosen = decision
                } else {
                    pending = decision
                }
            }
            if chosen != nil { break }
            Thread.sleep(forTimeInterval: 0.15)
        }
        guard let chosen else {
            actionFailureLatch = "全局路由选择页未通过严格校验" +
                (lastInvalid.map { "：\($0)" } ?? "（等待超时）")
            return
        }
        if case .select = chosen {
            let choiceOutcome = reader.pressNativeRouteChoice(target.route)
            guard choiceOutcome == .pressed else {
                actionFailureLatch = "无法按下已校验的全局路由选项「\(target.route.rawValue)」：\(choiceOutcome)"
                return
            }
        }

        // After the option press the chooser closes itself. Use the existing
        // readback (with its verified navigation and transient retry) to
        // prove the actual route, not the button's exit code.
        let routeDeadline = min(operationDeadline, Date().addingTimeInterval(12.0))
        while Date() < routeDeadline {
            let timeLeft = remaining
            guard timeLeft > 0.05 else { break }
            let readback = ShadowrocketReadback(processIdentifier: app.processIdentifier)
            switch readback.readFullState(within: min(4.0, timeLeft)) {
            case .success(let state):
                if state.route == target.route { return }
            case .failure(let failure):
                lastReadFailure = failure
            }
            Thread.sleep(forTimeInterval: 0.2)
        }
        actionFailureLatch = "已按下全局路由选择项，但重新读回仍未确认目标路由 \(target.route.rawValue)"
    }

    /// Some Shadowrocket route updates only become visible in AX after the
    /// app really is frontmost. Activate, then wait briefly for the actual
    /// NSWorkspace frontmost identity to match; repeat a few times.
    private static func ensureShadowrocketFront(_ app: NSRunningApplication) {
        for _ in 0..<20 {
            if NSWorkspace.shared.frontmostApplication?.processIdentifier == app.processIdentifier {
                return
            }
            _ = app.activate(options: [.activateAllWindows])
            Thread.sleep(forTimeInterval: 0.10)
        }
    }

    public func requestSetProxyType(_ target: ModeTarget) {
        lastTypeFailure = nil
        guard actionFailureLatch == nil else { return }
        guard let (app, state) = preflight() else { return }
        let decision = Policy.nextAction(target: target, from: state.observation)
        guard decision == .perform(.setProxyType(target, target.proxyType)) else {
            lastTypeFailure = .preflightNotNeeded
            return
        }
        guard remaining > 0.05 else {
            lastTypeFailure = .timeout
            actionFailureLatch = "总操作时间预算耗尽，未选择代理类型"
            return
        }

        let reader = ShadowrocketAXReader(processIdentifier: app.processIdentifier)
        let scan = reader.scanRelevantFields()
        if let error = scan.error { lastTypeFailure = .scanFailed(error); return }
        if scan.truncated { lastTypeFailure = .scanTruncated; return }
        let context = ScreenContextExtractor.from(scan.rows)
        guard let current = context.state.proxyType else {
            lastTypeFailure = .proxyTypeFieldMissing
            return
        }
        guard current != target.proxyType else {
            lastTypeFailure = .alreadyAtTarget
            return
        }

        let fieldOutcome = reader.pressProxyTypeControl()
        guard fieldOutcome == .pressed else {
            lastTypeFailure = .pressField(fieldOutcome)
            return
        }

        // The real chooser is a same-window page, not a popup. Poll briefly for
        // its strict shape (AXHeading 代理类型 + exactly HTTP / None, TUN 模式
        // as AXStaticText options, exactly one selected, each AXPress-capable).
        // No blind ToggleTUN path exists here.
        for _ in 0..<20 {
            guard Date() < operationDeadline else {
                lastTypeFailure = .timeout
                actionFailureLatch = "选择代理类型超时"
                return
            }
            Thread.sleep(forTimeInterval: 0.15)
            let choiceOutcome = reader.pressProxyTypeChoice(target.proxyType)
            if choiceOutcome == .missing { continue }
            guard choiceOutcome == .pressed else {
                lastTypeFailure = .pressChoice(choiceOutcome)
                actionFailureLatch = "选择代理类型失败：\(choiceOutcome)"
                return
            }
            lastTypeFailure = nil
            return
        }
        lastTypeFailure = .timeout
        actionFailureLatch = "代理类型选择器未出现或无法确认"
    }
}
