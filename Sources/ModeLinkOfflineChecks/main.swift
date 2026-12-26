import Foundation
import ModeLinkCore

// OFFLINE ONLY. This executable imports only ModeLinkCore.
// It must never import AppKit, ApplicationServices, or invoke Shortcuts.
var checksPassed = 0

func check(_ condition: Bool, _ message: String) {
    checksPassed += 1
    if !condition {
        fputs("FAIL: \(message)\n", stderr)
        exit(1)
    }
}

func observation(route: Route?, type: ProxyType?, vpn: Bool? = true,
                 trusted: Bool = true, running: Bool = true, ui: Bool = true) -> Observation {
    Observation(accessibilityTrusted: trusted, targetAppRunning: running, uiRecognized: ui,
                vpnConnected: vpn, route: route, proxyType: type)
}

final class MockIO: ModeLinkIO {
    var state: Observation
    var events: [String] = []
    var routeEffect: (ModeTarget) -> Void = { _ in }
    var typeEffect: (ModeTarget) -> Void = { _ in }

    init(_ state: Observation) {
        self.state = state
    }

    func observe() -> Observation { state }
    func requestSetRoute(_ target: ModeTarget) {
        events.append("route:\(target.routeShortcutName)")
        routeEffect(target)
    }
    func requestSetProxyType(_ target: ModeTarget) {
        events.append("type:\(target.proxyType.rawValue)")
        typeEffect(target)
    }
}

func checkPolicy() {
    check(Policy.nextAction(target: .daily, from: observation(route: .config, type: .http)) == .alreadySatisfied,
          "same target needs no write")
    check(Policy.nextAction(target: .daily, from: observation(route: .config, type: .http, trusted: false)) == .stop(.accessibilityDenied),
          "permission is checked first")
    check(Policy.nextAction(target: .globalProxy, from: observation(route: .config, type: .http, vpn: false)) == .stop(.vpnDisconnected),
          "VPN disconnected stops before write")
    check(Policy.nextAction(target: .globalProxy, from: observation(route: .config, type: .http, vpn: nil)) == .stop(.vpnUnknown),
          "VPN unknown stops before write")
    check(Policy.nextAction(target: .globalProxy, from: observation(route: .config, type: nil)) == .stop(.proxyTypeUnknown),
          "unknown proxy type is never inferred")
    check(Policy.nextAction(target: .daily, from: observation(route: nil, type: .http)) == .stop(.routeUnknown),
          "unknown route stops")
    check(Policy.nextAction(target: .daily, from: observation(route: .config, type: .http, ui: false)) == .stop(.uiNotRecognized),
          "UI drift stops")
    check(Policy.nextAction(target: .globalProxy, from: observation(route: .config, type: .http)) == .perform(.runRouteShortcut(.globalProxy)),
          "route difference chooses official route sub-shortcut first")
    check(Policy.nextAction(target: .daily, from: observation(route: .config, type: .noneTUN)) == .perform(.setProxyType(.daily, .http)),
          "only type difference chooses type action")
    check(Policy.isFullyVerified(target: .daily, in: observation(route: .config, type: .http)), "full verify")
    check(!Policy.isFullyVerified(target: .daily, in: observation(route: .config, type: .http, vpn: false)), "verify requires connected VPN")
}

func checkParser() {
    check(ShadowrocketUIValue.route(fromAccessibleText: "全局路由，配置") == .config, "route Chinese comma config")
    check(ShadowrocketUIValue.route(fromAccessibleText: "全局路由, 代理") == .proxy, "route proxy")
    check(ShadowrocketUIValue.route(fromAccessibleText: "全局路由, 直连") == .direct, "route direct")
    check(ShadowrocketUIValue.route(fromAccessibleText: "全局路由：配置") == nil, "unknown separator is nil")
    check(ShadowrocketUIValue.route(fromAccessibleText: "Router=配置") == nil, "unexpected wording is nil")
    check(ShadowrocketUIValue.exactProxyType(fromAccessibleValue: "None") == .noneTUN, "None is TUN")
    check(ShadowrocketUIValue.exactProxyType(fromAccessibleValue: "HTTP") == .http, "HTTP")
    check(ShadowrocketUIValue.exactProxyType(fromAccessibleValue: "TUN?") == nil, "unknown type text is nil")
}

func checkScreenStateExtraction() {
    let routeRow = AccessibleRow(role: "AXButton", description: "全局路由, 配置", title: "", value: "")
    check(ScreenStateExtractor.extract(from: [routeRow]).route == .config, "extract route from combined description")

    let chineseRow = AccessibleRow(role: "AXButton", description: "全局路由，代理", title: "", value: "")
    check(ScreenStateExtractor.extract(from: [chineseRow]).route == .proxy, "extract route with Chinese comma")

    let typeRow = AccessibleRow(role: "AXButton", description: "", title: "代理类型", value: "None")
    check(ScreenStateExtractor.extract(from: [typeRow]).proxyType == .noneTUN,
          "extract TUN from exact visible type value None")

    let typeCombined = AccessibleRow(role: "AXButton", description: "代理类型，HTTP", title: "", value: "")
    check(ScreenStateExtractor.extract(from: [typeCombined]).proxyType == .http,
          "extract HTTP from combined label")

    let unexpected = AccessibleRow(role: "AXButton", description: "全局路由, 场景", title: "", value: "")
    check(ScreenStateExtractor.extract(from: [unexpected]).route == nil,
          "unrecognised route value becomes unknown")

    let conflictA = AccessibleRow(role: "AXButton", description: "全局路由, 配置", title: "", value: "")
    let conflictB = AccessibleRow(role: "AXButton", description: "全局路由, 代理", title: "", value: "")
    check(ScreenStateExtractor.extract(from: [conflictA, conflictB]).route == nil,
          "conflicting visible fields are unknown")

    let missing = ScreenStateExtractor.extract(from: [])
    check(missing == ScreenState(), "missing fields are unknown")

    let notState = AccessibleRow(role: "AXStaticText", description: "HTTP 代理未启用", title: "", value: "未启用")
    check(ScreenStateExtractor.extract(from: [notState]).proxyType == nil,
          "absence of HTTP proxy is not inferred as TUN")

    // A UI string or checkbox must never become VPN state. The live adapter gets
    // VPN state only from SystemVPNStatusParser / scutil.
    let vpnText = AccessibleRow(role: "AXStaticText", description: "VPN：已连接", title: "", value: "")
    check(ScreenStateExtractor.extract(from: [vpnText]) == ScreenState(),
          "UI VPN-looking text is not state")
    let vpnBool = AccessibleRow(role: "AXCheckBox", description: "VPN 总开关", title: "", value: "1")
    check(ScreenStateExtractor.extract(from: [vpnBool]) == ScreenState(),
          "any UI checkbox value 1 is not VPN state")
}

