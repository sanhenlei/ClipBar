import Foundation
import SwiftUI
import AppKit
import Combine

// MARK: - 剪贴板历史（独立于收藏数据，持久化到 Application Support/ClipBar/history.json）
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
    @Published private(set) var scrollToTopToken: Int = 0
    var maxCount: Int
    private let defaults: UserDefaults
    private let fileURL: URL?
    private let saveKey = "ClipBarHistoryData_v1"
    private let saveQueue = DispatchQueue(label: "com.myproject.ClipBar.history.save", qos: .utility)

    static func defaultFileURL() -> URL {
        let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("ClipBar", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("history.json")
    }

    init(defaults: UserDefaults = .standard, fileURL: URL? = nil) {
        self.defaults = defaults
        // 显式传入 fileURL 或使用默认 UserDefaults.standard 时使用独立 JSON 文件，避免大图片塞爆 UserDefaults；
        // 单元测试仅传入隔离 UserDefaults 时仍落在该 suite 中，避免污染用户真实文件。
        if let fileURL {
            self.fileURL = fileURL
        } else if defaults === UserDefaults.standard {
            self.fileURL = Self.defaultFileURL()
        } else {
            self.fileURL = nil
        }
        let savedMax = defaults.object(forKey: "ClipBarHistMax") as? Int ?? 50
        self.maxCount = max(10, min(500, savedMax))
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

    /// 等待后台持久化队列写完（应用退出前或测试中使用）
    func flush() {
        saveQueue.sync {}
    }

    /// 通知历史列表滚动到顶部（窗口由隐藏恢复显示时调用）
    func requestScrollToTop() {
        scrollToTopToken += 1
    }

    private func save() {
        let snapshot = items
        if let url = fileURL {
            saveQueue.async {
                guard let encoded = try? JSONEncoder().encode(snapshot) else { return }
                let dir = url.deletingLastPathComponent()
                try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
                try? encoded.write(to: url, options: .atomic)
            }
        } else if let encoded = try? JSONEncoder().encode(snapshot) {
            defaults.set(encoded, forKey: saveKey)
        }
    }

    private func load() {
        if let url = fileURL {
            if let data = try? Data(contentsOf: url),
               let decoded = try? JSONDecoder().decode([ClipEntry].self, from: data) {
                items = Array(decoded.prefix(maxCount))
                return
            }
            // 首次迁移：从旧版 UserDefaults 读取历史记录并迁移到独立文件
            if let legacy = defaults.data(forKey: saveKey),
               let decoded = try? JSONDecoder().decode([ClipEntry].self, from: legacy) {
                items = Array(decoded.prefix(maxCount))
                if let encoded = try? JSONEncoder().encode(items) {
                    let dir = url.deletingLastPathComponent()
                    try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
                    if (try? encoded.write(to: url, options: .atomic)) != nil {
                        defaults.removeObject(forKey: saveKey)
                    }
                }
            }
            return
        }
        if let data = defaults.data(forKey: saveKey),
           let decoded = try? JSONDecoder().decode([ClipEntry].self, from: data) {
            items = Array(decoded.prefix(maxCount))
        }
    }
}

// MARK: - 剪贴板监控（App 存活期间常驻，App 退出即停止——原生进程不随窗口关闭休眠）
final class ClipboardManager: ObservableObject {
    private var timer: Timer?
    private var lastChangeCount: Int = 0
    private var pendingHistoryCopy: (changeCount: Int, entryId: UUID)?
    private let pasteboard = NSPasteboard.general
    private let processQueue = DispatchQueue(label: "com.myproject.ClipBar.clipboard.process", qos: .userInitiated)
    weak var history: ClipboardHistory?

    /// 遵循 nspasteboard.org 约定，忽略密码管理器等应用标记的敏感/临时剪贴板内容
    private static let ignoredPasteboardTypes: Set<NSPasteboard.PasteboardType> = [
        NSPasteboard.PasteboardType(rawValue: "org.nspasteboard.ConcealedType"),
        NSPasteboard.PasteboardType(rawValue: "org.nspasteboard.TransientType"),
        NSPasteboard.PasteboardType(rawValue: "org.nspasteboard.AutoGeneratedType"),
        NSPasteboard.PasteboardType(rawValue: "com.agilebits.onepassword"),
    ]

    /// 原始 PNG 字节上限（3 MB 编码为 Base64 后约 4 MB）
    private static let maxRawImageBytes = 3 * 1024 * 1024

    static func shouldIgnorePasteboardTypes(_ types: [NSPasteboard.PasteboardType]?) -> Bool {
        guard let types else { return false }
        return types.contains { ignoredPasteboardTypes.contains($0) }
    }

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

        let types = pasteboard.types
        if Self.shouldIgnorePasteboardTypes(types) {
            return
        }

        let hasFileURL = types?.contains(.fileURL) == true

        // 优先直接读取 PNG 避免重复编解码；大图片转码与 Base64 放到后台队列，不阻塞主线程
        if let pngData = pasteboard.data(forType: .png) {
            if pngData.count < Self.maxRawImageBytes {
                processQueue.async { [weak self] in
                    let bitmap = NSBitmapImageRep(data: pngData)
                    let size = bitmap?.size
                    let base64 = pngData.base64EncodedString()
                    DispatchQueue.main.async {
                        self?.history?.add(type: "img", content: base64, width: size?.width, height: size?.height)
                    }
                }
                return
            }
        } else if !hasFileURL, let tiffData = pasteboard.data(forType: .tiff) {
            // 复制 Finder 文件时剪贴板会附带文件图标 TIFF，跳过避免把文件夹图标记成图片历史
            processQueue.async { [weak self] in
                guard let bitmap = NSBitmapImageRep(data: tiffData),
                      let pngData = bitmap.representation(using: .png, properties: [:]),
                      pngData.count < Self.maxRawImageBytes else { return }
                let size = bitmap.size
                let base64 = pngData.base64EncodedString()
                DispatchQueue.main.async {
                    self?.history?.add(type: "img", content: base64, width: size.width, height: size.height)
                }
            }
            return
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
    @State private var previewItem: PreviewWrapper?
    private static let topAnchorID = "history-list-top"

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
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(spacing: 4) {
                            // 4pt 透明锚点 + 4pt 间距 = 与原 .padding(8) 完全一致的顶部留白
                            Color.clear
                                .frame(height: 4)
                                .id(Self.topAnchorID)
                            ForEach(list) { e in
                                if e.isImg {
                                    historyImgRow(e)
                                } else {
                                    historyTextRow(e)
                                }
                            }
                        }
                        .padding(.horizontal, 8)
                        .padding(.bottom, 8)
                    }
                    .onChange(of: history.scrollToTopToken) { _ in
                        DispatchQueue.main.async {
                            proxy.scrollTo(Self.topAnchorID, anchor: .top)
                        }
                    }
                }
            }
        }
        .sheet(item: $previewItem) { w in
            VStack {
                Image(nsImage: w.image).resizable().scaledToFit().frame(maxHeight: 460)
                Button("关闭") { previewItem = nil }.padding(.top, 8)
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
        let cachedImg = ImageCache.image(forKey: "hist-\(e.id.uuidString)", raw: e.content)
        return HStack(spacing: 8) {
            Group {
                if let img = cachedImg {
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
                        if let img = cachedImg { previewItem = PreviewWrapper(image: img) }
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
