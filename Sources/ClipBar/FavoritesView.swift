import SwiftUI
import UniformTypeIdentifiers

// MARK: - 收藏页：左分类树 + 右内容区
struct FavoritesView: View {
    @ObservedObject var store: Store
    var onNotify: (String) -> Void
    var onCopyPaste: () -> Void = {} // 双击：复制后隐藏面板并回上个应用模拟 ⌘V
    @AppStorage("ClipBarCatSize") private var catFontSize: Double = 12

    // 弹窗
    @State private var textDialog: TextDialogState?
    @State private var credDialog: CredDialogState?
    @State private var imgDialog: ImgDialogState?
    @State private var renameCat: Cat?
    @State private var renameName = ""
    @State private var newCatParent: Cat?
    @State private var newCatName = ""
    @State private var confirm: ConfirmKind?

    // 拖放
    @State private var reorderTarget: String?
    @State private var reorderBefore = false
    @State private var catDropTarget: String?

    // 密码显示（按条目）
    @State private var revealed: Set<String> = []
    @AppStorage("ClipBarTreeCollapsed") private var treeCollapsed = false

    enum ConfirmKind: Identifiable {
        case delCat(Cat, Int, Int)
        case delItem(FavItem)
        case moveCat(String, String, String, String) // srcId, srcName, dstId, dstName
        var id: String {
            switch self {
            case .delCat(let c, _, _): return "cat-\(c.id)"
            case .delItem(let i): return "item-\(i.id)"
            case .moveCat(let s, _, let d, _): return "move-\(s)-\(d)"
            }
        }
    }

    struct TreeRow: Identifiable {
        let cat: Cat
        let depth: Int
        var id: String { cat.id }
    }

    private var isFiltering: Bool { !store.catFilter.isEmpty }

    private var flatTree: [TreeRow] {
        var out: [TreeRow] = []
        func walk(_ parent: String, _ depth: Int) {
            for c in store.children(of: parent) where visible(c) {
                out.append(TreeRow(cat: c, depth: depth))
                if store.expanded.contains(c.id) || isFiltering { walk(c.id, depth + 1) }
            }
        }
        func visible(_ c: Cat) -> Bool {
            let kw = store.catFilter.lowercased()
            guard isFiltering else { return true }
            if c.name.lowercased().contains(kw) { return true }
            return store.children(of: c.id).contains(where: visible)
        }
        if let root = store.cat(id: store.rootId) {
            out.append(TreeRow(cat: root, depth: 0))
            walk(root.id, 1)
        }
        return out
    }

