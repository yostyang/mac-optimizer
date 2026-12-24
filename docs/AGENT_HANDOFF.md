# Mac一键优化（mac-optimizer）开发交接说明

> 更新时间：2026-12-14  
> 适用对象：接替开发本项目的 AI 编程助手或开发者

---

## 1. 当前项目状态

- **GitHub 仓库**：`https://github.com/yostyang/mac-optimizer`
- **本地路径**：`/Users/yost/yostyang/yost-dev-soft/mac-optimizer`
- **代码分支与版本**：`main` 与 `origin/main` 已同步在 **`28c4f43`**，当前代码版本 **`v2.33.0`（`CFBundleVersion` 68）**
- **本机已安装版本**：`/Applications/Mac一键优化.app` 已更新至 **`2.33.0 (68)`**
- **GitHub Releases 最新公开安装包**：**`v2.32.0 (66)`**（`v2.33.0` 尚未单独打 Release DMG）
- **必读项目文档**：
  - 完整架构与历代版本记录：`HANDOFF.md`
  - 功能总览与说明：`README.md`

---

## 2. 技术栈与构建/测试方式

本项目是纯 Swift / SwiftUI / AppKit 的 macOS 13+ 菜单栏应用，**无 Xcode 工程**，通过 `swiftc` 脚本直接编译与打包。

- **源码自动发现**：新增 `.swift` 文件放入 `Sources/MacOptimizer/` 下即可被 `build.sh` 自动编译；测试文件放入 `Sources/MacOptimizerTests/` 并在 `Tests.swift` 中调用。
- **开发期快速编译（单架构 `-Onone`，跳过 DMG）**：
  ```bash
  DEV_FAST=1 MOTEST=1 ./build.sh
  ```
- **完整验收测试（通用架构 `arm64 + x86_64` + `-O` + 6 道门禁）**：
  ```bash
  ./test.sh
  ```
  - 仅在有意调整页面布局/视觉并人工核验截图后，才使用 `./test.sh --approve` 刷新 `goldens/` 基准图。
  - 若需复用已核对的测试包可传 `./test.sh --reuse-build`。
- **生产构建（不含测试代码）**：
  ```bash
  ./build.sh          # 生成通用签名包与 build/Mac一键优化.dmg
  NODMG=1 ./build.sh  # 仅生成 build/Mac一键优化.app（本机安装用）
  ```
- **本机签名与助手缓存（切勿提交到 Git）**：
  - 签名钥匙串：`~/.filebutler-signing/signing.keychain-db` 与 `~/.filebutler-signing/pass`（`build.sh` 自动识别，用于保持登录项与通知授权不失效）。
  - 充电助手缓存：`helper-cache/5f1d821453804429/`（已就位，勿删）。

---

## 3. 必须遵守的 5 条硬红线

1. **严禁修改充电助手相关源码与配置**
   - 不可改动：`ChargeCore.swift`、`DNSCore.swift`、`ChargeHelper.swift`、`com.yost.macoptimizer.chargehelper.plist`。
   - 原因：自签名模式下 macOS 按助手 `cdhash` 记录授权；只要改 1 个字节，升级后用户就必须在系统设置中重新允许。构建日志必须出现：`充电助手源码未变：复用已签名助手 5f1d821453804429（升级不需要重新授权）`。
2. **最低系统与严格并发**
   - 最低支持 **macOS 13+**，必须支持 Apple Silicon + Intel 通用构建，禁止引入仅 macOS 14/15 可用的未降级 API。
   - 必须通过 `-strict-concurrency=complete` 编译且 **0 错误、0 警告**。
3. **6 道自动化验收门禁全绿才能提交**
   - `fontlint.sh`：全站说明文字 ≥ 12 pt（2/0）。
   - `statelint.sh`：页面状态统一使用 `StateLine`（1/0）。
   - `--selftest`：逻辑与边界单测（当前 1379/0）。
   - `--uitest`：真实 UI 交互测试（当前 267/0）。**切勿删除或修改现有 `.accessibilityIdentifier(...)`**（例如 `monitor.verdict`、`monitor.metrics`、`monitor.procs`、`proc.row.0`、`net.rates`、`bottom.primary` 等）。
   - `--snapshot`：浅/深色及最小窗口 `1080 × 720` 布局检查（当前 181/0）。
   - `ContrastGate`：WCAG AA 对比度 ≥ 4.5:1（当前 82 通过 / 0 失败 / 0 未验收）。
