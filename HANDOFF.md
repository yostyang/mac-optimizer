# Mac 一键优化 · 开发交接

更新：2026-12-14 · 代码版本 **2.34.0**（`CFBundleVersion` 70） · 已发布最新版 **2.34.0（70）** · 最低系统 macOS 13（各版本内容见文末分节，最新在最后）

界面规则的现行入口是 [docs/ui-spec-2.16.md](docs/ui-spec-2.16.md)：颜色、字号、内边距、布局门槛、对比度口径和 N1–N10 状态都记在那里；本文只讲怎么跑起来和每个版本的实现细节。

本文面向接手开发的人：先讲怎么跑起来，再讲 2.5 改了什么、设计令牌在哪、键盘与全局热键怎么接、测试与截图怎么处理，最后是还没做完/需要真机确认的事。

---

## 1. 构建与测试

```bash
./build.sh          # 通用二进制 + 签名；NODMG=1 只出 .app
./test.sh           # 自检 → 界面测试 → 离屏截图（含黄金图比对）
./safety-tests.sh    # 清理/卸载/DNS 纯逻辑与发布回滚，隔离运行且不改真实系统状态
./test.sh --approve # 界面改版后重拍黄金图，随后必须再跑一次 ./test.sh 验证
./measure.sh        # 菜单栏常驻 / 面板打开时的 CPU 与内存（需真机，见 §7）
```

- 纯 `swiftc`，没有 Xcode 工程。2.19 起源码在 `Sources/`（`MacOptimizer`、`MacOptimizerTests`、`ChargeHelper`、`Tools`），`Package.swift` 描述主程序模块。`build.sh` 仍自动收集 `Sources` 下的 `*.swift`（排除助手入口、`icon.swift`、`MeasureWindows.swift`，发布版再排除 `*Tests.swift`），新增文件不用再登记；两个架构并行编译。**新文件按功能命名**（例如 `ChargeSummary.swift`），不要再新建 `V2xx.swift`。`test.sh`、`install-local.sh`、`release.sh` 的用法不变。
- 本机 Swift 6.4 编译时 SwiftUI 宏插件受限，`build.sh` 需要 `SWIFTFLAGS=-disable-sandbox`；`test.sh` 会继承这个环境变量：
  ```bash
  SWIFTFLAGS=-disable-sandbox ./test.sh
  ```
- 固定签名证书在 `~/.filebutler-signing/`；充电助手按源码哈希缓存在 `helper-cache/`，源码不变就复用，避免升级后用户重新授权。
- `test.sh` 会退出正在运行的实例、跑完再恢复「常亮 / 接显示器模式」（`appstate.sh`）。别在测试中途手动开 App。
- `test.sh` 开头已挂 `caffeinate -d` 防空闲息屏：本机 displaysleep=2 分钟，App 退出后断言消失，无输入 2 分钟就锁屏、uitest「窗口就绪」失败。它只能防不能解锁，开跑前屏幕要处于解锁状态。

### 测试分三层

| 层 | 入口 | 内容 |
|---|---|---|
| 逻辑 | `--selftest` → `Tests.swift` + `V*_Tests.swift` | 指标读取、诊断、持久化、2.5 设计令牌/搜索/键盘/Toast |
| 交互 | `--uitest` → `uiChecks` | 辅助功能树找控件并点击；`V25.ui` 覆盖设置页与搜索 |
| 截图 | `--snapshot` → `snapshots` | 浅/深色、默认/最小窗口；`MOTests.contrast` 取样检查文字对比度，`MOTests.fits` 检查布局（2.13 起：标了摘要区的页面「摘要一屏可见、详情可局部滚动」，没标的仍要整页放得下；都不许出现滚动条）；`MOTests.golden` 与 `goldens/` 比对 |
| 字号 | `fontlint.sh`（`test.sh` 在自检后调用） | 2.13：说明文字 ≥ 12 pt；10–11 pt 只允许用于单位/时间，行尾注明 `// 单位` 或 `// 时间`，纯图标注明 `// 图标` |
| 状态 | `statelint.sh`（`test.sh` 在字号检查后调用） | 2.14：列出的页面里「正在… / 暂无 / 没有检测到」和整页转圈必须用 `StateLine`；新页面接入后把文件加进脚本的 `FILES` |

`test.sh` 会逐个检查 `build-test/shots/*.png` 是否齐全，新增截图名要同步加进 `test.sh` 的清单。

---

## 2. 2.5 做了什么（界面改版 + 全局命令面板）

### 设计基础（`V25Design.swift`、`CDSDesign.swift`、`main.swift` 顶部）

| 项 | 结论 |
|---|---|
| 色彩 | 中性灰阶 `#F2F2F5` / `#FFFFFF`（浅）、`#16162A` / `#1E1E33`（深，接近图标深蓝黑）。**去掉紫蓝渐变侧栏和面板头** |
| 品牌色 | `accent` = 图标那道弧线的紫（浅 `#6B5CFA`、深 `#7C6BFF`）；深色下文字另用 `accentText`（`#A99BFF`），避免紫色文字对比度不足 |
| 渐变 | **只留 `ScoreRing` 健康分圆环**（`accent2 → accent`），呼应图标弧线 |
| `accent2` | 青蓝，只给图表数据线；不再出现在图标、CPU 数字、侧栏 |
| 状态色 | `good` / `warn` / `bad` 单独一套，只表示正常、注意、危险；图标底色用 `statusTint()` |
| 材质 | `Vibrancy`（`NSVisualEffectView`，`.behindWindow`）；主窗口 `isOpaque=false` + `backgroundColor=.clear`。**测试模式自动退回实色**，否则离屏截图会拍成空白 |
| 字号 | `DS.title()` 17 / `DS.body()` 13 / `DS.sub()`、`DS.cap()` 12（2.13 起说明字不小于 12，原 11 / 10 已废止），见 `DS.fontSizes` |
| 圆角 | 3 种：`DS.r.card` 10 / `DS.r.control` 6 / `DS.r.pill` 999。`CDS` 旧令牌指向同一套，别再各写一份 |
| 描边 | 卡片阴影全部换成 1px `DS.border` 细描边；`.card()` 是唯一入口 |
| 图标 | `IconBadge`：彩色小方块 + 白色 SF Symbol；有 App 图标时用 `RowIcon` |

固定品牌紫，**不跟随系统强调色**（与 Raycast 一致，辨识度更高）。只借鉴列表、⌘K、快捷键提示这些 macOS 通行的交互模式，没有用 Raycast 的标志、图标或配色。

### 主窗口（`V25Shell.swift` + `main.swift` 的 `RootView`）

- 顶部 `TopBar`：搜索页面 / 操作 / 进程，输入 `edge` 会列出 Edge 的进程及「关标签 / 退出」；结果分组显示，选中行品牌紫填充。
- 侧栏 `Sidebar`：浅色半透明、分组标题、选中项圆角高亮；新增「设置」页（`sel = -8`）。
- 底部 `BottomBar`：左边当前状态，右边 `主操作 ↵` `操作 ⌘K` `切换页面 ⌘1–9`。
- `ActionPanel`：`⌘K` 弹出选中项的全部操作，可搜索；退出/关标签这类用红色标出。
- 键盘：`↑↓` 选择、`↵` 执行、`⌘↵` 走选中项的操作列表、`Esc` 清空/关闭、`⌘1–9` 切页。事件经 `KeyRouter`（`NSEvent.addLocalMonitorForEvents`）交给 `Shell.handle`；当前页面可通过 `Shell.listHandler` 接管列表导航。
- 处理结果：`Model.log` 不再堆在结论卡片里，改成 `ToastCenter` 底部 Toast，2.6 秒自动消失。

### 菜单栏面板（`Dashboard.swift` 的 `PanelContent`）

- 渐变大卡片 → 一行结论（不卡 / 有点卡 / 很卡 + 原因）。
- 2 列指标卡 → 紧凑列表：`PanelMetric` 每行图标、名称、数值、迷你曲线。曲线直接复用 `Monitor` 已有的 `cpuHist/gpuHist/downHist` 和 `TrafficHistory`，**没有新增采样定时器**。
- 6 个快捷按钮 → `QuickActions` 列表项，带开关状态和快捷键提示；和主窗口共用一份 `QuickActionList`。
- 高占用进程保留列表；`PanelKeys` 处理 `↑↓` 选择、`↵` 处理、`⌘K` 打开 `PanelMore`。
- 面板高度从 ~931 降到 ~657（`380×657`），不出滚动条的要求更容易满足。

### 逐页

- **列表 + 详情**：`ToolPage` 重写，覆盖资源排行、开机启动、浏览器、Spotlight、虚拟机、网络与 VPN、显示性能；右侧详情显示标题、说明和主操作。
- **只换皮**：实时监控、电池、显示器、显示性能、网络诊断、清理预览、改动与提醒——通过 `.card()` / `Card` / `PillButton` / 字号统一收口，图表和控件逻辑未动。
- **概览**：结论放在最上面，问题清单改 Raycast 列表样式，指标卡收成三张紧凑卡。
- 页面标题统一走 `DS.title()`（或 `PageHeader`）。

### 全局命令面板（`V25Shell.swift`）

