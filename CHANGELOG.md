# 更新记录

更早的版本说明在 `docs/releases/发布说明-*.md`。

## 2.33.1（69）

- 分区叠放时，当前窗口用紫色底和白色竖线标识。浅色和深色模式下都能辨认，切换时图标保持原位。
- 图标的整个 36 × 36 pt 区域都可点击，并向辅助功能提供选中状态。

## 2.33.0（68）

- 点击 CPU 或内存卡片，联动下方排行。可按应用或进程查看，也可展开应用查看子进程。
- 支持按名称或 PID 筛选、按列排序，查看近 60 秒的内存变化。

## 2.32.1（67）

设计令牌最终收尾：全量 `IconBadge` 尺寸令牌化与 `CDS` 动效常量并入 `DS`。

- **零硬编码图标尺寸**：补齐 `DS.Icon.compact (18)` 与 `DS.Icon.panel (20)`，将 `Dashboard.swift`、`V28Panel.swift`、`V25Shell.swift`、`main.swift` 中最后 6 处硬编码 `IconBadge(size:)` 全部替换为 `DS.Icon` 令牌。
- **`CDS` 动效并入 `DS`**：将 `motionMicro / motionSettle / pressScale / breathe / pulse` 并入 `DS`（`CDSDesign.swift` 仅保留旧测试转发别名），生产视图不再直接引用 `CDS`。

## 2.32.0（65）

全应用色彩明度与通透度提升（图形/文字双轨色板 + 深色表面层级扶正 + 徽章去衰减）。

- **表面提亮与深色层级扶正**：`Shell/V25Design.swift` 浅色表面升级为通透冷白（`#F6F7FB` 窗口 + `#FFFFFF` 卡片）；深色模式告别过黑表面并修正层级倒置，建立 `sidebar (#191B28) < window (#1D1F2E) < card (#25283B) < raised (#2D3046)` 正向明度阶梯。
- **图形/文字双轨提亮与徽章去衰减**：新增 `DS.graphic` / `DS.vivid` 高明度图形色（专供 `IconBadge`、`Spark` 曲线与 `Bar` 进度条，明度提升 35%–50%）；移除 `IconBadge` 的 `.hierarchical` 半透明衰减并将色底提升至 20%（浅）/ 26%（深），同时文字承载色继续 100% 满足 WCAG AA ≥ 4.5:1 对比度门禁。
- **验证**：新增 `V232Tests.swift`（4 项明度阶梯断言），未改动充电助手源码。

## 2.31.0（64）

图标体系全面统一（原生分层轻透风 + 4 档规范尺寸 + 真实 AppIcon 品牌标）。

- **设计令牌与轻透分层徽章**：`Shell/V25Design.swift` 新增 `DS.Icon` 4 档语义尺寸（`inline 14 / nav 16 / badge 24 / hero 32`）；`IconBadge` 升级为「14% 轻透色底 + 细描边 + `.hierarchical` 分层实色符号」（选中态自动切为纯白高对比），`SettingRow` 与 `EmptyState` 统一采用规范尺寸。
- **品牌标与侧栏符号校准**：新增 `AppBrandIcon`，侧栏左上角改用真实 `AppIcon` 与 Dock 保持一致；侧栏启用 `.hierarchical` 与「未选中线框 → 选中 `.fill` 实心」状态切换；校准 `waveform.path.ecg`、`lock.shield`、`sparkles` 与进程占位 `app.dashed`，消除风格混搭与语义撞车。
- **验证**：新增 `V231Tests.swift`（5 项断言），全仓库 `-strict-concurrency=complete` 0 错误 0 告警，未改动充电助手源码。

## 2.30.0（62）

分流优化运维闭环与菜单栏直达入口。

- **分流优化运维能力补齐**：`Network/SplitNet.swift` 新增守护日志（`/Library/Logs/split-net.log`）一键在 Finder 定位、备份目录文件计数展示，以及自定义 `profile.json` 一键「恢复默认配置」。
- **菜单栏面板直达**：`Monitor/V28Panel.swift` 在菜单栏面板设置菜单加入「国内直连分流优化…」快捷入口，不增加默认面板高度。
- **验证**：`V229Tests.swift` 补充备份计数与自定义配置重置断言，全程未改动充电助手源码。

## 2.29.0（61）

网络页新增「分流优化（split-net）」一键国内直连与海外加速。

