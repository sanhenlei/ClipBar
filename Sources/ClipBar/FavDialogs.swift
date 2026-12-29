import SwiftUI

// MARK: - 弹窗状态（sheet(item:) 用）
struct TextDialogState: Identifiable {
    let id = UUID()
    let editing: FavItem?
    let initialText: String
}

struct CredDialogState: Identifiable {
    let id = UUID()
    let editing: FavItem?
}

struct ImgDialogState: Identifiable {
    let id = UUID()
    let src: String
    let editing: FavItem?
}

// MARK: - 分类选择器（含就地新建分类）
struct CatPicker: View {
    private struct Entry: Identifiable {
        let cat: Cat
        let path: String
        var id: String { cat.id }
    }

    @ObservedObject var store: Store
    @Binding var selection: String
    @State private var showNew = false
    @State private var newName = ""

    private var sorted: [Entry] {
        store.data.cats
            .map { Entry(cat: $0, path: store.pathName($0.id)) }
            .sorted { $0.path < $1.path }
    }

    var body: some View {
        Menu {
            ForEach(sorted) { entry in
                Button(entry.path) { selection = entry.cat.id }
            }
            Divider()
            Button("＋ 新建分类…") { showNew = true }
        } label: {
            Label(store.pathName(selection), systemImage: "folder")
                .font(.system(size: 12))
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .alert("新建分类（加到当前所选之下）", isPresented: $showNew) {
            TextField("分类名", text: $newName)
            Button("新建") {
                let name = newName.trimmingCharacters(in: .whitespaces)
                if !name.isEmpty { selection = store.addCat(name, under: selection).id }
                newName = ""
            }
            Button("取消", role: .cancel) { newName = "" }
        }
    }
}

// MARK: - 文本条目 新建/编辑
struct TextItemSheet: View {
    @ObservedObject var store: Store
    let state: TextDialogState
    let onDone: (_ saved: Bool) -> Void

    @State private var title = ""
    @State private var text = ""
    @State private var catId = ""

