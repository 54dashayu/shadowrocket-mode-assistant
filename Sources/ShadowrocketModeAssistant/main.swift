import AppKit
import Foundation
import ModeLinkAX
import ModeLinkCore

/// Release-candidate UI for the already-verified read -> switch -> read-back
/// coordinator. This source is compiled but NOT launched during preparation.
/// It does not talk to a network service, does not persist a cached mode, and
/// never asks for access at launch.
final class ReleaseAppDelegate: NSObject, NSApplicationDelegate {
    private enum StatusTone {
        case green, blue, orange, neutral, failure

        var color: NSColor {
            switch self {
            case .green: return .systemGreen
            case .blue: return .systemBlue
            case .orange: return .systemOrange
            case .neutral: return .secondaryLabelColor
            case .failure: return .systemRed
            }
        }
    }

    private var window: NSWindow?
    private var lastState: ReadbackState?
    private var lastReadProcessID: pid_t?
    private var running = false
    private var pendingHideToken: UUID?
    private enum SwitchPurpose {
        case normal
        case startSafeTest
        case startDirectTrial
        case recovery(RecoveryReason)
    }
    private enum RecoveryReason {
        case timerSafe
        case timerDirect
        case partialFailure
        case manualInterruption
        case windowClosed
        case interruptedRelaunch
        case userRecovery
    }
    private var recoveryVerified = false
    private var directValidated = false
    private var activeAttempt: TimedRecoveryAttempt?
    private var interruptedAttempt: TimedRecoveryAttempt?
    private var interruptedNotice: String?
    private var pendingRecoveryWork: DispatchWorkItem?
    private var lastTrialFailureMessage: String?
    private let recoveryVerifiedDefaultsKey = "localRecoveryVerified.v1"
    private let directValidatedDefaultsKey = "directValidationVerified.v1"
    private let activeAttemptDefaultsKey = "timedRecoveryAttempt.v1"

    private let accessValue = NSTextField(wrappingLabelWithString: "目标级访问：检查中")
    private let statusCard = NSView()
    private let statusLabel = NSTextField(wrappingLabelWithString: "⚪ 尚未读取")
    private let factsLabel = NSTextField(wrappingLabelWithString:
        "全局路由：未知　　·　　代理类型：未知　　·　　VPN：未知")
    private let detailValue = NSTextField(wrappingLabelWithString: "准备读取当前实际状态。")
    private var modeButtons: [NSButton] = []
    private let recoveryButton = NSButton(title: "恢复日常（本机）", target: nil, action: nil)
    private let rereadButton = NSButton(title: "重新读取", target: nil, action: nil)
    private let requestButton = NSButton(title: "请求访问…", target: nil, action: nil)
    private let manualButton = NSButton(title: "人工恢复…", target: nil, action: nil)
    private let verifyRecoveryButton = NSButton(title: "验证本地回退（安全）", target: nil, action: nil)
    private let directNote = NSTextField(wrappingLabelWithString:
        "🟠 全局直连未启用：先点「验证本地回退（安全）」；该自检不会触碰直连。")

    private let contentWidth: CGFloat = 520

    func applicationDidFinishLaunching(_ notification: Notification) {
        loadValidationState()
        buildMenu()
        buildWindow()
        refreshAccessStatus()
        NSApp.activate(ignoringOtherApps: true)
        DispatchQueue.main.async { [weak self] in self?.readOnlyFromUI(automatic: true) }
    }

