# Mac 一键优化

- 用 `DEV_FAST=1 MOTEST=1 ./build.sh` 快速编译。跑 `./test.sh` 做真机验收时保持屏幕解锁，脚本会退出当前实例并恢复常亮与接显示器模式。截图变化先对照再更新对应的 `goldens/`。
- 以 `Info.plist` 查代码版本，以签名包查已安装版本，以 GitHub Releases 查发布状态。需要发布或重拍宣传素材时看 [README](README.md)，验收结果看 `build-test/summary.txt`。
- 充电助手的签名变化会影响 macOS 的后台授权。涉及助手源码、服务配置或签名时，先确认升级路径，再更新输入指纹并做真机升级验证。
- 改界面时先复用 [DS](Sources/MacOptimizer/Shell/V25Design.swift) 和 [页面骨架](Sources/MacOptimizer/Shell/PageScaffold.swift)。新增标识沿用页面命名，变更既有标识时同步核对界面测试。
- 按功能与影响面查 [文档索引和检查证据](docs/engineering-context-audit.md)。[HANDOFF](HANDOFF.md) 记录历史决策，待办见 [BACKLOG](docs/BACKLOG.md)。
- 缺失读数要保留未知状态。涉及清理、退出或设备设置时，尊重明确范围，回读确认后再报告成功。硬件能力和授权以实机证据为准。
