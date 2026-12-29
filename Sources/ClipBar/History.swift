import Foundation
import SwiftUI
import AppKit
import Combine
import CryptoKit

private func sha256Hex(_ data: Data) -> String {
    SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
}

// MARK: - 剪贴板历史（独立于收藏数据，持久化到 Application Support/ClipBar/history.json；图片独立存至 images/ 目录）
struct ClipEntry: Identifiable, Codable {
    let id: UUID
    let type: String // "text" | "img"
    let content: String // 文本内容；旧版图片为 base64；文件化图片为空串
    let timestamp: Date
    let width: CGFloat?
    let height: CGFloat?
    let imageFile: String? // 相对 images/ 的文件名，如 "<uuid>.png"
    let contentHash: String? // 原始 PNG 字节 SHA-256 十六进制

    var isImg: Bool { type == "img" }
    var isFileBackedImg: Bool { isImg && imageFile != nil }

    init(
        id: UUID,
        type: String,
        content: String,
        timestamp: Date,
        width: CGFloat? = nil,
        height: CGFloat? = nil,
        imageFile: String? = nil,
        contentHash: String? = nil
    ) {
        self.id = id
        self.type = type
        self.content = content
        self.timestamp = timestamp
        self.width = width
        self.height = height
        self.imageFile = imageFile
        self.contentHash = contentHash
    }
}