- **国内直连与海外加速（split-net 1.1.0）**：在「网络诊断 › 分流优化」标签与全局命令面板（`⌥Space` 搜「分流」）集成国内 IPv4 直连路由（chnroutes2）、阿里 DNS（`223.5.5.5 / 223.6.6.6`）与防污染海外 Hosts（ChatGPT、Muse/Meta AI、Discord、Google/Gemini、X/Twitter）。
- **免权限状态探测 + 管理员一键应用/卸载**：打开标签页即只读检测后台守护（`local.split-net`）、国内探测路由（`223.5.5.5`）、托管 Hosts 条目数与 Wi-Fi DNS；点击「一键应用优化」或「一键卸载还原」时弹出系统管理员授权，自动备份/恢复原 hosts 与 DNS 并写入改动记录；支持导出可自定义编辑的 `profile.json` 副本，不破坏应用签名。
- **工程与验证**：新增 `Network/SplitNet.swift` 与 `V229Tests.swift`（14 项断言），打包 `Resources/split-net/` 至 App 资源目录，全程未改动充电助手源码。

## 2.28.0（60）

全应用主页面 100% 统一 `PageScaffold` 骨架并清理旧 `PageScroll`。

- **网络诊断页升级**：`Network/NetView.swift`（`NetworkPage`）升级为 `PageScaffold(spacing: 14, padding: 20)` + `PageHeader`，标签切换与「开始诊断」按钮固定在顶部；同时隐藏诊断详情弹窗的滚动条。
- **清理旧容器**：移除已无任何调用的旧 `PageScroll` 与 `PageScrollContentHeightKey`（`Shell/main.swift`），全应用所有主页面 100% 统一为 `PageScaffold` 顶部固定 + 局部无滚动条滚动。
- **零改动特权助手**：全程未改动充电助手源码，升级无需重新授权。

## 2.27.0（59）

清理预览页原生分组升级与显示器页固定顶栏重构。

- **清理预览页原生分组**：`Clean/Clean.swift`（`CleanPage`）升级为 `PageHeader` + `InsetGroup` + `StatusPill` 布局，清理清单与白名单加入原生分隔线与分类胶囊，收紧页面边距并完整保留所有扫描、白名单与可访问性标识。
- **显示器页固定顶栏**：`Devices/DisplayView.swift` 由 `PageScroll` 升级为 `PageScaffold(padding: 20)`，标题、显示器切换器、标签与刷新按钮固定在顶部不随内容滚走；将「桌面分区」快捷入口归位至顶栏操作区。
- **零改动特权助手**：全程未改动充电助手源码，升级无需重新授权。

## 2.26.0（58）

改动与提醒页原生分组统一与工作场景状态反馈优化。

- **改动与提醒页原生分组统一**：将 `Records/Changes.swift`（`ChangesPage`）与 `Clean/CleanFooter.swift`（`CleanRecordsCard`）统一升级为 `PageHeader` + `InsetGroup` + `SettingRow` + `StatusPill` 布局，收紧顶部边距并合并充电助手状态徽章，完整保留所有恢复与可访问性标识。
- **工作场景状态反馈**：`Shell/WorkScenes.swift`（`WorkScenesStrip`）在切换场景后直接展示当前生效的场景摘要与主题色提示，便于确认并随时一键撤销。
- **零改动特权助手**：全程未改动充电助手源码，升级无需重新授权。

## 2.25.0（57）

设置页全量原生分组统一与菜单栏工作场景直达。

- **设置页原生分组统一**：将「设置」页全部区块统一重构为 macOS 原生风格 `InsetGroup` + `SettingRow` 分组（全局快捷键、菜单栏与面板、启动与常驻模式、诊断规则、侧栏工具、关于），移除旧的混合卡片布局并保留全部可访问性标识。
- **菜单栏面板工作场景子菜单**：在菜单栏面板右上角菜单新增「一键工作场景」子菜单，不增加默认面板高度，支持直接切换「外接带鱼屏办公 / 外出离电续航 / 会议专注模式」及「撤销上次场景切换」。
- **零改动特权助手**：全程未改动充电助手源码，升级无需重新授权。

## 2.24.0（56）

界面体验升级：原生设置分组组件、诊断规则可视化编辑、监控健康脉冲条与一键工作场景。

