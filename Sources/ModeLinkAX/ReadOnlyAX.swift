import Foundation
import AppKit
import ApplicationServices
import Security
import ModeLinkCore

/// Target allowlist. Every AX request path in this project starts here.
public enum ShadowrocketAXTarget {
    public static let bundleIdentifier = "com.liguangming.Shadowrocket"
    public static let expectedShortVersion = "2.2.94"
    public static let expectedBuild = "3564"
    public static let expectedBundlePath = "/Applications/Shadowrocket.app"

    public enum LocateError: Error, Equatable {
        case notRunning, ambiguous, wrongPath, wrongVersion, invalidSignature, launchNotAllowed, launchFailed, launchTimedOut, revealFailed, processChanged
    }

    /// Exact-bundle-ID, exact-path, exact-version, exactly-one-process allowlist.
    public static func locate() -> Result<NSRunningApplication, LocateError> {
        let matches = NSRunningApplication
            .runningApplications(withBundleIdentifier: bundleIdentifier)
            .filter { !$0.isTerminated }
        guard !matches.isEmpty else { return .failure(.notRunning) }
        guard matches.count == 1, let app = matches.first else { return .failure(.ambiguous) }
        guard app.bundleURL?.standardizedFileURL.path == expectedBundlePath else {
            return .failure(.wrongPath)
        }
        guard let bundle = app.bundleURL.flatMap({ Bundle(url: $0) }),
              bundle.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String == expectedShortVersion,
              bundle.object(forInfoDictionaryKey: "CFBundleVersion") as? String == expectedBuild else {
            return .failure(.wrongVersion)
        }
        return .success(app)
    }

    /// Open the exact installed official application, never the menu helper
    /// or packet-tunnel extension. Only called from an explicit UI preflight
    /// (including Dock open/reopen), never during an in-flight recovery.
    /// Completion is delivered once, on the main queue.
    public static func prepareForUserOperation(
        completion: @escaping (Result<NSRunningApplication, LocateError>) -> Void
    ) {
        dispatchPrecondition(condition: .onQueue(.main))
        let current = locate()
        if case .success(let app) = current {
            // Hidden windows are not accepted by the strict AX reader.
            // Reveal only the exact existing target immediately before a
            // user operation, not from a timer or unrelated background work.
            if app.isHidden {
                guard case .state(let vpn) = SystemVPNStatusProbe.read(),
                      TargetVisibilityPolicy.mayReveal(hidden: true,
                          exactTarget: true,
                          permissionAllowed: ShadowrocketAXTrust.status() == .allowed,
                          vpn: vpn, userPreflight: true),
                      case .success(let fresh) = locate(),
                      fresh.processIdentifier == app.processIdentifier else {
                    completion(.failure(.revealFailed)); return
                }
                // The return value is not reliable: macOS can report false
                // while asynchronously making the same process visible.
                // Trust only the freshly observed isHidden flag.
                _ = fresh.unhide()
                let deadline = Date().addingTimeInterval(3)
                let activationFallbackAt = Date().addingTimeInterval(0.75)
                var usedActivationFallback = false
                func waitForVisible() {
                    guard case .success(let ready) = locate(),
                          ready.processIdentifier == app.processIdentifier else {
                        completion(.failure(.revealFailed)); return
                    }
                    if !ready.isHidden {
                        completion(.success(ready))
                    } else if Date() < deadline {
                        if !usedActivationFallback && Date() >= activationFallbackAt {
                            usedActivationFallback = true
                            _ = ready.activate(options: [.activateAllWindows])
                        }
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15, execute: waitForVisible)
                    } else {
                        completion(.failure(.revealFailed))
                    }
                }
                waitForVisible()
            } else {
                completion(current)
            }
            return
        }
        guard case .failure(.notRunning) = current else {
            completion(current)
            return
        }
        let url = URL(fileURLWithPath: expectedBundlePath, isDirectory: true)
        guard url.resolvingSymlinksInPath().path == expectedBundlePath,
              let bundle = Bundle(url: url), bundle.bundleIdentifier == bundleIdentifier else {
            completion(.failure(.wrongPath)); return
        }
        guard bundle.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String == expectedShortVersion,
              bundle.object(forInfoDictionaryKey: "CFBundleVersion") as? String == expectedBuild else {
            completion(.failure(.wrongVersion)); return
        }
        // Require the observed official App Store / developer designated
        // requirement, not merely a matching mutable Info.plist.
        let requirementText = """
        (anchor apple generic and certificate leaf[field.1.2.840.113635.100.6.1.9] exists or anchor apple generic and certificate 1[field.1.2.840.113635.100.6.2.6] exists and certificate leaf[field.1.2.840.113635.100.6.1.13] exists and certificate leaf[subject.OU] = JBJ55K5C9X) and identifier "com.liguangming.Shadowrocket"
        """
        var code: SecStaticCode?
        var requirement: SecRequirement?
        guard SecStaticCodeCreateWithPath(url as CFURL, [], &code) == errSecSuccess,
              let code,
              SecRequirementCreateWithString(requirementText as CFString, [], &requirement) == errSecSuccess,
              let requirement,
              SecStaticCodeCheckValidity(code, [], requirement) == errSecSuccess else {
            completion(.failure(.invalidSignature)); return
        }
        guard case .state(let vpn) = SystemVPNStatusProbe.read(),
              TargetLaunchPolicy.mayLaunch(targetNotRunning: true,
                  installedIdentityMatches: true, signatureValid: true,
                  targetPermissionAllowed: ShadowrocketAXTrust.status() == .allowed,
                  vpn: vpn, userPreflight: true) else {
            completion(.failure(.launchNotAllowed)); return
        }
        // Avoid racing a user launching the app during the signature/probe.
        let afterProbe = locate()
        guard case .failure(.notRunning) = afterProbe else {
            completion(afterProbe); return
        }
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = false
        configuration.addsToRecentItems = false
        configuration.createsNewApplicationInstance = false
        configuration.allowsRunningApplicationSubstitution = false

