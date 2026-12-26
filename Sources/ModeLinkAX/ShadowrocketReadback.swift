import Foundation
import ModeLinkCore

public enum ReadbackFailure: Error, Equatable, Sendable {
    case targetTrustNotAllowed
    case targetTrustStatusUnavailable
    case targetUnavailable(ShadowrocketAXTarget.LocateError)
    case scanFailed(AXProbeError)
    case scanTruncated
    case navigationStop(NavigationStop, String)
    case controlPressFailed(RecognizedControl, AXControlPressOutcome)
    case postPressTimeout(FieldGoal)
    case operationTimedOut
    case missingField(FieldGoal)
    case vpnProbe(VPNProbeOutcome)
    case actionFailed(String)

    public var message: String {
        switch self {
        case .targetTrustNotAllowed: return "该 App 尚未获得仅针对 Shadowrocket 的临时访问许可。"
        case .targetTrustStatusUnavailable: return "此系统的目标级权限检查不可用。"
        case .targetUnavailable(let error):
            return "未找到唯一符合版本/路径的 Shadowrocket（\(error)）。"
        case .scanFailed(let error): return "AX 读取失败：\(error.label)。"
        case .scanTruncated: return "AX 树读取被节点/深度上限截断，无法证明唯一性。"
        case .navigationStop(let stop, let detail):
            return "导航停止：\(stop)（\(detail)）。"
        case .controlPressFailed(let control, let outcome):
            return "无法按下已识别控件「\(control.rawValue)」（\(outcome)）。"
        case .postPressTimeout(let goal): return "导航后等待页面变化超时（\(goal)）。"
        case .operationTimedOut: return "本次读取操作超出总时间预算，停止。"
        case .missingField(let goal): return "当前页仍未显示目标字段（\(goal)）。"
        case .vpnProbe(let outcome): return "系统 VPN 状态读取失败（\(outcome)）。"
        case .actionFailed(let detail): return "上一个切换动作失败/超时：\(detail)。不再继续。"
        }
    }
}

public struct ReadbackState: Equatable, Sendable {
    public let route: Route
    public let proxyType: ProxyType
    public let vpn: VPNConnectionState

    public init(route: Route, proxyType: ProxyType, vpn: VPNConnectionState) {
        self.route = route
        self.proxyType = proxyType
        self.vpn = vpn
    }

    public var observation: Observation {
        Observation(accessibilityTrusted: true,
                    targetAppRunning: true,
                    uiRecognized: true,
                    vpnConnected: SystemVPNStatusParser.vpnBool(vpn),
                    route: route,
                    proxyType: proxyType)
    }

    public var proxyTypeDescription: String {
        proxyType == .http ? "HTTP" : "None（TUN）"
    }
}

/// Automated, strictly label-driven, read-only navigation plus full readback.
/// Only the three exact labels in `RecognizedControl` can be pressed.
public final class ShadowrocketReadback {
    private let reader: ShadowrocketAXReader
    public let postPressTimeout: TimeInterval
    public let contextSettleDuration: TimeInterval

    public init(processIdentifier: pid_t,
                postPressTimeout: TimeInterval = 2.0,
                contextSettleDuration: TimeInterval = 0.25) {
        self.reader = ShadowrocketAXReader(processIdentifier: processIdentifier)
        self.postPressTimeout = postPressTimeout
        self.contextSettleDuration = contextSettleDuration
    }

    /// One true deadline covers route + navigation + proxy type + VPN read.
    public func readFullState(within timeout: TimeInterval = 6.0)
        -> Result<ReadbackState, ReadbackFailure> {
        let deadline = Date().addingTimeInterval(timeout)
        switch ShadowrocketAXTrust.status() {
        case .allowed: break
        case .notAllowed: return .failure(.targetTrustNotAllowed)
        case .unavailable: return .failure(.targetTrustStatusUnavailable)
        }

        let routeAttempt = navigate(goal: .route, deadline: deadline)
        let route: Route
        switch routeAttempt {
        case .failure(let failure): return .failure(failure)
        case .success(let context):
            guard let value = context.state.route else {
                return .failure(.missingField(.route))
            }
            route = value
        }

        let proxyAttempt = navigate(goal: .proxyType, deadline: deadline)
        let proxyType: ProxyType
        switch proxyAttempt {
        case .failure(let failure): return .failure(failure)
        case .success(let context):
            guard let value = context.state.proxyType else {
                return .failure(.missingField(.proxyType))
            }
            proxyType = value
        }

        let remaining = deadline.timeIntervalSinceNow
        guard remaining > 0 else { return .failure(.operationTimedOut) }
        let vpnResult = SystemVPNStatusProbe.read(timeout: min(2.0, remaining))
        switch vpnResult {
        case .state(let vpn):
            return .success(ReadbackState(route: route, proxyType: proxyType, vpn: vpn))
        default:
            return .failure(.vpnProbe(vpnResult))
        }
    }

    /// Read-only: bring the native home page (with the 全局路由 field) into
    /// view. Used before pressing the verified route chooser; this never
    /// changes route or proxy type.
    func bringRouteFieldIntoView(deadline: Date) -> ReadbackFailure? {
        switch navigate(goal: .route, deadline: deadline) {
        case .success: return nil
        case .failure(let failure): return failure
        }
    }