- **原生设置分组与诊断规则编辑器**：在 `Shell/V25Design.swift` 新增 macOS 原生风格 `InsetGroup` / `SettingRow` 组件；在 `Shell/DiagnosticRules.swift` 新增 `DiagnosticRulesStore`，在「设置」页可直接按 0.5 GB 步进调整高内存告警阈值并可视化增删忽略应用名单，支持一键恢复默认。
- **监控健康脉冲条**：升级 `MonitorVerdict`（`Monitor/MonitorSections.swift`），新增 `ScoreRing` 实时健康分环与行内「立即刷新」按钮，摘要信息与操作一屏直达。
- **一键工作场景**：新增 `Shell/WorkScenes.swift`（`WorkSceneStore` + `WorkScenesStrip`），在总览页（升级为 `PageScaffold`）与全局命令面板（`⌥Space` / 搜索框）提供「外接带鱼屏办公」「外出离电续航」「会议专注模式」一键切换与一步撤销；仅联动本应用开关（常亮、接显示器模式、充电上限、系统提醒），不启动也不退出第三方应用。
- **工程与测试**：新增 `V224Tests.swift`（19 项断言），全仓库在 `-strict-concurrency=complete` 下 0 错误 0 告警；未改动充电助手源码，升级无需重新授权。

## 2.22.0（55）

引入统一应用环境容器并完成全仓库 Swift 6 严格并发零告警迁移。

- **依赖容器**：新增 `Shell/AppEnvironment.swift`，汇聚 29 个核心状态对象并注入 `RootView`，支持测试按需替换独立实例；补充 `AtomicFlag`、`LockedBox` 与兼容 RunLoop 的 `onMainActor` 原语。
- **严格并发**：全仓库生产代码与 33 个测试套在 `-strict-concurrency=complete` 下达成 **0 错误 0 告警**（原 634 条告警全部清零）；`build.sh` 与 `Package.swift` 默认开启严格并发检查。未改动充电助手源码与编译参数。
- **验证**：新增 `V222Tests.swift`，真机 `./test.sh` 全量通过（`selftest` 1,315/0、`uitest` 267/0、`snapshot` 185/0、`contrast` 82/0/0）。

## 2.21.0（54）

模块归位、大文件拆分与构建/Lint 提速（纯结构整理，不改业务逻辑）。

- **大文件拆分与归位**：拆出 `Split/WorkController.swift`、`Network/AppTraffic.swift`、`Network/NetworkQuality.swift`、`Clean/Uninstaller.swift`、`Shell/PageScaffold.swift`、`Monitor/MonitorSections.swift`、`Shell/HotKeyCenter.swift` 与 `Devices/ChargeHelperUpgrade.swift`。
- **工程提速**：`build.sh` 新增 `DEV_FAST=1` 单架构 `-Onone` 快速编译模式；`statelint.sh` 升级为目录自动发现，新增页面自动纳入检查。

## 2.20.0（53）

诊断规则外部化、死代码清理与根目录整理。

- **规则外部化**：新增 `Shell/DiagnosticRules.swift`（`diagnostic.rules.v1`），统一浏览器、VPN、高内存阈值、虚拟机宿主机与用户自定义忽略名单，移除个人环境硬编码。
- **清理与归档**：移除已废弃的 `SpeedTester`/`SpeedCard`，将 Keychron 一次性诊断 CLI 隔离至 `#if MO_TESTS`，合并重复的电源断言查询，并将根目录 16 份 `发布说明-*.md` 归档至 `docs/releases/`。

## 2.19.5（52）

性能止血与并发/进程加固。

- **叠放图标条低占用**：`ZoneTabWatch` 改为仅在存在叠放分区时启用全局 `CGEvent` 鼠标钩子，无叠放区时休眠；`WorkController.notePointer` 缓存分区与 Dock 偏好；`ZoneAppIcon` 增加缓存，`ZoneTabOverlay` 复用 `NSHostingView`。
- **并发与进程加固**：消除 `DisplayManager` 与 `EnergyTracker` 中残留的 `DispatchQueue.main.sync`；`RealBTSource.classic()` 统一走 `ProcessRunner`；`SpeedTest24` 改用 `readabilityHandler` 持续排空输出且取消时回到 `.idle`。

## 2.19.4

点左侧图标时，除了把那一扇窗口提到前面，还会激活它所在的、已经打开的应用。营销版本为 2.19.4，构建号仍是 50。

- **点击**：Chrome、Edge、WPS 这一类应用，只做辅助功能的 raise 就会换到前面。微信和 QQ 会接受这个动作，但应用不在前面时，窗口仍留在后面。现在先激活那个已经在运行的应用，再 raise 指定的那一扇，并把它标成主窗口。不会因此启动或退出任何应用。
- 图标条的位置、第一次划过就出现、离开后再藏、以及程序坞在左边时让出的 16pt，都和 2.19.3 一样。点击仍不移动这条，也不重排图标。

## 2.19.3

左侧图标条固定在格子左缘的垂直正中，并且第一次把指针移过去就会出现。营销版本为 2.19.3，构建号仍是 50。

