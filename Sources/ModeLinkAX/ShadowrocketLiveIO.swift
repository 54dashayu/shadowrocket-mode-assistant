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
            guard app.processIdentifier == processIdentifier else {
                lastReadFailure = .targetUnavailable(.processChanged)
                return nil
            }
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
        guard let (initialApp, _) = preflight() else { return }
        guard prepareVisibleTargetForWrite(initialApp) else {
            actionFailureLatch = "全局路由切换前，未能确认 Shadowrocket 已处于可见的严格目标状态；未执行写入"
            return
        }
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
            guard isVerifiedVisible(app) else {
                actionFailureLatch = "路由选择前目标不可见；未按选项"
                return
            }
            let choiceOutcome = reader.pressNativeRouteChoice(target.route)
            guard choiceOutcome == .pressed else {
                actionFailureLatch = "无法按下已校验的全局路由选项「\(target.route.rawValue)」：\(choiceOutcome)"
                return
            }
        }

        // After the option press the chooser closes itself. Use the existing
        // readback (with its verified navigation and transient retry) to
        // prove the actual route, not the button's exit code.
        guard waitForStableReadback(target, routeOnly: true) else {
            actionFailureLatch = "已按下全局路由选择项，但未连续确认目标路由 \(target.route.rawValue)"
            return
        }
    }

    private func isVerifiedVisible(_ app: NSRunningApplication) -> Bool {
        guard case .success(let current) = ShadowrocketAXTarget.locate(),
              current.processIdentifier == processIdentifier,
              app.processIdentifier == processIdentifier,
              ShadowrocketAXTrust.status() == .allowed else { return false }
        return !current.isHidden
    }

    /// A foreground handoff is cooperative on current macOS and may be
    /// denied e.g. when another program is frontmost. Request it once, but
    /// never force it or use coordinates. The actual write boundary remains
    /// the verified visible process, exact AX chooser and fresh readback.
    private func prepareVisibleTargetForWrite(_ app: NSRunningApplication) -> Bool {
        guard isVerifiedVisible(app) else { return false }
        if NSWorkspace.shared.frontmostApplication?.processIdentifier == processIdentifier {
            return true
        }
        if #available(macOS 14.0, *), NSApp.isActive {
            NSApp.yieldActivation(to: app)
            _ = app.activate(from: NSRunningApplication.current, options: [.activateAllWindows])
        } else {
            _ = app.activate(options: [.activateAllWindows])
        }
        let deadline = min(operationDeadline, Date().addingTimeInterval(1.0))
        while Date() < deadline {
            guard isVerifiedVisible(app) else { return false }
            if NSWorkspace.shared.frontmostApplication?.processIdentifier == processIdentifier {
                return true
            }
            _ = RunLoop.main.run(mode: .default, before: Date().addingTimeInterval(0.10))
        }
        // Target-directed AX actions may be safe on a visible background
        // window, unlike coordinate clicks. Use the existing strict
        // fresh-read and exact selector gates; no success without stable
        // readback, and never retry an uncertain write.
        return isVerifiedVisible(app)
    }

    /// A successful AXPress is not confirmation. Wait for consecutive
    /// actual observations; never re-issue an uncertain press.
    private func waitForStableReadback(_ target: ModeTarget, routeOnly: Bool) -> Bool {
        let deadline = min(operationDeadline, Date().addingTimeInterval(12.0))
        var stable = StableModeReadback()
        while Date() < deadline {
            guard case .success(let app) = ShadowrocketAXTarget.locate(),
                  app.processIdentifier == processIdentifier,
                  ShadowrocketAXTrust.status() == .allowed else { return false }
            let remaining = min(deadline.timeIntervalSinceNow, 4.0)
            guard remaining > 0.05 else { break }
            switch ShadowrocketReadback(processIdentifier: processIdentifier).readFullState(within: remaining) {
            case .success(let state):
                if stable.observe(state.observation, target: target, routeOnly: routeOnly) {
                    return true
                }
            case .failure(let failure):
                stable.reset()
                lastReadFailure = failure
            }
            Thread.sleep(forTimeInterval: 0.20)
        }
        return false
    }

    public func requestSetProxyType(_ target: ModeTarget) {
        lastTypeFailure = nil
        guard actionFailureLatch == nil else { return }
        guard let (initialApp, _) = preflight() else { return }
        guard prepareVisibleTargetForWrite(initialApp) else {
            actionFailureLatch = "代理类型切换前未确认目标仍可见；未执行写入"
            return
        }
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
            guard isVerifiedVisible(app) else {
                actionFailureLatch = "代理类型选择前目标不可见；未按选项"
                return
            }
            let choiceOutcome = reader.pressProxyTypeChoice(target.proxyType)
            if choiceOutcome == .missing { continue }
            guard choiceOutcome == .pressed else {
                lastTypeFailure = .pressChoice(choiceOutcome)
                actionFailureLatch = "选择代理类型失败：\(choiceOutcome)"
                return
            }
            guard waitForStableReadback(target, routeOnly: false) else {
                lastTypeFailure = .timeout
                actionFailureLatch = "代理类型选择已按下，但未连续读回目标路由、代理类型与 VPN"
                return
            }
            lastTypeFailure = nil
            return
        }
        lastTypeFailure = .timeout
        actionFailureLatch = "代理类型选择器未出现或无法确认"
    }
}