    /// Closing the window only hides it. Clicking the single Dock item again
    /// sends reopen and we perform a fresh read instead of showing cached text.
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        guard let window else { return false }
        cancelPendingHide()
        showWindow(window)
        if !running && activeAttempt == nil && interruptedAttempt == nil {
            readOnlyFromUI(automatic: true)
        }
        return true
    }

    private func showWindow(_ window: NSWindow) {
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    private func buildMenu() {
        let main = NSMenu()
        let appItem = NSMenuItem()
        main.addItem(appItem)
        let menu = NSMenu()
        menu.addItem(withTitle: "显示窗口",
                     action: #selector(showWindowFromMenu),
                     keyEquivalent: "")
        menu.addItem(.separator())
        menu.addItem(withTitle: "退出 Shadowrocket 模式助手",
                     action: #selector(NSApplication.terminate(_:)),
                     keyEquivalent: "q")
        appItem.submenu = menu
        NSApp.mainMenu = main
    }

    @objc private func showWindowFromMenu() {
        guard let window else { return }
        cancelPendingHide()
        showWindow(window)
        if !running && activeAttempt == nil && interruptedAttempt == nil {
            readOnlyFromUI(automatic: true)
        }
    }

    private func style(_ field: NSTextField, size: CGFloat,
                       weight: NSFont.Weight = .regular,
                       color: NSColor = .labelColor,
                       width: CGFloat? = nil) {
        field.font = NSFont.systemFont(ofSize: size, weight: weight)
        field.textColor = color
        field.isSelectable = true
        field.isEditable = false
        field.isBordered = false
        field.drawsBackground = false
        field.lineBreakMode = .byWordWrapping
        field.translatesAutoresizingMaskIntoConstraints = false
        field.widthAnchor.constraint(equalToConstant: width ?? contentWidth).isActive = true
    }

    private func buildWindow() {
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: contentWidth + 48, height: 500),
            styleMask: [.titled, .closable, .miniaturizable],
            backing: .buffered, defer: false
        )
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String
        let versionedTitle = version.map { "Shadowrocket 模式助手 v\($0)" } ?? "Shadowrocket 模式助手"
        window.title = versionedTitle
        window.isRestorable = false

        let title = NSTextField(wrappingLabelWithString: versionedTitle)
        style(title, size: 23, weight: .semibold)
        let subtitle = NSTextField(wrappingLabelWithString:
            "点击模式后，先读取实际状态，再执行必要切换，并再次读回确认。")
        style(subtitle, size: 13, color: .secondaryLabelColor)
        style(accessValue, size: 13, weight: .semibold)
        style(statusLabel, size: 23, weight: .bold, width: contentWidth - 28)
        style(factsLabel, size: 14, weight: .medium, width: contentWidth - 28)
        style(detailValue, size: 13, color: .secondaryLabelColor, width: contentWidth - 28)

        statusCard.wantsLayer = true
        statusCard.layer?.cornerRadius = 12
        statusCard.layer?.borderWidth = 1.5
        statusCard.translatesAutoresizingMaskIntoConstraints = false
        let statusStack = NSStackView(views: [statusLabel, factsLabel, detailValue])
        statusStack.orientation = .vertical
        statusStack.alignment = .leading
        statusStack.spacing = 6
        statusStack.translatesAutoresizingMaskIntoConstraints = false
        statusCard.addSubview(statusStack)
        NSLayoutConstraint.activate([
            statusCard.widthAnchor.constraint(equalToConstant: contentWidth),
            statusStack.leadingAnchor.constraint(equalTo: statusCard.leadingAnchor, constant: 14),
            statusStack.trailingAnchor.constraint(equalTo: statusCard.trailingAnchor, constant: -14),
            statusStack.topAnchor.constraint(equalTo: statusCard.topAnchor, constant: 12),
            statusStack.bottomAnchor.constraint(equalTo: statusCard.bottomAnchor, constant: -12),
        ])
        setStatus(tone: .neutral, headline: "⚪ 尚未读取",
                  facts: "全局路由：未知　　·　　代理类型：未知　　·　　VPN：未知",
                  detail: "准备读取当前实际状态。")

        for (index, target) in ModeTarget.all.enumerated() {
            let button = NSButton(title: "\(target.emoji) \(target.displayName)",
                                  target: self, action: #selector(modeButtonPressed(_:)))
            button.tag = index
            button.bezelStyle = .rounded
            button.controlSize = .large
            button.font = NSFont.systemFont(ofSize: 16, weight: .semibold)
            button.translatesAutoresizingMaskIntoConstraints = false
            let availability = ReleasePolicy.availability(of: target,
                                                          recoveryVerified: recoveryVerified)
            button.isEnabled = availability == .available
            button.toolTip = availability == .available
                ? "切换并读回验证为 \(target.route.rawValue)+\(target.proxyTypeDescription)"
                : ReleasePolicy.directUnavailableText
            modeButtons.append(button)
        }
        let modeStack = NSStackView(views: modeButtons)
        modeStack.orientation = .horizontal
        modeStack.distribution = .fillEqually
        modeStack.spacing = 10
        modeStack.translatesAutoresizingMaskIntoConstraints = false
        modeStack.widthAnchor.constraint(equalToConstant: contentWidth).isActive = true

        style(directNote, size: 12, color: .systemOrange)

        recoveryButton.target = self
        recoveryButton.action = #selector(recoverDailyPressed)
        recoveryButton.bezelStyle = .rounded
        recoveryButton.font = NSFont.systemFont(ofSize: 14, weight: .semibold)
        recoveryButton.toolTip = "用本 App 的同一已验证闭环，恢复到 配置+HTTP。不需要网络或 Harness。"
        recoveryButton.translatesAutoresizingMaskIntoConstraints = false

        rereadButton.target = self
        rereadButton.action = #selector(rereadPressed)
        rereadButton.bezelStyle = .rounded
        rereadButton.translatesAutoresizingMaskIntoConstraints = false

        requestButton.target = self
        requestButton.action = #selector(requestTargetAccess)
        requestButton.bezelStyle = .rounded
        requestButton.translatesAutoresizingMaskIntoConstraints = false

        manualButton.target = self
        manualButton.action = #selector(showManualRecovery)
        manualButton.bezelStyle = .rounded
        manualButton.translatesAutoresizingMaskIntoConstraints = false

        verifyRecoveryButton.target = self
        verifyRecoveryButton.action = #selector(verifyLocalRecoveryPressed)
        verifyRecoveryButton.bezelStyle = .rounded
        verifyRecoveryButton.font = NSFont.systemFont(ofSize: 14, weight: .semibold)
        verifyRecoveryButton.toolTip =
            "只在 日常→全局代理→自动回日常 之间做限时自检，不会切换直连。"
        verifyRecoveryButton.translatesAutoresizingMaskIntoConstraints = false

        let buttonStack = NSStackView(views: [recoveryButton, rereadButton,
                                             requestButton, manualButton])
        buttonStack.orientation = .horizontal
        buttonStack.spacing = 8
        buttonStack.alignment = .centerY
        buttonStack.translatesAutoresizingMaskIntoConstraints = false

        let legend = NSTextField(wrappingLabelWithString:
            "颜色只来自现场读回：绿＝配置+HTTP　蓝＝代理+TUN　橙＝直连+HTTP　灰＝未核验。只有双字段和 VPN 均确认才显示成功。")
        style(legend, size: 12, color: .secondaryLabelColor)

        let footer = NSTextField(wrappingLabelWithString:
            "只操作本机 Shadowrocket，用它的原生全局路由选择页与代理类型页并真实读回；不需要联网。失败即停止；窗口收起后可再点 Dock 入口。")
        style(footer, size: 11, color: .tertiaryLabelColor)

        let stack = NSStackView(views: [
            title, subtitle, accessValue, statusCard, modeStack, directNote,
            verifyRecoveryButton, buttonStack, legend, footer,
        ])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 10
        stack.translatesAutoresizingMaskIntoConstraints = false

        let content = NSView()
        content.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 24),
            stack.topAnchor.constraint(equalTo: content.topAnchor, constant: 18),
            stack.widthAnchor.constraint(equalToConstant: contentWidth),
        ])
        window.contentView = content
        window.center()
        window.makeKeyAndOrderFront(nil)
        self.window = window
        updateDirectNote()
        updateControls()
    }

    private func refreshAccessStatus() {
        switch ShadowrocketAXTrust.status() {
        case .allowed:
            accessValue.stringValue = "目标级访问：已允许（仅 Shadowrocket，以系统显示为准）"
            accessValue.textColor = .systemGreen
        case .notAllowed:
            accessValue.stringValue = "目标级访问：尚未允许。可点击下方「请求访问…」后按系统界面确认；只请求 Shadowrocket。"
            accessValue.textColor = .systemOrange
        case .unavailable:
            accessValue.stringValue = "目标级访问检查：此系统不支持（需要 macOS 27.3+）"
            accessValue.textColor = .secondaryLabelColor
        }
    }

    @objc private func requestTargetAccess() {
        guard !running else { return }
        // Deliberate user click only. This asks for the single Shadowrocket
        // target and never for "all apps"; no System Settings change is made.
        _ = ShadowrocketAXTrust.requestTemporaryAccess()
        refreshAccessStatus()
        if ShadowrocketAXTrust.status() == .allowed {
            readOnlyFromUI(automatic: true)
        } else {
            detailValue.stringValue = "已请求仅 Shadowrocket 的目标级访问；请在系统界面确认。未读取状态、未修改设置。"
        }
    }

    private func setStatus(tone: StatusTone, headline: String, facts: String, detail: String) {
        let color = tone.color
        statusLabel.stringValue = headline
        statusLabel.textColor = color
        factsLabel.stringValue = facts
        detailValue.stringValue = detail
        statusCard.layer?.borderColor = color.withAlphaComponent(0.9).cgColor
        statusCard.layer?.backgroundColor = color.withAlphaComponent(0.13).cgColor
    }

    private func facts(for state: ReadbackState) -> String {
        let vpn: String
        switch state.vpn {
        case .connected: vpn = "已连接"
        case .disconnected: vpn = "未连接"
        case .connecting: vpn = "正在连接（不视为已连接）"
        case .unknown: vpn = "未知（不视为已连接）"
        }
        return "全局路由：\(state.route.rawValue)　　·　　代理类型：\(state.proxyTypeDescription)　　·　　VPN：\(vpn)"
    }

    private func showState(_ state: ReadbackState, detail: String) {
        let knownFacts = facts(for: state)
        guard state.vpn == .connected else {
            setStatus(tone: .neutral,
                      headline: "⚪ 未完全核验（VPN 未连接或未知）",
                      facts: knownFacts, detail: detail)
            return
        }
        if let target = ModeTarget.all.first(where: {
            $0.route == state.route && $0.proxyType == state.proxyType
        }) {
            let tone: StatusTone
            switch target.route {
            case .config: tone = .green
            case .proxy: tone = .blue
            case .direct: tone = .orange
            }
            setStatus(tone: tone,
                      headline: "\(target.emoji) 已核验：\(target.displayName)",
                      facts: knownFacts, detail: detail)
            return
        }
        setStatus(tone: .neutral, headline: "⚪ 未知组合（两值已读）",
                  facts: knownFacts,
                  detail: detail + " 可点击「恢复日常（本机）」选择明确目标修复。")
    }

    private func clearStateWithFailure(_ message: String) {
        lastState = nil
        lastReadProcessID = nil
        setStatus(tone: .failure,
                  headline: "⚠️ 未核验",
                  facts: "全局路由：未知　　·　　代理类型：未知　　·　　VPN：未知",
                  detail: message)
    }

    /// This is called only before a user-facing operation, before any
    /// mode write / trial record. The timed recovery path never calls it.
    private func prepareUserTarget(_ continuation: @escaping () -> Void) {
        ShadowrocketAXTarget.prepareForUserOperation { [weak self] result in
            guard let self else { return }
            switch result {
            case .success:
                continuation()
            case .failure(let error):
                switch error {
                case .ambiguous, .wrongPath, .wrongVersion, .invalidSignature:
                    self.invalidateValidationState()
                default:
                    // A preflight-only failure cannot imply a failed mode
                    // write. Keep previous validation credits, but require
                    // a fresh actual read before allowing any future write.
                    break
                }
                let detail: String
                switch error {
                case .launchNotAllowed:
                    detail = "Shadowrocket 主程序未运行，且 VPN 未确认已连接或权限未允许。请手动打开并确认 VPN 后重试。"
                case .launchTimedOut, .launchFailed, .notRunning:
                    detail = "Shadowrocket 主程序尚未就绪；请打开其窗口后点「重新读取」。"
                case .revealFailed:
                    detail = "Shadowrocket 暂时无法显示可读取窗口；请从菜单栏点击「打开 Shadowrocket」后重新读取。"
                default:
                    detail = "无法确认唯一匹配版本、路径和签名的 Shadowrocket（\(error)）；请检查安装。"
                }
                self.clearStateWithFailure(detail + " 未执行任何模式切换。")
                self.finishWork()
            }
        }
    }

    @discardableResult
    private func actualReadAndDisplay(detailOnSuccess: String) -> ReadbackState? {
        guard case .success(let app) = ShadowrocketAXTarget.locate() else {
            clearStateWithFailure("找不到唯一匹配版本与路径的 Shadowrocket。未执行任何切换。")
            return nil
        }
        let readback = ShadowrocketReadback(processIdentifier: app.processIdentifier)
        switch readback.readFullState() {
        case .success(let state):
            lastState = state
            lastReadProcessID = app.processIdentifier
            showState(state, detail: detailOnSuccess)
            return state
        case .failure(let failure):
            clearStateWithFailure("停止：\(failure.message)")
            return nil
        }
    }

    /// Re-hide only the exact process that just returned a fully verified
    /// mode. Never hide during timed validation, interrupted recovery, or
    /// failure; never quit or suspend the main program or VPN helper.
    private func hideVerifiedTargetWindow() {
        guard let state = lastState, let pid = lastReadProcessID,
              case .success(let app) = ShadowrocketAXTarget.locate(),
              TargetVisibilityPolicy.mayHide(
                  exactSameProcess: pid == app.processIdentifier,
                  fullyVerified: ModeTarget.all.contains {
                      Policy.isFullyVerified(target: $0, in: state.observation)
                  },
                  pendingRecovery: activeAttempt != nil || interruptedAttempt != nil,
                  permissionAllowed: ShadowrocketAXTrust.status() == .allowed) else { return }
        if !app.isHidden { _ = app.hide() }
        // The OS reports visibility asynchronously. Do not mistake the
        // immediate return value for observed hidden state.
        if app.isHidden {
            detailValue.stringValue += " Shadowrocket 已隐藏至后台。"
        } else {
            detailValue.stringValue += " 已请求将 Shadowrocket 隐藏到后台。"
        }
    }

    private func updateControls() {
        let blocked = running || activeAttempt != nil || interruptedAttempt != nil
        for (index, target) in ModeTarget.all.enumerated() {
            modeButtons[index].isEnabled =
                ReleasePolicy.canBeginSwitch(target, inFlight: blocked,
                                             recoveryVerified: recoveryVerified)
        }
        let idle = !running
        let waiting = activeAttempt != nil || interruptedAttempt != nil
        rereadButton.isEnabled = idle && !waiting
        recoveryButton.isEnabled = idle
        requestButton.isEnabled = idle && !waiting
        verifyRecoveryButton.isEnabled = idle && !waiting
        manualButton.isEnabled = true
        verifyRecoveryButton.title = recoveryVerified
            ? "重新验证本地回退（安全）" : "验证本地回退（安全）"
        updateDirectNote()
    }

    private func updateDirectNote() {
        if directValidated {
            directNote.stringValue =
                "🟠 全局直连已启用：本机回退自检和直连限时验证均已通过；可随时用「恢复日常（本机）」。"
            directNote.textColor = .systemGreen
        } else if recoveryVerified {
            directNote.stringValue =
                "🟠 全局直连可用但尚未正式启用：首次点击只做限时验证；8 秒后会自动回到 🟢 日常，回退成功才正式启用。"
            directNote.textColor = .systemOrange
        } else {
            directNote.stringValue =
                "🟠 全局直连未启用：先点「验证本地回退（安全）」。自检仅走 日常→全局代理→自动回日常，不触碰直连。"
            directNote.textColor = .systemOrange
        }
    }

    private func loadValidationState() {
        let defaults = UserDefaults.standard
        recoveryVerified = defaults.bool(forKey: recoveryVerifiedDefaultsKey)
        directValidated = defaults.bool(forKey: directValidatedDefaultsKey)
        if directValidated { recoveryVerified = true }

        // A persisted attempt means the previous process ended before the
        // timed rollback finished. It is never resumed or awarded: mark it
        // interrupted (or expired), invalidate both credits, and keep it for
        // the first read after launch so we can verify / do a manual-reason
        // recovery with no chance of setting the validation flags.
        if let data = defaults.data(forKey: activeAttemptDefaultsKey) {
            if let old = try? JSONDecoder().decode(TimedRecoveryAttempt.self, from: data) {
                var loaded = old
                let disposition = loaded.noteRelaunch(now: Date())
                interruptedAttempt = loaded
                interruptedNotice = disposition == .expired
                    ? "上次限时验证已过期后重新打开，未算通过；正在核验并恢复日常。"
                    : "上次限时验证被 App 退出/中断，未算通过；正在核验并恢复日常。"
            } else {
                interruptedNotice = "发现无法解析的上次限时验证记录，未算通过；正在核验并恢复日常。"
            }
            recoveryVerified = false
            directValidated = false
            saveValidationState()
            defaults.removeObject(forKey: activeAttemptDefaultsKey)
            defaults.synchronize()
        }
    }

    private func saveValidationState() {
        let defaults = UserDefaults.standard
        defaults.set(recoveryVerified, forKey: recoveryVerifiedDefaultsKey)
        defaults.set(directValidated, forKey: directValidatedDefaultsKey)
        defaults.synchronize()
    }

    private func invalidateValidationState() {
        guard recoveryVerified || directValidated else { return }
        recoveryVerified = false
        directValidated = false
        saveValidationState()
    }

    private func persistActiveAttempt() {
        let defaults = UserDefaults.standard
        if let attempt = activeAttempt {
            if let data = try? JSONEncoder().encode(attempt) {
                defaults.set(data, forKey: activeAttemptDefaultsKey)
            } else {
                defaults.removeObject(forKey: activeAttemptDefaultsKey)
            }
        } else {
            defaults.removeObject(forKey: activeAttemptDefaultsKey)
        }
        defaults.synchronize()
    }

    private func beginWork(_ detail: String) -> Bool {
        guard !running else {
            detailValue.stringValue = "已有操作正在进行，已忽略重复点击。"
            return false
        }
        cancelPendingHide()
        running = true
        updateControls()
        detailValue.stringValue = detail
        return true
    }

    private func finishWork() {
        running = false
        updateControls()
    }

    private func cancelPendingHide() {
        pendingHideToken = nil
    }

    private func scheduleWindowCollapse() {
        let token = UUID()
        pendingHideToken = token
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.9) { [weak self] in
            guard let self, self.pendingHideToken == token, !self.running else { return }
            self.window?.orderOut(nil)
        }
    }

    private func armRecoveryTimer(for id: UUID) {
        pendingRecoveryWork?.cancel()
        pendingRecoveryWork = nil
        guard let attempt = activeAttempt, attempt.id == id,
              attempt.phase == .awaitingTimer,
              let due = attempt.recoveryDueAt else { return }
        let delay = max(0, due.timeIntervalSinceNow)
        let work = DispatchWorkItem { [weak self] in
            self?.recoveryTimerFired(for: id)
        }
        pendingRecoveryWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }

    private func recoveryTimerFired(for id: UUID) {
        guard let attempt = activeAttempt, attempt.id == id,
              attempt.phase == .awaitingTimer else { return }
        if running {
            // Never start a second write concurrently. Retry the timer
            // callback shortly; the Attempt records the actual first fire
            // time only when we are ready to apply its state transition.
            pendingRecoveryWork = nil
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { [weak self] in
                self?.recoveryTimerFired(for: id)
            }
            return
        }
        pendingRecoveryWork = nil
        var updated = attempt
        switch updated.timerFired(at: Date()) {
        case .notAwaitingTimer:
            return
        case .notDue:
            activeAttempt = updated
            persistActiveAttempt()
            armRecoveryTimer(for: id)
        case .automatic:
            activeAttempt = updated
            persistActiveAttempt()
            beginRecovery(updated.kind == .safeSelfTest ? .timerSafe : .timerDirect)
        case .windowClosed:
            activeAttempt = updated
            persistActiveAttempt()
            beginRecovery(.windowClosed)
        }
    }

    private func beginRecovery(_ reason: RecoveryReason) {
        guard !running else { return }
        guard var attempt = activeAttempt else { return }
        guard attempt.recoveryAttempts < TimedRecoveryAttempt.maxRecoveryAttempts else {
            finalizeRecoveryFailure(
                "自动恢复已达到有限重试上限（\(TimedRecoveryAttempt.maxRecoveryAttempts) 次），没有继续写。")
            return
        }
        attempt.beginRecoveryAttempt()
        activeAttempt = attempt
        persistActiveAttempt()
        performSwitch(ReleasePolicy.recoveryTarget, purpose: .recovery(reason))
    }

    private func finalizeRecoveryFailure(_ message: String) {
        pendingRecoveryWork?.cancel()
        pendingRecoveryWork = nil
        activeAttempt = nil
        persistActiveAttempt()
        invalidateValidationState()
        let detail = message +
            " 请立即点「恢复日常（本机）」或查看「人工恢复…」。未确认成功，未解锁直连。"
        detailValue.stringValue = detail
        updateControls()
    }

    private func scheduleRetryAfterRecoveryFailure(_ reason: RecoveryReason) {
        pendingRecoveryWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            self?.pendingRecoveryWork = nil
            self?.beginRecovery(reason)
        }
        pendingRecoveryWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5, execute: work)
    }

    @objc private func rereadPressed() {
        readOnlyFromUI(automatic: false)
    }

    private func readOnlyFromUI(automatic: Bool) {
        guard beginWork("正在读取实际状态…") else { return }
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.refreshAccessStatus()
            let read = {
                let state = self.actualReadAndDisplay(
                    detailOnSuccess: automatic
                        ? "打开时读取完成；未执行任何切换。"
                        : "读取完成；未执行任何切换。")
                self.finishWork()
                if self.interruptedAttempt != nil {
                    self.handleInterruptedAttemptAfterRead(state)
                } else if let notice = self.interruptedNotice {
                    self.interruptedNotice = nil
                    self.detailValue.stringValue = notice
                } else if state != nil {
                    self.hideVerifiedTargetWindow()
                }
            }
            if self.interruptedAttempt != nil {
                read() // never launch during an interrupted recovery
            } else {
                self.prepareUserTarget(read)
            }
        }
    }

    private func handleInterruptedAttemptAfterRead(_ state: ReadbackState?) {
        guard let attempt = interruptedAttempt else { return }
        interruptedAttempt = nil
        let notice = interruptedNotice ?? "上次限时验证被中断，未算通过。"
        interruptedNotice = nil
        let isDaily = state?.route == .config && state?.proxyType == .http &&
            state?.vpn == .connected
        if isDaily {
            detailValue.stringValue = notice +
                " 当前已确认 🟢 日常分流（配置+HTTP、VPN 已连接）；本次未通过，未解锁直连。"
            updateControls()
            return
        }
        activeAttempt = attempt
        persistActiveAttempt()
        detailValue.stringValue = notice +
            " 当前不是已核验的绿色日常，正在执行本机安全恢复（不计通过）…"
        DispatchQueue.main.async { [weak self] in
            self?.beginRecovery(.interruptedRelaunch)
        }
    }

    @objc private func modeButtonPressed(_ sender: NSButton) {
        guard sender.tag >= 0, sender.tag < ModeTarget.all.count else { return }
        let target = ModeTarget.all[sender.tag]
        guard !running, activeAttempt == nil, interruptedAttempt == nil else { return }
        guard ReleasePolicy.canBeginSwitch(target, inFlight: false,
                                           recoveryVerified: recoveryVerified) else {
            if ReleasePolicy.availability(of: target, recoveryVerified: recoveryVerified) != .available {
                detailValue.stringValue = ReleasePolicy.directUnavailableText +
                    " 请先点「验证本地回退（安全）」。"
            }
            return
        }
        if target == .globalDirect {
            if directValidated {
                performSwitch(target, purpose: .normal)
            } else {
                startTimedTrial(kind: .directTrial, target: target)
            }
        } else {
            performSwitch(target)
        }
    }

    @objc private func recoverDailyPressed() {
        guard !running else {
            detailValue.stringValue = "正在操作中，请等待本次读取返回。"
            return
        }
        if var attempt = activeAttempt {
            pendingRecoveryWork?.cancel()
            pendingRecoveryWork = nil
            attempt.manualRecoveryStarted()
            activeAttempt = attempt
            persistActiveAttempt()
            detailValue.stringValue = "你已手动提前恢复：本次只做安全恢复，不计自动回退通过；正在回到日常…"
            beginRecovery(.manualInterruption)
            return
        }
        performSwitch(ReleasePolicy.recoveryTarget, purpose: .recovery(.userRecovery))
    }

    @objc private func verifyLocalRecoveryPressed() {
        guard !running, activeAttempt == nil, interruptedAttempt == nil else {
            detailValue.stringValue = "当前已有操作或自动回退倒计时在进行。"
            return
        }
        guard let current = lastState,
              current.route == .config, current.proxyType == .http,
              current.vpn == .connected else {
            detailValue.stringValue =
                "请先点 🟢 日常分流，等它核验为绿色（配置+HTTP、VPN 已连接），再运行本地回退自检。"
            return
        }
        startTimedTrial(kind: .safeSelfTest, target: .globalProxy)
    }

    private func startTimedTrial(kind: TimedRecoveryKind, target: ModeTarget) {
        guard !running, activeAttempt == nil, interruptedAttempt == nil else { return }
        // Do not arm a trial until the target is ready. A cold start
        // therefore cannot consume or invalidate an already-completed trial.
        guard beginWork("正在确认 Shadowrocket 主程序已就绪…") else { return }
        prepareUserTarget { [weak self] in
            guard let self else { return }
            self.finishWork()
            self.armTimedTrial(kind: kind, target: target)
        }
    }

    private func armTimedTrial(kind: TimedRecoveryKind, target: ModeTarget) {
        guard !running, activeAttempt == nil, interruptedAttempt == nil else { return }
        lastTrialFailureMessage = nil
        let attempt = TimedRecoveryAttempt(kind: kind, now: Date())
        activeAttempt = attempt
        // The attempt is persisted before the first write is even scheduled.
        persistActiveAttempt()
        let purpose: SwitchPurpose = kind == .safeSelfTest
            ? .startSafeTest : .startDirectTrial
        performSwitch(target, purpose: purpose)
    }

    private func performSwitch(_ target: ModeTarget, purpose: SwitchPurpose = .normal) {
        guard ReleasePolicy.canBeginSwitch(target,
                                           inFlight: running,
                                           recoveryVerified: recoveryVerified) else {
            detailValue.stringValue = ReleasePolicy.directUnavailableText
            return
        }
        guard beginWork("正在读取实际状态并准备「\(target.displayName)」…") else { return }
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.refreshAccessStatus()
            if self.activeAttempt == nil && self.interruptedAttempt == nil {
                self.prepareUserTarget { self.executeSwitch(target, purpose: purpose) }
            } else {
                // Preserve the existing timed-trial and recovery budget.
                self.executeSwitch(target, purpose: purpose)
            }
        }
    }

    /// All blocking AX / Shortcut work remains serial on the main queue, as in
    /// the already-tested candidate. The UI is disabled during this phase.
    private func executeSwitch(_ target: ModeTarget, purpose: SwitchPurpose) {
        defer { finishWork() }
        guard case .success(let app) = ShadowrocketAXTarget.locate() else {
            handleSwitchFailure("找不到唯一匹配版本与路径的 Shadowrocket。未执行任何切换。",
                                purpose: purpose)
            return
        }
        let io = ShadowrocketLiveIO(processIdentifier: app.processIdentifier)
        let outcome = Coordinator(io: io).request(target)

        // Differentiate a transient action acknowledgement from the actual
        // final state. Never replay a write after an uncertain acknowledgement.
        // For a timed trial, a failed coordinator still requires recovery and
        // cannot be awarded validation credit by this late-read path.
        switch outcome {
        case .alreadySatisfied:
            let message = "当前已经就是「\(target.displayName)」，未执行任何动作。"
            guard confirmActualMode(target, processIdentifier: app.processIdentifier,
                                    detail: message) else {
                handleSwitchFailure("操作前已满足，但最终连续只读复核失败；不显示成功。",
                                    purpose: purpose)
                return
            }
            handleVerifiedSuccess(target: target, purpose: purpose, actionPerformed: false)
        case .success:
            let message = "已连续两次读回目标路由、代理类型和 VPN 已连接。"
            guard confirmActualMode(target, processIdentifier: app.processIdentifier,
                                    detail: message) else {
                handleSwitchFailure("操作结束，但最终连续只读复核没有确认两项与 VPN；不显示成功。",
                                    purpose: purpose)
                return
            }
            handleVerifiedSuccess(target: target, purpose: purpose, actionPerformed: true)
        case .blocked(let reason, _):
            let message = "停止，不显示成功：\(io.lastReadFailure?.message ?? reason.message)"
            if confirmLateNormalResult(target, processIdentifier: app.processIdentifier,
                                       purpose: purpose) { return }
            handleSwitchFailure(message, purpose: purpose)
        case .failed(let reason, let before, let after):
            let extra = io.lastTypeFailure.map { "；代理类型动作：\($0)" } ?? ""
            let diagnostic = "；初始 \(before.route?.rawValue ?? "未知")/\(before.proxyType?.rawValue ?? "未知")，末次 \(after.route?.rawValue ?? "未知")/\(after.proxyType?.rawValue ?? "未知")"
            if confirmLateNormalResult(target, processIdentifier: app.processIdentifier,
                                       purpose: purpose) { return }
            handleSwitchFailure("失败，不显示成功：\(reason.message)\(extra)\(diagnostic)",
                                purpose: purpose)
        case .busy:
            handleSwitchFailure("有操作占用，未执行写入；不显示成功。", purpose: purpose)
        }
    }

    /// Fresh confirmation on the original exact process only. Transient
    /// navigation errors and mismatches reset the streak instead of ending
    /// the first read. No mode-changing action is performed here.
    private func confirmActualMode(_ target: ModeTarget, processIdentifier: pid_t,
                                   detail: String) -> Bool {
        let deadline = min(Date().addingTimeInterval(12.0),
                           activeAttempt?.expiresAt ?? .distantFuture)
        var stability = StableModeReadback()
        while Date() < deadline {
            guard ShadowrocketAXTrust.status() == .allowed,
                  case .success(let app) = ShadowrocketAXTarget.locate(),
                  app.processIdentifier == processIdentifier, !app.isHidden else { return false }
            let remaining = min(6.0, deadline.timeIntervalSinceNow)
            guard remaining > 0.05 else { break }
            let result = ShadowrocketReadback(processIdentifier: processIdentifier)
                .readFullState(within: remaining)
            switch result {
            case .success(let state):
                if stability.observe(state.observation, target: target, routeOnly: false) {
                    guard Date() <= deadline, ShadowrocketAXTrust.status() == .allowed,
                          case .success(let current) = ShadowrocketAXTarget.locate(),
                          current.processIdentifier == processIdentifier, !current.isHidden else { return false }
                    lastState = state
                    lastReadProcessID = processIdentifier
                    showState(state, detail: detail)
                    return true
                }
            case .failure:
                stability.reset()
            }
            Thread.sleep(forTimeInterval: 0.20)
        }
        return false
    }

    private func confirmLateNormalResult(_ target: ModeTarget,
                                         processIdentifier: pid_t,
                                         purpose: SwitchPurpose) -> Bool {
        guard case .normal = purpose, activeAttempt == nil, interruptedAttempt == nil else {
            return false
        }
        guard confirmActualMode(target, processIdentifier: processIdentifier,
                                detail: "此前操作反馈未确认；现已连续两次真实读回目标状态，未重复执行写入。") else {
            return false
        }
        // This only recognises an actual normal-mode state, never awards
        // recovery credit and never unlocks a previously locked direct mode.
        handleVerifiedSuccess(target: target, purpose: .normal, actionPerformed: false)
        return true
    }

    private func handleVerifiedSuccess(target: ModeTarget, purpose: SwitchPurpose,
                                       actionPerformed: Bool) {
        switch purpose {
        case .normal:
            hideVerifiedTargetWindow()
            scheduleWindowCollapse()
        case .startSafeTest:
            if actionPerformed {
                handleTrialSwitchVerified(.safeSelfTest)
            } else {
                handleSwitchFailure("验证开始前状态已经是目标，未执行切换；本次不计通过。",
                                    purpose: purpose)
            }
        case .startDirectTrial:
            if actionPerformed {
                handleTrialSwitchVerified(.directTrial)
            } else {
                handleSwitchFailure("验证开始前状态已经是目标，未执行切换；本次不计通过。",
                                    purpose: purpose)
            }
        case .recovery(let reason):
            handleRecoverySuccess(reason, actionPerformed: actionPerformed)
        }
    }

    private func handleTrialSwitchVerified(_ kind: TimedRecoveryKind) {
        let purpose: SwitchPurpose = kind == .safeSelfTest
            ? .startSafeTest : .startDirectTrial
        guard var attempt = activeAttempt, attempt.kind == kind else {
            handleSwitchFailure("验证状态记录不匹配，未显示成功。", purpose: purpose)
            return
        }
        guard attempt.recordSwitchVerified(at: Date()) else {
            handleSwitchFailure("已超过本次验证预算（\(Int(TimedRecoveryAttempt.defaultBudget)) 秒）；不显示成功。",
                                purpose: purpose)
            return
        }
        activeAttempt = attempt
        persistActiveAttempt()
        detailValue.stringValue = kind == .safeSelfTest
            ? "本地回退自检 1/2：已二次读回 🔵 全局代理。8 秒后自动恢复 🟢 日常分流（本机，不依赖网络或 Harness）…"
            : "直连限时验证：已二次读回 🟠 直连+HTTP。8 秒后自动恢复 🟢 日常分流（本机，不依赖网络或 Harness）…"
        armRecoveryTimer(for: attempt.id)
        updateControls()
    }

    private func handleRecoverySuccess(_ reason: RecoveryReason,
                                       actionPerformed: Bool) {
        if reason == .userRecovery {
            activeAttempt = nil
            persistActiveAttempt()
            detailValue.stringValue = "已恢复 🟢 日常分流（配置+HTTP、VPN 已连接）。"
            hideVerifiedTargetWindow()
            scheduleWindowCollapse()
            return
        }
        let attempt = activeAttempt
        let now = Date()
        let accepted: Bool
        switch reason {
        case .timerSafe:
            accepted = attempt?.kind == .safeSelfTest &&
                attempt?.canAwardAutomaticRecovery == true &&
                now <= (attempt?.expiresAt ?? .distantPast) && actionPerformed
        case .timerDirect:
            accepted = attempt?.kind == .directTrial &&
                attempt?.canAwardAutomaticRecovery == true &&
                now <= (attempt?.expiresAt ?? .distantPast) && actionPerformed
        case .partialFailure, .manualInterruption, .windowClosed,
             .interruptedRelaunch, .userRecovery:
            accepted = false
        }
        if accepted {
            recoveryVerified = true
            if reason == .timerDirect { directValidated = true }
            saveValidationState()
        } else {
            invalidateValidationState()
        }
        activeAttempt = nil
        persistActiveAttempt()
        detailValue.stringValue = recoveryResultMessage(reason, accepted: accepted)
        if accepted {
            hideVerifiedTargetWindow()
            scheduleWindowCollapse()
        } else if let window {
            showWindow(window)
        }
        updateControls()
    }

    private func recoveryResultMessage(_ reason: RecoveryReason,
                                       accepted: Bool) -> String {
        switch reason {
        case .timerSafe:
            return accepted
                ? "本地回退自检通过：已自动从 🔵 全局代理回到 🟢 日常分流（配置+HTTP、VPN 已连接）。现在可以点 🟠 全局直连 做首次限时验证。"
                : "自动回退定时已到，但没有满足验收条件；已恢复日常，未解锁直连。"
        case .timerDirect:
            return accepted
                ? "直连限时验证通过：已自动回到 🟢 日常分流（配置+HTTP、VPN 已连接）。三个模式现在都可直接选择，全局直连已正式启用。"
                : "自动回退定时已到，但没有满足验收条件；已恢复日常，未解锁直连。"
        case .partialFailure:
            let why = lastTrialFailureMessage.map { "原因：\($0) " } ?? ""
            return "已执行本机安全恢复到 🟢 日常分流（配置+HTTP、VPN 已连接），但本次验证未通过。\(why)直连未解锁；请修正并重新自检。"
        case .manualInterruption:
            return "你已手动提前恢复：本次没有自动回退验收，未解锁直连；当前 🟢 日常分流（配置+HTTP、VPN 已连接）。"
        case .windowClosed:
            return "定时回退窗口已关闭（可能系统睡眠或延迟），本次未算自动通过；已恢复到 🟢 日常分流。"
        case .interruptedRelaunch:
            return "上次限时验证因 App 退出/中断未完成，未算通过；已核验并恢复 🟢 日常分流。"
        case .userRecovery:
            return "已恢复 🟢 日常分流（配置+HTTP、VPN 已连接）。"
        }
    }

    private func handleSwitchFailure(_ message: String, purpose: SwitchPurpose) {
        switch purpose {
        case .normal:
            invalidateValidationState()
            showOperationFailure(message)
        case .startSafeTest, .startDirectTrial:
            lastTrialFailureMessage = message
            if var attempt = activeAttempt {
                attempt.recordSwitchFailed()
                activeAttempt = attempt
                persistActiveAttempt()
            }
            invalidateValidationState()
            showOperationFailure(message + " 已安排本机安全恢复（本次不计通过）。")
            DispatchQueue.main.async { [weak self] in
                self?.beginRecovery(.partialFailure)
            }
        case .recovery(let reason):
            invalidateValidationState()
            guard let attempt = activeAttempt else {
                showOperationFailure(message)
                return
            }
            if attempt.recoveryAttempts < TimedRecoveryAttempt.maxRecoveryAttempts,
               Date() <= attempt.expiresAt {
                showOperationFailure(
                    message + " 安全恢复第 \(attempt.recoveryAttempts) 次未成功；将进行有限重试…")
                scheduleRetryAfterRecoveryFailure(reason)
            } else {
                showOperationFailure(message)
                finalizeRecoveryFailure("安全恢复未确认成功，已停止自动重试。")
            }
        }
    }

    private func showOperationFailure(_ message: String) {
        // Read once more so the fields describe reality. A red failure banner
        // always wins, even if the late state happens to look like the target.
        let actual = actualReadAndDisplay(detailOnSuccess: "")
        let knownFacts = actual.map(facts(for:)) ??
            "全局路由：未知　　·　　代理类型：未知　　·　　VPN：未知"
        setStatus(tone: .failure,
                  headline: "⚠️ 操作未成功（不显示成功）",
                  facts: knownFacts,
                  detail: message + " 可点击「恢复日常（本机）」重试；也可查看「人工恢复说明…」。")
        if let window {
            showWindow(window)
        }
    }

    @objc private func showManualRecovery() {
        let alert = NSAlert()
        alert.messageText = "本机人工恢复方法"
        alert.informativeText = ReleasePolicy.manualRecoveryText
        alert.addButton(withTitle: "知道了")
        alert.runModal()
    }
}

let application = NSApplication.shared
let releaseDelegate = ReleaseAppDelegate()
application.delegate = releaseDelegate
application.setActivationPolicy(.regular)
application.run()
