# Signing and notarization (bring your own identity)

This source tree contains **no certificate, private key, provisioning
profile, Apple account, signing identity or notarization credential**.

## Local development: ad-hoc

Running the following creates a local-only, ad-hoc signed app using the
placeholder/default bundle id:

```sh
bash scripts/build_app.sh
```

Ad-hoc is fine only for local development/testing. It is not a distribution
identity, and a rebuilt app may have a different code hash so macOS may ask
for target-scoped permission again. It is not notarized; Gatekeeper may warn.

## Use your own Developer ID Application

1. Check identities already installed in your own login keychain, e.g.
   `security find-identity -v -p codesigning`. Do not share or export private
   keys.
2. Build with your own permanent bundle id and your own identity:

```sh
SIGN_IDENTITY='Developer ID Application: Your Name (TEAMID)' \
BUNDLE_ID='com.yourorg.shadowrocket-mode-assistant' \
bash scripts/build_app.sh
```

3. Verify what you made:

```sh
codesign --verify --deep --strict --verbose=4 "dist/Shadowrocket 模式助手.app"
codesign -dvvv "dist/Shadowrocket 模式助手.app"
codesign -d -r- "dist/Shadowrocket 模式助手.app"
spctl --assess --type execute --verbose=4 "dist/Shadowrocket 模式助手.app"
```

`codesign` being valid is separate from Gatekeeper acceptance. A Developer ID
signature without a notarization ticket normally yields
`Unnotarized Developer ID` from `spctl`. Do not disable Gatekeeper to work
around it.

## Notarization for external binary distribution

Not performed and not tested by this preparation. To distribute a binary,
the owner must use their own Apple Developer account and an app-specific
credential stored in their own keychain. A typical flow (not run here) is:

```sh
xcrun notarytool submit <your-archive.zip> --keychain-profile <your-profile> --wait
xcrun stapler staple "dist/Shadowrocket 模式助手.app"
spctl --assess --type execute --verbose=4 "dist/Shadowrocket 模式助手.app"
```

Use the official Apple tooling/instructions for your account. No credentials
belong in this repository. Then verify on a **separate clean Mac**:
Gatekeeper, target permission, UI shape, and every mode. Other macOS versions,
languages, architectures and Shadowrocket builds remain unvalidated.

## Identity stability and permissions

The verified private 1.1.1 build used a fixed Team ID + bundle id; its
Designated Requirement is the usual Developer ID identifier + Team OU
requirement. Keeping your own bundle id and identity across updates is the
way to avoid gratuitous re-authorization requests. Whether macOS asks again
is controlled by the OS, not by this project. The app only requests a
target-scoped Accessibility grant for `com.liguangming.Shadowrocket`; it never
asks for “all apps”. Do not modify TCC, Gatekeeper, SIP or system security
settings.