- `⌥Space` 默认全局热键，用 Carbon `RegisterEventHotKey`，**不需要辅助功能权限，不会多一个授权弹窗**。
- `CommandPalette`：浮动 `PaletteWindow`（620×440），和主窗口共用 `Shell` / `CmdIndex` / `SearchResults`；输入「接显示器」「体检」「关 Chrome 标签」直接执行。
- 设置页可录制快捷键（`set.hotkey`），存 `UserDefaults` 的 `hotkey.code` / `hotkey.mods`，改完重新注册。
- `CmdIndex.processes` 用 libproc（`ProcScan`）而不是 `ps`：只读、免权限、受限环境里也能列全进程。

---

## 3. 键盘与命令速查

| 场景 | 按键 | 行为 |
|---|---|---|
| 主窗口 | 输入任意文字 | 搜索页面 / 操作 / 进程 |
| 主窗口 | `↑` `↓` | 在结果或当前列表中移动 |
| 主窗口 | `↵` | 执行选中项的主操作 |
| 主窗口 / 面板 | `⌘K` | 打开选中项的全部操作 |
| 主窗口 | `⌘1`–`⌘9` | 切换 `navPages` 前 9 个页面 |
| 主窗口 / 面板 | `Esc` | 清空搜索 / 关闭操作面板 / 关闭全局面板 |
| 任意位置 | `⌥Space` | 唤起全局命令面板（可录制修改） |
| 菜单栏面板 | `↑` `↓` `↵` | 选进程、处理 |

`NavPage` / `navPages` 是页面清单的唯一来源；`features`（工具页 0–6）由它派生，`Loaders.rows(id)` 按 id 取数据。加页面时改 `navPages`，侧栏、搜索、`⌘1–9` 会一起更新。

---

## 4. 关键文件地图

| 文件 | 职责 |
|---|---|
| `main.swift` | 全局色值、`dyn`、`Model` / `Loaders` / `Sys`、`RootView`、`AppDelegate`、`NSWindow` 设置 |
| `V25Design.swift` | 设计令牌、毛玻璃、图标、列表行、Kbd、Toast、搜索框、页面标题 |
| `V25Shell.swift` | 页面清单、快捷操作清单、命令索引、`Shell`、侧栏/顶栏/底栏、`CmdK` 面板、全局热键与设置页 |
| `V25Tests.swift` | 2.5 的令牌/搜索/键盘/Toast 自检、界面测试、新增截图 |
| `Dashboard.swift` | 指标组件、快捷操作、进程列表、面板、实时监控页 |
| `Monitor.swift` | 采样与健康分（2.5 未改采样频率） |
| `Tests.swift` | 测试框架：AX 树、对比度、`fits`、黄金图比对 |
| `CDSDesign.swift` | 旧设计令牌别名 + 动效 / 渐隐（颜色与圆角已迁到 `DS`） |
| `goldens/` | 4 张基准图 × 1x/2x；`--approve` 重拍 |

---

## 5. 截图与对比度

- 改界面后：`./test.sh --approve` 重拍 `goldens/`，**再跑一次** `./test.sh` 确认黄金图比对通过。
- 介绍页截图在 `docs/`，取自 `build-test/shots/` 的 `golden-dashboard-*.png`、`golden-panel-dark.png`、`charge/display/network/bt-light.png`；`panel-dark-2x.png` 与 `panel-actions-2x.png` 是 2 倍放大/裁剪。改版后要同步更新 `docs/index.html` 里的 `width` / `height`。
- `MOTests.contrast` 在 2.5 重写过：10pt 小字的辅助功能框比实际字墨大一圈，取样向外扩 3px，用 5%/95% 分位代替极值；坐标对不上的无标签装饰节点跳过。**半透明背景最容易不达标**，改配色后务必跑浅/深两套。
- `MOTests.fits`（2.13 门槛 A，判定在 `LayoutGate.evaluate`）：页面用 `PageScaffold` 或 `.pageSummary()` 标出摘要区（标题、结论、主操作）时，摘要必须完整在默认 / 最小（1080×720）窗口的可见范围内、不在任何滚动区域里；只有位于摘要下方的滚动区域可以超出（详情局部滚动）。没标摘要区的页面仍按原规则整页放得下。任何情况下不许有常驻滚动条。资源排行是长列表，仍在 `V25.snapshots` 里单独跳过 `fits`。
- 菜单栏面板（2.13 门槛 B）：指标卡 `PanelLayout.tileHeight` ≥ 72，默认内容高度 ≤ 810 pt（`snapshots` 的「面板尺寸」，正式测试实测 803），矮屏幕上必须能滚动（`V213.snapshots` 的「矮屏面板可以滚动」）。

### 离屏截图的已知限制

部分机器/会话里，`--snapshot` 进程的离屏窗口不会生成 SwiftUI 辅助功能树（同一批 `--uitest` 却完全正常），表现为所有「文字对比度」检查取不到文字节点。此时 `contrast()` 会跳过并计数，`snapshots()` 结尾打印一条 ⚠️ 提示，**不算测试失败**；浅/深色截图仍然生成在 `build-test/shots/`，需要人工核对对比度。不要为了让 AX 树出现而在 `contrast()` 里对离屏窗口 `makeKeyAndOrderFront`——抢 key 会让后续窗口一起失效。

## 6. 已修的测试隐患

- `V24Tests` 卸载用例原来会读进本机真实的卸载日志，导致「记录条数」断言偶发失败；现在把 `logURL` 指到临时目录后清空 `records`。
- `V20Tests` / `V21Tests` 的圆角断言从 14/10 更新为 10/6。
- **截图缩放**：同一台机器两次运行，离屏窗口可能一次拍成 1x、一次 2x，导致「`@2x` 基准图没重拍」的假失败。`MOTests.golden` 现在统一降采样到 1x 再比对，`goldens/` 只保留一套；`diffRatio` 的像素阈值从 0.25 提到 0.45，只统计肉眼可见的变化，滤掉 2x→1x 的抗锯齿噪声。
- **辅助功能树**：测试进程改成 `.regular` 前台 App（`.accessory` 下 `NSApp.activate` 可能不生效，SwiftUI 不生成 AX 树，界面测试会大面积误报）；`contrast()` 在取不到文字节点时把离屏窗口置为 key 后重取；`uiChecks` 在窗口 `contentView` 被回收时重建 `RootView`。
- **退出残留**：`test.sh` 的 `osascript quit` 偶尔返回 -10004 且挂着不返回，残留实例会抢前台；现在限 5 秒，之后 `pkill -TERM` 兜底。
- **`install-local.sh` 静默退出**：脚本是 `set -euo pipefail`，而 `appstate.sh` 的 `mo_pid()` 用 `pgrep | head -1`；没有运行实例时 `pgrep` 返回 1，pipefail 让整个管道失败，`-e` 直接终止脚本（无输出、退出码 1）。`test.sh` 没有 `-e` 所以一直正常。现在 `mo_pid()` 末尾加 `|| true`，并把 `pgrep && { …; exit 1; }` 改成 `if`。
- **本机安装注意**：`build.sh` 用固定证书签的充电助手与已安装旧版的 cdhash 不同时，助手需要在「系统设置 › 通用 › 登录项与扩展 › 后台项目」重新允许一次（或到「电池」页重装助手）。`chargeHelperBuild` 已是 22 但 `--charge status` 超时就是这个现象。
- 对比度检查见 §5。

已连续两次 `./test.sh` 全绿：自检 504、界面 120、截图 116。

## 7. 还没做完 / 需要真机确认

1. **毛玻璃 + 实时曲线的 CPU 实测**。本次开发环境禁止 `ps`，`measure.sh` 跑不出数字。请在真机执行：
   ```bash
   ./measure.sh build/Mac一键优化.app 60
   ```
   对比「菜单栏常驻（面板关闭）」和「面板打开」两行的 CPU / RSS；重点看面板打开时 2 秒采样叠加迷你曲线有没有明显抬升。若超预算，优先把 `PanelMetric` 的 `Spark` 换成静态折线或降点数，而不是提高采样间隔（数据准确性优先）。
2. **真机毛玻璃观感**：离屏截图会退回实色，浅/深色下的 `NSVisualEffectView` 透明度、深色模式紫色文字对比度、交通灯与侧栏标题的间距，都需要在实际窗口里看一眼。
3. **全局热键冲突**：`⌥Space` 可能与输入法/其他启动器冲突；设置页可录制，但还没做「注册失败」的提示与自动回退。
4. **⌘K 面板的焦点**：`PaletteWindow` 已覆盖 `canBecomeKey`，但非激活面板在个别 macOS 版本上可能需要手动 `makeFirstResponder`；真机验证输入 `↵` / `↑↓` / `Esc`。
5. `docs/BACKLOG.md` 里的 B/K/D/N/C/X 系列与本次改版无关，仍按原优先级推进；`U03`（键盘操作、小窗口、长名称）随 2.5 完成了一部分。
6. 尚未发布 Release：版本号已在 `Info.plist` 升到 2.5（22），`README.md`、`docs/index.html` 已同步；打 DMG 与公证流程见 `release.sh`。

## 8. 守住的线

- 全中文界面；不出现可见滚动条；自身占用低。
- 只借鉴交互模式，不用 Raycast 的标志、图标和配色，保留自己的品牌紫。
- 数据准确、操作闭环：退出进程等待可观察结果，清理先进废纸篓，不把发出请求当成成功。
- 最低 macOS 13：新 API 都要有退路（毛玻璃用 `NSVisualEffectView`，全局热键用 Carbon，键盘用本地事件监听而非 `onKeyPress`）。