func ctx(route: Route? = nil, type: ProxyType? = nil,
         unique: Set<RecognizedControl> = [], ambiguous: Set<RecognizedControl> = []) -> ScreenContext {
    ScreenContext(state: ScreenState(route: route, proxyType: type),
                  uniqueControls: unique, ambiguousControls: ambiguous)
}

func checkNavigationPolicyAndVPN() {
    check(NavigationPolicy.decision(goal: .route, context: ctx(route: .config)) == .goalVisible,
          "route visible -> no navigation")
    check(NavigationPolicy.decision(goal: .route, context: ctx(unique: [.home])) == .press(.home),
          "route missing + exact home control -> press home")
    check(NavigationPolicy.decision(goal: .route, context: ctx()) == .stop(.missingControl(.home)),
          "route missing without recognized home -> stop")
    check(NavigationPolicy.decision(goal: .proxyType, context: ctx(type: .http)) == .goalVisible,
          "proxy type visible -> no navigation")
    check(NavigationPolicy.decision(goal: .proxyType, context: ctx(unique: [.proxy, .settings]))
          == .press(.proxy),
          "proxy control has priority at settings")
    check(NavigationPolicy.decision(goal: .proxyType, context: ctx(unique: [.settings]))
          == .press(.settings),
          "from home, exact settings control -> press settings")
    check(NavigationPolicy.decision(goal: .proxyType, context: ctx(ambiguous: [.proxy]))
          == .stop(.ambiguousControl(.proxy)),
          "ambiguous proxy control stops")

    let nav = NavigationSession(goal: .proxyType)
    let s0 = ctx(unique: [.settings, .home])
    let s1 = ctx(unique: [.proxy, .settings, .home])
    let s2 = ctx(type: .noneTUN, unique: [.settings, .home])
    check(nav.decide(on: s0) == .press(.settings), "nav step 1")
    check(nav.decide(on: s1) == .press(.proxy), "nav step 2")
    check(nav.decide(on: s2) == .goalVisible, "nav verifies visible target field")
    check(nav.pressCount == 2, "two allowed presses")

    let stuck = NavigationSession(goal: .route)
    check(stuck.decide(on: ctx(unique: [.home])) == .press(.home), "first visit can press")
    check(stuck.decide(on: ctx(unique: [.home])) == .stop(.noProgress), "same context is no progress")

    let bounded = NavigationSession(goal: .proxyType, maxPresses: 1)
    check(bounded.decide(on: ctx(unique: [.settings])) == .press(.settings), "first bounded press")
    check(bounded.decide(on: ctx(unique: [.proxy])) == .stop(.stepLimit), "step limit stops")

    let connected = "* (Connected) 1482FBB3-7FD0-4698-9952-C69150A39AD7 VPN (com.liguangming.Shadowrocket) \"Shadowrocket\" [VPN:com.liguangming.Shadowrocket]"
    check(SystemVPNStatusParser.parse(ncList: connected) == .connected, "scutil connected")
    let disconnected = connected.replacingOccurrences(of: "(Connected)", with: "(Disconnected)")
    check(SystemVPNStatusParser.parse(ncList: disconnected) == .disconnected, "scutil disconnected")
    let connecting = connected.replacingOccurrences(of: "(Connected)", with: "(Connecting)")
    check(SystemVPNStatusParser.parse(ncList: connecting) == .connecting, "scutil connecting")
    check(SystemVPNStatusParser.parse(ncList: connected + "\n" + connected) == .unknown,
          "multiple services for same bundle are unknown")
    check(SystemVPNStatusParser.parse(ncList: "some text with no VPN fields") == .unknown,
          "missing service is unknown")
    check(SystemVPNStatusParser.parse(ncList: "* (Connected) 11111111-1111-1111-1111-111111111111 VPN (com.example.other) \"Other\"") == .unknown,
          "another VPN bundle is ignored")
    check(SystemVPNStatusParser.vpnBool(.connecting) == nil, "connecting is not reported connected")
}

