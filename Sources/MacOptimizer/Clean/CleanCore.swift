// 清理与卸载的路径校验、扫描和数据模型；不依赖界面与系统授权。
import Foundation
import Darwin

struct CleanItem: Identifiable, Equatable {
    var id: String { path }
    var category: String
    var path: String
    var size: Int64
    var selected = false
    var isApp = false
    var bundleID = ""
}
struct CleanRecord: Identifiable, Codable, Equatable {
    var id = UUID()
    var date: Date
    var path: String
    var size: Int64
    var trashed: Bool
    var trashPath: String? = nil
    var restored: Bool? = nil
}
enum CleanLogic {
    static let maxFilesPerRoot = 5000
    static let maxDepth = 4
    static func home() -> String { NSHomeDirectory() }
    static func canonical(_ path: String) -> String {
        URL(fileURLWithPath: path).standardizedFileURL.resolvingSymlinksInPath().path
    }
    static func isInside(_ path: String, root: String) -> Bool {
        let p = canonical(path), r = canonical(root)
        return p != r && p.hasPrefix(r == "/" ? r : r + "/")
    }
    private static func isInsideCanonical(_ p: String, root r: String) -> Bool {
        p != r && p.hasPrefix(r == "/" ? r : r + "/")
    }
    /// 预先归一化白名单路径，避免扫描数百目录时重复 resolvingSymlinksInPath
    static func canonicalWhitelist(_ whitelist: [String]) -> [String] {
        whitelist.map { canonical($0) }
    }
    static func isWhitelistedCanonical(_ path: String, canonicalWhitelist: [String]) -> Bool {
        guard !canonicalWhitelist.isEmpty else { return false }
        let p = canonical(path)
        return canonicalWhitelist.contains { w in
            p == w || isInsideCanonical(p, root: w) || isInsideCanonical(w, root: p)
        }
    }
    // 默认保护：系统、应用本身、用户文档类目录一律不出现在清理清单里
    static func isProtected(_ path: String) -> Bool {
        let h = home()
        let p = URL(fileURLWithPath: path).standardizedFileURL.resolvingSymlinksInPath().path
        let roots = ["/System", "/Library", "/Applications/Mac一键优化.app"] + ["Documents", "Desktop", "Pictures", "Music", "Movies"].map { h + "/" + $0 }
        return p == "/" || p == h || p == h + "/Library" || roots.contains { p == $0 || p.hasPrefix($0 + "/") }
    }
    static func isWhitelisted(_ path: String, whitelist: [String]) -> Bool {
        guard !whitelist.isEmpty else { return false }
        let p = canonical(path)
        return whitelist.contains {
            let w = canonical($0)
            return p == w || isInsideCanonical(p, root: w) || isInsideCanonical(w, root: p)
        }
    }
    static func fmtSize(_ bytes: Int64) -> String {
        if bytes >= 1_073_741_824 { return String(format: "%.2f GB", Double(bytes) / 1_073_741_824) }
        if bytes >= 1_048_576 { return String(format: "%.1f MB", Double(bytes) / 1_048_576) }
        if bytes >= 1024 { return String(format: "%.0f KB", Double(bytes) / 1024) }
        return "\(bytes) B"
    }
    // 卸载残留路径清单（按应用名和 Bundle ID 推导，不扫描全盘）
    static func leftoversFor(appName: String, bundleID: String) -> [String] {
        let h = home()
        let base = appName.replacingOccurrences(of: ".app", with: "")
        var out: [String] = []
        if !bundleID.isEmpty {
            out += [h + "/Library/Application Support/\(bundleID)", h + "/Library/Caches/\(bundleID)", h + "/Library/Preferences/\(bundleID).plist", h + "/Library/Saved Application State/\(bundleID).savedState"]
        }
        out += [h + "/Library/Application Support/\(base)", h + "/Library/Caches/\(base)", h + "/Library/Preferences/\(base).plist"]
        return Array(Set(out)).sorted()
    }

