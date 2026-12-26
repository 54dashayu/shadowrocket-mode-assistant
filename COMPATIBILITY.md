# Compatibility matrix

| Dimension | Verified / required | Unknown or different |
|---|---|---|
| OS | macOS **27.3.1** (26C91), arm64; run verified on that host | Not validated elsewhere. Requires macOS 27.3+; `LSMinimumSystemVersion` is 27.3. No support is claimed for earlier OS versions. |
| Architecture | arm64 build | Universal/Intel not built or validated |
| Target app | bundle ID `com.liguangming.Shadowrocket` | Any other bundle: stop |
| Target path | exactly `/Applications/Shadowrocket.app` | Different path: stop |
| Target version | **2.2.94 (3564)** | Different version/build: stop; do not relax the check |
| Target instances | exactly one running instance before UI access | When absent, a user-facing preflight can start the exact official installed app once if signature, permission and connected VPN are confirmed; multiple instances: stop |
| UI language | the verified Simplified-Chinese labels | Other language, text or layout: stop |
| Global-route chooser | options exactly `配置, 根据配置文件规则转发流量。`, `代理, 通过代理转发流量。`, `直连, 不使用代理转发流量。`, `场景, 根据场景转发流量。`; exactly one selected | Any unexpected count, role, enabled/action failure or selection: stop |
| Proxy-type chooser | AXHeading `代理类型`, exactly `HTTP` and `None, TUN 模式`, exactly one selected | Undefined/ambiguous choice: stop |
| VPN | `scutil --nc list`: exactly one connected Shadowrocket VPN service | Unknown, disconnected, connecting or multiple matches: stop |
| Network | No network code, account, subscription or node list in this source tree | Not a proxy/VPN service; use your own existing Shadowrocket setup |
| Tools | Apple frameworks + `scutil` read-only probe; no third-party packages | No Bun, Clash, Mihomo, etc. required |
| App UI | Simplified Chinese | Other UIs not localized/tested |
| Signing | Source is unsigned; builder chooses identity | Requires macOS 27.3+; distribution needs own Developer ID + notarization |

## Fail-closed behavior (not a promise of generality)

`ShadowrocketAXTarget.locate()` checks the exact bundle ID, exact bundle path,
exact `CFBundleShortVersionString` and `CFBundleVersion`, and exactly one
process. Any failure is an error observation; no AX read or switch follows until a fresh exact target is confirmed. v1.1.4 permits a bounded user-facing cold start only for the verified installed app with the observed official signing requirement, target access and connected VPN. No automatic cold start during a timed recovery.

The screen-state parser accepts only exact known labels and values. A missing,
duplicated or ambiguous field, a truncated AX scan, an unexpected chooser
shape, unknown selection state, an unknown VPN response or a short operation
budget all stop the operation. There is no alternative text search, screen
coordinate click, blind toggle, “continue anyway” flag, or language/version
override.

## Semantics that are not generalized

- **配置** mode means `根据配置文件规则转发流量` in Shadowrocket. Which rules
  apply is determined by the user's existing configuration; this project does
  not read, modify or ship that configuration.
- **None = TUN** is the literal Shadowrocket 2.2.94 value observed in its proxy
  type UI. It is not inferred from `scutil --proxy`, a node name, or the
  absence of an HTTP proxy; the equivalence is only valid for the verified
  version.
- **代理** and **直连** route labels are Shadowrocket's own chooser labels.
  The project does not implement proxy or bypass behavior itself.
- The three modes do not depend on node names/subscription contents. They
  still require the user's existing Shadowrocket configuration and a connected
  VPN (the app does not initiate a VPN connection).

## 中文摘要

- 唯一实机验证：macOS **27.3.1 (26C91)** arm64；需要 27.3+；更早系统、其他架构未验证。
- Shadowrocket **2.2.94 (3564)**、`com.liguangming.Shadowrocket`、`/Applications/Shadowrocket.app`、
  简体中文界面、恰一个运行实例。
- 只接受已验证的 4 个全局路由选项和 2 个代理类型选项；任何数量、选中态、
  role、enabled/AXPress、布局变化、截断或未知取值都会停止。
- VPN 只认 `scutil --nc list` 里恰一个已连接的 Shadowrocket VPN 服务；
  断线/未知/多个均停止，绝不替你连接 VPN。
- **未知版本和语言绝不放宽安全门控，没有强制继续开关。**
- 三模式不依赖节点内容；**配置模式的真实流量规则由用户现有配置决定**；
  **None=TUN 只在已验证的 Shadowrocket 2.2.94 成立**，不能从系统代理推断。