func checkContextSettling() {
    let previous = ScreenContext(state: ScreenState(route: .config),
                                 uniqueControls: [.home, .settings],
                                 ambiguousControls: [], selectedTab: .home)
    // The transition frame: AXSelected flips before settings content appears.
    let selectionOnly = ScreenContext(state: ScreenState(route: .config),
                                      uniqueControls: [.home, .settings],
                                      ambiguousControls: [], selectedTab: .settings)
    let loaded = ScreenContext(state: ScreenState(route: .config),
                               uniqueControls: [.home, .settings, .proxy],
                               ambiguousControls: [], selectedTab: .settings)

    var settler = ScreenChangeSettler(previous: previous, settleDuration: 0.25)
    let t0 = Date(timeIntervalSince1970: 1000)
    check(!settler.observe(previous, at: t0), "unchanged context is not a change")
    check(!settler.observe(selectionOnly, at: t0.addingTimeInterval(0.05)),
          "selection flip is not enough to return immediately")
    check(!settler.observe(selectionOnly, at: t0.addingTimeInterval(0.20)),
          "still inside the settle interval")
    check(settler.observe(selectionOnly, at: t0.addingTimeInterval(0.31)),
          "unchanged changed context is accepted only after settle interval")

    var flickering = ScreenChangeSettler(previous: previous, settleDuration: 0.25)
    check(!flickering.observe(selectionOnly, at: t0), "first transition begins settle")
    check(!flickering.observe(loaded, at: t0.addingTimeInterval(0.1)),
          "content change restarts settle")
    check(!flickering.observe(selectionOnly, at: t0.addingTimeInterval(0.2)),
          "another change restarts settle again")
    check(!flickering.observe(selectionOnly, at: t0.addingTimeInterval(0.3)),
          "not yet stable for 0.25 seconds")
    check(flickering.observe(selectionOnly, at: t0.addingTimeInterval(0.46)),
          "settled after final context remains unchanged")

    let diagA = ScreenContext(state: ScreenState(route: .config),
                              uniqueControls: [.home], ambiguousControls: [],
                              rootDiagnostic: "nodes=1")
    let diagB = ScreenContext(state: ScreenState(route: .config),
                              uniqueControls: [.home], ambiguousControls: [],
                              rootDiagnostic: "nodes=2")
    check(diagA.sameActionableState(as: diagB),
          "diagnostic node counts do not cause false screen changes")
    check(!diagA.sameActionableState(as: previous),
          "different controls remain a real change")
}

func choiceRow(_ type: ProxyType, selected: Bool, role: String = "AXStaticText",
               enabled: Bool = true, actions: Set<String> = ["AXPress", "AXScrollToVisible"],
               capability: AXPressCapability = .selfPressable) -> AccessibleRow {
    AccessibleRow(role: role,
                  description: type == .http ? "HTTP" : "None, TUN 模式",
                  title: "", value: "", isEnabled: enabled, isSelected: selected,
                  siblingGroupID: "choice", depth: 3,
                  actionNames: actions, pressCapability: capability)
}

func chooserRows(selected: ProxyType? = .http, header: Bool = true) -> [AccessibleRow] {
    var rows: [AccessibleRow] = []
    if header {
        rows.append(AccessibleRow(role: "AXHeading", description: "代理类型",
                                  title: "", value: ""))
    }
    rows.append(choiceRow(.http, selected: selected == .http))
    rows.append(choiceRow(.noneTUN, selected: selected == .noneTUN))
    return rows
}

func checkRealProxyTypeChooser() {
    // Actual 07:54 UI: same-window chooser page, AXHeading "代理类型";
    // AXStaticText options "HTTP" and "None, TUN 模式", exactly one selected.
    // The chooser has no 代理类型 field value, so old field-based validation
    // must not be used.
    let actual = chooserRows(selected: .http)
    check(ScreenContextExtractor.from(actual).state.proxyType == nil,
          "real chooser page has no 代理类型 value field")
    check(AccessibleFieldCollector.shouldCollect(description: "None, TUN 模式", title: ""),
          "collector now keeps exact None, TUN 模式 option")
    check(ProxyTypeChooser.resolve(rows: actual, target: .noneTUN) == .target(index: 2),
          "real chooser validates None, TUN 模式 as target index 2")
    check(ProxyTypeChooser.resolve(rows: actual, target: .http) == .target(index: 1),
          "real chooser validates HTTP as target index 1")
    check(ProxyTypeChooser.resolve(rows: chooserRows(selected: .noneTUN), target: .http)
          == .target(index: 1),
          "selected state can be None after previous change")
    check(ProxyTypeChooser.resolve(rows: [], target: .noneTUN) == .waiting,
          "empty transitioning page waits rather than guessing")
    check(ProxyTypeChooser.resolve(rows: chooserRows(header: false), target: .noneTUN)
          == .waiting,
          "options without the chooser heading wait rather than pressing")

    let oneOption = [chooserRows()[0], chooserRows()[1]]
    check(ProxyTypeChooser.resolve(rows: oneOption, target: .noneTUN) == .waiting,
          "partially rendered chooser waits")

    if case .invalid = ProxyTypeChooser.resolve(rows: chooserRows(selected: nil), target: .http) {
        check(true, "chooser with no selected option is refused")
    } else { check(false, "chooser with no selected option is refused") }
    check(ProxyTypeChooser.resolve(rows: chooserRows(selected: .noneTUN), target: .http)
          == .target(index: 1),
          "valid selected None context can switch back to HTTP by target index 1")

    let twoSelected = [
        chooserRows()[0],
        choiceRow(.http, selected: true),
        choiceRow(.noneTUN, selected: true),
    ]
    if case .invalid = ProxyTypeChooser.resolve(rows: twoSelected, target: .http) {
        check(true, "chooser with two selected options is refused")
    } else { check(false, "chooser with two selected options is refused") }

    let noPress = [chooserRows()[0],
                   choiceRow(.http, selected: true, actions: [], capability: .notPressable),
                   chooserRows()[2]]
    if case .invalid = ProxyTypeChooser.resolve(rows: noPress, target: .noneTUN) {
        check(true, "chooser option without AXPress is refused")
    } else { check(false, "chooser option without AXPress is refused") }

    let wrongRole = [chooserRows()[0],
                     choiceRow(.http, selected: true, role: "AXButton"),
                     chooserRows()[2]]
    if case .invalid = ProxyTypeChooser.resolve(rows: wrongRole, target: .noneTUN) {
        check(true, "chooser option with unexpected role is refused")
    } else { check(false, "chooser option with unexpected role is refused") }

    let duplicate = [chooserRows()[0],
                     choiceRow(.http, selected: true),
                     choiceRow(.http, selected: false),
                     chooserRows()[2]]
    if case .invalid = ProxyTypeChooser.resolve(rows: duplicate, target: .http) {
        check(true, "duplicate HTTP option is refused")
    } else { check(false, "duplicate HTTP option is refused") }
}