    // MARK: - APFS 批量元数据扫描（getattrlistbulk，单次系统调用读取整批目录项+类型+大小）
    private static func walkBulk(
        root: String,
        maxDepth: Int?,
        isCancelled: () -> Bool,
        onFile: (_ fullPath: String, _ size: Int64) -> Void
    ) {
        var st = stat()
        guard lstat(root, &st) == 0 else { return }
        if (st.st_mode & S_IFMT) == S_IFREG {
            onFile(root, Int64(st.st_size))
            return
        }
        guard (st.st_mode & S_IFMT) == S_IFDIR else { return }

        var attrList = attrlist()
        attrList.bitmapcount = UInt16(ATTR_BIT_MAP_COUNT)
        attrList.commonattr = attrgroup_t(UInt32(ATTR_CMN_RETURNED_ATTRS) | UInt32(ATTR_CMN_NAME) | UInt32(ATTR_CMN_OBJTYPE))
        attrList.fileattr = attrgroup_t(UInt32(ATTR_FILE_DATALENGTH))

        let bufSize = 64 * 1024
        let buf = UnsafeMutableRawPointer.allocate(byteCount: bufSize, alignment: 8)
        defer { buf.deallocate() }

        var stack: [(path: String, depth: Int)] = [(root, 1)]
        var count = 0

        while let (dir, depth) = stack.popLast() {
            if isCancelled() || count >= maxFilesPerRoot { break }
            if let limit = maxDepth, depth > limit { continue }
            let fd = open(dir, O_RDONLY | O_DIRECTORY | O_NOFOLLOW)
            guard fd >= 0 else { continue }
            defer { close(fd) }

            let prefix = dir == "/" ? "/" : dir + "/"
            while !isCancelled() && count < maxFilesPerRoot {
                let n = Int(getattrlistbulk(fd, &attrList, buf, bufSize, 0))
                if n <= 0 { break }
                var entryPtr = buf
                for _ in 0..<n {
                    if isCancelled() || count >= maxFilesPerRoot { break }
                    let entryLen = entryPtr.load(as: UInt32.self)
                    defer { entryPtr = entryPtr.advanced(by: Int(entryLen)) }
                    guard entryLen >= 24 else { continue }

                    var field = entryPtr.advanced(by: MemoryLayout<UInt32>.size)
                    let returned = field.load(as: attribute_set_t.self)
                    field = field.advanced(by: MemoryLayout<attribute_set_t>.size)

                    var name = ""
                    if (returned.commonattr & attrgroup_t(ATTR_CMN_NAME)) != 0 {
                        let ref = field.load(as: attrreference_t.self)
                        let namePtr = field.advanced(by: Int(ref.attr_dataoffset)).assumingMemoryBound(to: CChar.self)
                        name = String(cString: namePtr)
                        field = field.advanced(by: MemoryLayout<attrreference_t>.size)
                    }
                    var objType: UInt32 = 0
                    if (returned.commonattr & attrgroup_t(ATTR_CMN_OBJTYPE)) != 0 {
                        objType = field.load(as: UInt32.self)
                        field = field.advanced(by: MemoryLayout<UInt32>.size)
                    }
                    var fileSize: Int64 = 0
                    if (returned.fileattr & attrgroup_t(ATTR_FILE_DATALENGTH)) != 0 {
                        fileSize = field.loadUnaligned(as: Int64.self)
                    }
                    guard !name.isEmpty, name != ".", name != ".." else { continue }
                    let full = prefix + name
                    if objType == VDIR.rawValue {
                        if maxDepth == nil || depth < (maxDepth ?? 0) {
                            stack.append((full, depth + 1))
                        }
                    } else if objType == VREG.rawValue {
                        count += 1
                        onFile(full, fileSize)
                    }
                }
            }
        }
    }

    // 扫描单个根目录：只算该目录下文件大小，限深度、限文件数、可取消（isCancelled 闭包）
    static func scanRoot(_ root: String, category: String, isCancelled: () -> Bool) -> [CleanItem] {
        var items: [CleanItem] = []
        items.reserveCapacity(128)
        walkBulk(root: root, maxDepth: maxDepth, isCancelled: isCancelled) { full, size in
            items.append(CleanItem(category: category, path: full, size: size))
        }
        return items
    }
    static func scanDirSize(_ path: String, isCancelled: () -> Bool = { false }) -> Int64 {
        guard !isCancelled() else { return 0 }
        var total: Int64 = 0
        walkBulk(root: path, maxDepth: nil, isCancelled: isCancelled) { _, size in
            total += size
        }
        return total
    }
    // 空间分析：只扫指定根、限深度、限数量，按大小倒序
    static func largeFiles(root: String, minSize: Int64, maxCount: Int, isCancelled: () -> Bool) -> [CleanItem] {
        var items: [CleanItem] = []
        walkBulk(root: root, maxDepth: maxDepth, isCancelled: isCancelled) { full, size in
            if size >= minSize { items.append(CleanItem(category: "大文件", path: full, size: size)) }
        }
        return items.sorted { $0.size > $1.size }.prefix(maxCount).map { $0 }
    }
}

