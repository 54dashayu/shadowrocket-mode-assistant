import Foundation

/// A sanitized accessibility row. The AX adapter intentionally returns only
/// rows whose label/value is one of the small recognized UI fields or controls.
/// Node names, subscription names and other page contents are not kept.
public enum AXPressCapability: Equatable, Sendable {
    case selfPressable
    case uniquePressableParent
    case notPressable
    case ambiguous
}

public struct AccessibleRow: Equatable, Sendable {
    public let role: String
    public let description: String
    public let title: String
    public let value: String
    public let isEnabled: Bool
    public let isInTabBar: Bool
    public let isSelected: Bool
    public let siblingGroupID: String
    public let depth: Int
    public let actionNames: Set<String>
    public let pressCapability: AXPressCapability

    public init(role: String, description: String, title: String, value: String,
                isEnabled: Bool = true,
                isInTabBar: Bool = false,
                isSelected: Bool = false,
                siblingGroupID: String = "",
                depth: Int = 0,
                actionNames: Set<String> = [],
                pressCapability: AXPressCapability = .notPressable) {
        self.role = role
        self.description = description
        self.title = title
        self.value = value
        self.isEnabled = isEnabled
        self.isInTabBar = isInTabBar
        self.isSelected = isSelected
        self.siblingGroupID = siblingGroupID
        self.depth = depth
        self.actionNames = actionNames
        self.pressCapability = pressCapability
    }
}

/// Only values read from the currently visible route/type fields.
/// VPN state is deliberately NOT here: a UI switch or node name is not proof
/// of VPN connection state. The live adapter gets VPN status separately from
/// an explicit system source.
public struct ScreenState: Equatable, Sendable {
    public var route: Route?
    public var proxyType: ProxyType?

    public init(route: Route? = nil, proxyType: ProxyType? = nil) {
        self.route = route
        self.proxyType = proxyType
    }
}

/// The only navigation labels this candidate is allowed to press. These are
/// exact AX labels from the observed Shadowrocket UI; no coordinates are used.
public enum RecognizedControl: String, CaseIterable, Hashable, Sendable {
    case home = "首页"
    case settings = "设置"
    case proxy = "代理"
}

/// The four observed direct-sibling tab labels. Only `home` and `settings` are
/// navigation controls; the other two are used only to validate the unique
/// four-sibling tab group. They are never pressed.
public enum TabBarLabel: String, CaseIterable, Hashable, Sendable {
    case home = "首页"
    case settings = "设置"
    case config = "配置"
    case data = "数据"
}

