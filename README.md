# Shadowrocket Mode Assistant

<img src="Resources/Icon/AppIcon-1254.png" width="144" alt="Three-color network mode icon">

**An independent, local-only macOS helper for Shadowrocket.** Source release v1.1.6; no downloadable application binary yet. [中文说明](README.zh-CN.md) · [MIT License](LICENSE)

Not affiliated with or endorsed by Shadowrocket. The name identifies the separate app this tool operates. The user must already have a working Shadowrocket configuration.

## What it is

A small **macOS 27.3+** visual assistant for switching an already configured
Shadowrocket's global route between three explicit targets and verifying the
actual result through Accessibility. It is local-only: there is no network
code, telemetry, account, subscription, node list, or proxy service in this
source tree.

| Button | Global route | Proxy type |
|---|---|---|
| 🟢 日常分流 | 配置 | HTTP |
| 🔵 全局代理 | 代理 | None (TUN) |
| 🟠 全局直连 | 直连 | HTTP |

These are labels from the verified Simplified-Chinese Shadowrocket interface.
The app reads the existing Shadowrocket UI and uses its native chooser pages;
it does not manage nodes or create a proxy connection. In **配置** mode the
actual traffic rules are whatever the user's existing Shadowrocket
configuration contains. **None = TUN is only an observed UI fact for
Shadowrocket 2.2.94 (3564)**; it is not inferred from `scutil --proxy` and is
not generalized to other apps/versions.

It is useful to people who already use exactly this Shadowrocket build and
want a Dock-based local mode switcher. It is **not a universal router
manager**: other clients, versions, windows layouts, languages and OS
versions are outside the tested adapter and are refused rather than guessed.
See [COMPATIBILITY.md](COMPATIBILITY.md).

## Verified scope

The only validated environment is:

- macOS **27.3.1** (26C91), arm64 build; target-scoped Accessibility available.
  Requires macOS 27.3+; earlier systems are unsupported.
- **Shadowrocket 2.2.94 (3564)**, bundle `com.liguangming.Shadowrocket`, at
  `/Applications/Shadowrocket.app`, exactly one running instance before any UI action.
- Simplified-Chinese Shadowrocket labels, with the exact tab group and native
  global-route/type chooser structure.
- System VPN list showing the Shadowrocket VPN connected.

As of v1.1.4, if the only missing component is the main Shadowrocket app, opening this assistant or selecting a mode can launch the exact installed, signature-verified app once, but only with target access and a previously connected VPN. The menu-bar helper and VPN extension may remain running independently. It waits for the main process and reads fresh state, with no launch or mode write from a recovery timer.

v1.1.5 also hides the verified Shadowrocket window after successful reads and mode changes, without quitting it or disconnecting the VPN. A hidden window cannot be reliably read through AX, so the assistant temporarily reveals it during user operations, then hides it again after a fresh verified result. It does not hide during timed recovery or on failure. A window can briefly appear; a running Dock icon can remain.

v1.1.6 improves readback after a mode change: it requests cooperative foreground activation before an exact-target write and waits for consecutive matching observations. If a normal operation reports an uncertain acknowledgement, it may perform a bounded, read-only final verification; it never repeats a mode-changing press. Failed timed trials still cannot award validation credit. Two normal blue/green cycles and both timed local recovery checks were verified on the supported test Mac; other window arrangements and versions are not claimed tested.

Unknown version, bundle path, language/UI shape, ambiguous controls, unknown
fields or missing VPN **stop the operation**. No alternative text matching,
coordinate tapping, blind toggle or “continue anyway” path exists. Details:
[COMPATIBILITY.md](COMPATIBILITY.md).

## Safety model in one paragraph

Every switch starts with a fresh read. It validates the whole observed layout,
selects only the exact native chooser option, then reads route, proxy type and
VPN again. An uncertain acknowledgement stops further mode writes; only fresh, consecutive, exact-target confirmation can report the actual normal mode. Before the first direct
trial the app persists a 90-second recovery obligation, uses an 8-second
(+3-second grace) local timer, retries at most twice, and only awards a
validation if the timer actually fired, no manual recovery happened, and a
fresh read confirms **配置 + HTTP + VPN connected**. A manual “恢复日常（本机）”
never counts as an automatic success. Exiting or sleeping invalidates an
unfinished trial instead of pretending the timer keeps running. After that
validation, direct becomes an ordinary selectable mode and the always-visible
local recovery button remains. Full narrative in
[SAFETY.md](SAFETY.md).

## Build and sign

Requires a macOS SDK providing the macOS 27.3 Accessibility APIs and a Swift
toolchain (verified with Swift 6.4.4). No third-party packages.

```sh
# Optional: regenerate AppIcon.icns from the retained original 1254px PNG
bash scripts/build_app_icon.sh

# 205 synthetic, core-only checks. No real AX/Shortcut/network call.
bash scripts/check_offline.sh

# Ad-hoc local development build (choose your own bundle id)
BUNDLE_ID='com.yourorg.shadowrocket-mode-assistant' bash scripts/build_app.sh

# Or use your own Developer ID
SIGN_IDENTITY='Developer ID Application: Your Name (TEAMID)' \
BUNDLE_ID='com.yourorg.shadowrocket-mode-assistant' bash scripts/build_app.sh
```

`build_app.sh` creates an app in `dist/` only; it never launches it, installs
it, changes the Dock, or requests a permission. Signing/notarization guidance
is in [SIGNING.md](SIGNING.md). The source tree contains no certificate,
private key, account or signing identity.

Grant **only Shadowrocket** the target-scoped Accessibility access from System
Settings (not all apps). No permission is requested at launch. This is a
powerful local capability even though the code allow-lists one bundle ID,
path, version and single process; review the source before trusting it.

## Privacy and publication status

- No network API, socket, analytics, updater, account or third-party package.
- No protocol/nodes/configuration files are read or included.
- Local app state is only a few UserDefaults values for the recovery timer
  and validation flags; diagnostics contain only allow-listed UI labels and
  structure, not node names or subscription contents.
- The source snapshot excludes build artifacts, logs, screenshots, real
  configurations, credentials, certificates, signing identities and personal
  paths. See [SAFETY.md](SAFETY.md) for operational limits.

This is a source-only release. No signed/notarized downloadable app is provided. Before binary distribution, a separately signed and notarized build needs independent clean-Mac testing. Direct mode can send traffic outside the proxy; perform initial tests locally, not through a remote connection, and keep a manual recovery path available.

## Files

- [README.zh-CN.md](README.zh-CN.md) — 中文说明
- [COMPATIBILITY.md](COMPATIBILITY.md) — compatibility matrix and fail-closed rules
- [SAFETY.md](SAFETY.md) — state machine, recovery semantics, failure stops
- [BUILDING.md](BUILDING.md) — build and synthetic-test instructions
- [SIGNING.md](SIGNING.md) — choose your own signing identity; notarization notes
- [LICENSE](LICENSE) — MIT
- [Resources/Icon/AppIcon-1254.png](Resources/Icon/AppIcon-1254.png) — retained original artwork
- [scripts/build_app_icon.sh](scripts/build_app_icon.sh) — standard macOS icon builder

Original icon artwork was provided by the project owner. No Apple, Shadowrocket
or third-party logos are bundled.