struct UninstallItem: Identifiable, Equatable { var id: String { path }; var path: String; var kind: String; var size: Int64; var selected = true }
struct UninstallEntry: Codable, Equatable { var original: String; var trashed: String? }
struct UninstallRecord: Codable, Identifiable, Equatable { var id = UUID(); var date: Date; var app: String; var bundleID: String; var entries: [UninstallEntry]; var restored = false }
enum UninstallLogic {
    static func validBundleID(_ value: String) -> Bool {
        let parts = value.split(separator: ".", omittingEmptySubsequences: false)
        let allowed = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-")
        return !value.isEmpty && parts.allSatisfy { !$0.isEmpty && $0.unicodeScalars.allSatisfy(allowed.contains) }
    }
    /// 残留只能位于这些根内部；不能移动根本身，也不能通过符号链接越界。
    static func validLeftover(_ path: String, home: String) -> Bool {
        let library = URL(fileURLWithPath: home).standardizedFileURL.path + "/Library"
        let lexicalPath = URL(fileURLWithPath: path).standardizedFileURL.path
        let roots = ["Application Support", "Caches", "Preferences", "Saved Application State", "Containers", "Application Scripts", "HTTPStorages", "Cookies", "WebKit", "Logs", "LaunchAgents"]
        return roots.contains { name in
            let root = library + "/" + name
            return lexicalPath.hasPrefix(root + "/") && CleanLogic.isInside(root, root: library) && CleanLogic.isInside(path, root: root)
        }
    }
    /// 返回不能卸载的原因；nil 表示可以
    static func blockReason(bundleID: String, path: String, whitelist: [String]) -> String? {
        let p = URL(fileURLWithPath: path).standardizedFileURL.path
        if bundleID.isEmpty { return "读不到这个应用的标识（Bundle ID），为避免误删不处理" }
        if !validBundleID(bundleID) { return "应用标识格式异常，为避免误删不处理" }
        if bundleID.hasPrefix("com.apple.") || p.hasPrefix("/System/") { return "系统自带应用，不提供卸载" }
        if bundleID == "com.yost.macoptimizer" { return "不能卸载本应用自己" }
        if CleanLogic.isWhitelisted(p, whitelist: whitelist) { return "该应用在白名单里" }
        if !p.hasSuffix(".app") { return "不是应用包" }
        return nil
    }
    /// 残留路径类别（参考 Mole 的思路自写）：只按 Bundle ID 精确匹配；应用名只用于少数常见目录且名称足够具体。
    /// 共享的 Group Containers 不默认归属某个应用，不列入。
    static func candidates(bundleID: String, name: String, home: String) -> [(String, String)] {
        guard validBundleID(bundleID) else { return [] }
        let L = home + "/Library"
        var out: [(String, String)] = [
            (L + "/Application Support/" + bundleID, "应用数据"), (L + "/Caches/" + bundleID, "缓存"),
            (L + "/Preferences/" + bundleID + ".plist", "偏好设置"), (L + "/Saved Application State/" + bundleID + ".savedState", "窗口状态"),
            (L + "/Containers/" + bundleID, "沙盒容器"), (L + "/Application Scripts/" + bundleID, "应用脚本"),
            (L + "/HTTPStorages/" + bundleID, "网络存储"), (L + "/HTTPStorages/" + bundleID + ".binarycookies", "Cookie"),
            (L + "/Cookies/" + bundleID + ".binarycookies", "Cookie"), (L + "/WebKit/" + bundleID, "网页数据"),
            (L + "/Logs/" + bundleID, "日志"), (L + "/Caches/com.crashlytics.data/" + bundleID, "崩溃数据")
        ]
        let generic: Set<String> = ["app", "apps", "helper", "update", "updater", "data", "cache", "google", "microsoft", "apple", "adobe", "mac", "macos"]
        if name.count >= 4, !name.contains("/"), !name.contains("\\"), !generic.contains(name.lowercased()) {
            out += [(L + "/Application Support/" + name, "应用数据"), (L + "/Caches/" + name, "缓存"), (L + "/Logs/" + name, "日志")]
        }
        let fm = FileManager.default
        for (dir, kind) in [(L + "/Preferences/ByHost", "偏好设置"), (L + "/LaunchAgents", "登录启动项")] {
            for f in (try? fm.contentsOfDirectory(atPath: dir)) ?? [] where f.hasPrefix(bundleID + ".") && f.hasSuffix(".plist") { out.append((dir + "/" + f, kind)) }
        }
        return out.filter { validLeftover($0.0, home: home) }
    }
    static func size(_ path: String) -> Int64 {
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: path, isDirectory: &isDir) else { return 0 }
        if !isDir.boolValue { return (try? FileManager.default.attributesOfItem(atPath: path)[.size] as? Int64) ?? 0 }
        return CleanLogic.scanDirSize(path)
    }
    static func scan(appPath: String, bundleID: String, name: String, home: String, whitelist: [String]) -> [UninstallItem] {
        guard blockReason(bundleID: bundleID, path: appPath, whitelist: whitelist) == nil else { return [] }
        var seen = Set<String>(), items: [UninstallItem] = []
        items.append(UninstallItem(path: appPath, kind: "应用本体", size: size(appPath)))
        seen.insert(appPath)
        for (p, k) in candidates(bundleID: bundleID, name: name, home: home) {
            let std = URL(fileURLWithPath: p).standardizedFileURL.path
            guard FileManager.default.fileExists(atPath: std), seen.insert(std).inserted else { continue }
            guard !CleanLogic.isWhitelisted(std, whitelist: whitelist) else { continue }
            items.append(UninstallItem(path: std, kind: k, size: size(std)))
        }
        return items
    }
}