        var completed = false
        func finish(_ result: Result<NSRunningApplication, LocateError>) {
            guard !completed else { return }
            completed = true
            completion(result)
        }
        // Bounded, single launch request; no repeated launch, no fallback
        // process or path, and no automatic route write on timeout.
        DispatchQueue.main.asyncAfter(deadline: .now() + 10) {
            finish(.failure(.launchTimedOut))
        }
        NSWorkspace.shared.openApplication(at: url, configuration: configuration) { app, error in
            DispatchQueue.main.async {
                guard !completed else { return }
                guard error == nil, let app,
                      app.bundleIdentifier == bundleIdentifier,
                      app.bundleURL?.standardizedFileURL.path == expectedBundlePath else {
                    finish(.failure(.launchFailed)); return
                }
                // Allow the new AppKit process to finish opening its UI.
                let deadline = Date().addingTimeInterval(5)
                func waitForTarget() {
                    guard !completed else { return }
                    switch locate() {
                    case .success(let ready):
                        if ready.isFinishedLaunching {
                            finish(.success(ready))
                        } else if Date() < deadline {
                            DispatchQueue.main.asyncAfter(deadline: .now() + 0.25, execute: waitForTarget)
                        } else {
                            finish(.failure(.launchTimedOut))
                        }
                    case .failure(.notRunning) where Date() < deadline:
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25, execute: waitForTarget)
                    case .failure(let error):
                        finish(.failure(error))
                    }
                }
                waitForTarget()
            }
        }
    }
}

/// Compatibility check used by the already-signed 0.1.0 source. On macOS 27.3
/// this is NOT sufficient evidence that Shadowrocket is allowed: per the SDK
/// header, AXIsProcessTrusted is also true if only some other target is allowed.
public enum AXReadPermission {
    public static func isTrusted() -> Bool { AXIsProcessTrusted() }
}

