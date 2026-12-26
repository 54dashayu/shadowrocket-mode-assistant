import Foundation

/// Parsers for the exact accessibility text values observed on this machine.
/// Keep them strict: a new or unrecognised UI string becomes `nil` (unknown),
/// never a guess.
public enum ShadowrocketUIValue {
    public static func route(fromAccessibleText text: String) -> Route? {
        let normalized = text
            .replacingOccurrences(of: "，", with: ",")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard normalized.hasPrefix("全局路由,") else { return nil }
        let value = normalized.dropFirst("全局路由,".count).trimmingCharacters(in: .whitespaces)
        return Route(rawValue: value)
    }

    public static func exactProxyType(fromAccessibleValue text: String) -> ProxyType? {
        ProxyType(rawValue: text.trimmingCharacters(in: .whitespacesAndNewlines))
    }
}
