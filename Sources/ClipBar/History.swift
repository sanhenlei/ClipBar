import Foundation
import SwiftUI
import AppKit
import Combine

// MARK: - 剪贴板历史（独立于收藏数据，存 UserDefaults）
struct ClipEntry: Identifiable, Codable {
    let id: UUID
    let type: String // "text" | "img"
    let content: String
    let timestamp: Date
    let width: CGFloat?
    let height: CGFloat?

    var isImg: Bool { type == "img" }
}

final class ClipboardHistory: ObservableObject {
    @Published var items: [ClipEntry] = []
    var maxCount: Int
    private let defaults: UserDefaults
    private let saveKey = "ClipBarHistoryData_v1"

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        self.maxCount = defaults.object(forKey: "ClipBarHistMax") as? Int ?? 50
        load()
    }

    func add(type: String, content: String, width: CGFloat? = nil, height: CGFloat? = nil) {
        if let first = items.first, first.type == type, first.content == content,
           !items.dropFirst().contains(where: { $0.type == type && $0.content == content }) {
            return
        }
        items.removeAll { $0.type == type && $0.content == content }
        let e = ClipEntry(id: UUID(), type: type, content: content, timestamp: Date(), width: width, height: height)
        items.insert(e, at: 0)
        if items.count > maxCount { items = Array(items.prefix(maxCount)) }
        save()
    }

    func promote(id: UUID) {
        guard let existing = items.first(where: { $0.id == id }) else { return }
        items.removeAll { $0.id == id || ($0.type == existing.type && $0.content == existing.content) }
        let promoted = ClipEntry(
            id: existing.id,
            type: existing.type,
            content: existing.content,
            timestamp: Date(),
            width: existing.width,
            height: existing.height
        )
        items.insert(promoted, at: 0)
        save()
    }

    func remove(_ e: ClipEntry) {
        items.removeAll { $0.id == e.id }
        save()
    }

    /// 调整历史上限（10-500），缩减时保留最新
    func setMax(_ n: Int) {
        maxCount = max(10, min(500, n))
        defaults.set(maxCount, forKey: "ClipBarHistMax")
        if items.count > maxCount {
            items = Array(items.prefix(maxCount))
            save()
        }
    }

    private func save() {
        if let encoded = try? JSONEncoder().encode(items) {
            defaults.set(encoded, forKey: saveKey)
        }
    }

    private func load() {
        if let data = defaults.data(forKey: saveKey),
           let decoded = try? JSONDecoder().decode([ClipEntry].self, from: data) {
            items = decoded
        }
    }
}

// MARK: - 剪贴板监控（App 存活期间常驻，App 退出即停止——原生进程不随窗口关闭休眠）
final class ClipboardManager: ObservableObject {
    private var timer: Timer?
    private var lastChangeCount: Int = 0
    private var pendingHistoryCopy: (changeCount: Int, entryId: UUID)?
    private let pasteboard = NSPasteboard.general
    weak var history: ClipboardHistory?

    func start() {
        lastChangeCount = pasteboard.changeCount
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { [weak self] _ in
            self?.check()
        }
    }

    func markHistoryCopy(entryId: UUID) {
        pendingHistoryCopy = (pasteboard.changeCount, entryId)
    }

    deinit { timer?.invalidate() }

    private func check() {
        let current = pasteboard.changeCount
        guard current != lastChangeCount else { return }
        lastChangeCount = current

        let pending = pendingHistoryCopy
        pendingHistoryCopy = nil
        if let pending, pending.changeCount == current {
            DispatchQueue.main.async {
                self.history?.promote(id: pending.entryId)
            }
            return
        }

        if let image = NSImage(pasteboard: pasteboard),
           let tiff = image.tiffRepresentation,
           let bitmap = NSBitmapImageRep(data: tiff),
           let png = bitmap.representation(using: .png, properties: [:]) {
            let base64 = png.base64EncodedString()
            if base64.count < 4 * 1024 * 1024 {
                let size = image.size
                DispatchQueue.main.async {
                    self.history?.add(type: "img", content: base64, width: size.width, height: size.height)
                }
                return
            }
        }

        if let text = pasteboard.string(forType: .string), !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            DispatchQueue.main.async {
                self.history?.add(type: "text", content: text)
            }
        }
    }
}

// MARK: - 历史页视图
struct HistoryView: View {
    @ObservedObject var history: ClipboardHistory
    var onRequestFavText: (String) -> Void
    var onRequestFavImg: (String) -> Void
    var onDidCopyEntry: (ClipEntry) -> Void = { _ in }
    var onPasteEntry: (ClipEntry) -> Void = { _ in }
    var onNotify: (String) -> Void

