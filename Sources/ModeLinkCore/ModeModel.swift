import Foundation

/// Values observed in the Shadowrocket accessibility interface.
/// Only these exact, known values may enter the planner.
public enum Route: String, CaseIterable, Equatable, Sendable {
    case config = "配置"
    case proxy = "代理"
    case direct = "直连"
}

/// The raw UI title for TUN is "None" on Shadowrocket 2.2.94.
/// We deliberately do not infer TUN from the absence of a system HTTP proxy.
public enum ProxyType: String, CaseIterable, Equatable, Sendable {
    case http = "HTTP"
    case noneTUN = "None"
}

public struct ModeTarget: Equatable, Sendable {
    public let emoji: String
    public let displayName: String
    public let route: Route
    public let proxyType: ProxyType
    public let menuTitle: String
    /// Existing sub-shortcut whose only routing effect is this target route.
    public let routeShortcutName: String

    public var proxyTypeDescription: String {
        switch proxyType {
        case .http: return "HTTP"
        case .noneTUN: return "None（TUN）"
        }
    }

    public var verifiedSuccessTitle: String {
        "\(emoji) \(displayName)｜已核验：全局路由＝\(route.rawValue)，代理类型＝\(proxyTypeDescription)"
    }

    public static let daily = ModeTarget(
        emoji: "🟢",
        displayName: "日常分流",
        route: .config,
        proxyType: .http,
        menuTitle: "🟢 日常分流（配置+HTTP）",
        routeShortcutName: "日常分流"
    )
    public static let globalProxy = ModeTarget(
        emoji: "🔵",
        displayName: "全局代理",
        route: .proxy,
        proxyType: .noneTUN,
        menuTitle: "🔵 全局代理（代理+TUN）",
        routeShortcutName: "全局代理"
    )
    public static let globalDirect = ModeTarget(
        emoji: "🟠",
        displayName: "全局直连",
        route: .direct,
        proxyType: .http,
        menuTitle: "🟠 全局直连（直连+HTTP）",
        routeShortcutName: "直连模式"
    )
    public static let all: [ModeTarget] = [.daily, .globalProxy, .globalDirect]
}

/// `nil` means "not known". It must never be converted into a guess.
public struct Observation: Equatable, Sendable {
    public var accessibilityTrusted: Bool
    public var targetAppRunning: Bool
    public var uiRecognized: Bool
    public var vpnConnected: Bool?
    public var route: Route?
    public var proxyType: ProxyType?

    public init(
        accessibilityTrusted: Bool,
        targetAppRunning: Bool,
        uiRecognized: Bool,
        vpnConnected: Bool?,
        route: Route?,
        proxyType: ProxyType?
    ) {
        self.accessibilityTrusted = accessibilityTrusted
        self.targetAppRunning = targetAppRunning
        self.uiRecognized = uiRecognized
        self.vpnConnected = vpnConnected
        self.route = route
        self.proxyType = proxyType
    }

    public static func trusted(route: Route?, proxyType: ProxyType?, vpnConnected: Bool? = true) -> Observation {
        Observation(
            accessibilityTrusted: true,
            targetAppRunning: true,
            uiRecognized: true,
            vpnConnected: vpnConnected,
            route: route,
            proxyType: proxyType
        )
    }
}

public enum StopReason: Equatable, Sendable {
    case accessibilityDenied
    case targetAppNotRunning
    case targetAppAmbiguous
    case targetAppVersionMismatch
    case uiNotRecognized
    case vpnDisconnected
    case vpnUnknown
    case routeUnknown
    case proxyTypeUnknown
    case readbackMismatch

    public var message: String {
        switch self {
        case .accessibilityDenied: return "辅助功能权限未授予；未做任何切换。"
        case .targetAppNotRunning: return "找不到 Shadowrocket；未做任何切换。"
        case .targetAppAmbiguous: return "Shadowrocket 进程不唯一；未做任何切换。"
        case .targetAppVersionMismatch: return "Shadowrocket 版本/路径不在已验证名单；未做任何切换。"
        case .uiNotRecognized: return "界面控件或取值与已验证模型不符；停止。"
        case .vpnDisconnected: return "VPN 未连接；请先手动连接，程序不会替你连接。"
        case .vpnUnknown: return "无法可靠读取 VPN 状态；停止。"
        case .routeUnknown: return "当前全局路由未知；停止。"
        case .proxyTypeUnknown: return "当前代理类型不是已知的 HTTP 或 None；停止。"
        case .readbackMismatch: return "操作后二次读回与目标不符；不显示成功。"
        }
    }
}

public enum Action: Equatable, Sendable {
    case runRouteShortcut(ModeTarget)
    case setProxyType(ModeTarget, ProxyType)
}

public enum Decision: Equatable, Sendable {
    case alreadySatisfied
    case perform(Action)
    case stop(StopReason)
}