    var body: some View {
        Group {
        if treeCollapsed {
            VStack(spacing: 0) {
                catTabBar
                Divider()
                contentPane
            }
        } else {
            HStack(spacing: 0) {
                treePane
                    .frame(width: 224)
                    .background(Color(.controlBackgroundColor))
                Divider()
                contentPane
            }
        }
        }
        // 删除/移动确认
        .alert("确认操作", isPresented: Binding(
            get: { confirm != nil },
            set: { if !$0 { confirm = nil } }
        ), presenting: confirm) { kind in
            switch kind {
            case .delCat(let c, _, _):
                Button("删除", role: .destructive) {
                    store.delCat(c.id)
                    confirm = nil
                }
            case .delItem(let i):
                Button("删除", role: .destructive) {
                    store.delItem(i.id)
                    confirm = nil
                }
            case .moveCat(let s, _, let d, _):
                Button("移动") {
                    store.moveCat(s, to: d)
                    confirm = nil
                }
            }
            Button("取消", role: .cancel) { confirm = nil }
        } message: { kind in
            switch kind {
            case .delCat(let c, let n, let kids):
                return Text("删除分类「\(c.name)」？\(n) 条内容\(kids > 0 ? "、\(kids) 个子分类" : "")将一并删除，不可恢复。")
            case .delItem(let i):
                return Text("删除「\(i.head)」？")
            case .moveCat(_, let srcName, _, let dstName):
                return Text("将分类「\(srcName)」移动到「\(dstName)」？")
            }
        }
        // 重命名分类
        .alert("重命名分类", isPresented: Binding(
            get: { renameCat != nil },
            set: { if !$0 { renameCat = nil } }
        )) {
            TextField("分类名", text: $renameName)
            Button("确定") {
                if let c = renameCat {
                    let name = renameName.trimmingCharacters(in: .whitespaces)
                    if !name.isEmpty { store.renameCat(id: c.id, to: name) }
                }
                renameCat = nil
            }
            Button("取消", role: .cancel) { renameCat = nil }
        }
        // 新建子分类
        .alert("新建分类", isPresented: Binding(
            get: { newCatParent != nil },
            set: {
                if !$0 {
                    newCatParent = nil
                    newCatName = ""
                }
            }
        )) {
            TextField("分类名", text: $newCatName)
            Button("新建") {
                if let p = newCatParent {
                    let name = newCatName.trimmingCharacters(in: .whitespaces)
                    if !name.isEmpty {
                        let c = store.addCat(name, under: p.id)
                        store.expanded.insert(p.id)
                        store.selectedCat = c.id
                    }
                }
                newCatName = ""
            }
            Button("取消", role: .cancel) { newCatName = "" }
        }
        // 三种编辑弹窗
        .sheet(item: $textDialog) { s in
            TextItemSheet(store: store, state: s) { _ in textDialog = nil }
        }
        .sheet(item: $credDialog) { s in
            CredSheet(store: store, state: s) { _ in credDialog = nil }
        }
        .sheet(item: $imgDialog) { s in
            ImgSheet(store: store, state: s) { _ in imgDialog = nil }
        }
    }