public enum TargetAXTrustStatus: Equatable, Sendable {
    case allowed
    case notAllowed
    case unavailable
}

/// Target-scoped trust check introduced in macOS 27.3.
/// `status()` never prompts. `requestTemporaryAccess()` is for a future explicit
/// user button only; it asks for this one bundle identifier, never "all apps".
public enum ShadowrocketAXTrust {
    public static func status() -> TargetAXTrustStatus {
        if #available(macOS 27.3, *) {
            let options: [String: Any] = [
                kAXTrustedCheckOptionTargetBundleIdentifier as String:
                    ShadowrocketAXTarget.bundleIdentifier,
            ]
            return AXIsProcessTrustedWithOptions(options as CFDictionary) ? .allowed : .notAllowed
        }
        return .unavailable
    }

    /// MUST NOT be called automatically at launch. Only from an explicit user
    /// action after the app has been added to the macOS per-app protection list.
    public static func requestTemporaryAccess() -> Bool {
        if #available(macOS 27.3, *) {
            let options: [String: Any] = [
                kAXTrustedCheckOptionTargetBundleIdentifier as String:
                    ShadowrocketAXTarget.bundleIdentifier,
                kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true,
            ]
            let immediate = AXIsProcessTrustedWithOptions(options as CFDictionary)
            return immediate
        }
        return false
    }
}

public enum AXProbeError: Equatable, Sendable {
    case apiDisabled
    case cannotComplete
    case invalidUIElement
    case notImplemented
    case illegalArgument
    case actionUnsupported
    case noVisibleWindow
    case other(Int32)

    init(_ error: AXError) {
        switch error {
        case .apiDisabled: self = .apiDisabled
        case .cannotComplete: self = .cannotComplete
        case .invalidUIElement: self = .invalidUIElement
        case .notImplemented: self = .notImplemented
        case .illegalArgument: self = .illegalArgument
        case .actionUnsupported: self = .actionUnsupported
        default: self = .other(error.rawValue)
        }
    }

    public var label: String {
        switch self {
        case .apiDisabled: return "kAXErrorAPIDisabled（未允许读取 Shadowrocket）"
        case .cannotComplete: return "kAXErrorCannotComplete（无响应或超时）"
        case .invalidUIElement: return "kAXErrorInvalidUIElement（界面元素失效）"
        case .notImplemented: return "kAXErrorNotImplemented"
        case .illegalArgument: return "kAXErrorIllegalArgument"
        case .actionUnsupported: return "kAXErrorActionUnsupported"
        case .noVisibleWindow: return "没有可读取的可见标准窗口"
        case .other(let code): return "AXError(\(code))"
        }
    }
}

public struct AXFieldScan: Equatable, Sendable {
    public let rows: [AccessibleRow]
    public let error: AXProbeError?
    public let scannedNodes: Int
    public let truncated: Bool

    public var isSuccess: Bool { error == nil }
}

public enum AXControlPressOutcome: Equatable, Sendable {
    case pressed
    case missing
    case ambiguous(Int)
    case disabled
    case unsupportedAction
    case incomplete
    case invalidChooser(String)
    case failed(AXProbeError)
}

/// Read-only traversal of the Shadowrocket AX tree plus a strictly allow-listed
/// label press. No coordinates, no CGEvent, no arbitrary app control.
public final class ShadowrocketAXReader {
    private let applicationElement: AXUIElement
    public let maxNodes: Int
    public let maxDepth: Int

    public init(processIdentifier: pid_t, maxNodes: Int = 1200, maxDepth: Int = 16) {
        self.applicationElement = AXUIElementCreateApplication(processIdentifier)
        self.maxNodes = maxNodes
        self.maxDepth = maxDepth
        AXUIElementSetMessagingTimeout(self.applicationElement, 0.35)
    }

    /// Legacy 0.1.0 entry point: rows only, failure collapses to unknown.
    public func readRelevantFields() -> [AccessibleRow] {
        scanInternal(rootKind: .application).scan.rows
    }