## 2.6（桌面分区）
- 代码：V26Split.swift（布局/坐标/AX 驱动/偏好/页面/命令），V26Tests.swift。导航 id -9。
- 测试用 FakeDriver/FakeScreens，不碰真实 AX。注意：容器上的 accessibilityIdentifier 会覆盖子项，需 .accessibilityElement(children: .contain)。
- 待办：真实窗口（Chrome/微信/Electron）人工验证。

## 2.6.1
- 分区目标：SystemAppTracker 记最近激活的外部应用；CommandPalette.open 先 capture()。结果走 SplitHUD（Toast + 无焦点浮层）。

## 2.6.2
- 空 ⌘K：Shell.contextItem(page:)；撤销按具体窗口（driver.armedWindow / arm）。
- UI 测试稳定性：SwiftUI 树需外部 AX 查询触发（primeAX），等待需分发 AppKit 事件（pump）。

## 第零期：安全与稳定（2026-11-06，基于 2.6.2）

- `DNSCore.swift` 的 `ProcessRunner` 是通用命令入口，替代原 `sh()`；双路非阻塞排空、输出限额、10 秒默认期限和超时子进程回收。
- `main.swift` 的 `LoginItems` 固定脚本 + argv 传名称，读取 JSON；VPN 建议默认全部不选；工具页使用 `ToolOperation` 回读后统计。
- 新增 `PhaseZeroTests.swift`。验证结果、首次 UI 前台失败与重跑证据、共享助手的构建影响见 [第零期说明](docs/phase-zero-safety.md)。

## 2026-11-06 HTML 改版第一期

已完成规范、7 个组件、监控 3×3/最小窗口紧凑布局、设置迁移、语义页面路由和进程阈值色。详见 `docs/phase-one-monitor.md`。标准流程批准黄金图后复测全绿：587 selftest / 134 uitest / 104 snapshot，0 失败。下一步为用户已授权的第二期网络总览、面板二级信息、概览 KPI 和真机性能比较。

## 2026-11-06 · 2.7.0（26）第零至第二期

第零、一期提交分别为 `5ae4fef`、`a85822f`。第二期加入网络总览、诊断详情入口、菜单指标二级信息与行尾曲线、概览 KPI 条。进程图标缓存为 16 pt / 2x；监控仍为 2/5 秒。约 4 MiB 面板 RSS 增量按用户明确确认接受，不再做无必要微调。

最终 2.7.0：自检 598、交互 137、截图 72 全部执行项通过；48 次离屏 AX 对比度跳过已注明并人工查看相关截图。批准黄金图后正常复测差异 0.00%；实际 DMG 包内自检 598 通过。详见 `docs/phase-two-summary.md` 和 `docs/release-validation-2.7.0.md`。

后续顺序：发布到 GitHub 并回下载核对哈希，再评估待办。用户新发双列下拉面板参考图暂不实现；电池数据、Keychron、电源/显示器能力与窗口工作流也先评估。首版分屏不考虑 iPad。不要把未验证的硬件读数或数据覆盖缺口当作 0。

## 2026-11-06 · 2.8.0（27）精致化

对应 `docs/BACKLOG.md` 的 U03、U04、B03、B05、D02。新代码集中在 `V28.swift`（状态/单位/功率趋势/能耗覆盖/色彩命名）、`V28Panel.swift`（双列面板）、`V28Tests.swift`。

### U04 统一状态与单位
- `StateLine(kind:text:detail:actions:updated:id:)`：六种状态 `loading / empty / unknown / stale / failed / done`，状态色只用 `good/warn/bad`，朗读前缀区分状态。失败或空白时用 `StateAction.retry / .refresh / .openSettings(url:)` 给出下一步。新页面写「正在读取」「暂无」「失败」一律用它，不再手写灰字。
- 单位口径（`extension Fmt`）：`Fmt.watts` 一位小数，`Fmt.percent` 整数，读不到一律 `Fmt.dash`（「—」）而不是 0；时间用 `Fmt.ago`（刚刚 / 42 秒前 / 10 分钟前）、`Fmt.clock`（今天 HH:mm，其他 MM-dd HH:mm）、`Fmt.span`（35 分钟 / 18 小时 40 分）。`UpdatedText` 每 5 秒刷新文字，不触发采样。
- 已迁移：电池功率/能耗、显示器色彩、改动记录、按应用流量、流量历史、卸载记录、清理白名单、进程列表空状态。其余页面的旧写法（例如清理扫描提示、DNS 失败文案）留待 A03 统一。

### U03 双列菜单面板
- 宽 400（`PanelLayout.width`），结构：结论头（图标 + 健康分 + 不卡/有点卡/很卡）→ 系统芯片行（`ViewThatFits` 放不下时依次去掉代理、运行时长）→ 3×2 指标卡（`PanelTile`，右上角状态标签：温度、内存压力、容量、网络类型、风扇个数）→ 电池宽卡（外设电量 `DeviceRing`，读不到画虚线环、朗读「电量未取得」）→ 进程列表（CPU / 内存列头对齐）→ 6 个快捷操作两行网格 + 优化记录。
- 保留的标识：`panel.open`、`panel.traffic`（现在在网络卡上）、`panel.battery.compact`、`act.*`；新增 `panel.header / panel.metrics / panel.battery / panel.stats / panel.device.<名称>`。
- 只用 DS 令牌；参考图里的风扇调速按钮没有做（需要特权写 SMC，会改动充电助手 → 用户要重新授权，也不符合「只读风扇」的现状）。
- 面板高度约 840（`PanelHeight` 仍按屏幕可见高度封顶，矮屏幕可无滚动条滚动）。黄金图 `goldens/panel-*.png` 已按新样式重拍；截图时蓝牙外设用 `V28.btFixture()` 固定数据。

### B03 电池功率趋势
- `PowerHistory`：只在内存里保留最近 2 小时；`Monitor.sample` 末尾 `record(snapshot)`，同一读数时间戳只记一次，超过 30 秒的旧读数不记。前台每 10 秒读一次电池（原有），后台新增每 30 秒读一次（只读 AppleSmartBattery 一个 IORegistry 对象）。
- 三条线分开画、不相加：输入（电源遥测）、充入、放电；系统功耗是估算，不画。相邻样本间隔 > 75 秒算断档，接电/拔电处断线并画虚线；`PowerHistory.segments` 是唯一的分段逻辑。
- 「功率与能耗」标签改为左右两列：左「整机功率 + 功率趋势」，右「电池详情 + 应用能耗」。原「紧凑条（菜单栏面板同款）」卡已去掉（面板不再用 `BatteryCompactBar`）。

### B05 能耗采样覆盖
- `EnergyStore` 新增可选字段 `sampled`（小时 → 采到的分钟数）、`firstSample`、`lastSample`；旧版 `energy.json` 没有这些字段仍能读，界面注明「约从…（旧记录按小时推断）」。
- `EnergyCoverage.compute(store, range:, now:)` 给出覆盖分钟、覆盖比例（只从首次采样起算）、每格覆盖、缺口段数；`CoverageStrip` 画在时间范围选择器旁。没有数据时显示 `StateLine`，不显示 0。
- 文案明确区分：应用能耗 = 按进程估算的处理器能耗（`ri_energy_nj`），整机功率 = 电源遥测与电池电流。

### D02 色彩模式语义
- 色彩模式卡分三组：① 系统 ICC（只改 Mac 输出换算）② 显示器硬件（VCP 0x14 色彩预设、0xDC 显示模式，写入显示器本身）③ 软件色温（右侧护眼卡）。
- 命名优先级：本机命名 > MCCS 标准名 > 编号。`DDCCaps.modeName`（0xDC）与 `presetStandardName`（0x14）；`DDCNames` 按「显示器身份 | VCP | 值」保存到 `UserDefaults` 的 `ddc.localNames`，多屏互不影响，留空恢复默认。
- 反馈：`DDCFeedback.kind(note)` 把原有核对文案映射成统一状态；失败时给「重试」（`DisplayManager.lastDDCAttempt`）和「恢复」。

### 测试与验收
- 基线（2.7.0 原样）在用户机器上：自检 598 / 界面 137 / 截图 72 全绿。
- 2.8 结果与真机待办见 PR 描述；`./measure.sh` 的面板打开 CPU/RSS 对比、矮屏面板观感、真实外设（含 Keychron「未取得」）与 Kuycon 显示器的硬件模式命名需在真机核对。
- Codex 沙盒里可以编译（`SWIFTFLAGS=-disable-sandbox`、`TMPDIR` 指到项目内），但启动不了图形界面；`test.sh` 必须在普通终端跑。

## 2026-11-08 · 2.9.2（30）升级后充电助手自动切换

对应 `docs/BACKLOG.md` 的 B08，验证记录见 `docs/release-validation-v2.9.2.md`。新代码在 `V292.swift`（`HelperCheck` 判断与切换、`SystemHelperProbe` 读进程和文件 ctime、`ChargeSettingsBackup`）与 `V292Tests.swift`（`MockHelperWorld` 模拟完整升级流程）。