/// The single source of truth for which accessibility rows are collected by
/// the AX scanner. It must include all four structural tab labels so
/// ScreenContextExtractor can check the four-sibling group. It does not make
/// 配置/数据 pressable: only RecognizedControl is reachable by navigation code.
public enum AccessibleFieldCollector {
    public static func shouldCollect(description: String, title: String) -> Bool {
        let text = "\(description) \(title)"
        if text.contains("全局路由") || text.contains("代理类型") { return true }
        let normalizedText = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if normalizedText == "HTTP" || normalizedText == "None" { return true }

        let normalizedDescription = description
            .replacingOccurrences(of: "\u{00A0}", with: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if TabBarLabel(rawValue: normalizedDescription) != nil { return true }
        if ProxyTypeChooser.optionType(description: normalizedDescription) != nil { return true }
        if NativeRouteOption.from(description: normalizedDescription) != nil { return true }
        return RecognizedControl.allCases.contains {
            $0.matches(description: description, title: title)
        }
    }
}

/// 0.2.4 实机发现：代理类型不是弹窗/菜单，而是同窗口内的「代理类型」选择页。
/// 标题是 AXHeading="代理类型"，两个选项是 AXStaticText，文字分别精确为
/// "HTTP" 与 "None, TUN 模式"；HTTP 被一个 AXGroup 包着，None 是该组之后的
/// 直接同胞（所以不能用“两者 immediate parent 相同”来判定）。
public enum ProxyTypeChoiceResolution: Equatable, Sendable {
    case waiting
    case invalid(String)
    case target(index: Int)
}

public enum ProxyTypeChooser {
    public static func optionType(description: String) -> ProxyType? {
        let normalized = description
            .replacingOccurrences(of: "\u{00A0}", with: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if normalized == "HTTP" { return .http }
        if normalized == "None, TUN 模式" { return .noneTUN }
        return nil
    }

    /// Validates the entire real chooser page. `index` is the row index to press.
    /// While the page is still transitioning into view we return `.waiting`,
    /// never a guessed option.
    public static func resolve(rows: [AccessibleRow],
                               target: ProxyType) -> ProxyTypeChoiceResolution {
        let headings = rows.indices.filter {
            rows[$0].role == "AXHeading" && rows[$0].description
                .trimmingCharacters(in: .whitespacesAndNewlines) == "代理类型"
        }
        let optionIndices = rows.indices.filter {
            optionType(description: rows[$0].description) != nil
        }
        if headings.isEmpty { return .waiting }
        guard headings.count == 1 else {
            return .invalid("代理类型选择页标题数量=\(headings.count)，要求唯一")
        }
        if optionIndices.count < 2 { return .waiting }
        guard optionIndices.count == 2 else {
            return .invalid("代理类型选项数量=\(optionIndices.count)，要求恰为 HTTP 与 None, TUN 模式")
        }
        let types = optionIndices.compactMap { optionType(description: rows[$0].description) }
        guard Set(types) == Set([ProxyType.http, ProxyType.noneTUN]) else {
            return .invalid("代理类型选项必须恰为 HTTP 与 None, TUN 模式")
        }
        for index in optionIndices {
            let row = rows[index]
            guard row.role == "AXStaticText" else {
                return .invalid("选项 role=\(row.role)，要求 AXStaticText")
            }
            guard row.isEnabled && row.actionNames.contains("AXPress") &&
                    row.pressCapability == .selfPressable else {
                return .invalid("选项不是 enabled 且真实可按：role=\(row.role), " +
                    "enabled=\(row.isEnabled), actions=\(row.actionNames.sorted().joined(separator: ",")), " +
                    "press=\(row.pressCapability)")
            }
        }
        let selected = optionIndices.filter { rows[$0].isSelected }
        guard selected.count == 1 else {
            return .invalid("已选中的代理类型选项数=\(selected.count)，要求恰好一个")
        }
        guard let index = optionIndices.first(where: {
            optionType(description: rows[$0].description) == target
        }) else {
            return .invalid("目标代理类型不在已验证的两个选项中")
        }
        return .target(index: index)
    }
}

/// The fields and recognized controls visible in one fresh AX scan.
public struct ScreenContext: Equatable, Sendable {
    public var state: ScreenState
    public var uniqueControls: Set<RecognizedControl>
    public var ambiguousControls: Set<RecognizedControl>
    /// Short, sanitized diagnostic text (role/action/capability only) for each
    /// of the three allow-listed control names. Never contains page contents.
    public var controlDiagnostics: [RecognizedControl: String]
    public var tabBarGroupID: String?
    public var selectedTab: TabBarLabel?
    /// Sanitized root/field counts useful for diagnosing AXWindows vs app-root
    /// differences. No arbitrary page text is stored here.
    public var rootDiagnostic: String

    public init(state: ScreenState, uniqueControls: Set<RecognizedControl>,
                ambiguousControls: Set<RecognizedControl>,
                controlDiagnostics: [RecognizedControl: String] = [:],
                tabBarGroupID: String? = nil,
                selectedTab: TabBarLabel? = nil,
                rootDiagnostic: String = "") {
        self.state = state
        self.uniqueControls = uniqueControls
        self.ambiguousControls = ambiguousControls
        self.controlDiagnostics = controlDiagnostics
        self.tabBarGroupID = tabBarGroupID
        self.selectedTab = selectedTab
        self.rootDiagnostic = rootDiagnostic
    }