    @State private var kw = ""
    @State private var tab = 0 // 0 全部 1 文字 2 图片
    @State private var preview: NSImage?

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Picker("", selection: $tab) {
                    Text("全部").tag(0)
                    Text("文字").tag(1)
                    Text("图片").tag(2)
                }
                .pickerStyle(.segmented)
                .frame(width: 150)
                HStack(spacing: 6) {
                    Image(systemName: "magnifyingglass").foregroundColor(.secondary).font(.system(size: 10))
                    TextField("搜索历史…", text: $kw).textFieldStyle(.plain).font(.system(size: 12))
                    if !kw.isEmpty {
                        Image(systemName: "xmark.circle.fill").foregroundColor(.secondary).font(.system(size: 10))
                            .contentShape(Rectangle())
                            .onTapGesture { kw = "" }
                    }
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
                .background(Color(.controlBackgroundColor))
                .cornerRadius(6)
            }
            .padding(8)
            .frame(maxWidth: .infinity, alignment: .leading)

            let list = history.items.filter { e in
                let typeOK = tab == 0 || e.type == (tab == 1 ? "text" : "img")
                let kwOK = kw.isEmpty || (!e.isImg && e.content.localizedCaseInsensitiveContains(kw))
                return typeOK && kwOK
            }

            if list.isEmpty {
                Spacer()
                Text(kw.isEmpty ? "暂无记录" : "无匹配记录").foregroundColor(.secondary).font(.system(size: 13))
                Spacer()
            } else {
                ScrollView {
                    LazyVStack(spacing: 4) {
                        ForEach(list) { e in
                            if e.isImg {
                                historyImgRow(e)
                            } else {
                                historyTextRow(e)
                            }
                        }
                    }
                    .padding(8)
                }
            }
        }
        .sheet(item: Binding(
            get: { preview.map { PreviewWrapper(image: $0) } },
            set: { if $0 == nil { preview = nil } }
        )) { w in
            VStack {
                Image(nsImage: w.image).resizable().scaledToFit().frame(maxHeight: 460)
                Button("关闭") { preview = nil }.padding(.top, 8)
            }
            .padding(16)
        }
    }

    private func historyTextRow(_ e: ClipEntry) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Text(e.content)
                .font(.system(size: 12))
                .lineLimit(3)
                .frame(maxWidth: .infinity, alignment: .leading)
            VStack(alignment: .trailing, spacing: 4) {
                Text(fmtDate(e.timestamp.timeIntervalSince1970 * 1000)).font(.system(size: 10)).foregroundColor(.secondary)
                HStack(spacing: 6) {
                    Button { onRequestFavText(e.content) } label: { Image(systemName: "star") }.buttonStyle(.plain).help("收藏")
                    Button { history.remove(e) } label: { Image(systemName: "trash").font(.system(size: 10)) }
                        .buttonStyle(.plain).foregroundColor(.secondary)
                }
            }
        }
        .padding(8)
        .background(Color(.controlBackgroundColor))
        .cornerRadius(6)
        .contentShape(Rectangle())
        .onTapGesture(count: 2) {
            triggerHistoryCopy(e, copy: { copyText(e.content) }, paste: true, notice: nil)
        }
        .onTapGesture {
            triggerHistoryCopy(e, copy: { copyText(e.content) }, paste: false, notice: "已复制")
        }
    }

    private func historyImgRow(_ e: ClipEntry) -> some View {
        HStack(spacing: 8) {
            Group {
                if let data = Data(base64Encoded: e.content), let img = NSImage(data: data) {
                    Image(nsImage: img).resizable().scaledToFit().frame(height: 64).cornerRadius(4)
                } else {
                    Rectangle().fill(Color.gray.opacity(0.2)).frame(height: 64)
                }
            }
            Spacer()
            VStack(alignment: .trailing, spacing: 6) {
                Text(fmtDate(e.timestamp.timeIntervalSince1970 * 1000)).font(.system(size: 10)).foregroundColor(.secondary)
                HStack(spacing: 6) {
                    Button { onRequestFavImg(e.content) } label: { Image(systemName: "star") }.buttonStyle(.plain).help("收藏")
                    Button {
                        if let data = Data(base64Encoded: e.content), let img = NSImage(data: data) { preview = img }
                    } label: { Image(systemName: "magnifyingglass") }.buttonStyle(.plain).help("预览大图")
                    Button { history.remove(e) } label: { Image(systemName: "trash").font(.system(size: 10)) }
                        .buttonStyle(.plain).foregroundColor(.secondary)
                }
            }
        }
        .padding(8)
        .background(Color(.controlBackgroundColor))
        .cornerRadius(6)
        .contentShape(Rectangle())
        .onTapGesture(count: 2) {
            triggerHistoryCopy(e, copy: { copyImage(e.content) }, paste: true, notice: nil)
        }
        .onTapGesture {
            triggerHistoryCopy(e, copy: { copyImage(e.content) }, paste: false, notice: "已复制图片")
        }
    }

    private func triggerHistoryCopy(_ e: ClipEntry, copy: () -> Bool, paste: Bool, notice: String?) {
        guard copy() else { return }
        onDidCopyEntry(e)
        if paste {
            onPasteEntry(e)
        } else if let notice {
            onNotify(notice)
        }
    }
}