4. **视觉与设计令牌规范**
   - 全中文界面；品牌紫 `#6E5BFF / #5846D6`；不显示滚动条。
   - 统一使用 `Shell/V25Design.swift` 中的 `DS` 令牌：`DS.r.card = 12`、`DS.Icon`（6 档语义尺寸）、`DS.text.tone(...)`（所有彩色文字必须包裹以保证 ≥ 4.5:1 对比度）、`DS.graphic` / `DS.vivid`（图表、进度条、徽章用高明度图形色）。
   - 深色模式保持正向明度阶梯：`sidebar (#191B28) < window (#1D1F2E) < card (#25283B) < raised (#2D3046)`。
   - 主页面统一使用 `PageScaffold` + `PageHeader` + `InsetGroup` / `SettingRow` / `StatusPill`。
5. **运行测试的环境前提**
   - 运行 `./test.sh` 时本机需保持**未锁屏**，并允许访问 WindowServer 与辅助功能树。脚本会自动退出当前运行的「Mac一键优化」，并在测试完成后恢复常亮与接显示器模式状态。

---

## 4. 核心代码目录速查

| 目录 / 文件 | 职责 |
|---|---|
| `Sources/MacOptimizer/Monitor/` | 实时监控：`Monitor.swift`（只读采样与调度）、`ProcTracker.swift`（全量进程候选、按应用聚合、近 60 秒内存增长滑窗）、`MonitorSections.swift` / `Dashboard.swift`（监控页卡片联动与双视图）、`V28Panel.swift`（菜单栏面板）、`V16.swift`（诊断与 `ProcDescribe` 归属判断） |
| `Sources/MacOptimizer/Shell/` | 外壳与设计系统：`V25Design.swift`（`DS` 全套色板/字号/图标/动效令牌）、`PageScaffold.swift`、`FooterContext.swift`（`ProcIdentity` 与底栏）、`WorkScenes.swift`（一键工作场景）、`ContrastGate.swift`、`main.swift` |
| `Sources/MacOptimizer/Network/` | 网络诊断、应用流量（`AppTraffic.swift`）与分流优化（`SplitNet.swift` + `Resources/split-net/`） |
| `Sources/MacOptimizer/Devices/` | 电池与充电控制视图（`Battery*.swift`）、显示器控制（`Display*.swift`）、蓝牙电量 |
| `Sources/MacOptimizer/Clean/` | 清理预览、卸载器与清理记录 |
| `Sources/MacOptimizer/Records/` | 改动与提醒记录页 |
| `Sources/MacOptimizerTests/` | 全量单测、UI 测试与截图测试（最新为 `V233Tests.swift`） |

---

## 5. 后续候选方向（v2.34.0 参考）

参考评估稿：`/Users/yost/Documents/ChatGPT/各种开发需求/outputs/Mac一键优化 · Mac Unseen 功能移植与改版评估.html`

- **优先推荐**：
  - 整机 Swap 换入 / 换出速率趋势曲线（与内存压力并排，休眠/计数回退留空不伪造）；
  - 电池与供电读数来源/口径说明（区分系统健康状态、满充容量比、更新时间与不可读原因）；
  - 磁盘实时读写速率采样（读取失败保留容量显示，不补零）。
- **明确不建议做**：风扇写入接管、触控板/开合角传感器游乐场、引入 Python/iSMC/smartctl 等外部依赖、全应用 16 入口重改。

---

## 6. 给下一位 AI 助手的开场指令（可直接复制）

```text
请先阅读 /Users/yost/yostyang/yost-dev-soft/mac-optimizer/docs/AGENT_HANDOFF.md 和 HANDOFF.md。
本项目是纯 Swift/SwiftUI 的 macOS 13+ 菜单栏应用（当前 v2.33.0 / build 68，纯 build.sh / test.sh 构建测试，无 Xcode 工程）。
请严格遵守文档中的 5 条红线（严禁触碰 ChargeHelper 相关文件、保持 -strict-concurrency=complete 零告警、保留所有 accessibilityIdentifier、统一使用 DS 令牌且彩色文字走 DS.text.tone(...)、提交前必须 ./test.sh 全部 6 道门禁通过）。

接下来我要做的需求是：【在此填写需求】
```