    private var canSave: Bool {
        !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var body: some View {
        VStack(spacing: 10) {
            Text(state.editing == nil ? "收藏到分类" : "编辑内容").font(.system(size: 14, weight: .semibold))
            TextField("备注（可选），如：生产环境-订单库", text: $title)
                .textFieldStyle(.roundedBorder)
            TextEditor(text: $text)
                .font(.system(size: 12))
                .frame(minHeight: 120)
                .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(Color.gray.opacity(0.35)))
            CatPicker(store: store, selection: $catId)
            HStack {
                Spacer()
                Button("取消") { onDone(false) }
                Button(state.editing == nil ? "保存" : "保存修改") {
                    guard canSave else { return }
                    let t = title.trimmingCharacters(in: .whitespaces)
                    if let e = state.editing {
                        store.updateItem(id: e.id) { $0.text = text; $0.title = t; $0.cat = catId }
                    } else {
                        store.addText(cat: catId, text: text, title: t)
                    }
                    onDone(true)
                }
                .disabled(!canSave)
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(16)
        .frame(width: 420)
        .onAppear {
            if let e = state.editing {
                title = e.title
                text = e.text
                catId = e.cat
            } else {
                text = state.initialText
                catId = store.selectedCat
            }
        }
    }
}

// MARK: - 服务器账号 新建/编辑
struct CredSheet: View {
    private struct EditableAccount: Identifiable {
        let id = UUID()
        var u: String
        var p: String
    }

    @ObservedObject var store: Store
    let state: CredDialogState
    let onDone: (_ saved: Bool) -> Void

    @State private var title = ""
    @State private var host = ""
    @State private var accounts: [EditableAccount] = []
    @State private var catId = ""

    private var canSave: Bool {
        !title.trimmingCharacters(in: .whitespaces).isEmpty || !host.trimmingCharacters(in: .whitespaces).isEmpty
    }

    var body: some View {
        VStack(spacing: 10) {
            Text(state.editing == nil ? "新建服务器账号" : "编辑服务器账号").font(.system(size: 14, weight: .semibold))
            TextField("备注（可选），如：生产环境-订单库", text: $title).textFieldStyle(.roundedBorder)
            TextField("主机 / IP，如：10.209.180.201", text: $host).textFieldStyle(.roundedBorder)
            ForEach($accounts) { $acc in
                HStack(spacing: 6) {
                    TextField("用户名", text: $acc.u).textFieldStyle(.roundedBorder)
                    SecureField("密码", text: $acc.p).textFieldStyle(.roundedBorder)
                    Button {
                        let targetId = acc.id
                        accounts.removeAll { $0.id == targetId }
                    } label: { Image(systemName: "minus.circle") }
                        .buttonStyle(.plain).foregroundColor(.secondary)
                }
            }
            Button("＋ 添加账号") { accounts.append(EditableAccount(u: "", p: "")) }
                .frame(maxWidth: .infinity, alignment: .leading)
            CatPicker(store: store, selection: $catId)
            HStack {
                Spacer()
                Button("取消") { onDone(false) }
                Button("保存") {
                    let t = title.trimmingCharacters(in: .whitespaces)
                    let h = host.trimmingCharacters(in: .whitespaces)
                    guard !t.isEmpty || !h.isEmpty else { return }
                    let cleaned = accounts
                        .map { Account(u: $0.u, p: $0.p) }
                        .filter { !$0.u.isEmpty || !$0.p.isEmpty }
                    if let e = state.editing {
                        store.updateItem(id: e.id) { $0.title = t; $0.host = h; $0.accounts = cleaned; $0.cat = catId }
                    } else {
                        store.addCred(cat: catId, title: t, host: h, accounts: cleaned)
                    }
                    onDone(true)
                }
                .disabled(!canSave)
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(16)
        .frame(width: 460)
        .onAppear {
            if let e = state.editing {
                title = e.title
                host = e.host
                accounts = e.accounts.isEmpty
                    ? [EditableAccount(u: "", p: "")]
                    : e.accounts.map { EditableAccount(u: $0.u, p: $0.p) }
                catId = e.cat
            } else {
                accounts = [EditableAccount(u: "", p: "")]
                catId = store.selectedCat
            }
        }
    }
}

// MARK: - 图片收藏/编辑
struct ImgSheet: View {
    @ObservedObject var store: Store
    let state: ImgDialogState
    let onDone: (_ saved: Bool) -> Void

    @State private var title = ""
    @State private var catId = ""

    var body: some View {
        let rawSrc = state.editing?.src ?? state.src
        let cacheKey = state.editing.map { "fav-\($0.id)" } ?? "sheet-img"
        VStack(spacing: 10) {
            Text(state.editing == nil ? "收藏图片到分类" : "编辑图片").font(.system(size: 14, weight: .semibold))
            Group {
                if let img = ImageCache.thumbnail(forKey: cacheKey, raw: rawSrc, maxPixelSize: 512) {
                    Image(nsImage: img).resizable().scaledToFit().frame(maxHeight: 160)
                } else {
                    Text("图片不可用").foregroundColor(.secondary)
                }
            }
            .frame(maxWidth: .infinity)
            .padding(6)
            .background(Color(.controlBackgroundColor))
            .cornerRadius(6)
            TextField("备注（可选）", text: $title).textFieldStyle(.roundedBorder)
            CatPicker(store: store, selection: $catId)
            HStack {
                Spacer()
                Button("取消") { onDone(false) }
                Button("保存") {
                    let t = title.trimmingCharacters(in: .whitespaces)
                    if let e = state.editing {
                        store.updateItem(id: e.id) { $0.title = t; $0.cat = catId }
                    } else {
                        store.addImg(cat: catId, src: state.src, title: t)
                    }
                    onDone(true)
                }
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(16)
        .frame(width: 420)
        .onAppear {
            if let e = state.editing {
                title = e.title
                catId = e.cat
            } else {
                catId = store.selectedCat
            }
        }
    }
}