    /// Read-only scan. Keeps only the small allow-listed fields/controls.
    /// A permission error, an empty-but-successful scan, and a truncated scan
    /// are distinct.
    public func scanRelevantFields() -> AXFieldScan {
        scanInternal().scan
    }

    /// App-root field scan. 0.1.0 actually read the route value this way; the
    /// window-root scan must therefore not be assumed to cover every field.
    /// This is used for state extraction only, never for tab-group eligibility.
    public func scanRelevantFieldsFromApplicationRoot() -> AXFieldScan {
        scanInternal(rootKind: .application).scan
    }

    private enum ControlResolution {
        case unique(AXUIElement)
        case ambiguous(Int)
        case none
    }

    private enum ScanRoot {
        case application
        case standardWindow
    }

    /// A bounded traversal. Pointer identity alone is not trusted for
    /// navigation: `ScreenContextExtractor` must find the exact four-sibling
    /// tab group and its selected state in these rows.
    private func scanInternal(rootKind: ScanRoot = .standardWindow)
        -> (scan: AXFieldScan, controls: [RecognizedControl: ControlResolution],
            rows: [AccessibleRow], targets: [AXUIElement?]) {
        let rootResult: (elements: [AXUIElement], error: AXProbeError?)
        switch rootKind {
        case .application:
            rootResult = ([applicationElement], nil)
        case .standardWindow:
            rootResult = standardWindowRoot()
        }
        if let error = rootResult.error {
            return (AXFieldScan(rows: [], error: error, scannedNodes: 0, truncated: false), [:], [], [])
        }
        var queue: [(AXUIElement, Int, String, String)] =
            rootResult.elements.enumerated().map { index, element in
                (element, 0, "r\(index)", "")
            }
        var head = 0
        var visited = 0
        var rows: [AccessibleRow] = []
        var targets: [AXUIElement?] = []
        var firstError: AXProbeError?
        var depthTruncated = false

        while head < queue.count && visited < maxNodes {
            let (element, depth, path, siblingGroup) = queue[head]
            head += 1
            visited += 1

            let role = Self.stringChecked(element, kAXRoleAttribute)
            if let error = role.error { firstError = error; break }
            let description = Self.stringChecked(element, kAXDescriptionAttribute)
            if let error = description.error { firstError = error; break }
            let title = Self.stringChecked(element, kAXTitleAttribute)
            if let error = title.error { firstError = error; break }
            let value = Self.valueTextChecked(element, kAXValueAttribute)
            if let error = value.error { firstError = error; break }
            let enabled = Self.boolChecked(element, kAXEnabledAttribute)
            if let error = enabled.error { firstError = error; break }
            let selected = Self.boolChecked(element, kAXSelectedAttribute)
            if let error = selected.error { firstError = error; break }

            if Self.mightIdentifyNeededField(description: description.value,
                                             title: title.value) {
                let actions = Self.actionsChecked(element)
                if let error = actions.error { firstError = error; break }
                var capability = AXPressCapability.notPressable
                var target: AXUIElement?

                if actions.value.contains(kAXPressAction as String) {
                    capability = .selfPressable
                    target = element
                } else {
                    let parent = Self.parentChecked(element)
                    if let error = parent.error { firstError = error; break }
                    if let parentElement = parent.value {
                        let parentActions = Self.actionsChecked(parentElement)
                        if let error = parentActions.error { firstError = error; break }
                        if parentActions.value.contains(kAXPressAction as String) {
                            capability = .uniquePressableParent
                            target = parentElement
                        }
                    }
                }

                rows.append(AccessibleRow(
                    role: role.value,
                    description: description.value,
                    title: title.value,
                    value: value.value,
                    isEnabled: enabled.value,
                    isInTabBar: false,
                    isSelected: selected.value,
                    siblingGroupID: siblingGroup,
                    depth: depth,
                    actionNames: actions.value,
                    pressCapability: capability
                ))
                targets.append(target)
            }

            if depth < maxDepth {
                let children = Self.childrenChecked(element)
                if let error = children.error { firstError = error; break }
                for (index, child) in children.value.enumerated() {
                    queue.append((child, depth + 1, "\(path).\(index)", path))
                }
            } else if depth == maxDepth {
                // Even a leaf at the maximum depth cannot prove the tree was fully
                // read; if it has children the scan is explicitly truncated.
                let children = Self.childrenChecked(element)
                if let error = children.error { firstError = error; break }
                if !children.value.isEmpty { depthTruncated = true }
            }
        }

        if let firstError {
            return (AXFieldScan(rows: [], error: firstError,
                                scannedNodes: visited, truncated: false), [:], [], [])
        }

        let truncated = head < queue.count || depthTruncated
        let scan = AXFieldScan(rows: rows, error: nil,
                               scannedNodes: visited, truncated: truncated)

        let context = ScreenContextExtractor.from(rows)
        var controls: [RecognizedControl: ControlResolution] = [:]
        for control in RecognizedControl.allCases {
            guard context.uniqueControls.contains(control) else {
                if context.ambiguousControls.contains(control) {
                    controls[control] = .ambiguous(2)
                } else {
                    controls[control] = ControlResolution.none
                }
                continue
            }

            let indices = rows.indices.filter { index in
                let row = rows[index]
                let label = row.description
                    .replacingOccurrences(of: "\u{00A0}", with: " ")
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                guard label == control.rawValue else { return false }
                switch control {
                case .home, .settings:
                    return row.siblingGroupID == context.tabBarGroupID
                case .proxy:
                    return context.selectedTab == .settings &&
                        row.siblingGroupID != context.tabBarGroupID &&
                        row.actionNames.contains("AXPress") &&
                        (row.pressCapability == .selfPressable ||
                            row.pressCapability == .uniquePressableParent)
                }
            }
            if indices.count == 1, let i = indices.first, let target = targets[i] {
                controls[control] = .unique(target)
            } else {
                controls[control] = ControlResolution.none
            }
        }
        return (scan, controls, rows, targets)
    }