func tabRow(_ label: TabBarLabel, group: String = "g0", selected: Bool = false,
            actions: Set<String> = ["AXPress"],
            capability: AXPressCapability = .selfPressable,
            role: String = "AXStaticText", enabled: Bool = true,
            description: String? = nil) -> AccessibleRow {
    AccessibleRow(role: role, description: description ?? label.rawValue,
                  title: "", value: "", isEnabled: enabled,
                  isSelected: selected, siblingGroupID: group, depth: 4,
                  actionNames: actions, pressCapability: capability)
}

func tabGroup(selected: Set<TabBarLabel> = [.home], group: String = "g0")
    -> [AccessibleRow] {
    TabBarLabel.allCases.map { tabRow($0, group: group, selected: selected.contains($0)) }
}

func checkTabBarActionCapabilityAndDiagnostics() {
    // Actual 00:38 CUA structure: four direct-sibling AXStaticText labels,
    // exactly one selected, all with AXPress. No AXTabGroup role.
    let home = ScreenContextExtractor.from(tabGroup(selected: [.home]))
    check(home.uniqueControls == Set([.home, .settings]),
          "four-sibling tab group: home and settings are eligible")
    check(home.selectedTab == .home && home.tabBarGroupID == "g0",
          "selected tab and sibling group are recognized")
    check(!home.uniqueControls.contains(.proxy),
          "settings content button is not recognized on home")

    // 00:54 regression: the scanner filter used to keep only RecognizedControl
    // (首页/设置/代理), dropping 配置/数据 before the four-sibling extractor.
    // Exercise the actual filter function first, then the actual extractor.
    let actualActions: Set<String> = ["AXCancel", "AXPress", "AXScrollToVisible", "AXShowMenu"]
    let realRows = [
        tabRow(.home, group: "r0.0.0.0.0", selected: true, actions: actualActions),
        tabRow(.config, group: "r0.0.0.0.0", actions: actualActions),
        tabRow(.data, group: "r0.0.0.0.0", actions: actualActions),
        tabRow(.settings, group: "r0.0.0.0.0", actions: actualActions),
    ]
    let collected = realRows.filter {
        AccessibleFieldCollector.shouldCollect(description: $0.description, title: $0.title)
    }
    check(collected.count == 4,
          "field collector keeps all four tab labels, including 配置 and 数据")
    let endToEnd = ScreenContextExtractor.from(collected)
    check(endToEnd.uniqueControls == Set([.home, .settings]),
          "filter -> extractor end-to-end recognizes the four-sibling group")
    check(endToEnd.selectedTab == .home && endToEnd.tabBarGroupID == "r0.0.0.0.0",
          "filter -> extractor preserves selected sibling group")
    check(!endToEnd.uniqueControls.contains(.proxy),
          "filter -> extractor still exposes no proxy control on home")
    check(NavigationPolicy.decision(goal: .proxyType, context: endToEnd)
          == .press(.settings),
          "after filter fix, proxyType navigation first presses the verified settings tab")
    check(RecognizedControl.allCases == [.home, .settings, .proxy],
          "collecting 配置/数据 must not add them as pressable controls")

    let twoLabelContext = ScreenContextExtractor.from([
        tabRow(.home, group: "g0", selected: true),
        tabRow(.settings, group: "g0", selected: false),
    ])
    check(!twoLabelContext.uniqueControls.contains(.home),
          "two listed tab labels still do not form the required four-sibling group")
    check((twoLabelContext.controlDiagnostics[.home] ?? "").contains("候选=2"),
          "actual diagnostic reports candidate=2")

    // The exact 0.2.1 diagnostic case: a lone text label has AXPress but is not
    // part of the four-sibling structure. It must not be enough.
    let lone = tabRow(.home, group: "g0", selected: true,
                      actions: ["AXCancel", "AXPress", "AXScrollToVisible", "AXShowMenu"],
                      description: "首页")
    let loneContext = ScreenContextExtractor.from([lone])
    check(!loneContext.uniqueControls.contains(.home),
          "lone AXStaticText with AXPress is not enough without four-sibling group")
    check((loneContext.controlDiagnostics[.home] ?? "").contains("role=AXStaticText"),
          "diagnostic exposes role")
    check((loneContext.controlDiagnostics[.home] ?? "").contains("actions=") &&
            (loneContext.controlDiagnostics[.home] ?? "").contains("AXPress"),
          "diagnostic exposes action names")
    check((loneContext.controlDiagnostics[.home] ?? "").contains("group="),
          "diagnostic exposes short sibling-group feature")

    let oneNotPress = tabGroup(selected: [.home]).map { row in
        row.description == "数据"
            ? tabRow(.data, group: "g0", actions: [], capability: .notPressable)
            : row
    }
    check(!ScreenContextExtractor.from(oneNotPress).uniqueControls.contains(.home),
          "all four labels must have real AXPress")

    check(!ScreenContextExtractor.from(tabGroup(selected: [])).uniqueControls.contains(.home),
          "no selected tab is refused")
    check(!ScreenContextExtractor.from(tabGroup(selected: [.home, .data])).uniqueControls.contains(.home),
          "two selected tabs is refused")
    let noData = tabGroup(selected: [.home]).filter { $0.description != "数据" }
    check(!ScreenContextExtractor.from(noData).uniqueControls.contains(.home) &&
            !ScreenContextExtractor.from(noData).uniqueControls.contains(.settings),
          "missing 数据 tab invalidates group")

    let twoGroups = tabGroup(selected: [.home], group: "g0") +
        tabGroup(selected: [.home], group: "g1")
    let twoContext = ScreenContextExtractor.from(twoGroups)
    check(!twoContext.uniqueControls.contains(.home),
          "two complete four-sibling groups are ambiguous")
    check((twoContext.controlDiagnostics[.home] ?? "").contains("无唯一合法"),
          "diagnostic reports ambiguous tab group")

    // On settings the "代理" page button is a normal unique content button,
    // not required to be a tab. On other pages such a label is not accepted.
    let proxy = AccessibleRow(role: "AXButton", description: "代理", title: "", value: "",
                              isEnabled: true, siblingGroupID: "contentGroup", depth: 5,
                              actionNames: ["AXPress"], pressCapability: .selfPressable)
    let settingsContext = ScreenContextExtractor.from(tabGroup(selected: [.settings]) + [proxy])
    check(settingsContext.selectedTab == .settings &&
            settingsContext.uniqueControls.contains(.proxy),
          "unique settings content button 代理 is recognized outside tab bar")
    check(NavigationPolicy.decision(goal: .proxyType, context: settingsContext)
          == .press(.proxy),
          "on selected settings page navigation presses the unique 代理 content button")
    let homeWithProxy = ScreenContextExtractor.from(tabGroup(selected: [.home]) + [proxy])
    check(!homeWithProxy.uniqueControls.contains(.proxy),
          "代理 content button is not eligible on home")

    let twoProxy = ScreenContextExtractor.from(tabGroup(selected: [.settings]) + [proxy, proxy])
    check(twoProxy.ambiguousControls.contains(.proxy) &&
            !twoProxy.uniqueControls.contains(.proxy),
          "two settings 代理 buttons are ambiguous")

    let proxyNoPress = AccessibleRow(role: "AXButton", description: "代理", title: "", value: "",
                                     isEnabled: true, siblingGroupID: "contentGroup", depth: 5,
                                     actionNames: [], pressCapability: .notPressable)
    check(!ScreenContextExtractor.from(tabGroup(selected: [.settings]) + [proxyNoPress])
            .uniqueControls.contains(.proxy),
          "代理 without AXPress is refused")

    // A reliable two-field combination outside the three presets must not be
    // treated as alreadySatisfied; the user may choose a target to repair it.
    let unknownCombo = observation(route: .proxy, type: .http)
    check(Policy.nextAction(target: .daily, from: unknownCombo)
          == .perform(.runRouteShortcut(.daily)),
          "unknown combination can be explicitly repaired by a chosen target")

    // Settings may restore directly to the last proxy page: no forced extra
    // tap of 代理 when 代理类型 is already visible.
    check(NavigationPolicy.decision(goal: .proxyType,
                                    context: ctx(type: .http, unique: [.settings, .home]))
          == .goalVisible,
          "direct restore to proxy page needs no proxy tap")
}

