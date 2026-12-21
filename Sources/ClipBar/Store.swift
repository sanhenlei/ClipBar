import Foundation

// MARK: - 数据模型（与 uTools 插件 clip-favs-data.json 完全同 schema）
struct Cat: Identifiable, Codable, Equatable {
    var id: String
    var name: String
    var parent: String // "" = 根
}

struct Account: Codable, Equatable {
    var u: String
    var p: String
}

struct FavItem: Identifiable, Codable, Equatable {
    var id: String
    var cat: String
    var type: String // "text" | "cred" | "img"
    var title: String
    var text: String
    var src: String // 图片 dataURL
    var host: String
    var accounts: [Account]
    var order: Double
    var created: Double
    var pin: Bool

    var isCred: Bool { type == "cred" }
    var isImg: Bool { type == "img" }

    enum CodingKeys: String, CodingKey {
        case id, cat, type, title, text, src, host, accounts, order, created, pin
    }

    // 插件导出的 JSON 缺字段（无 pin/accounts/host 等）也能解码
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(String.self, forKey: .id) ?? "i\(UUID().uuidString)"
        cat = try c.decodeIfPresent(String.self, forKey: .cat) ?? ""
        type = try c.decodeIfPresent(String.self, forKey: .type) ?? "text"
        title = try c.decodeIfPresent(String.self, forKey: .title) ?? ""
        text = try c.decodeIfPresent(String.self, forKey: .text) ?? ""
        src = try c.decodeIfPresent(String.self, forKey: .src) ?? ""
        host = try c.decodeIfPresent(String.self, forKey: .host) ?? ""
        accounts = try c.decodeIfPresent([Account].self, forKey: .accounts) ?? []
        order = try c.decodeIfPresent(Double.self, forKey: .order) ?? 0
        created = try c.decodeIfPresent(Double.self, forKey: .created) ?? 0
        pin = try c.decodeIfPresent(Bool.self, forKey: .pin) ?? false
    }

    init(id: String, cat: String, type: String, title: String = "", text: String = "", src: String = "", host: String = "", accounts: [Account] = [], order: Double = 0, created: Double = 0, pin: Bool = false) {
        self.id = id
        self.cat = cat
        self.type = type
        self.title = title
        self.text = text
        self.src = src
        self.host = host
        self.accounts = accounts
        self.order = order
        self.created = created
        self.pin = pin
    }

    var head: String {
        if isCred {
            if title.isEmpty && host.isEmpty { return "(未命名)" }
            if title.isEmpty { return host }
            if host.isEmpty { return title }
            return "\(title) (\(host))"
        }
        if isImg { return title.isEmpty ? "图片" : title }
        let line = text.split(separator: "\n").first.map(String.init) ?? text
        let s = line.trimmingCharacters(in: .whitespaces)
        return s.isEmpty ? "(空)" : String(s.prefix(30))
    }
}

struct FavData: Codable {
    var cats: [Cat]
    var items: [FavItem]
}

// MARK: - 收藏数据层
final class Store: ObservableObject {
    @Published var data: FavData {
        didSet { rebuildIndexes() }
    }
    @Published var selectedCat: String = ""
    @Published var expanded: Set<String> = []
    @Published var catFilter: String = "" // 树分类名过滤
    @Published var localKw: String = "" // 本分类内容搜索
    @Published private(set) var boundStoragePending = false // 外部绑定文件未就绪期间禁止覆写

    private var fileURL: URL
    private let mirrorURL: URL
    private let defaults: UserDefaults
    private var retryTimer: Timer?
    private var retryAttempts = 0

    // 派生索引：将树查询和计数从 O(C² + I) 降为 O(1)
    private var catsById: [String: Cat] = [:]
    private var childrenByParent: [String: [Cat]] = [:]
    private var itemsById: [String: FavItem] = [:]
    private var directCountByCat: [String: Int] = [:]
    private var subCountByCat: [String: Int] = [:]
    private var cachedRootId: String = ""

