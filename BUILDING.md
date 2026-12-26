# Building and offline testing

## Tested build environment

- macOS **27.3.1 (26C91)**, arm64
- Swift **6.4.4** command-line toolchain (Command Line Tools worked; Xcode is
  not required by this project)
- macOS SDK with the macOS 27.3 target-scoped Accessibility symbols

The deployment target of the generated app is **macOS 27.3**. Lower macOS
versions or non-arm64 builds have not been validated and are not supported.

## No external dependencies

The package has only local targets (`ModeLinkCore`, `ModeLinkAX`,
`ShadowrocketModeAssistant`, `ModeLinkOfflineChecks`). It uses Apple's
Foundation/AppKit/ApplicationServices, `sips`/`iconutil` for icon generation
and a read-only `scutil` probe for VPN status. It does not fetch packages or
call a network API.

## Regenerate the icon (optional)

```sh
bash scripts/build_app_icon.sh
```

This creates the standard ten-entry `Resources/Icon/AppIcon.iconset` and
`Resources/Icon/AppIcon.icns` from the retained
`Resources/Icon/AppIcon-1254.png` (1254×1254 RGBA original). It modifies no
source and never launches an app.

## Synthetic core-only checks

```sh
bash scripts/check_offline.sh
```

Expected final line: `Offline mock checks passed: 175. No AppKit, Accessibility,
Shortcuts, or network code was imported or run.`

The checks import only `ModeLinkCore`. They use synthetic observations and
rows, including chosen-option/selected-state/ambiguous/missing/truncated cases
and the timed-recovery state transitions; they do not read a real
Shadowrocket, run a real shortcut, prompt for permission or change any state.

## Build a local app bundle

```sh
BUNDLE_ID='com.yourorg.shadowrocket-mode-assistant' bash scripts/build_app.sh
```

By default the script writes `dist/Shadowrocket 模式助手.app`, copies
`Resources/Info.plist.in` and `Resources/Icon/AppIcon.icns`, sets the chosen
`CFBundleIdentifier`, and creates an **ad-hoc** signature. Set
`SIGN_IDENTITY='Developer ID Application: ... (TEAMID)'` to use your own
Developer ID instead; also read [SIGNING.md](SIGNING.md). The default bundle ID
is only the placeholder `org.example.ShadowrocketModeAssistant`. Choose your
own reverse-DNS id and keep it fixed across your updates.

The script never launches the app, installs it into `/Applications`, edits
the Dock, grants/requests Accessibility access, or notarizes anything. Do not
launch it until you have reviewed it and are ready to grant only the
Shadowrocket target in System Settings.

After changing the bundle id or signing identity, macOS may ask for the
target-scoped permission again. That is a system decision; the project does
not alter TCC or Gatekeeper.

A clean build of this public preparation directory was checked locally on
2026-12-26: the offline executable reported 175 passing checks and the default
ad-hoc `build_app.sh` produced a valid scratch app with the example bundle id
and `AppIcon.icns`. The scratch app, `.build` and caches were then removed;
this directory contains source only.

## What the generated app does — and does not — include

Included: the compiled `ShadowrocketModeAssistant`, `Info.plist`, and
`AppIcon.icns`. No preference, node, subscription, certificate, signing
identity, test evidence or build cache is packaged.

Wrong Shadowrocket versions, paths, languages or layouts are deliberately
unsupported. See [COMPATIBILITY.md](COMPATIBILITY.md). Do not add coordinate
clicks, fuzzy text matching or a "continue anyway" bypass to make an unknown
version work.