func checkHappyPath() {
    let io = MockIO(observation(route: .config, type: .http))
    io.routeEffect = { io.state.route = $0.route }
    io.typeEffect = { io.state.proxyType = $0.proxyType }
    let out = Coordinator(io: io).request(.globalProxy)
    guard case .success(let before, let after) = out else {
        check(false, "happy path should succeed, got \(out)")
        return
    }
    check(before.route == .config && before.proxyType == .http, "captured before state")
    check(after.route == .proxy && after.proxyType == .noneTUN, "captured after readback")
    check(io.events == ["route:全局代理", "type:None"], "route then type, once each")
}

func checkRouteReadbackFailureStopsBeforeType() {
    let io = MockIO(observation(route: .config, type: .http))
    io.routeEffect = { _ in } // silent failure / stale UI
    let out = Coordinator(io: io).request(.globalProxy)
    guard case .failed(.readbackMismatch, _, let after) = out else {
        check(false, "route readback should fail, got \(out)")
        return
    }
    check(after.route == .config && after.proxyType == .http, "no state assumed")
    check(io.events == ["route:全局代理"], "type action must not run after route readback failure")
}

func checkTypeReadbackFailure() {
    let io = MockIO(observation(route: .config, type: .noneTUN))
    io.typeEffect = { _ in } // simulated no effect
    let out = Coordinator(io: io).request(.daily)
    guard case .failed(.readbackMismatch, _, let after) = out else {
        check(false, "type readback should fail, got \(out)")
        return
    }
    check(after.route == .config && after.proxyType == .noneTUN, "state reported honestly")
    check(io.events == ["type:HTTP"], "one type action only")
}

func checkTypeOnlySuccess() {
    let io = MockIO(observation(route: .config, type: .noneTUN))
    io.typeEffect = { io.state.proxyType = $0.proxyType }
    let out = Coordinator(io: io).request(.daily)
    guard case .success(_, let after) = out else {
        check(false, "type-only path should succeed, got \(out)")
        return
    }
    check(after.route == .config && after.proxyType == .http, "type-only readback")
    check(io.events == ["type:HTTP"], "no route action needed")
}

func checkDisconnectMidFlight() {
    let io = MockIO(observation(route: .config, type: .http))
    io.routeEffect = {
        io.state.route = $0.route
        io.state.vpnConnected = false
    }
    let out = Coordinator(io: io).request(.globalProxy)
    guard case .blocked(.vpnDisconnected, _) = out else {
        check(false, "mid-flight disconnect should stop, got \(out)")
        return
    }
    check(io.events == ["route:全局代理"], "no type action after disconnect")
}

func checkAlreadySatisfied() {
    let io = MockIO(observation(route: .direct, type: .http))
    let out = Coordinator(io: io).request(.globalDirect)
    guard case .alreadySatisfied = out else {
        check(false, "already satisfied, got \(out)")
        return
    }
    check(io.events.isEmpty, "zero IO actions for satisfied state")
    check(io.state.route == .direct && io.state.proxyType == .http, "state untouched")
}