    /// Actionable screen identity for change detection. Diagnostic node counts
    /// may vary without a page change, so they intentionally do not participate.
    public func sameActionableState(as other: ScreenContext) -> Bool {
        state == other.state &&
            uniqueControls == other.uniqueControls &&
            ambiguousControls == other.ambiguousControls &&
            tabBarGroupID == other.tabBarGroupID &&
            selectedTab == other.selectedTab
    }
}

/// Pure extraction from only the visible accessibility rows supplied by the
/// read-only adapter. Missing or conflicting fields become nil ("unknown").
/// This file never calls Accessibility APIs itself.
public enum ScreenStateExtractor {
    public static func extract(from rows: [AccessibleRow]) -> ScreenState {
        var routes: Set<Route> = []
        var proxyTypes: Set<ProxyType> = []

        for row in rows {
            let labels = [row.description, row.title]
                .map(normalize)
                .filter { !$0.isEmpty }

            for rawLabel in labels {
                let (label, inlineValue) = splitLabelValue(rawLabel)

                if label == "全局路由" {
                    if let inlineValue {
                        if let route = parseRoute(inlineValue) { routes.insert(route) }
                    } else if let route = parseRoute(row.value) {
                        routes.insert(route)
                    }
                }

                if label == "代理类型" {
                    if let inlineValue {
                        if let type = parseProxyType(inlineValue) { proxyTypes.insert(type) }
                    } else if let type = parseProxyType(row.value) {
                        proxyTypes.insert(type)
                    }
                }
            }
        }

        return ScreenState(route: exactlyOne(routes), proxyType: exactlyOne(proxyTypes))
    }

    // MARK: - Strict scalar parsers

