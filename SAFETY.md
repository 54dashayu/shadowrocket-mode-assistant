# Safety model

The app is a strict closed loop. It does **not** trust a button press, a
shortcut exit code, the previous displayed state, or a chosen menu item as
proof of success.

## Per-switch loop

1. Re-check the exact Shadowrocket target identity and target-scoped
   Accessibility status.
2. Read the whole state through a bounded AX scan and verified navigation:
   global route + proxy type + system VPN state.
3. Refuse if any of accessibility, app identity, recognized UI, VPN, route or
   type are unknown/ambiguous. Stop.
4. If the exact target is already satisfied, do not write.
5. Otherwise:
   - if the route differs, navigate only to the verified native 全局路由
     chooser, verify its four exact labels and exactly one selected option,
     press the exact target option once, wait for the chooser to close and
     re-read the whole state;
   - only if the route readback matches may it set proxy type through the
     verified native 代理类型 chooser (two exact options, one selected).
   - if the route readback does not match, never proceed to the type chooser.
6. Before writing, request cooperative foreground activation once. It may be
   denied by macOS; never force activation or use coordinates. The write still
   requires the exact visible process, permission, fresh state and exact chooser.
7. Each write is followed by bounded, consecutive matching observations.
   A mismatch, unknown field or transient read error resets the streak.
   Before displaying verified success, the app independently requires two
   consecutive fresh target-route, target-type and connected VPN observations
   within a bounded final confirmation, with the original exact visible process
   and access rechecked.

A blocked, failed, ambiguous, unknown, truncated or timed-out step stops further
mode writes. If a **normal**, non-timed switch had an uncertain acknowledgement,
the app can use the same bounded final read-only confirmation (up to 12 seconds)
to verify the actual target mode, explicitly noting the earlier uncertainty.
It never repeats a mode-changing press, never claims success without two
matching fresh observations, and cannot create or unlock recovery credits via
this path. A failed timed trial is still ineligible and must recover.

## First-time direct validation and local rollback

Direct is gated until the app has completed a local timed self-test.

1. **Before any first write of the safe self-test or the first direct trial**,
   the app writes a `TimedRecoveryAttempt` to `UserDefaults.standard`
   (`timedRecoveryAttempt.v1`). It contains a UUID, kind (`safeSelfTest` or
   `directTrial`), arm time, a **90-second total deadline**, phase, the timer
   due/window times, attempt count and `automaticEligible`.
2. On a fully confirmed trial switch, it records an **8-second** recovery due
   time plus a **3-second** grace window. If the budget or window cannot be
   satisfied it does not arm a pass.
3. When the in-app timer fires inside the window it transitions the attempt
   to `recovering` and performs the existing daily Coordinator path. It retries
   at most **2** times, within the total budget. Timer callbacks never start a
   second concurrent write; if the main queue is busy they wait/retry.
4. On partial/unknown/timeout failures after a trial has begun the app
   records `recordSwitchFailed` (automatic eligibility false) and still
   schedules the local `.daily` recovery. That recovery is a safety action,
   not a pass. Failure is visible with actual fields and the local recovery
   button.
5. A manual 「恢复日常（本机）」 during an active attempt calls
   `manualRecoveryStarted()`; it clears automatic eligibility and performs a
   plain local recovery. It **cannot** set either validation flag.
6. Only a timer that actually fired inside the window, with no manual
   intervention, the matching attempt kind, an actually performed recovery
   (not just “already satisfied”), inside the budget, and a fresh full readback
   of **配置 + HTTP + VPN connected** awards a flag:
   - safe self-test passes → `localRecoveryVerified.v1 = true`;
   - then a first direct trial (also timed) passes → `directValidationVerified.v1 = true`.
7. After direct validation, direct is an ordinary persistent choice: it does
   not auto-revert every 8 seconds. The always-visible local recovery button
   remains. Re-validating the safe test later is allowed.

## Cold-start behavior (v1.1.4)

The main app, menu-bar helper and VPN tunnel are separate processes. If the main app is absent when the user opens/reopens the assistant, requests a fresh read or selects a mode, the assistant may issue one bounded non-activating launch request for the exact supported app. It checks bundle path, identifier, exact version/build, the observed official signing requirement, the target-scoped permission, and the VPN's current connected state. It requires a fresh read before any mode change. A refusal/timeout before writes is not a failed mode switch and does not award validation; an identity mismatch invalidates prior validation. Existing timed recovery paths never launch a process. A closed window or exited main app does not itself disconnect the VPN; an unknown or disconnected VPN still stops.

## Background-window behavior (v1.1.5)

An actual hidden Shadowrocket window is not a readable visible AX standard window. Before an explicit user operation, the assistant re-displays only the verified target if the target permission and connected VPN are confirmed. It checks the actual hidden flag rather than trusting the immediate `unhide()` return code; a bounded activation fallback is allowed for the same process. Following a fresh complete verification, it requests hiding the same process, after the switch or after a successful final timed recovery. No process termination, VPN disconnection, other-app hiding, or visibility changes during an active timer or failure. Windows may briefly appear; running Dock icons are not controlled.

## Sleep, quit, restart and expiry

- If a persisted attempt exists at launch, it is **never resumed or awarded**:
  `noteRelaunch` clears automatic eligibility and invalidates both flags.
  The app explicitly says the previous timed validation was interrupted and
  does not count.
- After the automatic state read at launch, if the actual state is not green
  daily, the app performs an ineligible (non-awarding) local daily recovery;
  if it is already green, it only reports the verified state and still does
  not count the interrupted test.
- A late timer (after sleep or delay) takes the `.windowClosed` path:
  automatic eligibility is false, a safety recovery still runs, but no flag
  is set.
- After a 90-second budget expiry a relaunch is reported as expired, not
  passed. The app does not claim a timer can run after process termination.
- A manual recovery outside a validation attempt does not alter an already
  legitimately persisted validation.

## What stays manual / what is not automatic

- No VPN connect/disconnect, no proxy account, subscription, node edits,
  profile conversion, Shortcuts editing, driver installs, or OS permission
  changes.
- Route switching uses the native Shadowrocket chooser in the current
  verified source. Old route shortcut names are not edited or deleted by this
  project. An unused legacy `ShortcutRunner.swift` helper still exists in the
  module because the verified 1.1.1 source included it; `requestSetRoute`
  does not call it.
- Manual recovery instruction: open Shadowrocket → 首页 → 全局路由 → 配置;
  设置 → 代理 → 代理类型 → HTTP; return to this app and read again.
- If the app itself shows red failure, do not assume success; use the local
  recovery button/instruction and verify the visible fields.

## 中文摘要

- 每次切换必须新读、严格匹配、必要才写、写后再次读回；route 未确认就绝不进入类型选择。
- 首次直连前必须先完成安全的 8 秒计时自检；首次直连也是限时验证。
- 90 秒总预算、8 秒计时、3 秒宽限、最多 2 次恢复；timer 自然触发且未人工干预才可能通过。
- 人工提前「恢复日常」绝不算自动通过；重启/睡眠/过期均不误标，仍会做安全恢复但不设置验证。
- 验证后直连成为普通持久模式；「恢复日常（本机）」一直保留。
- 写入反馈不确定时停止继续写入；普通操作最多 12 秒只读复核，连续两次真实匹配才显示已核验，绝不补写或授予回退资格。失败的计时试验仍不计通过；无法确认时显示失败、不隐藏。