    /// The tab-group scan is limited to exactly one visible, non-minimized
    /// AXStandardWindow. If there are zero or several, navigation stops.
    private func standardWindowRoot() -> (elements: [AXUIElement], error: AXProbeError?) {
        let all = visibleWindowRoots()
        if let error = all.error { return ([], error) }
        var standardWindows: [AXUIElement] = []
        for window in all.roots {
            let subrole = Self.stringChecked(window, kAXSubroleAttribute)
            if let error = subrole.error { return ([], error) }
            if subrole.value == "AXStandardWindow" { standardWindows.append(window) }
        }
        guard standardWindows.count == 1 else { return ([], AXProbeError.noVisibleWindow) }
        return (standardWindows, nil)
    }

    /// Press exactly one enabled, tab-bar-scoped element carrying one of the
    /// three exact allow-listed labels, either directly pressable or with a
    /// unique pressable parent. Any truncated scan is refused.
    public func pressRecognizedControl(_ control: RecognizedControl) -> AXControlPressOutcome {
        let result = scanInternal()
        if let error = result.scan.error { return .failed(error) }
        if result.scan.truncated { return .incomplete }
        guard let resolution = result.controls[control] else { return .missing }
        switch resolution {
        case .unique(let target): return press(target)
        case .ambiguous(let count): return .ambiguous(count)
        case .none: return .missing
        }
    }

    private static func mightIdentifyNeededField(description: String,
                                                 title: String) -> Bool {
        // Keep this in Core so the exact filter->ScreenContextExtractor path is
        // directly covered by offline tests. Include all four tab labels; do
        // not make 配置/数据 navigation controls (RecognizedControl stays 3).
        AccessibleFieldCollector.shouldCollect(description: description, title: title)
    }