    static func defaultURL() -> URL {
        let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("ClipBar", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("data.json")
    }

    private static func decodeFile(at url: URL) -> FavData? {
        guard let d = try? Data(contentsOf: url),
              let decoded = try? JSONDecoder().decode(FavData.self, from: d),
              !decoded.cats.isEmpty else { return nil }
        return decoded
    }

    init(fileURL url: URL? = nil, mirrorURL: URL? = nil, defaults: UserDefaults = .standard, startRetryTimer: Bool = true) {
        self.defaults = defaults
        // 仅传 url 不传 mirrorURL 时（如单元测试），镜像与主文件同路径，避免污染默认 data.json
        if let url, mirrorURL == nil {
            self.mirrorURL = url
            self.fileURL = url
        } else {
            let resolvedMirror = mirrorURL ?? Self.defaultURL()
            self.mirrorURL = resolvedMirror
            // 用户绑定过外部存储文件（云盘同步）则优先使用该路径
            self.fileURL = url ?? defaults.string(forKey: "ClipBarStoreURL").map { URL(fileURLWithPath: $0) } ?? resolvedMirror
        }

        let bound = fileURL.standardizedFileURL != self.mirrorURL.standardizedFileURL
        var shouldSaveInitial = false
        var shouldSaveMirror = false

        if let decoded = Self.decodeFile(at: fileURL) {
            data = Self.heal(decoded)
            boundStoragePending = false
            shouldSaveMirror = bound
        } else if bound {
            // 绑定了外部文件但开机时云盘尚未挂载就绪：禁止写回空文件，先用本地镜像兜底
            boundStoragePending = true
            if let mirrored = Self.decodeFile(at: self.mirrorURL) {
                data = Self.heal(mirrored)
            } else {
                let root = Cat(id: Self.rid("c"), name: "全部分类", parent: "")
                data = FavData(cats: [root], items: [])
            }
        } else {
            let root = Cat(id: Self.rid("c"), name: "全部分类", parent: "")
            data = FavData(cats: [root], items: [])
            shouldSaveInitial = !FileManager.default.fileExists(atPath: fileURL.path)
        }

        rebuildIndexes()
        selectedCat = rootId
        expanded = [rootId]

        if boundStoragePending && startRetryTimer {
            scheduleBoundReload()
        } else if shouldSaveInitial {
            save()
        } else if shouldSaveMirror {
            saveMirror()
        }
    }

    deinit {
        retryTimer?.invalidate()
    }

    private func rebuildIndexes() {
        var catMap: [String: Cat] = Dictionary(minimumCapacity: data.cats.count)
        var childMap: [String: [Cat]] = [:]
        var foundRoot = ""
        for c in data.cats {
            catMap[c.id] = c
            if c.parent.isEmpty && foundRoot.isEmpty {
                foundRoot = c.id
            }
            childMap[c.parent, default: []].append(c)
        }

        var itemMap: [String: FavItem] = Dictionary(minimumCapacity: data.items.count)
        var directCounts: [String: Int] = [:]
        for item in data.items {
            itemMap[item.id] = item
            directCounts[item.cat, default: 0] += 1
        }

        catsById = catMap
        childrenByParent = childMap
        itemsById = itemMap
        directCountByCat = directCounts
        cachedRootId = foundRoot

        var totals: [String: Int] = Dictionary(minimumCapacity: data.cats.count)
        var visiting: Set<String> = []
        func computeSubCount(_ id: String) -> Int {
            if let cached = totals[id] { return cached }
            guard !visiting.contains(id) else { return 0 }
            visiting.insert(id)
            var total = directCounts[id, default: 0]
            for child in childMap[id] ?? [] {
                total += computeSubCount(child.id)
            }
            visiting.remove(id)
            totals[id] = total
            return total
        }
        for c in data.cats {
            _ = computeSubCount(c.id)
        }
        subCountByCat = totals
    }

    // MARK: 持久化
    func save() {
        guard !(isBound && boundStoragePending) else { return }
        guard let encoded = try? JSONEncoder().encode(data) else { return }
        try? encoded.write(to: fileURL, options: .atomic)
        if isBound {
            try? encoded.write(to: mirrorURL, options: .atomic)
        }
    }

    private func saveMirror() {
        guard let encoded = try? JSONEncoder().encode(data) else { return }
        try? encoded.write(to: mirrorURL, options: .atomic)
    }

    func reload() {
        if isBound && boundStoragePending {
            _ = reloadBoundIfNeeded()
            return
        }
        if let decoded = Self.decodeFile(at: fileURL) {
            data = Self.heal(decoded)
            if catsById[selectedCat] == nil {
                selectedCat = rootId
            }
            expanded.insert(rootId)
            if isBound { saveMirror() }
        }
    }

    @discardableResult
    func reloadBoundIfNeeded() -> Bool {
        guard isBound && boundStoragePending else { return false }
        guard let decoded = Self.decodeFile(at: fileURL) else { return false }
        data = Self.heal(decoded)
        if catsById[selectedCat] == nil {
            selectedCat = rootId
        }
        expanded.insert(rootId)
        boundStoragePending = false
        stopRetryTimer()
        saveMirror()
        return true
    }

    private func scheduleBoundReload() {
        stopRetryTimer()
        retryAttempts = 0
        retryTimer = Timer.scheduledTimer(withTimeInterval: 2.0, repeats: true) { [weak self] _ in
            guard let self else { return }
            self.retryAttempts += 1
            if self.reloadBoundIfNeeded() || self.retryAttempts >= 30 {
                self.stopRetryTimer()
            }
        }
    }

    private func stopRetryTimer() {
        retryTimer?.invalidate()
        retryTimer = nil
    }

    static func rid(_ prefix: String = "x") -> String {
        prefix + String(Int(Date().timeIntervalSince1970 * 1000), radix: 36) + String(Int.random(in: 100_000...999_999), radix: 36)
    }

    // 自愈：去重分类 ID、唯一根分类、消除父子环路、分类挂根下、条目不指向失效分类
    static func heal(_ d: FavData) -> FavData {
        var d = d
        var seenCatIds: Set<String> = []
        d.cats = d.cats.filter { c in
            guard !c.id.isEmpty, !seenCatIds.contains(c.id) else { return false }
            seenCatIds.insert(c.id)
            return true
        }
        if !d.cats.contains(where: { $0.parent.isEmpty }) {
            d.cats.append(Cat(id: rid("c"), name: "全部分类", parent: ""))
        }
        let rootId = d.cats.first(where: { $0.parent.isEmpty })!.id
        let ids = Set(d.cats.map(\.id))
        for i in d.cats.indices where d.cats[i].id != rootId && (d.cats[i].parent.isEmpty || !ids.contains(d.cats[i].parent)) {
            d.cats[i].parent = rootId
        }
        // 断开分类父链中的任何环路（如 A -> B -> A 或自环），避免路径遍历死循环
        var parentMap: [String: String] = Dictionary(uniqueKeysWithValues: d.cats.map { ($0.id, $0.parent) })
        for i in d.cats.indices where d.cats[i].id != rootId {
            var visited: Set<String> = [d.cats[i].id]
            var cur = d.cats[i].parent
            while !cur.isEmpty && cur != rootId {
                if visited.contains(cur) {
                    d.cats[i].parent = rootId
                    parentMap[d.cats[i].id] = rootId
                    break
                }
                visited.insert(cur)
                guard let next = parentMap[cur] else {
                    d.cats[i].parent = rootId
                    parentMap[d.cats[i].id] = rootId
                    break
                }
                cur = next
            }
        }
        for i in d.items.indices {
            if d.items[i].cat.isEmpty || !ids.contains(d.items[i].cat) { d.items[i].cat = rootId }
            if d.items[i].type.isEmpty { d.items[i].type = "text" }
            if d.items[i].type == "img" && d.items[i].src.isEmpty { d.items[i].type = "text" }
        }
        return d
    }

    var rootId: String { cachedRootId }

    // MARK: 分类
    func children(of parent: String) -> [Cat] { childrenByParent[parent] ?? [] }
    func cat(id: String) -> Cat? { catsById[id] }

    func path(of id: String) -> [Cat] {
        var p: [Cat] = []
        var visited: Set<String> = []
        var cur = cat(id: id)
        while let c = cur, !visited.contains(c.id) {
            visited.insert(c.id)
            p.append(c)
            cur = c.parent.isEmpty ? nil : cat(id: c.parent)
        }
        return p.reversed()
    }

    func pathName(_ id: String) -> String { path(of: id).map(\.name).joined(separator: " / ") }

    func descendantCatIds(of id: String) -> Set<String> {
        var ids: Set<String> = [id]
        var queue: [String] = [id]
        var head = 0
        while head < queue.count {
            let cur = queue[head]
            head += 1
            for child in childrenByParent[cur] ?? [] where !ids.contains(child.id) {
                ids.insert(child.id)
                queue.append(child.id)
            }
        }
        return ids
    }

    /// 后代子分类总数（不含自身）
    func descendantCatCount(of id: String) -> Int {
        max(0, descendantCatIds(of: id).count - 1)
    }

    func subCount(_ id: String) -> Int {
        subCountByCat[id] ?? 0
    }

    @discardableResult
    func addCat(_ name: String, under parent: String) -> Cat {
        let resolvedParent = (parent.isEmpty || catsById[parent] == nil) ? rootId : parent
        let c = Cat(id: Self.rid("c"), name: name, parent: resolvedParent)
        data.cats.append(c)
        save()
        return c
    }

    func renameCat(id: String, to name: String) {
        if let i = data.cats.firstIndex(where: { $0.id == id }) {
            data.cats[i].name = name
            save()
        }
    }

    func delCat(_ id: String) {
        guard let c = cat(id: id), !c.parent.isEmpty else { return } // 根不可删
        let doomed = descendantCatIds(of: id)
        data.cats.removeAll { doomed.contains($0.id) }
        data.items.removeAll { doomed.contains($0.cat) }
        if catsById[selectedCat] == nil { selectedCat = rootId }
        save()
    }

    func canMove(_ id: String, to target: String) -> Bool {
        guard id != target, let c = cat(id: id), !c.parent.isEmpty, catsById[target] != nil else { return false } // 根不可移动
        return !descendantCatIds(of: id).contains(target) // 目标不能是自己的后代
    }

    @discardableResult
    func moveCat(_ id: String, to newParent: String) -> Bool {
        guard canMove(id, to: newParent),
              let i = data.cats.firstIndex(where: { $0.id == id }) else { return false }
        data.cats[i].parent = newParent
        save()
        return true
    }

    // MARK: 条目
    func item(id: String) -> FavItem? { itemsById[id] }

    func byOrder(_ a: FavItem, _ b: FavItem) -> Bool {
        if a.pin != b.pin { return a.pin && !b.pin }
        let ao = a.order != 0 ? a.order : a.created
        let bo = b.order != 0 ? b.order : b.created
        return ao > bo
    }

    static func match(_ i: FavItem, _ kw: String) -> Bool {
        let k = kw.lowercased()
        if i.isCred {
            let fields = [i.title, i.host] + i.accounts.flatMap { [$0.u, $0.p] }
            return fields.contains { $0.lowercased().contains(k) }
        }
        if i.isImg { return i.title.lowercased().contains(k) }
        return (i.title + "\n" + i.text).lowercased().contains(k)
    }

    /// 展示列表：根分类无搜索时 = 最近 20 条非凭据（isRecent）；否则本分类（可按 kw 过滤），置顶优先
    func displayItems(catId: String, kw: String) -> (list: [FavItem], isRecent: Bool) {
        if catId == rootId && kw.isEmpty {
            let l = data.items.filter { !$0.isCred }.sorted { $0.created > $1.created }.prefix(20)
            return (Array(l), true)
        }
        var l = data.items.filter { $0.cat == catId && (kw.isEmpty || Self.match($0, kw)) }
        l.sort(by: byOrder)
        return (l, false)
    }

    private func group(_ i: FavItem) -> String { i.isCred ? "cred" : "card" }

    /// 拖动排序：同组（凭据/卡片）内按插件语义重排，未置顶不得越过置顶
    func reorderItem(_ dragId: String, target targetId: String, before: Bool, in catId: String, kind: String) {
        guard dragId != targetId else { return }
        let vis = data.items
            .filter { $0.cat == catId && group($0) == kind }
            .sorted(by: byOrder)
            .map(\.id)
        guard let di = vis.firstIndex(of: dragId), vis.contains(targetId), let drag = item(id: dragId) else { return }
        var v = vis
        v.remove(at: di)
        var to = (v.firstIndex(of: targetId) ?? 0) + (before ? 0 : 1)
        if !drag.pin {
            to = max(to, v.filter { item(id: $0)?.pin == true }.count)
        }
        v.insert(dragId, at: min(to, v.count))
        assignOrder(v)
    }

    private func assignOrder(_ ids: [String]) {
        var orderById: [String: Double] = Dictionary(minimumCapacity: ids.count)
        for (i, id) in ids.enumerated() {
            orderById[id] = Double(ids.count - i)
        }
        for idx in data.items.indices {
            if let nextOrder = orderById[data.items[idx].id] {
                data.items[idx].order = nextOrder
            }
        }
        save()
    }

    private func resolvedCat(_ cat: String) -> String {
        (cat.isEmpty || catsById[cat] == nil) ? rootId : cat
    }

    func addText(cat: String, text: String, title: String) {
        let now = Date().timeIntervalSince1970 * 1000
        data.items.append(FavItem(id: Self.rid("i"), cat: resolvedCat(cat), type: "text", title: title, text: text, order: now, created: now))
        save()
    }

    func addCred(cat: String, title: String, host: String, accounts: [Account]) {
        let now = Date().timeIntervalSince1970 * 1000
        let cleaned = accounts.filter { !$0.u.isEmpty || !$0.p.isEmpty }
        data.items.append(FavItem(id: Self.rid("i"), cat: resolvedCat(cat), type: "cred", title: title, host: host, accounts: cleaned, order: now, created: now))
        save()
    }

    func addImg(cat: String, src: String, title: String) {
        let now = Date().timeIntervalSince1970 * 1000
        data.items.append(FavItem(id: Self.rid("i"), cat: resolvedCat(cat), type: "img", title: title, src: src, order: now, created: now))
        save()
    }

    func updateItem(id: String, apply: (inout FavItem) -> Void) {
        if let i = data.items.firstIndex(where: { $0.id == id }) {
            apply(&data.items[i])
            save()
        }
    }

    func delItem(_ id: String) {
        data.items.removeAll { $0.id == id }
        save()
    }

    func togglePin(_ id: String) {
        updateItem(id: id) { $0.pin.toggle() }
    }

    func moveItem(_ id: String, to catId: String) {
        updateItem(id: id) { $0.cat = resolvedCat(catId) }
    }

    // MARK: 导入 / 导出（与 uTools 插件 clip-favs-data.json 互通）
    func exportJSON() throws -> String {
        let d = try JSONEncoder().encode(data)
        return String(data: d, encoding: .utf8) ?? "{}"
    }

    /// 覆盖式载入：直接替换全部数据，重复导入不会产生重复数据
    func loadJSON(_ text: String) throws {
        guard let d = try? JSONDecoder().decode(FavData.self, from: Data(text.utf8)),
              !d.cats.isEmpty else {
            throw NSError(domain: "ClipBar", code: 1, userInfo: [NSLocalizedDescriptionKey: "文件格式不符（需要包含 cats 与 items）"])
        }
        data = Self.heal(d)
        selectedCat = rootId
        expanded.insert(rootId)
        save()
    }

    var isBound: Bool { fileURL.standardizedFileURL != mirrorURL.standardizedFileURL }
    var storageFileName: String { fileURL.lastPathComponent }
    var storagePath: String { fileURL.path }

    /// 把所选文件绑定为存储文件：文件含有效数据→覆盖当前数据；空/新文件→把当前数据写进去；
    /// 非空但格式无效或不可读→抛错而不覆写原文件。
    /// 路径持久化，重启后继续读写该文件（可放云盘实现多机同步）
    func bindStorage(to url: URL) throws {
        if FileManager.default.fileExists(atPath: url.path) {
            let raw = try Data(contentsOf: url)
            if !raw.isEmpty {
                guard let nd = try? JSONDecoder().decode(FavData.self, from: raw), !nd.cats.isEmpty else {
                    throw NSError(domain: "ClipBar", code: 1, userInfo: [NSLocalizedDescriptionKey: "文件格式不符（需要包含 cats 与 items）"])
                }
                data = Self.heal(nd)
                selectedCat = rootId
                expanded = [rootId]
                fileURL = url
                boundStoragePending = false
                stopRetryTimer()
                defaults.set(url.path, forKey: "ClipBarStoreURL")
                save()
                return
            }
        }
        fileURL = url
        boundStoragePending = false
        stopRetryTimer()
        defaults.set(url.path, forKey: "ClipBarStoreURL")
        save()
    }

    /// 解除绑定：改回默认 data.json（当前数据随之写回默认文件）
    func resetStorage() {
        stopRetryTimer()
        boundStoragePending = false
        defaults.removeObject(forKey: "ClipBarStoreURL")
        fileURL = mirrorURL
        save()
    }
}