func checkReleasePolicy() {
    check(ModeTarget.all.count == 3, "three visible release modes")
    check(ReleasePolicy.availability(of: .daily) == .available, "daily is directly selectable")
    check(ReleasePolicy.availability(of: .globalProxy) == .available, "global proxy is directly selectable")
    check(ReleasePolicy.availability(of: .globalDirect) == .unavailableDirectNeedsLocalFallback,
          "direct stays disabled without reliable local recovery")
    check(ReleasePolicy.canBeginSwitch(.daily, inFlight: false), "daily may start when idle")
    check(!ReleasePolicy.canBeginSwitch(.daily, inFlight: true), "single-flight blocks duplicate taps")
    check(!ReleasePolicy.canBeginSwitch(.globalDirect, inFlight: false), "direct never begins")
    check(ReleasePolicy.availability(of: .globalDirect, recoveryVerified: true) == .available,
          "direct is selectable after the safe local-recovery self-test")
    check(ReleasePolicy.canBeginSwitch(.globalDirect, inFlight: false, recoveryVerified: true),
          "direct may begin after self-test when idle")
    check(!ReleasePolicy.canBeginSwitch(.globalDirect, inFlight: true, recoveryVerified: true),
          "direct remains single-flight after self-test")
    check(ReleasePolicy.recoveryTarget == .daily, "local recovery button targets daily")
    check(ReleasePolicy.shouldCollapseWindow(.success(before: observation(route: .config, type: .http),
                                                       after: observation(route: .proxy, type: .noneTUN))),
          "successful switch may collapse the window")
    check(ReleasePolicy.shouldCollapseWindow(.alreadySatisfied(observation(route: .config, type: .http))),
          "freshly verified already-at-target is also a success")
    check(!ReleasePolicy.shouldCollapseWindow(.blocked(.vpnDisconnected,
                                                       observation(route: .config, type: .http))),
          "blocked outcome stays visible")
    check(!ReleasePolicy.shouldCollapseWindow(.failed(.readbackMismatch,
                                                       before: observation(route: .config, type: .http),
                                                       after: observation(route: .config, type: .http))),
          "failed outcome stays visible")
    check(!ReleasePolicy.shouldCollapseWindow(.busy), "busy stays visible")
    check(ReleasePolicy.directUnavailableText.contains("未执行任何切换"),
          "disabled direct explains that nothing was executed")
    check(ReleasePolicy.manualRecoveryText.contains("全局路由")
            && ReleasePolicy.manualRecoveryText.contains("HTTP"),
          "manual local recovery instruction names both exact UI fields")
}

func routeChooserRows(selected: NativeRouteOption = .config,
                      headings: Int = 2,
                      disabled: NativeRouteOption? = nil,
                      notPressable: NativeRouteOption? = nil,
                      extraSelection: NativeRouteOption? = nil) -> [AccessibleRow] {
    var rows: [AccessibleRow] = []
    for _ in 0..<headings {
        rows.append(AccessibleRow(role: "AXHeading", description: "全局路由",
                                  title: "", value: ""))
    }
    for option in NativeRouteOption.allCases {
        rows.append(AccessibleRow(
            role: "AXStaticText",
            description: option.rawValue,
            title: "", value: "",
            isEnabled: option != disabled,
            isSelected: option == selected || option == extraSelection,
            actionNames: option == notPressable ? [] : ["AXPress"],
            pressCapability: option == notPressable ? .notPressable : .selfPressable))
    }
    return rows
}

func checkNativeRouteChooser() {
    check(NativeRouteChooser.decide(rows: routeChooserRows(selected: .config), target: .config)
          == .alreadySelected(.config), "native route chooser sees the selected config option")
    check(NativeRouteChooser.decide(rows: routeChooserRows(selected: .config), target: .proxy)
          == .select(index: 3, currentlySelected: .config), "native chooser selects the exact 代理 row (index 3)")
    check(NativeRouteChooser.decide(rows: routeChooserRows(selected: .proxy), target: .config)
          == .select(index: 2, currentlySelected: .proxy), "native chooser can go back to 配置")
    check(NativeRouteChooser.decide(rows: routeChooserRows(selected: .proxy), target: .direct)
          == .select(index: 4, currentlySelected: .proxy), "native chooser can target 直连 when a caller decides")
    check(NativeRouteChooser.decide(rows: routeChooserRows(selected: .config, headings: 0), target: .proxy)
          == .waiting, "route chooser not fully visible => waiting")
    if case .invalid = NativeRouteChooser.decide(
        rows: routeChooserRows(selected: .config, headings: 1), target: .proxy) {
        check(true, "one header only is invalid")
    } else { check(false, "one header only must be invalid") }
    if case .invalid = NativeRouteChooser.decide(
        rows: routeChooserRows(selected: .config, disabled: .proxy), target: .proxy) {
        check(true, "disabled route option is invalid")
    } else { check(false, "disabled route option must be invalid") }
    if case .invalid = NativeRouteChooser.decide(
        rows: routeChooserRows(selected: .config, notPressable: .proxy), target: .proxy) {
        check(true, "non-pressable route option is invalid")
    } else { check(false, "non-pressable route option must be invalid") }
    if case .invalid = NativeRouteChooser.decide(
        rows: routeChooserRows(selected: .config, extraSelection: .proxy), target: .proxy) {
        check(true, "two selected route options invalid")
    } else { check(false, "two selected route options must be invalid") }
    check(NativeRouteChooser.decide(rows: routeChooserRows(selected: .config).filter {
        $0.description != NativeRouteOption.scenario.rawValue
    }, target: .proxy) == .invalid("全局路由选项数量=3，要求恰为四项"),
          "three route options invalid")
    let noSelection = routeChooserRows(selected: .config).map { row -> AccessibleRow in
        var selected = row.isSelected
        if NativeRouteOption.from(description: row.description) != nil { selected = false }
        return AccessibleRow(role: row.role, description: row.description,
                             title: row.title, value: row.value,
                             isEnabled: row.isEnabled, isSelected: selected,
                             actionNames: row.actionNames, pressCapability: row.pressCapability)
    }
    check(NativeRouteChooser.decide(rows: noSelection, target: .proxy) == .waiting,
          "no selected option means chooser is still loading")
    check(ScreenStateExtractor.extract(from: routeChooserRows(selected: .config)) == ScreenState(),
          "chooser labels are not mistaken for the home route field state")
    for option in NativeRouteOption.allCases {
        check(AccessibleFieldCollector.shouldCollect(description: option.rawValue, title: ""),
              "AX collector includes the exact native chooser option: \(option.displayName)")
    }
    check(!AccessibleFieldCollector.shouldCollect(description: "任意文本选项", title: ""),
          "collector still rejects arbitrary unrelated description text")
}