- 入口：`ChargeClient.repairAfterUpdate` 在后台队列跑 `HelperCheck.run`，结果写入 `ChargeClient.upgrade`，成功后才记录 `chargeHelperBuild`。`keepSettings` 在状态刷新时调用，每次启动最多补写一次设置。
- 原则：只改主程序，不碰助手代码，避免用户重新授权。注册后变成需要授权时立即停下提示，不循环注册。
- 测试拖拽替换升级：退出 App → 把 `/Applications/Mac一键优化.app` 移进废纸篓 → 用 `ditto` 放入新版 → 打开，观察助手进程号是否变化。

## 2026-11-10 · 2.10.0（31）自定义分区、拖动到分区、清理记录恢复

对应 `docs/BACKLOG.md` 的 S02、C01，验证记录见 `docs/release-validation-v2.10.0.md`。新代码在 `V210.swift`（自定义比例、开关、清理恢复）、`V210Drag.swift`（拖动到分区）、`V210Tests.swift`。

### 自定义比例
- `SplitPrefs.weights(uuid)` 是唯一的取值入口：固定模板（`split.templates`）或自定义（`split.custom`，`[uuid: [Int]]`），二选一，互相清除。`SplitLayout.rects(weights:in:)` 负责布局。
- `SplitController.place(_ zone:)` 仍按左/中/右；`place(index:)` 按序号。四栏时没有唯一的中区，命令面板额外给出第 2、3 区。
- 上下平分：`split.customRows`（`[uuid: [Int]]`，每栏 1 或 2），只对自定义比例有效。`SplitPrefs.zones(uuid, in:)` 是取全部区的唯一入口（比例 + 上下平分 + 间距），归位、拖动高亮都走它；区的顺序是从左到右、每栏从上到下，`SplitLayout.firstZone(ofColumn:rows:)` 把栏换成序号。预览图是 y 向下的坐标，要传 `flipped: true`。
- 间距：`split.gap`（0–24，默认 `SplitLayout.gap` = 8），所有屏幕共用。

### 拖动到分区
- `DragGesture` 是纯逻辑状态机：按下 → 候选（按住 ⇧ 且移动 ≥ 6 pt 时取鼠标下的窗口）→ 拖动中（窗口尺寸不变、位置变化且方向与鼠标一致）→ 松手给出落点。坐标一律用辅助功能坐标。
- 不要把跟随判断改回「位移相等」：真机上窗口位置读数比鼠标慢，严格比较会大量误拒。
- 撤销位置在松手后用 `DragGesture.originalFrame` 反推（鼠标在窗口里的相对位置不变），不受读数延迟影响。
- `AXDragSource.window(at:)` 先按坐标取元素，取不到再查窗口列表按位置匹配；排除本应用、非标准窗口和全屏窗口。
- `DragZones` 负责全局监听（每秒最多 30 次采样）、高亮浮层和落点；只在偏好 `split.dragZones` 打开时启动，测试里不启动。
- 调试：`--dragspike <日志路径>` 强制启用并写日志，同时跳过充电助手核对（供从测试副本直接运行）。

### 清理记录恢复
- `CleanRestore.status / restore / freePath` 是纯逻辑；`CleanStore.restore` 更新记录的 `restored`（可选字段，旧记录可读）并写改动记录。

### Keychron 键盘电量（K02）
- `V210HID.swift`：`KeychronHID.parse` 解析 3 号报告，`read` 用 IOHIDManager 找蓝牙连接、产品名含 Keychron 的设备，依次试输入报告和特性报告。需要「输入监控」权限（`IOHIDCheckAccess` / `IOHIDRequestAccess`），没有权限时不碰 HID。
- `BTParse.apply(hid:to:access:)` 只把地址对得上的读数并进列表；对不上、没权限都写明原因。做法参考开源的 Keychron K3 Battery Sync。
- 排查：`Mac一键优化.app/Contents/MacOS/MacOptimizer --read-keychron-battery`。

### 其他
- `HelperCheck.autoRepairAllowed(bundlePath:)`：从 `/Volumes` 或 AppTranslocation 运行时不自动重新注册充电助手。
- 截图测试里「改动与提醒」「清理」「桌面分区」都用固定样例，不读本机真实数据。

## 2026-11-10 · 2.10.1（33）拖动到分区更可靠

用户反馈微信主窗口按住 ⇧ 拖动时有高亮，但松手后有时不归位。改动都在 `V210Drag.swift`：

- `DragGesture.shiftCounts`：松手时 ⇧ 正按着，或松开不超过 `shiftGrace`（0.3 秒）都算数。`DragZones` 用事件时间记录 `lastShift`。
- 归位 0.25 秒后复查：`DragGesture.needsRetry` 判断位置是否偏离落区超过 4 pt，偏了就 `SplitController.replaceDragged` 再放一次（不改撤销位置）。尺寸受限不算偏离。
- 尺寸受限的提示改为「…但它的窗口不能缩到这个区这么小（尺寸受应用限制）」。
- 三种原因是推断，真机上哪一种在起作用还没有确认；`--dragspike <日志>` 的日志会写明松手时 ⇧ 的状态和是否触发了复查。

排查 Keychron：从终端直接运行二进制时，输入监控权限算在终端头上；要用 `open -n -W --stdout <文件> <App> --args --read-keychron-battery` 才按应用自己的权限判断。

## 2026-11-10 · 2.11.0（34）菜单栏合并状态图标（M01）

代码在 `V211Trio.swift`、`V211Tests.swift`；基于 `fix/2.10.1-drag-reliability`。

- 菜单栏显示内容新增 `trio`（`BatteryAlerts.settings.menuIndicator`）。`StatusBar.render` 在该模式下用 `TrioIcon.image` 画图标；`TrioModel` 变化（配置、音量、Wi-Fi）会触发重画。
- `TrioConfig`（`menubar.trio`，JSON）：显示哪几项、紧凑/并排、大小、百分比、着色、面板控制、Wi-Fi 名称。`sanitized()` 保证至少一项、顺序固定。
- `TrioLayout.make` 是纯计算，决定各项在图标里的位置；紧凑模式下 Wi-Fi 与音量上下叠放。没有电池的 Mac 自动不画电池。
- 单色模式输出模板图（跟随菜单栏深浅）；着色模式是非模板图，墨色取 `labelColor`。
- 数据：Wi-Fi 用 CoreWLAN（`rssiValue`、`powerOn`，名称需要定位权限且默认不读）；音量用 CoreAudio 的虚拟主音量和静音属性，变化靠属性监听，不轮询。Wi-Fi 跟随现有的低频采样刷新。
- 面板：`TrioPanelCard` 只在该模式且 `config.panel` 为真时出现。
- 设置：`TrioSettings` 嵌在设置页「菜单栏显示内容」下方，只在选了「合并状态」时出现。
- 截图测试新增 `trio-gallery`（各种设置下的图标）、`trio-settings`、`trio-panel`，供人工查看。


## 2026-11-11 · 2.12.0（35）可读性 P0（已随 v2.12.0 发布）

依据《视觉与交互优化方案》P0，代码在 `V25Design.swift`（令牌）、`V211Trio.swift`（电池符号）、`V212Tests.swift`（静态对比度与图标检查）。

- 文字承载色 `DS.text`：`secondary` #62626E / #A1A1B0，`good` #08744F / #34D399，`warn` #8B5100 / #FFB340，`bad` #B42318 / #FF6B6B；选中行字 `onSelection` 白、`onSelectionSecondary` #EEECFB。**小字一律用 `DS.text.*`，图标、圆环、曲线继续用 `good/warn/bad/accent`**；颜色来自变量时用 `DS.text.tone(c)` 换成对应文字色。
- `DS.selectionFill` #5846D6：承载白字的填充（列表/操作面板/进程选中行、主按钮）。品牌紫 `accent` 只做图形、焦点和开关。
- 全部 `.foregroundColor(.secondary)` 已换成 `DS.text.secondary`（旧的是半透明黑，浅色约 3.9:1）。`Color.secondary` 只剩描边等图形用途；`tempTint(nil)` 仍返回 `.secondary`（V28 测试约定），标签文字经 `tone()` 转成 `DS.text.secondary`。
- 菜单栏电池：`TrioIcon.batteryMarks` 决定画数字/闪电；显示百分比时充电也画闪电，放在数字左边，放不下就缩小字号。
- 内边距：令牌化。指标卡 `DS.cardPadding`（16），带标题的 `Card` → `DS.titledCardPadding`（仍为 12），面板卡与 `Tile` → `DS.tilePadding`（10）。曾把 `Card` 改成 16，`./test.sh` 的 `fits` 报电池页最小窗口（浅/深）超出 28 pt，所以退回 12；统一到 16 放到 2.13（先改「摘要不滚、详情局部滚动」规则）。
- 颜色变化会让黄金图比对失败，属于预期：用户放行后 `./test.sh --approve` 重拍，再跑一次 `./test.sh` 确认。


## 2026-11-11 · 2.13.0（36）结构与密度 P1（已随 v2.13.1 发布）

依据《视觉与交互优化方案》P1，新代码在 `V213.swift`、`V213Tests.swift`、`fontlint.sh`。用户 11/11 23:15 确认改两条测试门槛（见 §1、§5）：A「整页不滚」→「摘要不滚、详情局部滚动 + 说明字 ≥ 12 pt」；B 面板指标卡下限 96 → 72、默认内容 ≤ 810 pt（2.13.1，进程默认展开，正式测试实测 803）、矮屏必须能滚。其余门槛不变。