    // MARK: 左侧分类树
    private var treePane: some View {
        VStack(spacing: 4) {
            HStack(spacing: 4) {
                smallBtn("＋ 分类", "在根分类下新建") { newCatParent = store.cat(id: store.rootId) }
                smallBtn(store.expanded.count >= store.data.cats.count ? "折叠" : "展开", "全部展开/折叠") {
                    if store.expanded.count >= store.data.cats.count {
                        store.expanded = [store.rootId]
                    } else {
                        store.expanded = Set(store.data.cats.map(\.id))
                    }
                }
                smallBtn("导入", "选择 JSON 作为存储文件：有效内容覆盖当前数据，之后持续读写该文件（可放云盘多机同步）") { importFile() }
                smallBtn("导出", "导出为 uTools 插件可导入的 JSON") { exportFile() }
                Spacer(minLength: 0)
                smallBtn("«", "收起为 tabs 栏") { treeCollapsed = true }
            }
            .padding(.horizontal, 6)
            .padding(.top, 6)

            if store.isBound {
                HStack(spacing: 4) {
                    Image(systemName: store.boundStoragePending ? "exclamationmark.triangle.fill" : "externaldrive.connected.to.line.below")
                        .font(.system(size: 10))
                        .foregroundColor(store.boundStoragePending ? .orange : .secondary)
                    Text(store.boundStoragePending ? "等待同步文件就绪…" : store.storageFileName)
                        .font(.system(size: 10))
                        .foregroundColor(store.boundStoragePending ? .orange : .secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .help(store.storagePath)
                    Spacer(minLength: 0)
                    if store.boundStoragePending {
                        Button("重试") {
                            if store.reloadBoundIfNeeded() {
                                onNotify("已加载同步文件：\(store.storageFileName)")
                            } else {
                                onNotify("同步文件仍未就绪")
                            }
                        }
                        .buttonStyle(.plain)
                        .font(.system(size: 10))
                        .foregroundColor(.accentColor)
                    }
                    Button("恢复默认") {
                        store.resetStorage()
                        onNotify("已恢复默认存储：data.json")
                    }
                    .buttonStyle(.plain)
                    .font(.system(size: 10))
                    .foregroundColor(.secondary)
                    .help("解除外部文件绑定，改回默认 data.json（当前数据写回默认文件）")
                }
                .padding(.horizontal, 6)
                .padding(.vertical, 3)
                .background(Color(.textBackgroundColor).opacity(0.6))
                .cornerRadius(5)
                .padding(.horizontal, 6)
            }

            HStack {
                Image(systemName: "magnifyingglass").foregroundColor(.secondary).font(.system(size: 10))
                TextField("搜分类", text: $store.catFilter).textFieldStyle(.plain).font(.system(size: 11))
                if isFiltering {
                    Button { store.catFilter = "" } label: { Image(systemName: "xmark.circle.fill") }
                        .buttonStyle(.plain).foregroundColor(.secondary)
                }
            }
            .padding(4)
            .background(Color(.textBackgroundColor))
            .cornerRadius(6)
            .padding(.horizontal, 6)

            ScrollView {
                LazyVStack(spacing: 0) {
                    ForEach(flatTree) { r in
                        treeRow(r)
                    }
                }
                .padding(6)
            }
        }
    }

    private func smallBtn(_ title: String, _ tip: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title).font(.system(size: 11))
        }
        .buttonStyle(.plain)
        .padding(.horizontal, 5)
        .padding(.vertical, 2)
        .background(Color(.textBackgroundColor))
        .cornerRadius(5)
        .help(tip)
    }

    // MARK: 折叠态：横向 tabs 级联栏，选中分类的每一层祖先各一行，父级页签跟随高亮，多级分类每级可选
    private var catTabBar: some View {
        // 选中分类的祖先链：例 sqlserver → [sql, sqlserver]；sql → [sql]；全部分类 → []
        var chain: [Cat] = []
        var visited: Set<String> = []
        var cur = store.cat(id: store.selectedCat)
        while let c = cur, c.id != store.rootId, !visited.contains(c.id) {
            visited.insert(c.id)
            chain.append(c)
            cur = c.parent.isEmpty ? nil : store.cat(id: c.parent)
        }
        chain.reverse()
        var rows: [(cats: [Cat], activeId: String?)] = [
            (store.children(of: store.rootId), chain.first?.id)
        ]
        for (i, c) in chain.enumerated() {
            let kids = store.children(of: c.id)
            if kids.isEmpty { break }
            rows.append((kids, i + 1 < chain.count ? chain[i + 1].id : nil))
        }
        return VStack(alignment: .leading, spacing: 0) {
            ForEach(rows.indices, id: \.self) { i in
                let row = rows[i]
                if i > 0 { Divider() }
                HStack(spacing: 0) {
                    if i == 0 {
                        Button { treeCollapsed = false } label: { Image(systemName: "sidebar.left") }
                            .buttonStyle(.plain).help("展开分类树")
                            .padding(.horizontal, 10)
                        Rectangle().fill(Color.gray.opacity(0.25)).frame(width: 1, height: 16)
                        if let root = store.cat(id: store.rootId) {
                            catTab(root, label: "全部")
                        }
                    } else {
                        Text("└").font(.system(size: 10)).foregroundColor(.secondary)
                            .padding(.leading, 14).padding(.trailing, 4)
                    }
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 0) {
                            ForEach(row.cats, id: \.id) { catTab($0, sub: i > 0, activeId: row.activeId) }
                        }
                        .padding(.horizontal, 4)
                    }
                }
                .frame(height: i == 0 ? 32 : 26)
            }
        }
        .background(Color(.controlBackgroundColor))
    }

    private func selectCategory(_ c: Cat) {
        if store.selectedCat != c.id {
            store.selectedCat = c.id
            store.localKw = ""
        }
        store.expanded.insert(c.id)
    }

    private func catTab(_ c: Cat, sub: Bool = false, label: String? = nil, activeId: String? = nil) -> some View {
        let selected = (activeId ?? store.selectedCat) == c.id
        return Text(label ?? c.name)
            .font(.system(size: sub ? catFontSize - 1 : catFontSize, weight: selected ? .semibold : .regular))
            .lineLimit(1)
            .padding(.horizontal, 12)
            .frame(maxHeight: .infinity)
            .background(selected ? Color.accentColor.opacity(0.15) : Color.clear)
            .overlay(alignment: .trailing) {
                Rectangle().fill(Color.gray.opacity(0.25)).frame(width: 1, height: 14) // tab 间分割线
            }
            .contentShape(Rectangle())
            .onTapGesture {
                selectCategory(c)
            }
            .help(c.name)
    }

    private func treeRow(_ r: TreeRow) -> some View {
        let c = r.cat
        let isRoot = c.parent.isEmpty
        let selected = store.selectedCat == c.id
        let hasKids = !store.children(of: c.id).isEmpty
        return HStack(spacing: 4) {
            Image(systemName: "chevron.right")
                .font(.system(size: 8))
                .frame(width: 10)
                .rotationEffect(.degrees(store.expanded.contains(c.id) && hasKids ? 90 : 0))
                .foregroundColor(.secondary)
                .contentShape(Rectangle())
                .onTapGesture {
                    if store.expanded.contains(c.id) { store.expanded.remove(c.id) } else { store.expanded.insert(c.id) }
                }
            Text(c.name)
                .font(.system(size: catFontSize, weight: selected ? .semibold : .regular))
                .lineLimit(1)
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
                .onTapGesture {
                    selectCategory(c)
                }
            Text("\(store.subCount(c.id))").font(.system(size: 10)).foregroundColor(.secondary)
            if !isRoot {
                Image(systemName: "plus").font(.system(size: 9)).help("新建子分类")
                    .contentShape(Rectangle())
                    .onTapGesture { newCatParent = c }
                Image(systemName: "pencil").font(.system(size: 9)).help("重命名")
                    .contentShape(Rectangle())
                    .onTapGesture {
                        renameCat = c
                        renameName = c.name
                    }
                Image(systemName: "trash").font(.system(size: 9)).help("删除")
                    .contentShape(Rectangle())
                    .onTapGesture {
                        confirm = .delCat(c, store.subCount(c.id), store.descendantCatCount(of: c.id))
                    }
            }
        }
        .padding(.horizontal, 6)
        .padding(.vertical, 3)
        .background(selected ? Color.accentColor.opacity(0.16) : Color.clear)
        .cornerRadius(5)
        .padding(.leading, CGFloat(r.depth) * 12)
        .contentShape(Rectangle())
        .onTapGesture {
            selectCategory(c)
        }
        .draggable(DragID(value: "cat:\(c.id)")) // 根分类不可拖（drop 校验 canMove 兜底）
        .dropDestination(for: String.self) { payload, _ in
            guard let s = payload.first else { return false }
            if s.hasPrefix("item:") {
                let id = String(s.dropFirst(5))
                guard store.item(id: id) != nil else { return false }
                store.moveItem(id, to: c.id)
                onNotify("已移动到：\(c.name)")
                return true
            }
            if s.hasPrefix("cat:") {
                let id = String(s.dropFirst(4))
                guard let src = store.cat(id: id), store.canMove(id, to: c.id) else { return false }
                confirm = .moveCat(id, src.name, c.id, c.name)
                return true
            }
            return false
        } isTargeted: { t in
            catDropTarget = t ? c.id : (catDropTarget == c.id ? nil : catDropTarget)
        }
        .overlay(
            RoundedRectangle(cornerRadius: 5)
                .strokeBorder(Color.accentColor, lineWidth: catDropTarget == c.id ? 1.5 : 0)
        )
    }

    // MARK: 右侧内容区
    private var contentPane: some View {
        let (list, isRecent) = store.displayItems(catId: store.selectedCat, kw: store.localKw)
        let creds = list.filter(\.isCred)
        let cards = list.filter { !$0.isCred }
        let dragEnabled = !isRecent && store.localKw.isEmpty
        return VStack(spacing: 0) {
            // 标题行：路径 + 本分类搜索 + 新建按钮
            HStack(spacing: 6) {
                Text(store.pathName(store.selectedCat))
                    .font(.system(size: 13, weight: .semibold))
                    .lineLimit(1)
                Spacer()
                HStack(spacing: 4) {
                    Image(systemName: "magnifyingglass").foregroundColor(.secondary).font(.system(size: 10))
                    TextField("本分类内搜索…", text: $store.localKw).textFieldStyle(.plain).font(.system(size: 11))
                    if !store.localKw.isEmpty {
                        Button { store.localKw = "" } label: {
                            Image(systemName: "xmark.circle.fill").font(.system(size: 10))
                        }
                        .buttonStyle(.plain)
                        .foregroundColor(.secondary)
                    }
                }
                .padding(4)
                .background(Color(.textBackgroundColor))
                .cornerRadius(6)
                .frame(width: 150)
                smallBtn("＋ 账号", "新建服务器账号") { credDialog = CredDialogState(editing: nil) }
                smallBtn("＋ 内容", "收藏文本内容") { textDialog = TextDialogState(editing: nil, initialText: "") }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 8)

            Divider()

            if list.isEmpty {
                Spacer()
                Text(store.localKw.isEmpty ? "此分类暂无内容\n复制点东西，从历史页 ★ 收藏进来，或点「＋ 内容」" : "本分类内没有匹配的内容")
                    .multilineTextAlignment(.center)
                    .foregroundColor(.secondary).font(.system(size: 12))
                Spacer()
            } else {
                ScrollView {
                    LazyVStack(spacing: 6) {
                        if !creds.isEmpty && !isRecent {
                            ForEach(creds) { c in
                                credGroup(c, dragEnabled: dragEnabled)
                            }
                        }
                        ForEach(cards) { item in
                            cardRow(item, isRecent: isRecent, dragEnabled: dragEnabled)
                        }
                    }
                    .padding(10)
                }
            }
        }
    }

    // MARK: 卡片行（文本/图片）
    private func cardRow(_ item: FavItem, isRecent: Bool, dragEnabled: Bool) -> some View {
        let base = FavCardView(
            item: item,
            catpath: isRecent ? store.pathName(item.cat) : nil,
            onCopy: {
                if item.isImg { _ = copyImage(item.src) } else { copyText(item.text) }
                onNotify(item.isImg ? "已复制图片" : "已复制：\(item.head)")
            },
            onCopyPaste: { onCopyPaste() },
            onEdit: { edit(item) },
            onPin: { store.togglePin(item.id) },
            onDel: { confirm = .delItem(item) }
        )
        return Group {
            if dragEnabled {
                DropReorderable(
                    accepts: { s in
                        guard s.hasPrefix("item:"), let d = store.item(id: String(s.dropFirst(5))) else { return false }
                        return d.isCred == item.isCred
                    },
                    onDrop: { dragId, before in
                        store.reorderItem(dragId, target: item.id, before: before, in: store.selectedCat, kind: item.isCred ? "cred" : "card")
                    },
                    target: $reorderTarget,
                    before: $reorderBefore,
                    rowId: item.id
                ) {
                    base.draggable(DragID(value: "item:\(item.id)"))
                }
            } else {
                base
            }
        }
    }

    // MARK: 凭据组
    private func credGroup(_ item: FavItem, dragEnabled: Bool) -> some View {
        let base = CredGroupView(
            item: item,
            revealed: Binding(
                get: { revealed.contains(item.id) },
                set: { if $0 { revealed.insert(item.id) } else { revealed.remove(item.id) } }
            ),
            onCopy: { v in
                copyText(v)
                onNotify("已复制：\(item.head)")
            },
            onCopyPaste: { onCopyPaste() },
            onEdit: { edit(item) },
            onPin: { store.togglePin(item.id) },
            onDel: { confirm = .delItem(item) }
        )
        return Group {
            if dragEnabled {
                DropReorderable(
                    accepts: { s in
                        guard s.hasPrefix("item:"), let d = store.item(id: String(s.dropFirst(5))) else { return false }
                        return d.isCred
                    },
                    onDrop: { dragId, before in
                        store.reorderItem(dragId, target: item.id, before: before, in: store.selectedCat, kind: "cred")
                    },
                    target: $reorderTarget,
                    before: $reorderBefore,
                    rowId: item.id
                ) {
                    base.draggable(DragID(value: "item:\(item.id)"))
                }
            } else {
                base
            }
        }
    }

    private func edit(_ item: FavItem) {
        switch item.type {
        case "cred": credDialog = CredDialogState(editing: item)
        case "img": imgDialog = ImgDialogState(src: item.src, editing: item)
        default: textDialog = TextDialogState(editing: item, initialText: item.text)
        }
    }

    // MARK: 导入 / 导出
    private func importFile() {
        let op = NSOpenPanel()
        op.canChooseFiles = true
        op.canChooseDirectories = false
        op.allowsMultipleSelection = false
        op.allowedContentTypes = [.json]
        if op.runModal() == .OK, let url = op.url {
            do {
                try store.bindStorage(to: url)
                onNotify("已绑定存储文件（之后数据读写此文件）：\(url.path)")
            } catch {
                onNotify("导入失败：\(error.localizedDescription)")
            }
        }
    }

    private func exportFile() {
        let sp = NSSavePanel()
        sp.nameFieldStringValue = "clip-favs-data.json"
        sp.allowedContentTypes = [.json]
        if sp.runModal() == .OK, let url = sp.url {
            do {
                try store.exportJSON().write(to: url, atomically: true, encoding: .utf8)
                onNotify("已导出到：\(url.lastPathComponent)")
            } catch {
                onNotify("导出失败：\(error.localizedDescription)")
            }
        }
    }
}