    /// Press the single visible 代理类型 control (used only after the caller has
    /// freshly read the current value and decided it is wrong).
    public func pressProxyTypeControl() -> AXControlPressOutcome {
        let page = scanRelevantFields()
        if let error = page.error { return .failed(error) }
        if page.truncated { return .incomplete }

        let found = findPressables { description, title in
            for text in [description, title] {
                let normalized = text.replacingOccurrences(of: "\u{00A0}", with: " ")
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                let separators = ["，", ",", "：", ":"]
                if normalized == "代理类型" { return true }
                for separator in separators where normalized.hasPrefix("代理类型\(separator)") {
                    return true
                }
            }
            return false
        }
        if let error = found.error { return .failed(error) }
        if found.truncated { return .incomplete }
        guard !found.elements.isEmpty else { return .missing }
        guard found.elements.count == 1 else { return .ambiguous(found.elements.count) }
        return press(found.elements[0])
    }

    /// Press the one real 全局路由 field on the home page. The field is the
    /// AXButton whose accessible description is
    /// "全局路由, 配置 / 代理 / 直连" (a heading has a different role).
    /// We re-scan and require exactly one enabled, self-pressable candidate.
    public func pressGlobalRouteControl() -> AXControlPressOutcome {
        let result = scanInternal()
        if let error = result.scan.error { return .failed(error) }
        if result.scan.truncated { return .incomplete }

        let indices = result.rows.indices.filter { index in
            let row = result.rows[index]
            let normalized = row.description
                .replacingOccurrences(of: "\u{00A0}", with: " ")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            return row.role == "AXButton" && row.isEnabled &&
                row.actionNames.contains("AXPress") &&
                row.pressCapability == .selfPressable &&
                (normalized.hasPrefix("全局路由,") || normalized.hasPrefix("全局路由，"))
        }
        guard !indices.isEmpty else { return .missing }
        guard indices.count == 1 else { return .ambiguous(indices.count) }
        guard let target = result.targets[indices[0]] else { return .missing }
        return press(target)
    }

    /// Strict validation of the settled native route chooser for a target.
    /// Only the four observed full option labels with exactly one AXSelected
    /// are accepted; the state is otherwise `.waiting` or `.invalid`.
    public func routeChooserDecision(for target: Route) -> NativeRouteChooserDecision {
        let result = scanInternal()
        if let error = result.scan.error {
            return .invalid("AX 读取失败：\(error.label)")
        }
        if result.scan.truncated {
            return .invalid("AX 读取被截断，无法证明选择页唯一")
        }
        return NativeRouteChooser.decide(rows: result.rows, target: target)
    }

    /// Re-validate the native route chooser and press the exact target
    /// AXStaticText option. Never guesses by coordinates or title fragments.
    public func pressNativeRouteChoice(_ target: Route) -> AXControlPressOutcome {
        let result = scanInternal()
        if let error = result.scan.error { return .failed(error) }
        if result.scan.truncated { return .incomplete }
        switch NativeRouteChooser.decide(rows: result.rows, target: target) {
        case .waiting:
            return .missing
        case .invalid(let reason):
            return .invalidChooser(reason)
        case .alreadySelected:
            // An idempotent no-op; the caller still performs a fresh state read.
            return .pressed
        case .select(let index, _):
            guard result.rows.indices.contains(index), let target = result.targets[index] else {
                return .missing
            }
            return press(target)
        }
    }

    /// After pressing 代理类型, Shadowrocket opens a same-window chooser page
    /// (AXHeading "代理类型") with two AXStaticText options: "HTTP" and
    /// "None, TUN 模式". Validate that page and the unique selected option;
    /// never reuse the old popup-menu assumptions.
    public func pressProxyTypeChoice(_ type: ProxyType) -> AXControlPressOutcome {
        let result = scanInternal()
        if let error = result.scan.error { return .failed(error) }
        if result.scan.truncated { return .incomplete }
        switch ProxyTypeChooser.resolve(rows: result.rows, target: type) {
        case .waiting:
            return .missing
        case .invalid(let reason):
            return .invalidChooser(reason)
        case .target(let index):
            guard result.rows.indices.contains(index), let target = result.targets[index] else {
                return .missing
            }
            return press(target)
        }
    }