- **摘要与详情**：`PageScaffold { 摘要 } details: { 详情 }`；摘要背后铺一个 `SummaryMarkerView`（真实 NSView，不接收点击、辅助功能忽略），`LayoutGate.evaluate` 据此判定。已改用的页面：实时监控、电池。其他页面没超出，暂沿用整页规则。
- **实时监控**：`MonitorVerdict`（不卡/有点卡/很卡 + 健康状态 + 一句原因）→ `CoreReadings`（CPU、内存、磁盘、网络，保留 `monitor.metrics`、`net.rates`）→ 详情区：`MonitorProcesses`（连续进程列表，`monitor.procs`）、`MonitorDetails`（GPU、温度、风扇、电池、系统状态、当前高占用、KPI、脚注）。旧的 `MetricTiles` 仍保留（`tiles24` 截图与各卡片构造在用）。
- **菜单栏面板**：`PanelTile` 72 pt（标题行 / 数值 + 曲线同一行 / 一行说明）；进程默认展开（`panel.procs.toggle`，用户收起后记住选择，状态存 `panel.procExpanded`；键不存在时视为展开）；快捷操作默认 4 个（麦克风、常亮、充电上限、接显示器），`PanelPrefs`（`panel.quickActions`）可在面板「编辑」或设置页「面板快捷操作」增减，至少 1 个。测试进程用临时偏好域，不读写用户设置。`PanelHeight` 下限 600 → 420，矮屏不再超出屏幕。
- **侧栏**：`navGroups` = 状态（概览、实时监控、电池）/ 日常控制（显示器、网络诊断、桌面分区）/ 整理与恢复（清理预览、开机启动、改动与提醒）/ 全部工具（其余工具页）/ 设置。`navPages` 顺序与侧栏一致，所以 ⌘1–9 变为：概览、实时监控、电池、显示器、网络诊断、桌面分区、清理预览、开机启动、改动与提醒。搜索仍直达每一页。
- **底栏与 ⌘K**：`BottomBar` 常驻当前页面动作（`ContextActions.page`，最多 2 个：体检 / 刷新 / 充电上限开关 / 重新诊断 / 扫描 / 分区）和「全部操作 ⌘K」。空搜索时 ⌘K 一律打开 `ContextActions.item(page)`：当前页面 → 快捷操作 → 前往，`CmdAction.group` 决定分组标题。没有强制退出。
- **字号**：`DS.sub`、`DS.cap`、`DS.eyebrow` 都是 12；源码里 10–11 pt 的说明文字全部改到 12。`fontlint.sh` 守住。
- **内边距**：带标题 `Card` 的 `DS.titledCardPadding` 统一到 16（2.12 因电池页最小窗口超出 28 pt 退回 12，电池页改成摘要 + 详情后放开）。
- 黄金图：实时监控与面板结构改变，`./test.sh --approve` 重拍后再跑一遍验证。


## 2026-11-12 · 2.14.0（38）补齐页面体验（已随 v2.14.0 发布）

对应 `docs/BACKLOG.md` 的 2.14 小节（含测试门槛与页面状态矩阵）。新文件按功能命名：`ChargeSummary.swift`、`DisplayKind.swift`、`SplitRatioEditor.swift`、`CleanFooter.swift`、`PageExperienceTests.swift`、`statelint.sh`。

- **电池页目标 / 实际**：`ChargeSummary.make(phase:st:reading:)` 是唯一判断，电池页摘要 `ChargeSummaryRow` 与充电卡 `cardLine(enabled:)` 共用。暂停原因只在 `adapterMode` 且上限启用时出现；防抖秒数取 `ChargeConst.displayDebounce`。没装助手时不显示助手的旧状态。
- **显示器**：`DisplayInfo.kindLabel / titleWithKind`，`DisplayKindTag` 放在分辨率卡标题旁。
- **分区百分比**：`SplitCustom` 改为百分比（合计 100、单栏 ≥ 10%）。`SplitPrefs.custom` 先读 `split.customPct`，没有再把 2.10–2.13 的 `split.custom`（1–9 权重）换算出来；保存只写新键，旧键保留便于回退；选模板或关闭分区时两个键一起清。`moveDivider`（键盘，5% 刻度 / ⇧ 1%）、`dragDivider`（拖动，吸附 5% / ⌥ 不吸附）、`set(_:column:to:)`（输入框，相邻栏补差，放不下返回原因）都是纯函数。
  - 编辑器拖动时只改 `@State live`，松手才保存：保存会让分区页 `.id(tick)` 重建，拖动中保存会打断手势。
  - 项目里有自己的 `DragGesture`（`V210Drag.swift` 的状态机），SwiftUI 手势要写 `SwiftUI.DragGesture`。
- **清理页**：`PageScaffold` 新增可选 `footer:`（旧写法不变）。底栏 `CleanFooter` 背后铺 `PinnedFooterMarkerView`，截图测试据此核对最小窗口长清单时底栏在窗口内。清理记录与恢复在改动记录页 `CleanRecordsCard`；旧 ChangeLog 里「去清理预览恢复」的说明由 `ChangesPage.restoreText` 改指新位置。
- **统一状态**：`ToolOperation.verified / stateKind`；工具页加载、操作结果、更新时间；网络延迟 / DNS / 助手提示；分区未授权与无显示器；设置页全局快捷键注册失败（`CommandPalette.hotKeyFailed`）与登录项失败（`Actions.setLogin` 返回原因）；卸载提示 `UninstallTab.noteKind`。
- **其他**：进程名缓存（`Readers.topProcesses`、`ProcName.appName`）按进程号 + 启动时间核对。
- 截图新增 `clean214-long-*`、`charge214-summary-*`（已加进 `test.sh` 清单）。分区、清理、改动页结构变化会让相关截图变化；面板与实时监控黄金图不应变化。


## 2026-11-14 · 2.15.1（41）安全修复发布

六项修复见 `docs/safety-review-fixes.md`。完整自检 990/0、交互 196/0、截图 156/0；CI 和本机升级完成。助手代码有变，真机在系统重新允许后台项目后恢复，原充电设置保留。发布与哈希回核见 `docs/release-validation-v2.15.1.md`。

## 2026-11-14 · 2.16.0（42）可读性与操作闭环（已随 v2.16.0 发布）

依据《Mac一键优化_PRD_V2.16.0.md》的 N1–N10。规范入口是 `docs/ui-spec-2.16.md`。新文件：`ContrastGate.swift`、`ContrastTests.swift`、`BatteryLevel.swift`、`RecordsHistory.swift`、`SplitZones.swift`、`FooterContext.swift`、`V216Tests.swift`。

### N1 对比度验收不依赖 AX
- `.contrastTarget(id, role)` 在目标背后铺真实透明 `NSView`（与 2.13 `SummaryMarkerView` 同做法），只在 `MOTests.active` 时插入。`ContrastTests.swift` 遍历 NSView 层级找标记，在真实位图里取样：最多亮度档作背景，离背景最远的墨迹 90 分位作前景；透明叠加、选中底、卡片色都按实际像素算。
- 结果三态 `passed / failed / unverified`。缺必测目标、目标被滚动裁掉、截图失败、没测到任何文字都记 `unverified`（`measuredRatio` 为空，不写 0）。汇总写入 `shots/contrast-report.json` 与 `contrast-summary.txt`；`test.sh` 要求「通过数 > 0、失败 0、未验收 0」，否则不放行。
- 必测口径：正文 4.5:1；大字（≥ 18 pt，或 ≥ 14 pt 且 semibold）= 3:1；承载含义的图形 3:1。口径固定在 `ContrastRole`，执行时不能按结果调整。
- 截图阶段新增 `states216-light/dark`（选中、禁用、错误、长名称、低电量、未知）和 `axless216-light/dark`（整树 `accessibilityHidden` + 故意缺 `probe.missing`，必须 `unverified` 且另两段仍测到数值）。`Test.swift` 的 `MOTests.contrast` 已从 AX 版本整体替换；旧的 `contrastSkips` 逻辑删除。
- 截图窗口创建前先置 `MOTests.active = true`，否则第一帧没有布局标记。

### N2 颜色与 N3 低电量
- `BatteryLevel.of` 是电量状态的唯一判断（≤ 10 危险、11–20 注意）；图形 `graphic`、文字 `text`、AppKit `graphicNS` 同一判定。`main.swift` 的 `goodNS / warnNS / badNS` 与 SwiftUI `good / warn / bad` 同源；`TrioIcon.batteryColor` 改走 `BatteryLevel`。
- 低电量标记 `LowBatteryMark`：危险是三角、注意是圆形，旁边有「电量极低 / 电量低」；朗读 `BatterySpeech.label` 含设备名、有效数值和状态，未知/过期不读成 0%，缓存读数注明。未知显示「— · 未取得」，过期主值隐藏、详情保留最近成功值。
- 界面里剩余的系统红/橙（GlowAlert、显示器提示、网络 VPN 提示）改用 `bad / warn` 令牌；`PillButton` 禁用态不再靠 `.opacity(0.5)`，改为浅底 + `DS.text.secondary`（否则半透明文字对比度不达标）。