    private func navigate(goal: FieldGoal, deadline: Date)
        -> Result<ScreenContext, ReadbackFailure> {
        let session = NavigationSession(goal: goal)
        var pendingContext: ScreenContext?

        while Date() < deadline {
            let context: ScreenContext
            if let pending = pendingContext {
                context = pending
                pendingContext = nil
            } else {
                switch readContext() {
                case .success(let value): context = value
                case .failure(let failure):
                    if Self.isTransientAXFailure(failure), Date() < deadline {
                        Thread.sleep(forTimeInterval: 0.10)
                        continue
                    }
                    return .failure(failure)
                }
            }

            switch session.decide(on: context) {
            case .goalVisible:
                return .success(context)
            case .stop(let stop):
                let detail = Self.diagnostic(for: stop, in: context) +
                    "；" + context.rootDiagnostic
                return .failure(.navigationStop(stop, detail))
            case .press(let control):
                let outcome = reader.pressRecognizedControl(control)
                guard outcome == .pressed else {
                    return .failure(.controlPressFailed(control, outcome))
                }
                let changed = waitForContextChange(from: context, goal: goal, deadline: deadline)
                switch changed {
                case .success(let newContext): pendingContext = newContext
                case .failure(let failure): return .failure(failure)
                }
            }
        }
        return .failure(.operationTimedOut)
    }

    private func waitForContextChange(from previous: ScreenContext,
                                      goal: FieldGoal,
                                      deadline: Date) -> Result<ScreenContext, ReadbackFailure> {
        let localDeadline = min(deadline, Date().addingTimeInterval(postPressTimeout))
        var settler = ScreenChangeSettler(previous: previous,
                                          settleDuration: contextSettleDuration)
        while Date() < localDeadline {
            Thread.sleep(forTimeInterval: 0.05)
            let context: ScreenContext
            switch readContext() {
            case .success(let value): context = value
            case .failure(let failure):
                if Self.isTransientAXFailure(failure), Date() < localDeadline {
                    Thread.sleep(forTimeInterval: 0.10)
                    continue
                }
                return .failure(failure)
            }
            if settler.observe(context, at: Date()) { return .success(context) }
        }
        return Date() >= deadline ? .failure(.operationTimedOut) : .failure(.postPressTimeout(goal))
    }

    private static func diagnostic(for stop: NavigationStop, in context: ScreenContext) -> String {
        switch stop {
        case .missingControl(let control), .ambiguousControl(let control):
            return context.controlDiagnostics[control] ?? "无控件诊断"
        case .noProgress: return "同一界面上下文重复，无进展"
        case .stepLimit: return "达到导航步数上限"
        }
    }

    /// A window/activation may invalidate an AX element during a transition.
    /// Retry only these two transient AX read errors, only while the overall
    /// operation deadline still has room; every other failure still stops.
    private static func isTransientAXFailure(_ failure: ReadbackFailure) -> Bool {
        if case .scanFailed(.invalidUIElement) = failure { return true }
        if case .scanFailed(.cannotComplete) = failure { return true }
        return false
    }

    /// Field state comes from the app-root scan that the previously verified
    /// 0.1.0 reader used. Navigation evidence comes only from the unique
    /// standard window. The two source summaries are deliberately tiny and
    /// contain only whitelist labels/states, roles and counts.
    private func readContext() -> Result<ScreenContext, ReadbackFailure> {
        let windowScan = reader.scanRelevantFields()
        if let error = windowScan.error { return .failure(.scanFailed(error)) }
        if windowScan.truncated { return .failure(.scanTruncated) }

        let appScan = reader.scanRelevantFieldsFromApplicationRoot()
        if let error = appScan.error { return .failure(.scanFailed(error)) }
        if appScan.truncated { return .failure(.scanTruncated) }

        let windowContext = ScreenContextExtractor.from(windowScan.rows)
        let appState = ScreenStateExtractor.extract(from: appScan.rows)
        let appRoute = appState.route?.rawValue ?? "未知"
        let appType = appState.proxyType?.rawValue ?? "未知"
        let winRoute = windowContext.state.route?.rawValue ?? "未知"
        let winType = windowContext.state.proxyType?.rawValue ?? "未知"
        let controls = windowContext.uniqueControls.map(\.rawValue).sorted().joined(separator: ",")
        let diag = "appRoot[nodes=\(appScan.scannedNodes),trunc=\(appScan.truncated),route=\(appRoute),type=\(appType)] " +
            "window[nodes=\(windowScan.scannedNodes),trunc=\(windowScan.truncated),route=\(winRoute),type=\(winType),controls=\(controls)] " +
            "tabGroup=\(windowContext.tabBarGroupID == nil ? "未确认" : "已识别"), selected=\(windowContext.selectedTab?.rawValue ?? "未知")"

        let context = ScreenContext(
            state: appState,
            uniqueControls: windowContext.uniqueControls,
            ambiguousControls: windowContext.ambiguousControls,
            controlDiagnostics: windowContext.controlDiagnostics,
            tabBarGroupID: windowContext.tabBarGroupID,
            selectedTab: windowContext.selectedTab,
            rootDiagnostic: diag
        )
        return .success(context)
    }
}
