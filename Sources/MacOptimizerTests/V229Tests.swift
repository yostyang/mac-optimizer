import Foundation

@MainActor
enum V229Tests {
    static func tests() {
        MOTests.sec("2.29.0 国内直连分流优化（split-net）")
        profileTests()
        parseTests()
        commandTests()
    }

    private static func profileTests() {
        let root = SplitNetService.bundleRoot()
        #if ENABLE_SPLIT_NET
        MOTests.check(SplitNetFeature.isEnabled, "ENABLE_SPLIT_NET=1 时功能开关开启")
        MOTests.check(root != nil, "已打包 split-net 资源目录", root?.path ?? "nil")
        if let root {
            let profURL = root.appendingPathComponent("config/profile.json")
            let prof = SplitNetProfile.load(from: profURL)
            MOTests.check(prof != nil, "可解析内置 profile.json")
            if let prof {
                MOTests.check(prof.hosts_groups.count == 5, "包含 5 个防污染 Hosts 分组", "\(prof.hosts_groups.count)")
                MOTests.check(prof.totalHostEntries >= 30, "包含完整海外服务域名条目", "\(prof.totalHostEntries)")
                MOTests.check(prof.dnsServers == ["223.5.5.5", "223.6.6.6"], "默认配置阿里 DNS")
            }
            let prefixURL = root.appendingPathComponent("data/cn-ipv4.txt")
            let exists = FileManager.default.fileExists(atPath: prefixURL.path)
            MOTests.check(exists, "包含国内 IPv4 网段表 cn-ipv4.txt")
        }
        #else
        MOTests.check(!SplitNetFeature.isEnabled, "商业默认构建（ENABLE_SPLIT_NET=0）关闭 split-net 开关")
        MOTests.check(root == nil, "商业默认构建不加载 split-net 资源目录", root?.path ?? "nil")
        #endif
    }

    private static func parseTests() {
        let sampleHosts = """
        127.0.0.1 localhost
        # >>> split-net
        # ChatGPT
        172.64.155.209\tchatgpt.com
        172.64.155.209\twww.chatgpt.com
        # <<< split-net
        """
        let managed = SplitNetStatus.parseManagedHosts(sampleHosts)
        MOTests.check(managed.managed && managed.count == 2, "解析托管 Hosts 块与条目数", "\(managed)")

        let plainHosts = "127.0.0.1 localhost\n255.255.255.255 broadcasthost\n"
        let unmanaged = SplitNetStatus.parseManagedHosts(plainHosts)
        MOTests.check(!unmanaged.managed && unmanaged.count == 0, "未托管 Hosts 返回 false/0")

        let routeOut = """
           route to: 223.5.5.5
        destination: 223.5.5.0
               mask: 255.255.255.0
            gateway: 192.168.1.1
          interface: en0
              flags: <UP,GATEWAY,DONE,STATIC,PRCLONING>
        """
        let parsed = SplitNetStatus.parseRouteGet(routeOut)
        MOTests.check(parsed.gateway == "192.168.1.1" && parsed.iface == "en0", "解析 route -n get 网关与网卡")

        var st = SplitNetStatus()
        st.lanGateway = "192.168.1.1"
        st.testNextHop = "192.168.1.1"
        st.testInterface = "en0"
        MOTests.check(st.routeDirect, "国内探测走 en0 局域网网关判定为直连")
        st.testInterface = "utun4"
        MOTests.check(!st.routeDirect && st.routeSummary.contains("VPN"), "国内探测走 utun 判定为走 VPN")
    }

    private static func commandTests() {
        let quoted = SplitNetService.shellQuote("/Applications/Mac一键优化.app/Contents/Resources/split-net/lib/mac/apply.sh")
        MOTests.check(quoted.hasPrefix("'") && quoted.hasSuffix("'"), "单引号转义支持中文与空格路径")
        let withQuote = SplitNetService.shellQuote("/tmp/a'b/c.sh")
        MOTests.check(withQuote == "'/tmp/a'\\''b/c.sh'", "单引号内部引号正确转义", withQuote)

        let escaped = SplitNetService.appleScriptEscape("a\"b\\c")
        MOTests.check(escaped == "a\\\"b\\\\c", "AppleScript 字符串转义正确")

        let items = CmdIndex.actions("分流")
        #if ENABLE_SPLIT_NET
        MOTests.check(items.contains { $0.id == "action.splitnet" }, "全局命令搜索命中「国内直连与海外加速」")
        #else
        MOTests.check(!items.contains { $0.id == "action.splitnet" }, "商业默认构建全局命令搜索隐藏「分流优化」")
        #endif

        let tmpDir = FileManager.default.temporaryDirectory.appendingPathComponent("mo-splitnet-\(getpid())")
        try? FileManager.default.createDirectory(at: tmpDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmpDir) }
        let fakeProfile = tmpDir.appendingPathComponent("profile.json")
        try? Data("{}".utf8).write(to: fakeProfile)
        try? Data("bak".utf8).write(to: tmpDir.appendingPathComponent("hosts.2026"))
        MOTests.check(SplitNetService.countFiles(in: tmpDir.path) == 2, "备份目录文件计数正确")
        MOTests.check(SplitNetService.resetCustomProfile(at: fakeProfile), "可重置自定义 profile.json 副本")
        MOTests.check(!SplitNetService.resetCustomProfile(at: fakeProfile), "重复重置不存在的副本返回 false")
    }
}