### N4–N6
- N4：`BatteryView` 关闭提醒时只留总开关和一句说明，阈值、充满、插拔、异常耗电、全屏与外设选项整段不渲染；`BatteryAlerts.permissionNote` 区分未决定 / 拒绝 / 允许，不允许时不显示「已生效」。
- N5：`BTBattery` 逐设备记录 `lastAttemptAt / lastSuccessAt / lastPercent / lastSource`，`BTDisplay` 增加 `freshness`（有效 / 缓存 / 过期 / 未取得）、`reasonKind` 与 `sourceReportedAt`；缓存窗口 = `interval × 2` = 10 分钟。`BTReadingDetail` 是鼠标/键盘都能打开的弹层，按原因给刷新或系统设置入口。
- N6：`fontlint.sh` 增加第二条检查——页面文字不得直接 `.system(size:)`，例外在行尾登记 `// 图标 / 数字 / 动态 / 单位 / 时间 / 令牌`。当前登记例外 16 处。

### N8 记录完整浏览
- `RecordsHistory.entries` 合并 `CleanStore.records` 与 `Uninstaller.records`，按本地日期分组、时间倒序；`RecordsHistoryView` 是「改动与提醒」里「查看全部」打开的独立窗口（`history.list` / `history.close`）。
- 恢复仍走 `CleanRestore` 与卸载原有逻辑：不覆盖同名、改名放回、原目录重建；恢复中同一项禁用，成功后原地更新。不新增清空历史或批量恢复。1000 条样例（700 清理 + 300 卸载）在自检里固定生成。

### N9 分区
- 新偏好 `split.layout.v2`（`SplitLayoutV2`：`schemaVersion`、`displayID`、`columnPercents`、`rowPercentsByColumn`）。旧键不删：旧的 `customRows` 平分读成 `[50, 50]`，新比例只写 v2；旧版回退只看到它能表达的栏宽与是否平分。
- `SplitRows`：上下各 ≥ 20%，默认 50 / 50，拖动吸附 5%（⌥ 不吸附），↑ ↓ 5%（⇧ 1%），输入框只接受 20–80 的整数。拖动只改 `@State live`，松手才保存；Esc 取消。保存失败回到上次成功值并说明。
- `SplitPrefs.resetCustom(uuid)` 只把当前屏幕恢复两栏 50 / 50、关闭上下拆分，仍保持自定义启用；间距和其他屏幕不动。
- `SplitNames` 生成「右侧 1/3」「左侧上方」这类名称，`SplitThumb.image` 画当前屏幕布局并高亮目标区；`SplitZoneTarget` 带布局签名，`place(target:)` 在执行前核对屏幕和签名，布局变了就不执行旧区域。

### N10 底栏
- `FooterContext` 保存当前页对象：`id` 用稳定标识（进程 = 进程号 + 启动时间；工具行 = 应用进程号 + 启动时间或标题；记录 = UUID），`verify` 在执行前再核对对象仍在。`busyID` 防止同一对象重复执行；执行中按钮显示「正在处理…」。
- `BottomBar` 选中对象时显示「名称 · 类型」+ 主操作 + 「更多操作 ⌘K」；无选中回退到 `ContextActions.page` 最多两个；切页清本页选择。⌘K 在对象操作之后仍带当前页面与「前往」分组。
- 实时监控 `MonitorProcesses` 可点选，↑↓ 选择、↵ 执行、Esc 清除；列表刷新后按稳定键找回，找不到就清除并说明「已不在高占用列表中」。工具页 `ToolPage` 同样从行号改为 `selKey`，刷新不会把操作转给同一行的另一个应用。

### 本机验证
`SWIFTFLAGS=-disable-sandbox ./test.sh`（macOS 27.2.1，解锁并加 `caffeinate`）：自检 1063、界面交互 205、截图 175、对比度 72 通过 0 失败 0 未验收、字号 2、页面状态 1，全部 0 失败；基准图差异 ≤ 0.13%，未重拍。回归中发现并修掉 `SplitPrefs.setCustom` 先写栏宽后读旧上下比例的问题（加栏或拖动调宽会静默清掉上下拆分），并更新一条过时的外设朗读断言。代理进程无法注册 WindowServer，GUI 用例只能在本机 Terminal 运行；锁屏会让「测试窗口就绪」前置检查失败，不作为结果。助手源码未变，复用已签名助手 `7fa85c04f483b64d`。详见 `docs/release-validation-v2.16.0.md`。