    private static func normalize(_ text: String) -> String {
        text.replacingOccurrences(of: "\u{00A0}", with: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func splitLabelValue(_ text: String) -> (String, String?) {
        for separator in ["，", ",", "：", ":"] {
            if let range = text.range(of: separator) {
                let label = normalize(String(text[..<range.lowerBound]))
                let value = normalize(String(text[range.upperBound...]))
                return (label, value.isEmpty ? nil : value)
            }
        }
        return (text, nil)
    }

    private static func parseRoute(_ value: String) -> Route? {
        Route(rawValue: normalize(value))
    }

    private static func parseProxyType(_ value: String) -> ProxyType? {
        // Exact UI values only. Do not accept TUN-associated wording as proof;
        // the verified interface value on 2.2.94 is "None".
        let normalized = normalize(value)
        if normalized.caseInsensitiveCompare("HTTP") == .orderedSame { return .http }
        if normalized.caseInsensitiveCompare("None") == .orderedSame { return .noneTUN }
        return nil
    }

    private static func exactlyOne<T: Hashable>(_ values: Set<T>) -> T? {
        // Conflicting UI evidence is not a state we act on.
        values.count == 1 ? values.first : nil
    }
}

public enum ScreenContextExtractor {
    /// Recognizes navigation only from a structurally verified group of four
    /// direct-sibling AXStaticText tabs: exactly 首页/配置/数据/设置, all
    /// enabled with AXPress, exactly one AXSelected. No AXTabGroup role is
    /// required. The on-settings "代理" content control is recognized
    /// separately only when 设置 is the selected tab and the candidate is the
    /// unique exact AXPress-capable 代理 element outside the tab group.
    public static func from(_ rows: [AccessibleRow]) -> ScreenContext {
        let state = ScreenStateExtractor.extract(from: rows)
        var unique: Set<RecognizedControl> = []
        var ambiguous: Set<RecognizedControl> = []
        var diagnostics: [RecognizedControl: String] = [:]

        let tabCandidates = Dictionary(grouping: rows) { $0.siblingGroupID }
        var validGroups: [[AccessibleRow]] = []
        for (groupID, group) in tabCandidates where !groupID.isEmpty {
            guard group.count == 4 else { continue }
            guard group.allSatisfy({ $0.role == "AXStaticText" && $0.isEnabled &&
                $0.actionNames.contains("AXPress") &&
                $0.pressCapability == .selfPressable }) else { continue }
            let labels = group.compactMap { TabBarLabel(rawValue: normalized($0.description)) }
            guard Set(labels).count == 4 else { continue }
            guard group.filter({ $0.isSelected }).count == 1 else { continue }
            validGroups.append(group)
        }

        let tabGroup = validGroups.count == 1 ? validGroups[0] : nil
        let selected = tabGroup?.first(where: { $0.isSelected })
            .flatMap { TabBarLabel(rawValue: normalized($0.description)) }

        if let tabGroup {
            if tabGroup.contains(where: { TabBarLabel(rawValue: normalized($0.description)) == .home }) {
                unique.insert(.home)
            }
            if tabGroup.contains(where: { TabBarLabel(rawValue: normalized($0.description)) == .settings }) {
                unique.insert(.settings)
            }
        }

        if selected == .settings {
            let contentProxyCandidates = rows.filter { row in
                row.isEnabled && row.actionNames.contains("AXPress") &&
                    (row.pressCapability == .selfPressable ||
                        row.pressCapability == .uniquePressableParent) &&
                    row.siblingGroupID != (tabGroup?.first?.siblingGroupID ?? "\u{0}") &&
                    normalized(row.description) == RecognizedControl.proxy.rawValue
            }
            if contentProxyCandidates.count == 1 {
                unique.insert(.proxy)
            } else if contentProxyCandidates.count > 1 {
                ambiguous.insert(.proxy)
            }
            diagnostics[.proxy] = contentProxyCandidates.prefix(4).map(describe).joined(separator: " | ")
        } else {
            diagnostics[.proxy] = "仅在选中设置页时识别标签栏外的唯一「代理」内容按钮"
        }

        if tabGroup == nil {
            let tabLike = rows.filter {
                $0.role == "AXStaticText" &&
                    TabBarLabel(rawValue: normalized($0.description)) != nil
            }
            let summary = tabLike.prefix(8).map(describe).joined(separator: " | ")
            diagnostics[.home] = "无唯一合法四同胞tab组（候选=\(tabLike.count)）：\(summary)"
            diagnostics[.settings] = diagnostics[.home]
        } else {
            diagnostics[.home] = "tab组=已识别，选中=\(selected?.rawValue ?? "未知")"
            diagnostics[.settings] = diagnostics[.home]
        }

        return ScreenContext(state: state, uniqueControls: unique, ambiguousControls: ambiguous,
                             controlDiagnostics: diagnostics,
                             tabBarGroupID: tabGroup?.first?.siblingGroupID,
                             selectedTab: selected)
    }

    private static func normalized(_ text: String) -> String {
        text.replacingOccurrences(of: "\u{00A0}", with: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func describe(_ row: AccessibleRow) -> String {
        "label=\(normalized(row.description)), role=\(row.role), " +
            "enabled=\(row.isEnabled), selected=\(row.isSelected), " +
            "actions=\(row.actionNames.sorted().joined(separator: ",")), " +
            "press=\(row.pressCapability), group=\(row.siblingGroupID), depth=\(row.depth)"
    }

}

public extension RecognizedControl {
    func matches(description: String, title: String) -> Bool {
        for text in [description, title] {
            let normalized = text
                .replacingOccurrences(of: "\u{00A0}", with: " ")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if normalized == rawValue { return true }
            // Some AX descriptions append the control's current state after a comma.
            for separator in [",", "，"] {
                if normalized == "\(rawValue)\(separator)" { return true }
                if normalized.hasPrefix("\(rawValue)\(separator)") { return true }
            }
        }
        return false
    }
}