func checkTimedRecoveryAttempt() {
    let t0 = Date(timeIntervalSince1970: 1_800_000_000)
    var armed = TimedRecoveryAttempt(kind: .directTrial, now: t0)
    check(armed.phase == .armed && !armed.automaticEligible,
          "attempt is armed before the first write and cannot award")
    check(armed.expiresAt > t0, "armed attempt records its budget/deadline")

    // A route may have changed before the type read/final readback failed.
    // This is .recordSwitchFailed, not success; obligation remains, no credit.
    armed.recordSwitchFailed()
    check(armed.phase == .recovering && !armed.canAwardAutomaticRecovery,
          "partially applied route + failed final readback cannot award")
    armed.beginRecoveryAttempt()
    check(!armed.canAwardAutomaticRecovery,
          "even recovery after partial switch failure is a safety recovery, not a pass")

    var success = TimedRecoveryAttempt(kind: .safeSelfTest, now: t0)
    check(success.recordSwitchVerified(at: t0.addingTimeInterval(5)),
          "an in-budget verified switch arms the timer")
    check(success.phase == .awaitingTimer && success.automaticEligible,
          "verified switch enters awaiting timer")
    check(success.recoveryDueAt == t0.addingTimeInterval(13) &&
            success.recoveryWindowEndsAt == t0.addingTimeInterval(16),
          "8s timer plus 3s grace recorded")
    let early = success.timerFired(at: t0.addingTimeInterval(12))
    check(early == .notDue(1) && success.phase == .awaitingTimer,
          "early timer does not trigger and stays waiting")
    let auto = success.timerFired(at: success.recoveryDueAt!)
    check(auto == .automatic && success.canAwardAutomaticRecovery,
          "timer fired inside its window makes the auto credit eligible")
    success.beginRecoveryAttempt()
    check(success.canAwardAutomaticRecovery,
          "actual recovery attempt with automatic eligibility can be awarded")

    var manual = TimedRecoveryAttempt(kind: .directTrial, now: t0)
    _ = manual.recordSwitchVerified(at: t0.addingTimeInterval(1))
    manual.manualRecoveryStarted()
    check(manual.phase == .recovering && !manual.canAwardAutomaticRecovery,
          "manual early recovery is marked manual and cannot award")
    manual.beginRecoveryAttempt()
    check(!manual.canAwardAutomaticRecovery,
          "manual recovery still cannot unlock direct after success")

    var firedThenManual = TimedRecoveryAttempt(kind: .directTrial, now: t0)
    _ = firedThenManual.recordSwitchVerified(at: t0.addingTimeInterval(1))
    _ = firedThenManual.timerFired(at: firedThenManual.recoveryDueAt!)
    firedThenManual.manualRecoveryStarted()
    check(!firedThenManual.canAwardAutomaticRecovery,
          "manual recovery even after the timer fired is still not an automatic pass")

    var late = TimedRecoveryAttempt(kind: .directTrial, now: t0)
    _ = late.recordSwitchVerified(at: t0.addingTimeInterval(1))
    let afterWindow = late.timerFired(at: t0.addingTimeInterval(1) + 8 + 3 + 0.1)
    check(afterWindow == .windowClosed && !late.canAwardAutomaticRecovery,
          "late timer after sleep/window close cannot award")
    late.beginRecoveryAttempt()
    check(!late.canAwardAutomaticRecovery, "window-closed recovery remains non-awardable")

    var relaunch = TimedRecoveryAttempt(kind: .directTrial, now: t0)
    _ = relaunch.recordSwitchVerified(at: t0.addingTimeInterval(1))
    let disposition = relaunch.noteRelaunch(now: t0.addingTimeInterval(20))
    check(disposition == .interrupted && !relaunch.canAwardAutomaticRecovery,
          "app relaunch before deadline is interrupted and cannot award")
    var expired = TimedRecoveryAttempt(kind: .directTrial, now: t0)
    _ = expired.recordSwitchVerified(at: t0.addingTimeInterval(1))
    let expiredDisposition = expired.noteRelaunch(now: t0.addingTimeInterval(91))
    check(expiredDisposition == .expired && !expired.canAwardAutomaticRecovery,
          "app relaunch after expiry is expired and cannot award")

    var relaunchAfterFire = TimedRecoveryAttempt(kind: .directTrial, now: t0)
    _ = relaunchAfterFire.recordSwitchVerified(at: t0.addingTimeInterval(1))
    _ = relaunchAfterFire.timerFired(at: relaunchAfterFire.recoveryDueAt!)
    _ = relaunchAfterFire.noteRelaunch(now: t0.addingTimeInterval(20))
    check(!relaunchAfterFire.canAwardAutomaticRecovery,
          "relaunch after timer fire but before recovery still cannot award")
    var failedCannotRegain = TimedRecoveryAttempt(kind: .safeSelfTest, now: t0)
    failedCannotRegain.recordSwitchFailed()
    check(!failedCannotRegain.recordSwitchVerified(at: t0.addingTimeInterval(2)),
          "a failed switch cannot later be re-labelled as verified")

    var tooLate = TimedRecoveryAttempt(kind: .directTrial, now: t0)
    check(!tooLate.recordSwitchVerified(at: t0.addingTimeInterval(91)),
          "a switch confirmed after budget expiry cannot arm a passing timer")
    check(!tooLate.automaticEligible && tooLate.phase == .armed,
          "expired confirmation leaves no award path")
    check(TimedRecoveryAttempt.maxRecoveryAttempts == 2,
          "recovery retry budget is finite (2)")
}