// MARK: - 收藏卡片（文本/图片）
struct FavCardView: View {
    let item: FavItem
    let catpath: String?
    let onCopy: () -> Void
    let onCopyPaste: () -> Void
    let onEdit: () -> Void
    let onPin: () -> Void
    let onDel: () -> Void
    @AppStorage("ClipBarCardSize") private var cardFontSize: Double = 12

    @State private var hovered = false

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            VStack(alignment: .leading, spacing: 3) {
                if !item.title.isEmpty {
                    Text(item.title).font(.system(size: cardFontSize + 1, weight: .semibold)).lineLimit(1)
                }
                if item.isImg {
                    Group {
                        if let img = ImageCache.thumbnail(forKey: "fav-\(item.id)", raw: item.src, maxPixelSize: 256) {
                            Image(nsImage: img).resizable().scaledToFit().frame(maxHeight: 64)
                        } else {
                            Text("图片不可用").foregroundColor(.secondary)
                        }
                    }
                    .cornerRadius(4)
                } else {
                    Text(trimHead(item.text))
                        .font(.system(size: cardFontSize))
                        .foregroundColor(item.title.isEmpty ? .primary : .secondary)
                        .lineLimit(2)
                }
                if let p = catpath {
                    Text("📍 \(p)").font(.system(size: 10)).foregroundColor(Color.accentColor)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
            .onTapGesture(count: 2) { onCopy(); onCopyPaste() }
            .onTapGesture { onCopy() }

            Text(fmtDate(item.created)).font(.system(size: 10)).foregroundColor(.secondary)
        }
        .padding(8)
        .background(Color(.controlBackgroundColor))
        .cornerRadius(6)
        .overlay(alignment: .topTrailing) {
            if hovered {
                HStack(spacing: 6) {
                    Button { onPin() } label: { Image(systemName: item.pin ? "pin.slash" : "pin") }
                        .buttonStyle(.plain).help(item.pin ? "取消置顶" : "置顶")
                    Button { onEdit() } label: { Image(systemName: "pencil") }
                        .buttonStyle(.plain).help("编辑")
                    Button { onDel() } label: { Image(systemName: "trash") }
                        .buttonStyle(.plain).help("删除")
                }
                .font(.system(size: 10))
                .padding(4)
                .background(Color(.controlBackgroundColor))
                .cornerRadius(5)
                .overlay(RoundedRectangle(cornerRadius: 5).strokeBorder(Color.gray.opacity(0.3)))
                .padding(4)
            }
        }
        .onHover { hovered = $0 }
        .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(item.pin ? Color.accentColor : .clear, lineWidth: 1))
    }
}

