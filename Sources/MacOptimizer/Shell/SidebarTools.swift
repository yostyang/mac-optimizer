// 2.19：侧栏工具可以收藏，也可以在所属分组里调整顺序。
// 没有收藏、也没有自定义顺序时，显示顺序与 navPages 一致，⌘1–9 不变。
// 设置页始终留在最后，不能收藏、不能挪走。
import Foundation

struct SidebarLayout: Codable, Equatable {
    var favorites: [String] = []
    var order: [String] = []
}

enum SidebarCatalog {
    static let key = "sidebar.tools.v1"

    static func load(_ defaults: UserDefaults) -> SidebarLayout {
        guard let data = defaults.data(forKey: key), let layout = try? JSONDecoder().decode(SidebarLayout.self, from: data) else { return SidebarLayout() }
        return sanitize(layout)
    }

    static func sanitize(_ layout: SidebarLayout) -> SidebarLayout {
        let allowed = Set(movableKeys())
        var favorites: [String] = []
        for key in layout.favorites where allowed.contains(key) && !favorites.contains(key) { favorites.append(key) }
        var order: [String] = []
        for key in layout.order where allowed.contains(key) && !order.contains(key) { order.append(key) }
        for key in movableKeys() where !order.contains(key) && !layout.order.isEmpty { order.append(key) }
        return SidebarLayout(favorites: favorites, order: order)
    }

    static func movableKeys() -> [String] {
        navPages.filter { $0.group != "设置" }.map(\.id.storageKey)
    }

    static func page(_ key: String) -> NavPage? {
        navPages.first { $0.id.storageKey == key }
    }

    static func pages(in group: String, layout: SidebarLayout) -> [NavPage] {
        let base = navPages.filter { $0.group == group }
        guard group != "设置", !layout.order.isEmpty else { return base }
        return base.sorted { a, b in
            let ia = layout.order.firstIndex(of: a.id.storageKey) ?? Int.max
            let ib = layout.order.firstIndex(of: b.id.storageKey) ?? Int.max
            if ia != ib { return ia < ib }
            return (navPages.firstIndex { $0.id == a.id } ?? 0) < (navPages.firstIndex { $0.id == b.id } ?? 0)
        }
    }

    static func favoritePages(_ layout: SidebarLayout) -> [NavPage] {
        layout.favorites.compactMap(page)
    }

    struct Section: Equatable, Identifiable {
        var title: String
        var pages: [NavPage]
        var id: String { title }
    }

    /// 默认布局的分组和顺序与 navGroups / navPages 相同。有收藏时在最上面多一组。
    static func sections(_ layout: SidebarLayout) -> [Section] {
        var out: [Section] = []
        let pins = favoritePages(layout)
        if !pins.isEmpty { out.append(Section(title: "收藏", pages: pins)) }
        for group in navGroups {
            let pages = pages(in: group, layout: layout)
            if !pages.isEmpty { out.append(Section(title: group, pages: pages)) }
        }
        return out
    }

    /// ⌘1–9 按看得到的顺序，收藏在前且不重复。设置不占快捷键。
    static func shortcutPages(_ layout: SidebarLayout) -> [NavPage] {
        var seen = Set<Page>()
        var out: [NavPage] = []
        func add(_ pages: [NavPage]) {
            for page in pages where page.group != "设置" && seen.insert(page.id).inserted { out.append(page) }
        }
        add(favoritePages(layout))
        for group in navGroups where group != "设置" { add(pages(in: group, layout: layout)) }
        return out
    }

    static func toggleFavorite(_ key: String, layout: SidebarLayout) -> SidebarLayout {
        guard movableKeys().contains(key) else { return layout }
        var next = layout
        if let index = next.favorites.firstIndex(of: key) { next.favorites.remove(at: index) }
        else { next.favorites.append(key) }
        return next
    }

    /// 在所属分组里上移或下移。不跨组，设置页不动。
    static func move(_ key: String, by delta: Int, layout: SidebarLayout) -> SidebarLayout {
        guard let page = page(key), page.group != "设置", delta != 0 else { return layout }
        var next = layout
        if next.order.isEmpty { next.order = movableKeys() }
        let groupKeys = pages(in: page.group, layout: next).map(\.id.storageKey)
        guard let local = groupKeys.firstIndex(of: key) else { return layout }
        let dest = local + delta
        guard groupKeys.indices.contains(dest) else { return next }
        let other = groupKeys[dest]
        guard let i = next.order.firstIndex(of: key), let j = next.order.firstIndex(of: other) else { return next }
        next.order.swapAt(i, j)
        return next
    }

    static func moveFavorite(_ key: String, by delta: Int, layout: SidebarLayout) -> SidebarLayout {
        guard delta != 0, let i = layout.favorites.firstIndex(of: key) else { return layout }
        let j = i + delta
        guard layout.favorites.indices.contains(j) else { return layout }
        var next = layout
        next.favorites.swapAt(i, j)
        return next
    }
}

@MainActor
final class SidebarStore: ObservableObject {
    static let shared = SidebarStore()
    @Published private(set) var layout = SidebarLayout()
    private var defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        layout = SidebarCatalog.load(defaults)
    }

    func beginTest(defaults: UserDefaults) -> () -> Void {
        let previousDefaults = self.defaults
        let previous = layout
        self.defaults = defaults
        layout = SidebarCatalog.load(defaults)
        return { [weak self] in
            guard let self else { return }
            self.defaults = previousDefaults
            self.layout = previous
        }
    }

    func toggleFavorite(_ key: String) { write(SidebarCatalog.toggleFavorite(key, layout: layout)) }
    func move(_ key: String, by delta: Int) { write(SidebarCatalog.move(key, by: delta, layout: layout)) }
    func moveFavorite(_ key: String, by delta: Int) { write(SidebarCatalog.moveFavorite(key, by: delta, layout: layout)) }

    private func write(_ next: SidebarLayout) {
        let clean = SidebarCatalog.sanitize(next)
        guard let data = try? JSONEncoder().encode(clean) else { return }
        defaults.set(data, forKey: SidebarCatalog.key)
        layout = clean
    }
}