func checkDuplicateRequestIsRejectedWhileBusy() {
    let io = MockIO(observation(route: .config, type: .http))
    var coordinator: Coordinator!
    var nestedOutcome: RunOutcome?
    io.routeEffect = {
        nestedOutcome = coordinator.request(.daily) // must be rejected, not queued
        io.state.route = $0.route
    }
    io.typeEffect = { io.state.proxyType = $0.proxyType }
    coordinator = Coordinator(io: io)
    let out = coordinator.request(.globalProxy)
    check(nestedOutcome == .busy, "duplicate tap while busy must be rejected")
    guard case .success = out else {
        check(false, "outer request should still finish", )
        return
    }
    check(io.events == ["route:全局代理", "type:None"], "nested tap must not add actions")
}

checkPolicy()
checkParser()
checkScreenStateExtraction()
checkNavigationPolicyAndVPN()
checkContextSettling()
checkRealProxyTypeChooser()
checkTabBarActionCapabilityAndDiagnostics()
checkHappyPath()
checkRouteReadbackFailureStopsBeforeType()
checkTypeReadbackFailure()
checkTypeOnlySuccess()
checkDisconnectMidFlight()
checkAlreadySatisfied()
checkDuplicateRequestIsRejectedWhileBusy()
checkReleasePolicy()
checkNativeRouteChooser()
checkTimedRecoveryAttempt()
func checkColdLaunchPolicy() {
    func allowed(_ missing: Bool = true, _ identity: Bool = true,
                 _ signature: Bool = true, _ permission: Bool = true,
                 _ vpn: VPNConnectionState = .connected,
                 _ user: Bool = true) -> Bool {
        TargetLaunchPolicy.mayLaunch(targetNotRunning: missing,
            installedIdentityMatches: identity, signatureValid: signature,
            targetPermissionAllowed: permission, vpn: vpn, userPreflight: user)
    }
    check(allowed(), "cold launch allowed only with all conditions")
    check(!allowed(false), "never relaunch a running or ambiguous target")
    check(!allowed(true, false), "wrong installed metadata must stop")
    check(!allowed(true, true, false), "unverified signature must stop")
    check(!allowed(true, true, true, false), "missing target permission must stop")
    for vpn: VPNConnectionState in [.disconnected, .connecting, .unknown] {
        check(!allowed(true, true, true, true, vpn), "must not launch with unverified VPN")
    }
    check(!allowed(true, true, true, true, .connected, false),
          "no cold launch during non-user timed recovery")
}
checkColdLaunchPolicy()
func checkTargetVisibilityPolicy() {
    check(TargetVisibilityPolicy.mayReveal(hidden: true, exactTarget: true, permissionAllowed: true, vpn: .connected, userPreflight: true), "reveal only before verified user operation")
    check(!TargetVisibilityPolicy.mayReveal(hidden: true, exactTarget: false, permissionAllowed: true, vpn: .connected, userPreflight: true), "wrong process cannot be revealed")
    check(!TargetVisibilityPolicy.mayReveal(hidden: true, exactTarget: true, permissionAllowed: false, vpn: .connected, userPreflight: true), "denied target cannot be revealed")
    check(!TargetVisibilityPolicy.mayReveal(hidden: true, exactTarget: true, permissionAllowed: true, vpn: .unknown, userPreflight: true), "unknown VPN cannot reveal")
    check(!TargetVisibilityPolicy.mayReveal(hidden: true, exactTarget: true, permissionAllowed: true, vpn: .connected, userPreflight: false), "timer may not reveal")
    check(TargetVisibilityPolicy.mayHide(exactSameProcess: true, fullyVerified: true, pendingRecovery: false, permissionAllowed: true), "hide after fresh verified result")
    check(!TargetVisibilityPolicy.mayHide(exactSameProcess: false, fullyVerified: true, pendingRecovery: false, permissionAllowed: true), "no hiding a different process")
    check(!TargetVisibilityPolicy.mayHide(exactSameProcess: true, fullyVerified: false, pendingRecovery: false, permissionAllowed: true), "no hiding a failed result")
    check(!TargetVisibilityPolicy.mayHide(exactSameProcess: true, fullyVerified: true, pendingRecovery: true, permissionAllowed: true), "never hide during recovery")
    check(!TargetVisibilityPolicy.mayHide(exactSameProcess: true, fullyVerified: true, pendingRecovery: false, permissionAllowed: false), "no hiding when access revoked")
}
checkTargetVisibilityPolicy()
func checkStableModeReadback() {
    var stable = StableModeReadback()
    let blue = observation(route: .proxy, type: .noneTUN)
    let green = observation(route: .config, type: .http)
    let routeOnly = observation(route: .proxy, type: .http)
    check(!stable.observe(blue, target: .globalProxy, routeOnly: false), "one read cannot satisfy stability")
    check(stable.observe(blue, target: .globalProxy, routeOnly: false), "two identical fresh blue reads")
    check(!stable.observe(green, target: .globalProxy, routeOnly: false), "mismatch resets")
    check(!stable.observe(blue, target: .globalProxy, routeOnly: false), "new streak after mismatch")
    check(!stable.observe(observation(route: .proxy, type: .noneTUN, vpn: nil), target: .globalProxy, routeOnly: false), "unknown VPN resets")
    check(!stable.observe(blue, target: .globalProxy, routeOnly: false), "unknown VPN broke streak")
    stable.reset()
    check(!stable.observe(routeOnly, target: .globalProxy, routeOnly: true), "route stage first read")
    check(!stable.observe(blue, target: .globalProxy, routeOnly: true), "changed type restarts stability")
    check(stable.observe(blue, target: .globalProxy, routeOnly: true), "route stage identical readings")
    stable.reset()
    check(!stable.observe(routeOnly, target: .globalProxy, routeOnly: false), "wrong type not full success")
    check(!stable.observe(observation(route: .proxy, type: nil), target: .globalProxy, routeOnly: true), "missing type never stable")
}
checkStableModeReadback()

print("Offline mock checks passed: \(checksPassed). No AppKit, Accessibility, Shortcuts, or network code was imported or run.")
