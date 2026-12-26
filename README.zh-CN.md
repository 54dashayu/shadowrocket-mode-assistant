# Shadowrocket 模式助手

<img src="Resources/Icon/AppIcon-1254.png" width="144" alt="三色网络模式图标">

**独立运行的 macOS 本机 Shadowrocket 模式切换工具。** v1.1.6 源码版，暂不提供可下载的应用二进制。[English](README.md) · [MIT 许可证](LICENSE)

不是 Shadowrocket 官方工具，也未获其背书。需用户自行安装并配置好 Shadowrocket。

## 这个项目是什么

一个 **macOS 27.3+** 小工具：通过 macOS Accessibility，读取现有 Shadowrocket
界面的真实路由与代理类型，在三个明确的目标之间切换，并在切换后再次读回
路由、代理类型和系统 VPN 状态。纯本机运行：源码没有联网 API、遥测、账号、
订阅、节点列表或代理服务。

| 按钮 | 全局路由 | 代理类型 |
|---|---|---|
| 🟢 日常分流 | 配置 | HTTP |
| 🔵 全局代理 | 代理 | None（TUN） |
| 🟠 全局直连 | 直连 | HTTP |

这些是简体中文 Shadowrocket 已验证界面中的标签。工具只操作现有
Shadowrocket 的界面，不管理节点、不建立代理连接。**配置** 模式的实际分流
规则取决于用户已有配置。**None = TUN 只在已验证的 Shadowrocket 2.2.94
(3564) 成立**，不能从 `scutil --proxy` 推断，也不能推广到其他 App/版本。

它适合“已经在用这个确切 Shadowrocket 版本、想用本机小按钮切换”的人；
**不是通用路由器管理器**：其他客户端、版本、界面布局、语言、系统版本不在
适配范围，遇到会直接停止，绝不猜测。见 [COMPATIBILITY.md](COMPATIBILITY.md)。

## 唯一验证过的范围

- macOS **27.3.1**（26C91），arm64，目标级 Accessibility 可用。
  需要 macOS 27.3+；更早版本不支持。
- **Shadowrocket 2.2.94 (3564)**，bundle `com.liguangming.Shadowrocket`，
  路径 `/Applications/Shadowrocket.app`，**只允许一个运行实例**。
- 简体中文 Shadowrocket 界面，带有已验证的四标签结构和原生全局路由/
  代理类型选择页。
- `scutil --nc list` 中 Shadowrocket 的 VPN 为已连接。

自 v1.1.4 起，如果菜单栏和 VPN 仍在运行但 Shadowrocket 主程序已退出，打开助手或点击模式可在已确认权限、VPN 已连接、版本/路径及官方签名匹配时自动唤起一次主程序，并等待就绪、重新读回。安全回退期间不自动唤起。窗口标题显示实际版本号。

v1.1.5 在核验成功后自动隐藏 Shadowrocket 主窗口，不退出进程、不关闭 VPN。隐藏窗口无法可靠 AX 读回，故操作期间会短暂恢复显示，成功后重新隐藏；计时回退期间及失败时不隐藏。运行中的 Dock 图标可能仍在。

v1.1.6 改进切换后的读回：写入前请求系统协作激活确切目标，并等待连续两次匹配的现场状态；普通操作反馈不确定时，允许有限的只读复核，不重复写入。失败的计时试验仍不能授予回退资格。本机支持环境已完成两轮普通蓝绿切换与两种计时回退验证；不代表其他窗口排列或版本已验证。

未知版本、路径、语言/界面形态、不唯一控件、读不到的字段或未知 VPN 都
**停止**。没有猜文本、坐标点击、盲 Toggle 或“仍然继续”的路径。
详见 [COMPATIBILITY.md](COMPATIBILITY.md)。

## 安全模型摘要

每一步切换都先现场读取、严格验证整个界面结构，只按原生选择页里精确匹配的
选项；每次动作后再读取路由、代理类型和 VPN。反馈不确定时停止进一步写入，只允许有限的真实状态复核。第一次直连试验向 90 秒预算内持久登记本机恢复义务，使用
8 秒（+3 秒宽限）的 App 内计时器，恢复最多 2 次；只有计时器确实触发、
没有人提前手动恢复、且全新读回确认 **配置 + HTTP + VPN 已连接** 才授予
验证通过。点「恢复日常（本机）」绝不会冒充自动通过。退出或睡眠会使未完成
的试验作废，不声称进程退出后还能继续计时。验证后直连才成为普通持久可选
模式；「恢复日常（本机）」始终保留。完整说明见 [SAFETY.md](SAFETY.md)。

## 构建与签名

需要提供 macOS 27.3 Accessibility API 的 SDK 和 Swift 工具链（验证环境为
Swift 6.4.4）。没有第三方依赖。

```sh
bash scripts/build_app_icon.sh      # 可选：从保留的 1254px 原图重建 AppIcon.icns
bash scripts/check_offline.sh       # 205 项只依赖核心逻辑的合成检查
BUNDLE_ID='com.yourorg.shadowrocket-mode-assistant' bash scripts/build_app.sh

# 使用自己的 Developer ID
SIGN_IDENTITY='Developer ID Application: Your Name (TEAMID)' \
BUNDLE_ID='com.yourorg.shadowrocket-mode-assistant' bash scripts/build_app.sh
```

`build_app.sh` 只在 `dist/` 生成 app；不会启动、安装、改 Dock 或请求权限。
签名/公证说明见 [SIGNING.md](SIGNING.md)。源码里没有证书、私钥、账号或
签名身份。若使用自己的签名，请保持同一 bundle ID 与签名身份，以免重新授权。

在系统设置里，只给 **Shadowrocket 这一个目标** 目标级 Accessibility 权限，
不要给整台电脑上的所有 App。启动时不会主动请求权限。虽然代码限定了一个
bundle ID、路径、版本和单一进程，这仍是较强的本地能力，使用前请审查源码。

## 隐私与发布状态

- 没有网络 API、socket、统计上报、更新器、账号或第三方库。
- 不读取、不附带节点清单、代理配置文件或订阅内容。
- 本地只存几个 UserDefaults 值用于恢复计时器与验证标志；诊断内容只有
  allow-list 的界面标签/结构，不含节点名、配置内容或订阅信息。
- 该源码快照不含构建产物、日志、截图、真实配置、证书、签名身份、个人路径。
  操作限制见 [SAFETY.md](SAFETY.md)。

本次仅发布源码，尚无签名并公证的可下载应用。二进制发布前，需另行签名、公证并在独立 Mac 验证。直连模式可能让流量绕过代理；首次验证应在本机现场操作，保留手动恢复途径，不要仅依赖远程连接。

## 文件

- [COMPATIBILITY.md](COMPATIBILITY.md) — 兼容矩阵与失败门控
- [SAFETY.md](SAFETY.md) — 状态机、计时恢复、失败停止
- [BUILDING.md](BUILDING.md) — 构建及离线测试
- [SIGNING.md](SIGNING.md) — 自选签名身份/公证说明
- [LICENSE](LICENSE) — MIT 许可证
- [Resources/Icon/AppIcon-1254.png](Resources/Icon/AppIcon-1254.png) — 保留的原图
- [scripts/build_app_icon.sh](scripts/build_app_icon.sh) — 标准 macOS 图标构建脚本

图标原画为本项目原创设计；没有捆绑 Apple、Shadowrocket 或第三方商标图案。
