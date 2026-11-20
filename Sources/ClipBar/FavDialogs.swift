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
    @ObservedObject var store: Store
    @Binding var selection: String
    @State private var showNew = false
    @State private var newName = ""

    private var sorted: [Cat] {
        store.data.cats.sorted { store.pathName($0.id) < store.pathName($1.id) }
    }

    var body: some View {
        Menu {
            ForEach(sorted) { c in
                Button(store.pathName(c.id)) { selection = c.id }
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
    let onDone: () -> Void

    @State private var title = ""
    @State private var text = ""
    @State private var catId = ""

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
                Button("取消") { onDone() }
                Button(state.editing == nil ? "保存" : "保存修改") {
                    let t = title.trimmingCharacters(in: .whitespaces)
                    if let e = state.editing {
                        store.updateItem(id: e.id) { $0.text = text; $0.title = t; $0.cat = catId }
                    } else {
                        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
                        store.addText(cat: catId, text: text, title: t)
                    }
                    onDone()
                }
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
    @ObservedObject var store: Store
    let state: CredDialogState
    let onDone: () -> Void

    @State private var title = ""
    @State private var host = ""
    @State private var accounts: [Account] = []
    @State private var catId = ""

    var body: some View {
        VStack(spacing: 10) {
            Text(state.editing == nil ? "新建服务器账号" : "编辑服务器账号").font(.system(size: 14, weight: .semibold))
            TextField("备注（可选），如：生产环境-订单库", text: $title).textFieldStyle(.roundedBorder)
            TextField("主机 / IP，如：10.209.180.201", text: $host).textFieldStyle(.roundedBorder)
            ForEach(accounts.indices, id: \.self) { i in
                HStack(spacing: 6) {
                    TextField("用户名", text: $accounts[i].u).textFieldStyle(.roundedBorder)
                    SecureField("密码", text: $accounts[i].p).textFieldStyle(.roundedBorder)
                    Button { accounts.remove(at: i) } label: { Image(systemName: "minus.circle") }
                        .buttonStyle(.plain).foregroundColor(.secondary)
                }
            }
            Button("＋ 添加账号") { accounts.append(Account(u: "", p: "")) }
                .frame(maxWidth: .infinity, alignment: .leading)
            CatPicker(store: store, selection: $catId)
            HStack {
                Spacer()
                Button("取消") { onDone() }
                Button("保存") {
                    let t = title.trimmingCharacters(in: .whitespaces)
                    let h = host.trimmingCharacters(in: .whitespaces)
                    guard !t.isEmpty || !h.isEmpty else { return }
                    if let e = state.editing {
                        store.updateItem(id: e.id) { $0.title = t; $0.host = h; $0.accounts = accounts; $0.cat = catId }
                    } else {
                        store.addCred(cat: catId, title: t, host: h, accounts: accounts)
                    }
                    onDone()
                }
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(16)
        .frame(width: 460)
        .onAppear {
            if let e = state.editing {
                title = e.title
                host = e.host
                accounts = e.accounts.isEmpty ? [Account(u: "", p: "")] : e.accounts
                catId = e.cat
            } else {
                accounts = [Account(u: "", p: "")]
                catId = store.selectedCat
            }
        }
    }
}

// MARK: - 图片收藏/编辑
struct ImgSheet: View {
    @ObservedObject var store: Store
    let state: ImgDialogState
    let onDone: () -> Void

    @State private var title = ""
    @State private var catId = ""

    var body: some View {
        VStack(spacing: 10) {
            Text(state.editing == nil ? "收藏图片到分类" : "编辑图片").font(.system(size: 14, weight: .semibold))
            Group {
                if let data = Data(base64Encoded: state.editing?.src ?? state.src), let img = NSImage(data: data) {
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
                Button("取消") { onDone() }
                Button("保存") {
                    let t = title.trimmingCharacters(in: .whitespaces)
                    if let e = state.editing {
                        store.updateItem(id: e.id) { $0.title = t; $0.cat = catId }
                    } else {
                        store.addImg(cat: catId, src: state.src, title: t)
                    }
                    onDone()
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