- **位置**：图标条按窗口个数垂直居中。会盖住关闭、最小化、缩放按钮时，只下移到刚好避开，然后停住。点击、或者前面的窗口换了，都不挪动这条，也不重排图标。窗口个数变了才按新高度重新居中一次。
- **出现**：热区铺满格子的整条左缘，大约 44pt 宽。指针划过一次就出现，不用反复蹭。离开热区和图标条之后再藏起来。程序坞自动隐藏在左边时，最左一格仍往里让 16pt，热区本身仍然够宽。

## 2.19.2

叠放窗口的切换条从区的底边挪到左缘，改成竖排应用图标，平时藏着。营销版本为 2.19.2，构建号仍是 50。

- **左侧图标**：两个或更多窗口占住同一个格子时，左缘准备一条竖排图标。平时不显示。指针移到这个区的左缘才滑出来，离开后再藏起来。图标约 24pt，可点区域约 36pt。点一下只把那一扇窗口提到前面。
- 图标顺序按第一次看见的先后，新窗口加在末尾，不跟着谁在前面重排。高亮标出当前最前面的窗口。图标条从关闭、最小化、缩放按钮下面开始，不盖住它们。程序坞自动隐藏在屏幕左边时，最左一格的热区再往里让一点。
- 什么时候准备这条图标，仍用 2.19.1 的格子判断。不移动、不启动、不退出。`work.layouts.v1` 和没有 `joinsStack` 的旧指定不变。

## 2.19.1

两个或更多窗口已经在同一个分区格子里时，底部标签会自己出现。营销版本为 2.19.1，构建号仍是 50（与已发布的 2.19.0 相同，发布脚本才会加一）。

- **自动标签**：不用先在「应用默认分区」里指定，也不必点「应用到这些窗口」。窗口已经落在当前布局的同一个格子里（例如带鱼屏右侧 1/4 上方，或这块屏幕自己的自定义格子）就显示和 2.19 一样的底部标签。点一下只把那一扇窗口提到前面。
- 工作模式恢复、按住 ⇧ 拖进分区、或自己把窗口移进同一个格子，都会按现在的位置重新判断。预览本身不把桌面标签条抬起来。只盖住格子一角、或两扇窗口彼此稍有重叠但并不占住同一个格子，不出标签。
- 不为此移动、启动或退出任何应用。`work.layouts.v1` 和 `split.appZones.v1` 的含义不变：没有 `joinsStack` 的旧指定仍是一区一窗。

## 2.19.0（49）

同一个区可以叠放多扇窗口，侧栏工具可以收藏和排序。尚未发布，也没有打 tag。

- **叠放**：把三扇及以上的窗口放进同一个区。它们用同一块矩形，区底部有标签，点一下把对应窗口提到前面。同一应用的其他窗口可以按标题或顺序单独指定。没有勾选叠放的旧指定仍是一区一窗。
- **侧栏**：工具可以收藏，收藏出现在顶部；上下移动只发生在原来的分组里。没有收藏、也没有改过顺序时，侧栏和 ⌘1–9 与 2.18 相同。
- **工程**：源码按目录拆到 `Sources/`，并增加 `Package.swift`。`build.sh`、`test.sh`、`install-local.sh`、`release.sh` 仍是编译、测试和发布的入口。
- 工作模式仍用 `work.layouts.v1`，应用默认分区仍用 `split.appZones.v1`。不会启动没打开的应用，也不会退出任何应用。带鱼屏默认仍是 1:2:1（25/50/25）。

## 2.18.0（48）

桌面分区增加工作模式和应用默认分区。已发布为 `v2.18.0`。

- **工作模式**：把当前选中窗口的位置和大小存成一个名字。恢复前先看预览。显示器排列或应用变了，仍然放得下的窗口会恢复，每一项跳过都写明原因。这次移动可以撤销。不会启动没打开的应用，也不会退出任何应用。
- **应用默认分区**：把一个常用应用指定到一个区。浏览器可以放左侧或中间，微信可以放右侧。右栏已经分成上下时，两个应用可以分别放上半区和下半区。同一个区只放一个窗口，不会把三个及以上的窗口叠在同一个区里。
- **Keychron**：介绍页改为 2.17.1 的结论。这台 K3 Pro（K3P-H3，CKBT51 1.3.2）的 HID 报告是死值；同一读数 24 小时不变显示「未取得」，并提示按 Fn+B。没有改成实时百分比。

## 2.17.1（46）

见 `docs/releases/发布说明-2.17.1.md`。Keychron 自报电量加陈旧检测。