    private struct PressSearch {
        let elements: [AXUIElement]
        let error: AXProbeError?
        let truncated: Bool
    }

    private func findPressables(matching: (String, String) -> Bool) -> PressSearch {
        let roots = visibleWindowRoots()
        if let error = roots.error {
            return PressSearch(elements: [], error: error, truncated: false)
        }
        var queue: [(AXUIElement, Int)] = roots.roots.map { ($0, 0) }
        var head = 0
        var visited = 0
        var matches: [AXUIElement] = []
        var depthTruncated = false

        while head < queue.count && visited < maxNodes {
            let (element, depth) = queue[head]
            head += 1
            visited += 1

            let role = Self.stringChecked(element, kAXRoleAttribute)
            if let error = role.error { return PressSearch(elements: [], error: error, truncated: false) }
            let description = Self.stringChecked(element, kAXDescriptionAttribute)
            if let error = description.error { return PressSearch(elements: [], error: error, truncated: false) }
            let title = Self.stringChecked(element, kAXTitleAttribute)
            if let error = title.error { return PressSearch(elements: [], error: error, truncated: false) }
            let enabled = Self.boolChecked(element, kAXEnabledAttribute)
            if let error = enabled.error { return PressSearch(elements: [], error: error, truncated: false) }

            let isPressableRole = ["AXButton", "AXRadioButton", "AXPopUpButton", "AXMenuItem"]
                .contains(role.value)
            if enabled.value && isPressableRole && matching(description.value, title.value) {
                let actions = Self.actionsChecked(element)
                if let error = actions.error {
                    return PressSearch(elements: [], error: error, truncated: false)
                }
                if actions.value.contains(kAXPressAction as String) {
                    matches.append(element)
                }
            }

            if depth < maxDepth {
                let children = Self.childrenChecked(element)
                if let error = children.error {
                    return PressSearch(elements: [], error: error, truncated: false)
                }
                for child in children.value { queue.append((child, depth + 1)) }
            } else if depth == maxDepth {
                let children = Self.childrenChecked(element)
                if let error = children.error {
                    return PressSearch(elements: [], error: error, truncated: false)
                }
                if !children.value.isEmpty { depthTruncated = true }
            }
        }
        return PressSearch(elements: matches, error: nil, truncated: head < queue.count || depthTruncated)
    }

    /// Confine every lookup to the app's current visible top-level windows.
    /// This avoids treating hidden windows or unrelated app-wide elements as
    /// eligible navigation labels/options.
    private func visibleWindowRoots() -> (roots: [AXUIElement], error: AXProbeError?) {
        var raw: CFTypeRef?
        let error = AXUIElementCopyAttributeValue(applicationElement,
                                                  kAXWindowsAttribute as CFString, &raw)
        if let error = Self.errorOrNil(error) { return ([], error) }
        guard let raw, CFGetTypeID(raw) == CFArrayGetTypeID() else {
            return ([], AXProbeError.noVisibleWindow)
        }
        let array = raw as! NSArray
        var roots: [AXUIElement] = []
        for item in array {
            guard CFGetTypeID(item as CFTypeRef) == AXUIElementGetTypeID() else { continue }
            let window = item as! AXUIElement
            let role = Self.stringChecked(window, kAXRoleAttribute)
            if let error = role.error { return ([], error) }
            guard role.value == "AXWindow" else { continue }
            let minimized = Self.boolChecked(window, kAXMinimizedAttribute)
            if let error = minimized.error { return ([], error) }
            if !minimized.value { roots.append(window) }
        }
        if roots.isEmpty { return ([], AXProbeError.noVisibleWindow) }
        return (roots, nil)
    }

