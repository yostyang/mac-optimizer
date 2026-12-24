// swift-tools-version: 5.9
// 2.19：用 SwiftPM 描述主程序模块。正式编译、测试、安装、发布仍走 build.sh / test.sh / install-local.sh / release.sh。
// 助手和两个独立小工具继续由这些脚本单独 swiftc，因为它们和主程序共用源文件、不能拆成另一个模块而不改可见性。
import PackageDescription

let package = Package(
    name: "MacOptimizer",
    platforms: [.macOS(.v13)],
    products: [
        .executable(name: "MacOptimizer", targets: ["MacOptimizer"]),
    ],
    targets: [
        .executableTarget(
            name: "MacOptimizer",
            path: "Sources/MacOptimizer",
            swiftSettings: [
                .unsafeFlags(["-strict-concurrency=complete", "-warnings-as-errors"]),
            ]
        ),
    ]
)