已发布 [v2.16.0](https://github.com/yostyang/mac-optimizer/releases/tag/v2.16.0)：标签目标提交 `6e0924e`，DMG `Mac-Optimizer-2.16.0.dmg` 6,825,626 字节，SHA-256 `2a7bf76bd80db82a62c52584029c506878fdeae7a5dadfaf3a7053102b91ebd6`，Release 同时提供 `.sha256`。这不是当前最新发布；最新发布是 v2.17.1（46）。本机需要时运行 `./install-local.sh`。

## 2026-11-30 · 2.18.0（47）工作模式与应用默认分区（未发布）

在现有分区上加两件事，不重做自定义比例、1:2:1 的 25/50/25、栏内上下拆分（≥20%）和 ⇧ 拖动。

- **工作模式**：`WorkMode.swift` / `WorkModeView.swift`。只保存用户勾选的窗口（bundle id，没有 bundle id 时用应用名）及其相对所在显示器可用区域的位置和大小，键 `work.layouts.v1`。恢复必须先预览；确认时再核对一次。显示器不在当前排列、窗口放不进现在的可用区域、应用没开、窗口标题对不上或有多个同名窗口、窗口不可移动，都会跳过并写明原因。能放的照放。不启动应用，不退出任何应用。保存、删除、重命名和这次窗口移动各自可以撤销一步。
- **应用默认分区**：`AppZones.swift`。一个应用在一块屏幕上指定一个区（栏 + 整栏 / 上 / 下），键 `split.appZones.v1`。右栏已经上下拆分时，两个应用可以分别放上半区和下半区。2.18 的记录没有 `role` / `joinsStack`，读出来仍是最前面的窗口、不叠放。没打开的应用跳过，不启动。

## 2.34.0（应用净变化与资源排行）

- ProcGrowthTracker 在采样队列按时间窗维护进程和整组的驻留内存。进程身份按 PID 与启动时间判断，应用按外层包路径分组。采样中断超过 15 秒、时间回退或组成员完全更换时重建相应基线。表格列出真实覆盖时长，至少 10 秒才计算变化。
- 两页使用同一份 ProcSnapshot。资源排行只列运行中的普通应用，先筛选再取内存前 15。点击明细按组标识进入监控。监控选中的单进程仍由底栏在操作前验证身份。
- V234Tests 覆盖成员更替、真实时长、进程预热、精确搜索、普通应用筛选、键盘操作和跨页定位。沿用 2 秒详细和 5 秒轻量采样周期，资源排行可见时使用详细采样。

本机验收（2026-12-14）通过 1,391 项逻辑测试、275 项界面交互、185 项截图、82 项对比度和 3 项源码检查。截图首次发现监控页打开会提前滚动，修正后复测通过，并更新浅色、深色两张监控基准图。已安装双架构签名构建 70，充电助手签名与上一版一致，常亮和接显示器状态已回读恢复。

同机短测每段预热 15 秒、采样约 20 秒。面板关闭时，2.33.1 / 2.34.0 的 CPU 为 0.40% / 1.05%，中断唤醒 1.79 / 2.59 次每秒。面板打开时，CPU 为 3.24% / 3.68%，中断唤醒 5.48 / 4.82 次每秒。两版在不同时间测量，系统负载没有固定，结果仅供参考。休眠后的基线重建由模拟采样中断测试覆盖。

## 2.33.1（叠放窗口选中状态）

桌面浮层和分屏页面共用 ZoneRailView。以 ZoneStack.selectedID 判断选中窗口，紫底和白色竖线随前后关系变化，图标不重排。切换条预览见 docs/media/zone-tabs-2.33.1.png。

## 2.33.0（实时监控升级：指标卡联动 + 按应用/进程双视图 + 近 60 秒内存增长追踪）

- **全量候选采样与 60 秒内存增量**：新增 `Monitor/ProcTracker.swift`（`ProcGrowthTracker` / `ProcSample` / `AppProcGroup`），在 `Readers.sampleProcesses` 单次 `proc_listallpids` + `proc_pidinfo` 扫描中收集全量用户进程，复用 `ProcDescribe` 归属与 `ProcIdentity`（PID + 启动时间）防复用；前台维护 60 秒带时间戳滑窗，自动处理新启动进程（「新启动」）、样本不足（「采集中」）与休眠/隐藏超 15 秒空缺重置，零新增权限、不改动充电助手。
- **监控页联动与双视图**：`MonitorSections.swift` / `Dashboard.swift` 支持点击 **CPU / 内存** 核心卡片联动下方排行口径；列表新增「按应用 / 按进程」切换、列表内名称/PID 先筛选再截断、按列排序（CPU / 内存 / 60 秒增长）及应用行点击展开子进程明细（聚合行默认只查看，选中唯一进程经 `ProcIdentity.check` 后提供底栏退出操作）；新增 `V233Tests.swift`（18 项断言）。

## 2.32.1（设计令牌收尾：`IconBadge` 全量令牌化与 `CDS` 动效并入 `DS`）

- 生产代码不再残留硬编码 `IconBadge(size:)` 与 `CDS.` 直接引用；`DS.Icon` 覆盖全部 6 档语义尺寸，`CDS` 仅保留旧测试转发别名。

## 2.32.0（色彩明度与通透度升级：图形/文字双轨色板 + 深色层级扶正）

- **表面提亮与深色扶正**：`Shell/V25Design.swift` 建立深色 `sidebar (#191B28) < window (#1D1F2E) < card (#25283B) < raised (#2D3046)` 正向明度阶梯，浅色窗口提亮为 `#F6F7FB`。
- **高明度图形双轨色与徽章去衰减**：新增 `DS.graphic` / `DS.vivid`，用于 `IconBadge`、`Spark` 与 `Bar`；去除 `IconBadge` 的 `.hierarchical` 半透明衰减并将底色升至 `20% / 26%`；新增 `V232Tests.swift`（4 项断言）。

## 2.31.0（图标体系全面统一：原生分层轻透风 + DS.Icon 令牌）

- **4 档图标尺寸与轻透分层徽章**：`Shell/V25Design.swift` 新增 `DS.Icon`（`inline 14 / nav 16 / badge 24 / hero 32`）与 `AppBrandIcon`；`IconBadge` 升级为 14% 轻透色底 + 细描边 + `.hierarchical` 分层符号。
- **侧栏与符号校准**：侧栏左上角改用真实 `AppIcon`，侧栏项支持未选中线框 → 选中 `.fill` 实心；校准 `waveform.path.ecg`、`lock.shield`、`sparkles` 与进程占位 `app.dashed`；新增 `V231Tests.swift`（5 项断言）。

## 2.30.0（分流优化运维闭环与菜单栏直达入口）

- **分流优化运维能力**：`Network/SplitNet.swift` 新增守护日志定位、备份文件数统计与自定义配置一键恢复默认（`splitnet.log` / `splitnet.profile.reset`）。
- **菜单栏面板直达**：`Monitor/V28Panel.swift` 在面板设置菜单加入「国内直连分流优化…」入口，直达网络页第 4 标签。

## 2.29.0（网络页新增「分流优化（split-net）」一键国内直连与海外加速）

- **内置资源与脚本**：将 `split-net`（v1.1.0）Mac 脚本、chnroutes2 国内 IPv4 网段表与 `profile.json` 打包进 `Resources/split-net/` 并由 `build.sh` 复制到 `Contents/Resources/split-net/`（支持 `SPLIT_NET_PROFILE` 覆盖路径，不修改充电助手源码）。
- **免权限探测 + 管理员一键应用/卸载**：新增 `Network/SplitNet.swift`（`SplitNetProfile` / `SplitNetStatus` / `SplitNetService` / `SplitNetStore` / `SplitNetTab`），接入 `NetworkPage` 第 4 标签（`net.tab.3`）、`AppEnvironment` 与 `CmdIndex` 全局搜索，并新增 `V229Tests.swift`（14 项断言）。

## 2.28.0（网络诊断页升级与全应用 PageScaffold 100% 统一）

- **网络诊断页升级**：`Network/NetView.swift`（`NetworkPage`）升级为 `PageScaffold(spacing: 14, padding: 20)` + `PageHeader`，详情弹窗隐藏滚动条。
- **清理旧容器**：移除 `Shell/main.swift` 中已无任何引用的 `PageScroll` 与 `PageScrollContentHeightKey`，全应用主页面实现 100% 统一骨架。

## 2.27.0（清理预览页原生分组与显示器页固定顶栏）

- **清理预览页原生分组**：`Clean/Clean.swift`（`CleanPage`）升级为 `PageHeader` + `InsetGroup` + `StatusPill` + `Hairline()`，收紧边距为 `20pt`，完整保留所有扫描、白名单与可访问性标识。
- **显示器页固定顶栏**：`Devices/DisplayView.swift` 由 `PageScroll` 升级为 `PageScaffold(padding: 20)`，将「桌面分区」入口归位至顶栏操作区，保持显示器选择器与标签固定不滚走。

## 2.26.0（改动与提醒页原生分组统一与工作场景状态反馈）

- **改动与提醒页原生分组统一**：`Records/Changes.swift`（`ChangesPage`）与 `Clean/CleanFooter.swift`（`CleanRecordsCard`）统一升级为 `PageHeader` + `InsetGroup` + `SettingRow` + `StatusPill`，完整保留 `v19.alertsOn`、`v22.notificationPermission`、`changes.clean`、`changes.restore` 等可访问性标识。
- **工作场景实时反馈**：`Shell/WorkScenes.swift`（`WorkScenesStrip`）切换场景后直接显示当前生效摘要与对应主题色。

## 2.25.0（设置页全量原生分组统一与菜单栏工作场景子菜单）

- **设置页原生分组统一**：`Shell/V25Shell.swift` 将 `SettingsPage` 全部区块统一重构为 `InsetGroup` + `SettingRow`（全局快捷键、菜单栏与面板、启动与常驻模式、诊断规则、侧栏工具、关于），移除旧的 `row(...)` 辅助函数，完整保留所有 `.accessibilityIdentifier`。
- **菜单栏面板工作场景子菜单**：`Monitor/V28Panel.swift` 在面板头部设置菜单中新增「一键工作场景」子菜单，支持一键切换三大场景及撤销上次切换，不影响默认面板高度。

## 2.24.0（原生设置分组、诊断规则编辑器、监控健康脉冲条与一键工作场景）

- **原生设置分组与诊断规则编辑器**：`Shell/V25Design.swift` 新增 `InsetGroup` / `SettingRow`；`Shell/DiagnosticRules.swift` 新增 `@MainActor DiagnosticRulesStore`；`Shell/V25Shell.swift` 设置页接入高内存阈值（0.5–16.0 GB，步进 0.5 GB）与忽略应用名单可视化增删及一键重置。
- **监控健康脉冲条**：`Monitor/MonitorSections.swift` 的 `MonitorVerdict` 升级为 `ScoreRing(size: 38)` 实时健康分环 + 行内「立即刷新」按钮。
- **一键工作场景**：新增 `Shell/WorkScenes.swift`（`WorkSceneID` / `WorkSceneStore` / `WorkScenesStrip`），提供「外接带鱼屏办公」「外出离电续航」「会议专注模式」与一步撤销，接入 `Overview`（升级为 `PageScaffold`）与 `CmdIndex` 全局命令搜索，同时注入 `AppEnvironment`。
- **自检**：新增 `V224Tests.swift`（19 项断言），全仓库在 `-strict-concurrency=complete` 下 0 错误 0 告警，未改动充电助手源码。

## 2.22.0（AppEnvironment 单例收敛与全仓库 Swift 6 严格并发）

- **依赖容器收敛**：新增 `Shell/AppEnvironment.swift`，集中汇聚 29 个核心状态对象（`AppEnvironment.live` 注入 `RootView`，支持测试按需替换独立实例）；同时提供 `AtomicFlag`、`LockedBox` 与 `onMainActor` 并发原语。
- **全仓库 `-strict-concurrency=complete` 零告警**：
  - 全量 UI/控制器 `ObservableObject`（Clean / Records / Network / Devices / Monitor / Split / Shell）与测试套统一标注 `@MainActor`；
  - 消除跨线程可变捕获数据竞争（`CleanStore.cancelled`、`NetDiag`、`NetCard`、`SpeedTest24`、`NetInfo`、`BTBattery`、`DisplayManager`、`EnergyTracker`、`Monitor` 等），`AudioDevices` / `Mic` 属性地址改为计算属性消除可变全局状态；
  - `build.sh` 主程序编译与 `Package.swift` 默认开启 `-strict-concurrency=complete`（**未改动 `ChargeHelper` / `ChargeCore` / `DNSCore` 编译参数与源码**，助手签名哈希保持不变）。
- **自检**：新增 `V222Tests.swift`（6 项断言），全仓库生产与测试包均在 `-strict-concurrency=complete` 下达成 **0 错误 0 告警**。

## 2.21.0（模块归位、大文件拆分与构建/Lint 提速）

- **模块归位与大文件拆分（纯结构整理，不改业务逻辑与充电助手源码）**：
  - `Split/WorkModeView.swift`（原 927 行）拆分为 `Split/WorkController.swift`（状态机）与 `Split/WorkModeView.swift`（视图）。
  - `Records/V24.swift`（原 714 行）按领域拆分为 `Network/AppTraffic.swift`、`Network/NetworkQuality.swift` 与 `Clean/Uninstaller.swift`，移除 `Records/V24.swift`。
  - `Split/V213.swift` 拆分为 `Shell/PageScaffold.swift`（页面骨架、LayoutGate、上下文动作）与 `Monitor/MonitorSections.swift`（面板偏好与监控分区），移除 `Split/V213.swift`。
  - `Records/V292.swift` 归位为 `Devices/ChargeHelperUpgrade.swift`。
  - `Devices/AudioDevices.swift` 中的全局热键注册中心拆出为 `Shell/HotKeyCenter.swift`。
- **构建与 Lint 提速**：
  - `build.sh` 新增 `DEV_FAST=1` 开发模式（仅本机架构 + `-Onone` + 跳过 DMG），大幅缩短日常迭代编译耗时；默认及发布编译仍保持双架构通用 `-O`。
  - `statelint.sh` 改为自动扫描 `Sources/MacOptimizer/` 下全部 Swift 文件（仅保留 3 个已登记的旧卡片/行内文案排除项），新增页面自动纳入检查。

## 2.20.0（诊断规则外部化、死代码清理与根目录整理）

- **诊断规则外部化**：新增 `Shell/DiagnosticRules.swift`（`DiagnosticConfig` / `DiagnosticRules`，键 `diagnostic.rules.v1`），统一浏览器关键词、VPN 客户端关键词、高内存阈值、虚拟机宿主机 bundle ID 与用户自定义忽略名单；`main.swift`、`NetView.swift`、`Network.swift` 统一复用 `DiagnosticRules`，移除硬编码的 `"Grok"`、`"工作"` 豁免与 `"鹊桥VPN"` 控制台进程查杀逻辑。
- **死代码清理与隔离**：移除已废弃的 `SpeedTester` / `SpeedCard`（`Network/SpeedTraffic.swift`，保留 `SpeedCalc` 供旧单测）；将 Keychron 4 个一次性诊断 CLI 参数与 `KeychronBLE` 收入 `#if MO_TESTS`，不再编入正式发布包；抽取 `PowerAssertions.hasCurrentProcessAssertion` 消除 `Monitor.swift` 与 `V16.swift` 中重复的 `IOPMCopyAssertionsByProcess` 代码。
- **仓库根目录整理**：将根目录 16 份 `发布说明-*.md` 归档至 `docs/releases/`，同步更新 `CHANGELOG.md` 引用。
- **自检**：新增 `V220Tests.swift`（13 项）。未改动充电助手源码，助手签名哈希保持不变。

## 2.19.5（性能止血与并发/进程加固）

- **叠放图标条低占用**：`ZoneTabWatch` 改为按需启停全局 `CGEvent` 鼠标监听（`setPointerTracking(enabled:)`），无叠放区时完全休眠；事件回调已在主 RunLoop 上时直接调用 `notePointer`，不再每帧额外 `DispatchQueue.main.async`。
- **指针热路径缓存**：`WorkController.notePointer` 在无叠放区且浮层未显示时立即返回；`refreshObservedTabs()` 缓存当前屏幕分区与 `DockAutoHide.hidesOnLeft`，指针移动不再每像素重算布局或反复读取 `com.apple.dock` 偏好。
- **图标与浮层复用**：`ZoneAppIcon` 按 `appKey` 缓存应用图标（上限 128）；`ZoneTabOverlay` 通过轻量 `ZoneRailModel` 更新已有 `NSHostingView`，避免仅切换高亮时重建整棵视图树。
- **消除后台 `DispatchQueue.main.sync`**：`DisplayManager`（`setProfile` / `setDDC`）改用 `stateLock` 无阻塞核对 `epoch` / 显示器连接状态 / DDC 令牌；`EnergyTracker.save()` 改为非阻塞异步快照写盘。未改动 `ChargeCore` / `ChargeHelper`，助手签名哈希保持不变。
- **统一子进程读取**：`RealBTSource.classic()` 改走 `ProcessRunner.run(..., timeout: 5)`；`SpeedTest24` 改为 `readabilityHandler` 持续排空输出（上限 `ProcessRunner.outputLimit`），且 `cancel()` 立即回到 `.idle` 而不再误落 `.failed`。
- **自检**：新增 `V2195Tests.swift`（9 项）；`fontlint.sh`、`statelint.sh`、`safety-tests.sh`（52/0）均通过。真机需补跑 `SWIFTFLAGS=-disable-sandbox ./test.sh` 与 `./measure.sh`。

## 2.19.4（点图标时同时激活应用）

- **点击**：`ZoneFrontSequence.bring` 先 `ZoneAppActivating.activate`，再 `ZoneWindowRaising.raise`。`SystemWorkWindows.activate` 只对已经在跑的 pid 调用 `NSRunningApplication.activate`，并设置 AX frontmost；找不到进程就返回 false，不会启动。`raise` 在 AXRaise 之后把该窗口标成 main / focused。窗口元素不在了才返回 false，不拿 AXRaise 的状态码当失败。
- 微信和 QQ 会接受 AXRaise，但应用不在前面时窗口仍留在当前应用后面。Chrome、Edge、WPS 只 raise 就会换到前面。点另一枚图标再走一遍同样的激活和 raise。
- 图标条几何、`showDelay` 0、`hideDelay` 0.45、左侧程序坞 16pt、非激活浮层和滑出动画都没改。确认分区时仍只 raise，不会把每个区的应用挨个激活。

## 2.19.3（图标条居中，并且一次就能唤出）

- **位置**：`ZoneRailLayout.rail` 按图标个数算出高度，在格子左缘垂直居中。会压到红黄绿按钮时只下移到按钮下沿。点击和高亮变化不改这个矩形；窗口个数变了才按新高度再居中一次。浮层在矩形没变时只换内容，不再做位移动画。
- **唤出**：热区宽 44pt，高等于整条格子。`showDelay` 为 0。指针从热区外划到另一边、采样点没落在热区里，也算经过。鼠标移动用只听不拦的 `CGEvent` 钩，避免全局 `mouseMoved` 漏掉快速移动。程序坞藏在左边时，最左一格仍内收 16pt，热区宽度不变。

## 2.19.2（左侧自动隐藏的图标条）

- **位置**：`ZoneRail.swift`、`ZoneTabBar.swift`。竖排贴在区的左缘，并从红黄绿按钮下面开始，不盖住关闭、最小化、缩放。图标 24pt，可点区域 36pt。
- **出现**：仍只在两扇及以上窗口占住同一个格子时准备（2.19.1 的 75% 规则）。平时藏着。指针进入左缘约 0.15 秒后滑出，离开热区和条本身约 0.5 秒后藏回。程序坞 `autohide` 且 `orientation` 为 `left` 时，最左一格的热区再往里 16pt。其他区的热区贴着自己的左缘。
- **顺序**：第一次看见的顺序保留，新窗口加在末尾。不按前后关系重排。高亮是当前最前面的那一扇。点一下仍只 `raise`。
- 预览不把桌面图标条抬起来。`work.layouts.v1` 与 `split.appZones.v1` 没改。

## 2.19.1（已经叠在同一个区里时，切换条自己准备好）

- **占住哪个格子**：`ZoneOccupancy.swift`。用这块屏幕当前的 `zones`（带鱼屏默认仍是 1:2:1，自定义比例和上下拆分走同一份）。窗口和格子都要有至少 75% 的面积落在交集里，才算占住这个格子。只擦到边上、或两扇窗口彼此重叠但没有占住同一个格子，不出标签。窗口中心在哪块屏幕，就只用那块屏幕的格子。
- **底部标签**：算出来至少两扇窗口时，走原来的 `ZoneTabOverlay`。点一下仍然只 `raise`，不改位置，不启动，不退出。预览（`stageZones`）不把浮层抬起来。确认叠放、工作模式恢复、⇧ 拖动或 ⌘K 归位之后会按落点再算一次。没有 `joinsStack` 的旧指定仍是一区一窗。
- **何时重算**：不设周期定时器。已有辅助功能权限时，监听各应用的窗口创建、移动和改变大小，再加鼠标松开和应用切换；连续通知合并成安静 0.45 秒后的一次窗口列表读取。测试里不启动这个监听。
- `work.layouts.v1` 与 `split.appZones.v1` 的读写格式没有改。

## 2.19（叠放、侧栏、目录）

- **窗口角色与叠放**：`ZoneStack.swift`、`ZoneTabBar.swift`。同一应用可以按最前面的窗口、第 n 扇或窗口标题分别指定。把另一扇窗口放进已经有窗口的区时，这些指定的 `joinsStack` 变为 true，计划把它们放到同一个矩形。三扇及以上都支持。区底部的标签只把对应窗口提到前面（辅助功能 raise），不改其他人的位置，不启动、不退出。没有 `joinsStack` 的旧指定仍是一区一窗。带鱼屏模板仍是 1:2:1（25/50/25）。⇧ 拖动和右栏上下拆分没有改。
- **侧栏**：`SidebarTools.swift`，键 `sidebar.tools.v1`。收藏出现在顶部，排序只在原来的分组里。设置不能收藏，也不能挪走。空设置时分组、顺序和 ⌘1–9 与 `navPages` 一致。
- **目录**：生产代码在 `Sources/MacOptimizer/`，测试在 `Sources/MacOptimizerTests/`，助手入口在 `Sources/ChargeHelper/`，`icon.swift` 与 `MeasureWindows.swift` 在 `Sources/Tools/`。仍是一次 `swiftc` 编成一个模块，所以没有改访问级别。`safety-tests.sh`、`fontlint.sh`、`statelint.sh`、`measure.sh` 按文件名查找，不再假设源码在仓库根目录。
- 搜索「工作模式」会打开预览，不会直接移动。分区页用 `PageScaffold`：标题在摘要里，模板、工作模式和默认分区在下面滚动。
- 新界面字符串中英都有（`L`，测试可强制语言）。截图 `work218-light/dark` 与 `work218-en-light/dark`。
- 自检在 `WorkModeTests`。真机的界面交互、离屏截图和实际窗口移动要在用户的 Mac 上跑 `SWIFTFLAGS=-disable-sandbox ./test.sh`。本环境不是 Mac，没有编译、没有安装。