    private func press(_ element: AXUIElement) -> AXControlPressOutcome {
        var actionNames: CFArray?
        let actionError = AXUIElementCopyActionNames(element, &actionNames)
        if actionError != .success { return .failed(AXProbeError(actionError)) }
        let names = (actionNames as? [String]) ?? []
        guard names.contains(kAXPressAction as String) else { return .unsupportedAction }
        let pressError = AXUIElementPerformAction(element, kAXPressAction as CFString)
        return pressError == .success ? .pressed : .failed(AXProbeError(pressError))
    }

    private struct AttrResult<T> {
        let value: T
        let error: AXProbeError?
    }

    private static func errorOrNil(_ error: AXError) -> AXProbeError? {
        if error == .success || error == .noValue || error == .attributeUnsupported {
            return nil
        }
        return AXProbeError(error)
    }

    private static func stringChecked(_ element: AXUIElement, _ attribute: String) -> AttrResult<String> {
        var raw: CFTypeRef?
        let error = AXUIElementCopyAttributeValue(element, attribute as CFString, &raw)
        return AttrResult(value: (raw as? String) ?? "", error: errorOrNil(error))
    }

    private static func valueTextChecked(_ element: AXUIElement, _ attribute: String) -> AttrResult<String> {
        var raw: CFTypeRef?
        let error = AXUIElementCopyAttributeValue(element, attribute as CFString, &raw)
        if let errorOrNil = errorOrNil(error) {
            return AttrResult(value: "", error: errorOrNil)
        }
        if let text = raw as? String { return AttrResult(value: text, error: nil) }
        if let number = raw as? NSNumber { return AttrResult(value: number.stringValue, error: nil) }
        return AttrResult(value: "", error: nil)
    }

    private static func boolChecked(_ element: AXUIElement, _ attribute: String) -> AttrResult<Bool> {
        var raw: CFTypeRef?
        let error = AXUIElementCopyAttributeValue(element, attribute as CFString, &raw)
        if let errorOrNil = errorOrNil(error) {
            return AttrResult(value: false, error: errorOrNil)
        }
        return AttrResult(value: (raw as? NSNumber)?.boolValue ?? false, error: nil)
    }

    private static func childrenChecked(_ element: AXUIElement) -> AttrResult<[AXUIElement]> {
        var raw: CFTypeRef?
        let error = AXUIElementCopyAttributeValue(element, kAXChildrenAttribute as CFString, &raw)
        if let errorOrNil = errorOrNil(error) {
            return AttrResult(value: [], error: errorOrNil)
        }
        guard let raw, CFGetTypeID(raw) == CFArrayGetTypeID() else {
            return AttrResult(value: [], error: nil)
        }
        let array = raw as! NSArray
        var result: [AXUIElement] = []
        for item in array {
            guard CFGetTypeID(item as CFTypeRef) == AXUIElementGetTypeID() else { continue }
            result.append(item as! AXUIElement)
        }
        return AttrResult(value: result, error: nil)
    }

    private static func actionsChecked(_ element: AXUIElement) -> AttrResult<Set<String>> {
        var raw: CFArray?
        let error = AXUIElementCopyActionNames(element, &raw)
        if let errorOrNil = errorOrNil(error) {
            return AttrResult(value: [], error: errorOrNil)
        }
        let names = (raw as? [String]) ?? []
        return AttrResult(value: Set(names), error: nil)
    }

    private static func parentChecked(_ element: AXUIElement) -> AttrResult<AXUIElement?> {
        var raw: CFTypeRef?
        let error = AXUIElementCopyAttributeValue(element, kAXParentAttribute as CFString, &raw)
        if let errorOrNil = errorOrNil(error) {
            return AttrResult(value: nil, error: errorOrNil)
        }
        guard let raw, CFGetTypeID(raw) == AXUIElementGetTypeID() else {
            return AttrResult(value: nil, error: nil)
        }
        let element = raw as! AXUIElement
        return AttrResult(value: Optional(element), error: nil)
    }
}