final class ClipboardHistory: ObservableObject {
    @Published var items: [ClipEntry] = []
    @Published private(set) var scrollToTopToken: Int = 0
    var maxCount: Int
    private let defaults: UserDefaults
    private let fileURL: URL?
    private let imagesDirURL: URL?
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
        if let url = self.fileURL {
            self.imagesDirURL = url.deletingLastPathComponent().appendingPathComponent("images", isDirectory: true)
        } else {
            self.imagesDirURL = nil
        }
        let savedMax = defaults.object(forKey: "ClipBarHistMax") as? Int ?? 50
        self.maxCount = max(10, min(500, savedMax))
        load()
    }

    func imageURL(for entry: ClipEntry) -> URL? {
        guard let dir = imagesDirURL, let file = entry.imageFile, !file.isEmpty else { return nil }
        return dir.appendingPathComponent(file)
    }

    func imageBase64ForFavorite(_ entry: ClipEntry) -> String? {
        if let url = imageURL(for: entry) {
            return autoreleasepool {
                guard let data = try? Data(contentsOf: url) else { return nil }
                return data.base64EncodedString()
            }
        }
        return entry.content.isEmpty ? nil : entry.content
    }

    private func isSameEntry(_ a: ClipEntry, _ b: ClipEntry) -> Bool {
        guard a.type == b.type else { return false }
        if a.isImg {
            if let ha = a.contentHash, let hb = b.contentHash {
                return ha == hb
            }
            if !a.content.isEmpty && !b.content.isEmpty {
                return a.content == b.content
            }
            return a.id == b.id
        }
        return a.content == b.content
    }

    func add(type: String, content: String, width: CGFloat? = nil, height: CGFloat? = nil) {
        if let first = items.first, first.type == type, first.content == content,
           !items.dropFirst().contains(where: { $0.type == type && $0.content == content }) {
            return
        }
        let removed = items.filter { $0.type == type && $0.content == content }
        items.removeAll { $0.type == type && $0.content == content }
        let e = ClipEntry(id: UUID(), type: type, content: content, timestamp: Date(), width: width, height: height)
        items.insert(e, at: 0)
        var evicted = removed
        if items.count > maxCount {
            evicted.append(contentsOf: items.dropFirst(maxCount))
            items = Array(items.prefix(maxCount))
        }
        deleteUnreferencedImageFiles(from: evicted)
        save()
    }

    func addImage(pngData: Data, width: CGFloat? = nil, height: CGFloat? = nil) {
        guard let dir = imagesDirURL else {
            add(type: "img", content: pngData.base64EncodedString(), width: width, height: height)
            return
        }
        let hash = sha256Hex(pngData)
        let fm = FileManager.default
        if let first = items.first, first.isImg, first.contentHash == hash,
           !items.dropFirst().contains(where: { $0.isImg && $0.contentHash == hash }),
           let existingFile = first.imageFile,
           fm.fileExists(atPath: dir.appendingPathComponent(existingFile).path) {
            return
        }

        let matching = items.filter { $0.isImg && $0.contentHash == hash }
        var reuseFile: String?
        for m in matching {
            if let f = m.imageFile, fm.fileExists(atPath: dir.appendingPathComponent(f).path) {
                reuseFile = f
                break
            }
        }

        let id = UUID()
        let filename: String
        if let existing = reuseFile {
            filename = existing
        } else {
            filename = "\(id.uuidString).png"
            try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
            guard (try? pngData.write(to: dir.appendingPathComponent(filename), options: .atomic)) != nil else {
                return
            }
        }

        items.removeAll { $0.isImg && $0.contentHash == hash }
        let entry = ClipEntry(
            id: id,
            type: "img",
            content: "",
            timestamp: Date(),
            width: width,
            height: height,
            imageFile: filename,
            contentHash: hash
        )
        items.insert(entry, at: 0)

        var evicted = matching
        if items.count > maxCount {
            evicted.append(contentsOf: items.dropFirst(maxCount))
            items = Array(items.prefix(maxCount))
        }
        deleteUnreferencedImageFiles(from: evicted)
        save()
    }

    func promote(id: UUID) {
        guard let existing = items.first(where: { $0.id == id }) else { return }
        let removed = items.filter { $0.id != id && isSameEntry($0, existing) }
        items.removeAll { $0.id == id || isSameEntry($0, existing) }
        let promoted = ClipEntry(
            id: existing.id,
            type: existing.type,
            content: existing.content,
            timestamp: Date(),
            width: existing.width,
            height: existing.height,
            imageFile: existing.imageFile,
            contentHash: existing.contentHash
        )
        items.insert(promoted, at: 0)
        deleteUnreferencedImageFiles(from: removed)
        save()
    }

    func remove(_ e: ClipEntry) {
        items.removeAll { $0.id == e.id }
        deleteUnreferencedImageFiles(from: [e])
        save()
    }

    /// 调整历史上限（10-500），缩减时保留最新
    func setMax(_ n: Int) {
        maxCount = max(10, min(500, n))
        defaults.set(maxCount, forKey: "ClipBarHistMax")
        if items.count > maxCount {
            let evicted = Array(items.dropFirst(maxCount))
            items = Array(items.prefix(maxCount))
            deleteUnreferencedImageFiles(from: evicted)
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

    private func deleteUnreferencedImageFiles(from removed: [ClipEntry]) {
        guard let dir = imagesDirURL, !removed.isEmpty else { return }
        let activeFiles = Set(items.compactMap(\.imageFile))
        let toDelete = Set(removed.compactMap(\.imageFile)).subtracting(activeFiles)
        guard !toDelete.isEmpty else { return }
        saveQueue.async {
            let fm = FileManager.default
            for file in toDelete {
                try? fm.removeItem(at: dir.appendingPathComponent(file))
            }
        }
    }

    private func pruneOrphanImageFiles() {
        guard let dir = imagesDirURL else { return }
        let activeFiles = Set(items.compactMap(\.imageFile))
        saveQueue.async {
            let fm = FileManager.default
            guard let files = try? fm.contentsOfDirectory(atPath: dir.path) else { return }
            for name in files where name.hasSuffix(".png") && !activeFiles.contains(name) {
                try? fm.removeItem(at: dir.appendingPathComponent(name))
            }
        }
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

    private func migrateLegacyImagesIfNeeded() -> Bool {
        guard let dir = imagesDirURL else { return false }
        let fm = FileManager.default
        var migrated = false
        for i in items.indices {
            let e = items[i]
            guard e.isImg, e.imageFile == nil, !e.content.isEmpty else { continue }
            let didMigrate: Bool = autoreleasepool {
                guard let data = decodeBase64ImageData(e.content) else { return false }
                let hash = sha256Hex(data)
                let filename = "\(e.id.uuidString).png"
                try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
                guard (try? data.write(to: dir.appendingPathComponent(filename), options: .atomic)) != nil else {
                    return false
                }
                items[i] = ClipEntry(
                    id: e.id,
                    type: e.type,
                    content: "",
                    timestamp: e.timestamp,
                    width: e.width,
                    height: e.height,
                    imageFile: filename,
                    contentHash: hash
                )
                return true
            }
            if didMigrate { migrated = true }
        }
        return migrated
    }

    private func load() {
        if let url = fileURL {
            if let data = try? Data(contentsOf: url),
               let decoded = try? JSONDecoder().decode([ClipEntry].self, from: data) {
                items = Array(decoded.prefix(maxCount))
                if migrateLegacyImagesIfNeeded() {
                    save()
                }
                pruneOrphanImageFiles()
                return
            }
            // 首次迁移：从旧版 UserDefaults 读取历史记录并迁移到独立文件
            if let legacy = defaults.data(forKey: saveKey),
               let decoded = try? JSONDecoder().decode([ClipEntry].self, from: legacy) {
                items = Array(decoded.prefix(maxCount))
                _ = migrateLegacyImagesIfNeeded()
                if let encoded = try? JSONEncoder().encode(items) {
                    let dir = url.deletingLastPathComponent()
                    try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
                    if (try? encoded.write(to: url, options: .atomic)) != nil {
                        defaults.removeObject(forKey: saveKey)
                    }
                }
                pruneOrphanImageFiles()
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

    /// 原始 PNG 字节上限（3 MB）
    private static let maxRawImageBytes = 3 * 1024 * 1024
    /// 单条纯文本上限（1 MB UTF-8）
    private static let maxTextBytes = 1 * 1024 * 1024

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

        // 优先直接读取 PNG 避免重复编解码；仅通过 ImageIO 读取头部尺寸，不解码整张位图
        if let pngData = pasteboard.data(forType: .png) {
            if pngData.count < Self.maxRawImageBytes {
                processQueue.async { [weak self] in
                    let size = autoreleasepool { imagePixelSize(from: pngData) }
                    DispatchQueue.main.async {
                        self?.history?.addImage(pngData: pngData, width: size?.width, height: size?.height)
                    }
                }
                return
            }
        } else if !hasFileURL, let tiffData = pasteboard.data(forType: .tiff) {
            // 复制 Finder 文件时剪贴板会附带文件图标 TIFF，跳过避免把文件夹图标记成图片历史
            processQueue.async { [weak self] in
                let result: (Data, CGSize)? = autoreleasepool {
                    guard let bitmap = NSBitmapImageRep(data: tiffData),
                          let pngData = bitmap.representation(using: .png, properties: [:]),
                          pngData.count < Self.maxRawImageBytes else { return nil }
                    return (pngData, bitmap.size)
                }
                guard let (pngData, size) = result else { return }
                DispatchQueue.main.async {
                    self?.history?.addImage(pngData: pngData, width: size.width, height: size.height)
                }
            }
            return
        }

        if let text = pasteboard.string(forType: .string),
           text.utf8.count <= Self.maxTextBytes,
           !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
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
            Text(historyPreviewText(e.content))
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
        let imgURL = history.imageURL(for: e)
        let cachedThumb = imgURL.flatMap { ImageCache.thumbnail(forKey: "hist-\(e.id.uuidString)", fileURL: $0) }
            ?? ImageCache.thumbnail(forKey: "hist-\(e.id.uuidString)", raw: e.content)
        let copyAction: () -> Bool = {
            if let url = imgURL { return copyImage(fileURL: url) }
            return copyImage(e.content)
        }
        return HStack(spacing: 8) {
            Group {
                if let img = cachedThumb {
                    Image(nsImage: img).resizable().scaledToFit().frame(height: 64).cornerRadius(4)
                } else {
                    Rectangle().fill(Color.gray.opacity(0.2)).frame(height: 64)
                }
            }
            Spacer()
            VStack(alignment: .trailing, spacing: 6) {
                Text(fmtDate(e.timestamp.timeIntervalSince1970 * 1000)).font(.system(size: 10)).foregroundColor(.secondary)
                HStack(spacing: 6) {
                    Button {
                        if let raw = history.imageBase64ForFavorite(e) { onRequestFavImg(raw) }
                    } label: { Image(systemName: "star") }.buttonStyle(.plain).help("收藏")
                    Button {
                        let full = imgURL.flatMap { ImageCache.fullImage(fileURL: $0) } ?? ImageCache.fullImage(raw: e.content)
                        if let img = full { previewItem = PreviewWrapper(image: img) }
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
            triggerHistoryCopy(e, copy: copyAction, paste: true, notice: nil)
        }
        .onTapGesture {
            triggerHistoryCopy(e, copy: copyAction, paste: false, notice: "已复制图片")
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