// MARK: - 凭据组（一行一个账号）
struct CredGroupView: View {
    let item: FavItem
    @Binding var revealed: Bool
    let onCopy: (String) -> Void
    let onCopyPaste: () -> Void
    let onEdit: () -> Void
    let onPin: () -> Void
    let onDel: () -> Void
    @AppStorage("ClipBarCardSize") private var cardFontSize: Double = 12

    @State private var hovered = false

    var body: some View {
        Grid(alignment: .leading, horizontalSpacing: 8, verticalSpacing: 2) {
            ForEach(item.accounts.indices, id: \.self) { i in
                let a = item.accounts[i]
                GridRow {
                    cell(i == 0 ? (item.title.isEmpty ? "—" : item.title) : "", bold: i == 0)
                    cell(i == 0 ? item.host : "", mono: true)
                        .frame(minWidth: 100, alignment: .leading) // ≥ 15 字符（xxx.xxx.xxx.xxx）不被截断
                    cell(a.u, mono: true, copyValue: a.u)
                    passwordCell(a.p)
                    Text("").frame(width: 64)
                }
            }
            if item.accounts.isEmpty {
                GridRow {
                    cell(item.title.isEmpty ? "—" : item.title, bold: true)
                    cell(item.host, mono: true).frame(minWidth: 100, alignment: .leading)
                    cell("（无账号）").gridCellColumns(2)
                    Text("").frame(width: 64)
                }
            }
        }
        .padding(8)
        .background(Color(.controlBackgroundColor))
        .cornerRadius(6)
        .overlay(alignment: .topTrailing) {
            if hovered {
                HStack(spacing: 6) {
                    Button { onPin() } label: { Image(systemName: item.pin ? "pin.slash" : "pin") }
                        .buttonStyle(.plain).help(item.pin ? "取消置顶" : "置顶")
                    Button { onEdit() } label: { Image(systemName: "pencil") }
                        .buttonStyle(.plain).help("编辑")
                    Button { onDel() } label: { Image(systemName: "trash") }
                        .buttonStyle(.plain).help("删除")
                }
                .font(.system(size: 10))
                .padding(4)
                .background(Color(.controlBackgroundColor))
                .cornerRadius(5)
                .overlay(RoundedRectangle(cornerRadius: 5).strokeBorder(Color.gray.opacity(0.3)))
                .padding(4)
            }
        }
        .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(item.pin ? Color.accentColor : .clear, lineWidth: 1))
        .onHover { hovered = $0 }
    }

    private func cell(_ text: String, bold: Bool = false, mono: Bool = false, copyValue: String? = nil) -> some View {
        Group {
            if text.isEmpty && copyValue == nil {
                Text("")
            } else {
                Text(text)
                    .font(.system(size: cardFontSize - 1, weight: bold ? .semibold : .regular, design: mono ? .monospaced : .default))
                    .lineLimit(1)
                    .contentShape(Rectangle())
                    .onTapGesture(count: 2) {
                        let v = copyValue ?? text
                        if !v.isEmpty { onCopy(v); onCopyPaste() }
                    }
                    .onTapGesture {
                        let v = copyValue ?? text
                        if !v.isEmpty { onCopy(v) }
                    }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func passwordCell(_ p: String) -> some View {
        HStack(spacing: 4) {
            if p.isEmpty {
                Text("")
            } else {
                Text(revealed ? p : "••••••")
                    .font(.system(size: cardFontSize - 1, design: .monospaced))
                    .lineLimit(1)
                    .contentShape(Rectangle())
                    .onTapGesture(count: 2) { onCopy(p); onCopyPaste() }
                    .onTapGesture { onCopy(p) }
                Image(systemName: revealed ? "eye" : "eye.slash")
                    .font(.system(size: 9))
                    .foregroundColor(.secondary)
                    .contentShape(Rectangle())
                    .onTapGesture { revealed.toggle() }
            }
        }
        // 密码列不拉伸：紧贴内容，右侧只留固定按钮位，空由前面几列分摊
    }
}

