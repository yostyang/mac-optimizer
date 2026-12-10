// 2.4 应用卸载（含残留扫描、废纸篓移入与记录持久化，从 Records/V24.swift 拆出）。
import AppKit
import Foundation

// MARK: - 卸载应用（含残留）
@MainActor
final class Uninstaller: ObservableObject {
    static var shared = Uninstaller()
    @Published var appPath = ""; @Published var appName = ""; @Published var bundleID = ""
    @Published var items: [UninstallItem] = []
    @Published var note = ""
    @Published var saveError = ""
    @Published var busy = false
    @Published var records: [UninstallRecord] = []
    /// 2.16 N8：正在恢复的卸载记录
    @Published var restoringIDs: Set<UUID> = []
    var home = NSHomeDirectory()
    var whitelist: () -> [String] = { CleanStore.shared.whitelist }
    var isRunning: (String) -> Bool = { bid in !NSRunningApplication.runningApplications(withBundleIdentifier: bid).isEmpty }
    var moveToTrash: @Sendable (URL) throws -> URL? = { url in var r: NSURL?; try FileManager.default.trashItem(at: url, resultingItemURL: &r); return r as URL? }
    var logURL = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("MacOptimizer/uninstall-log.json")
    init() { if let d = try? Data(contentsOf: logURL), let v = try? JSONDecoder().decode([UninstallRecord].self, from: d) { records = v } }
    func saveLog(force: Bool = false) {
        if MOTests.active && !force { return }
        do {
            try FileManager.default.createDirectory(at: logURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            try JSONEncoder().encode(records).write(to: logURL, options: .atomic)
            saveError = ""
        } catch {
            saveError = "卸载记录未保存：\(error.localizedDescription)"
        }
    }
    func choose() {
        let p = NSOpenPanel(); p.directoryURL = URL(fileURLWithPath: "/Applications"); p.allowedContentTypes = [.applicationBundle]; p.canChooseDirectories = false
        p.message = "选择要卸载的应用（只会先列出清单，确认后才移到废纸篓）"
        if p.runModal() == .OK, let u = p.url { load(u.path) }
    }
    func load(_ path: String) {
        let b = Bundle(path: path)
        bundleID = b?.bundleIdentifier ?? ""
        appName = (b?.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String) ?? (b?.object(forInfoDictionaryKey: "CFBundleName") as? String) ?? ((path as NSString).lastPathComponent as NSString).deletingPathExtension
        appPath = path; items = []
        if let r = UninstallLogic.blockReason(bundleID: bundleID, path: path, whitelist: whitelist()) { note = r; return }
        busy = true; note = "正在列出残留…"
        let (bid, name, home, wl) = (bundleID, ((path as NSString).lastPathComponent as NSString).deletingPathExtension, self.home, whitelist())
        DispatchQueue.global(qos: .userInitiated).async {
            let xs = UninstallLogic.scan(appPath: path, bundleID: bid, name: name, home: home, whitelist: wl)
            onMainActor { self.items = xs; self.busy = false; self.note = "找到 \(xs.count - 1) 处残留，确认后连同应用一起移到废纸篓" }
        }
    }
    var selectedSize: Int64 { items.filter(\.selected).reduce(0) { $0 + $1.size } }
    /// 只移到废纸篓；应用正在运行时不处理（不强制退出，请用户自己退出）
    func trashSelected(completion: (@MainActor @Sendable () -> Void)? = nil) {
        guard !busy else { return }
        let sel = items.filter(\.selected)
        guard !sel.isEmpty else { note = "请先勾选要移到废纸篓的项"; return }
        if isRunning(bundleID) { note = "\(appName) 正在运行：请先自己退出它，再点卸载（本应用不会强制退出其他应用）"; return }
        if let r = UninstallLogic.blockReason(bundleID: bundleID, path: appPath, whitelist: whitelist()) { note = r; return }
        busy = true; note = "正在移到废纸篓…"
        let move = moveToTrash, wl = whitelist(), targetAppPath = appPath, userHome = home
        DispatchQueue.global(qos: .userInitiated).async {
            var entries: [UninstallEntry] = [], fails: [String] = []
            for it in sel {
                let valid = it.kind == "应用本体"
                    ? CleanLogic.canonical(it.path) == CleanLogic.canonical(targetAppPath)
                    : UninstallLogic.validLeftover(it.path, home: userHome) && !CleanLogic.isProtected(it.path)
                if !valid || CleanLogic.isWhitelisted(it.path, whitelist: wl) { fails.append(it.path); continue }
                do { let t = try move(URL(fileURLWithPath: it.path)); entries.append(UninstallEntry(original: it.path, trashed: t?.path)) }
                catch { fails.append(it.path) }
            }
            let doneEntries = entries, doneFails = fails
            onMainActor {
                if !doneEntries.isEmpty {
                    self.records.append(UninstallRecord(date: Date(), app: self.appName, bundleID: self.bundleID, entries: doneEntries)); self.saveLog()
                    ChangeLog.shared.add(kind: .clean, title: "卸载到废纸篓：" + self.appName, detail: "\(doneEntries.count) 项（应用与残留）", reversible: true, restoreNote: "在「清理预览 › 卸载应用」的记录里点恢复")
                }
                let moved = Set(doneEntries.map(\.original)); self.items.removeAll { moved.contains($0.path) }
                self.note = "已移到废纸篓 \(doneEntries.count) 项" + (doneFails.isEmpty ? "，可在下方记录里恢复" : "；\(doneFails.count) 项没有移动（可能需要管理员权限或受保护），已保留")
                self.busy = false; completion?()
            }
        }
    }
    /// 恢复：把废纸篓里的项移回原位置；原位置已有同名文件时不覆盖
    @discardableResult func restore(_ rec: UninstallRecord) -> (ok: Int, skipped: Int) {
        let (ok, skipped) = Self.moveBack(rec)
        applyRestore(rec, ok: ok, skipped: skipped)
        return (ok, skipped)
    }
    /// 文件移回（不改记录，可在后台执行）：废纸篓里还在、原位置没有同名时才移
    nonisolated static func moveBack(_ rec: UninstallRecord, fm: FileManager = .default) -> (ok: Int, skipped: Int) {
        var ok = 0, skipped = 0
        for e in rec.entries {
            guard let t = e.trashed, fm.fileExists(atPath: t), !fm.fileExists(atPath: e.original) else { skipped += 1; continue }
            do { try fm.createDirectory(atPath: (e.original as NSString).deletingLastPathComponent, withIntermediateDirectories: true); try fm.moveItem(atPath: t, toPath: e.original); ok += 1 } catch { skipped += 1 }
        }
        return (ok, skipped)
    }
    func applyRestore(_ rec: UninstallRecord, ok: Int, skipped: Int) {
        if let i = records.firstIndex(where: { $0.id == rec.id }) { records[i].restored = skipped == 0; saveLog() }
        note = "已恢复 \(ok) 项" + (skipped > 0 ? "；\(skipped) 项没有恢复（废纸篓里已不在，或原位置已有同名文件，未覆盖）" : "")
    }
}
