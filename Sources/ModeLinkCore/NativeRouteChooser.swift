import Foundation

/// Exact AX labels observed by read-only navigation on Shadowrocket 2.2.94
/// (2026-12-26) in its native 首页 → 全局路由 chooser. The descriptions include
/// the explanatory subtitle; only this full known text is accepted.
public enum NativeRouteOption: String, CaseIterable, Equatable, Sendable {
    case config = "配置, 根据配置文件规则转发流量。"
    case proxy = "代理, 通过代理转发流量。"
    case direct = "直连, 不使用代理转发流量。"
    case scenario = "场景, 根据场景转发流量。"

    public static func from(description: String) -> NativeRouteOption? {
        let normalized = description
            .replacingOccurrences(of: "\u{00A0}", with: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return NativeRouteOption(rawValue: normalized)
    }

    public var route: Route? {
        switch self {
        case .config: return .config
        case .proxy: return .proxy
        case .direct: return .direct
        case .scenario: return nil
        }
    }

    public var displayName: String {
        switch self {
        case .config: return "配置"
        case .proxy: return "代理"
        case .direct: return "直连"
        case .scenario: return "场景"
        }
    }

    public static func option(for route: Route) -> NativeRouteOption {
        switch route {
        case .config: return .config
        case .proxy: return .proxy
        case .direct: return .direct
        }
    }
}

public enum NativeRouteChooserDecision: Equatable, Sendable {
    case waiting
    case invalid(String)
    /// Press the option at `index` in the rows passed to `decide`.
    case select(index: Int, currentlySelected: NativeRouteOption)
    case alreadySelected(NativeRouteOption)
}

/// Strict resolver for the observed native 全局路由 chooser page.
///
/// The settled page has two AXHeading "全局路由" (page title and section title)
/// and exactly four AXStaticText options with the exact full descriptions in
/// NativeRouteOption; exactly one option is AXSelected. Each option must be
/// enabled, advertise AXPress, and be self-pressable. The resolver never guesses
/// a row, never presses scene/other controls, and returns `.waiting` rather
/// than acting while the page is still transitioning.
public enum NativeRouteChooser {
    public static func decide(rows: [AccessibleRow],
                              target: Route) -> NativeRouteChooserDecision {
        func norm(_ text: String) -> String {
            text.replacingOccurrences(of: "\u{00A0}", with: " ")
                .trimmingCharacters(in: .whitespacesAndNewlines)
        }

        let headings = rows.filter {
            $0.role == "AXHeading" && norm($0.description) == "全局路由"
        }
        if headings.isEmpty { return .waiting }
        guard headings.count == 2 else {
            return .invalid("全局路由选择页标题数量=\(headings.count)，要求 2")
        }

        let indexOptions = rows.indices.compactMap { index -> (Int, NativeRouteOption)? in
            guard let option = NativeRouteOption.from(description: rows[index].description)
            else { return nil }
            return (index, option)
        }
        if indexOptions.isEmpty { return .waiting }
        guard indexOptions.count == 4 else {
            return .invalid("全局路由选项数量=\(indexOptions.count)，要求恰为四项")
        }
        let options = indexOptions.map { $0.1 }
        guard Set(options).count == 4, Set(options) == Set(NativeRouteOption.allCases) else {
            return .invalid("全局路由选项不是已验证的配置/代理/直连/场景四项")
        }

        for (index, option) in indexOptions {
            let row = rows[index]
            guard row.role == "AXStaticText" else {
                return .invalid("全局路由选项「\(option.displayName)」role=\(row.role)，要求 AXStaticText")
            }
            guard row.isEnabled && row.actionNames.contains("AXPress") &&
                    row.pressCapability == .selfPressable else {
                return .invalid("全局路由选项「\(option.displayName)」不是 enabled 且真实可按：" +
                    "enabled=\(row.isEnabled), " +
                    "actions=\(row.actionNames.sorted().joined(separator: ",")), " +
                    "press=\(row.pressCapability)")
            }
        }

        let selected = indexOptions.filter { rows[$0.0].isSelected }
        if selected.isEmpty { return .waiting }
        guard selected.count == 1 else {
            return .invalid("全局路由已选中选项数=\(selected.count)，要求恰好一个")
        }
        let current = selected[0].1
        let targetOption = NativeRouteOption.option(for: target)
        guard let targetIndex = indexOptions.first(where: { $0.1 == targetOption })?.0 else {
            return .invalid("全局路由目标「\(targetOption.displayName)」不在已验证选项中")
        }
        if current == targetOption { return .alreadySelected(current) }
        return .select(index: targetIndex, currentlySelected: current)
    }
}
