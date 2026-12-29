import XCTest
import AppKit
@testable import ClipBar

final class StoreTests: XCTestCase {
    private func makeStore() -> Store {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("clipbar-test-\(UUID().uuidString).json")
        return Store(fileURL: url)
    }

    private func testJSON() throws -> String {
        let d = FavData(
            cats: [
                Cat(id: "r1", name: "全部分类", parent: ""),
                Cat(id: "c1", name: "工作", parent: "r1"),
                Cat(id: "c2", name: "服务器", parent: "c1"),
            ],
            items: [
                FavItem(id: "i1", cat: "c2", type: "text", text: "hello"),
                FavItem(id: "i2", cat: "c2", type: "cred", title: "生产库", host: "10.0.0.1", accounts: [Account(u: "root", p: "pw")]),
                FavItem(id: "i3", cat: "c1", type: "text", text: "todo"),
            ]
        )
        return String(data: try JSONEncoder().encode(d), encoding: .utf8)!
    }

    func testImportOverwrite() throws {
        let s = makeStore()
        let json = try testJSON()
        try s.loadJSON(json)
        try s.loadJSON(json) // 覆盖模式：重复导入直接替换，不得产生重复
        XCTAssertEqual(s.data.items.count, 3)
        XCTAssertEqual(s.data.cats.count, 3)
        let server = s.data.cats.first { $0.name == "服务器" }
        XCTAssertEqual(s.pathName(server!.id), "全部分类 / 工作 / 服务器")
    }

    func testDelCatCascades() throws {
        let s = makeStore()
        try s.loadJSON(try testJSON())
        let work = s.data.cats.first { $0.name == "工作" }!
        s.delCat(work.id) // 连带子分类与内容
        XCTAssertEqual(s.data.items.count, 0)
        XCTAssertEqual(s.data.cats.count, 1)
    }

    func testCanMoveRejectsDescendantAndRoot() throws {
        let s = makeStore()
        try s.loadJSON(try testJSON())
        let root = s.rootId
        let work = s.data.cats.first { $0.name == "工作" }!
        let server = s.data.cats.first { $0.name == "服务器" }!
        XCTAssertFalse(s.canMove(root, to: work.id)) // 根不可移动
        XCTAssertFalse(s.canMove(work.id, to: server.id)) // 不能移到自己的后代
        XCTAssertTrue(s.canMove(server.id, to: root))
    }

    func testReorderRespectsPin() throws {
        let s = makeStore()
        let cat = s.addCat("测试", under: s.rootId).id // 非根分类才走置顶 + order 排序
        s.addText(cat: cat, text: "a", title: "")
        s.addText(cat: cat, text: "b", title: "")
        s.addText(cat: cat, text: "c", title: "")
        s.addText(cat: cat, text: "d", title: "")
        let ids = s.displayItems(catId: cat, kw: "").list.map(\.id)
        let oldest = ids.last! // d 排最后
        s.togglePin(ids[0]) // 置顶最新一条
        s.reorderItem(oldest, target: ids[0], before: true, in: cat, kind: "card")
        let after = s.displayItems(catId: cat, kw: "").list
        XCTAssertEqual(after.first?.pin, true) // 置顶仍在最前
        XCTAssertEqual(after[1].text, "a") // 被拖项钳制到置顶之后
    }

    func testRootRecentViewShows20NonCred() throws {
        let s = makeStore()
        try s.loadJSON(try testJSON())
        let (list, isRecent) = s.displayItems(catId: s.rootId, kw: "")
        XCTAssertTrue(isRecent)
        XCTAssertFalse(list.contains { $0.isCred }) // 根分类最近视图不含凭据
        for i in 0..<(list.count - 1) {
            XCTAssertGreaterThanOrEqual(list[i].created, list[i + 1].created)
        }
    }

    func testBoundStorageUnavailableDoesNotOverwriteAndRecovers() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("clipbar-bound-test-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let suiteName = "ClipBarStoreTests-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let mirrorURL = dir.appendingPathComponent("mirror.json")
        let boundURL = dir.appendingPathComponent("cloud/clip-favs-data.json")
        try Data(testJSON().utf8).write(to: mirrorURL, options: .atomic)
        defaults.set(boundURL.path, forKey: "ClipBarStoreURL")

        let s = Store(mirrorURL: mirrorURL, defaults: defaults, startRetryTimer: false)
        XCTAssertTrue(s.isBound)
        XCTAssertTrue(s.boundStoragePending)
        XCTAssertEqual(s.data.items.count, 3)
        XCTAssertFalse(FileManager.default.fileExists(atPath: boundURL.path))

        s.save()
        XCTAssertFalse(FileManager.default.fileExists(atPath: boundURL.path))

        // 模拟云盘就绪并写入新数据
        try FileManager.default.createDirectory(at: boundURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        let fresh = FavData(
            cats: [Cat(id: "r1", name: "全部分类", parent: "")],
            items: [FavItem(id: "fresh1", cat: "r1", type: "text", text: "from-cloud")]
        )
        try JSONEncoder().encode(fresh).write(to: boundURL, options: .atomic)

        XCTAssertTrue(s.reloadBoundIfNeeded())
        XCTAssertFalse(s.boundStoragePending)
        XCTAssertEqual(s.data.items.map(\.text), ["from-cloud"])

        let mirroredAfter = try JSONDecoder().decode(FavData.self, from: Data(contentsOf: mirrorURL))
        XCTAssertEqual(mirroredAfter.items.map(\.text), ["from-cloud"])
    }

    func testBindStorageRejectsCorruptNonEmptyFileWithoutOverwriting() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("clipbar-corrupt-test-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let suiteName = "ClipBarStoreCorruptTests-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let mirrorURL = dir.appendingPathComponent("mirror.json")
        let badURL = dir.appendingPathComponent("bad.json")
        try Data("not json".utf8).write(to: badURL, options: .atomic)

        let s = Store(mirrorURL: mirrorURL, defaults: defaults, startRetryTimer: false)
        XCTAssertThrowsError(try s.bindStorage(to: badURL))
        XCTAssertEqual(try String(contentsOf: badURL, encoding: .utf8), "not json")
        XCTAssertFalse(s.isBound)
    }

    func testHealBreaksCategoryCyclesAndDeduplicatesIds() {
        let cyclic = FavData(
            cats: [
                Cat(id: "r1", name: "全部分类", parent: ""),
                Cat(id: "a", name: "A", parent: "b"),
                Cat(id: "b", name: "B", parent: "a"),
                Cat(id: "self", name: "Self", parent: "self"),
                Cat(id: "a", name: "A-dup", parent: "r1"),
            ],
            items: []
        )
        let healed = Store.heal(cyclic)
        XCTAssertEqual(healed.cats.count, 4)
        let s = makeStore()
        s.data = healed
        // 环路被断开后，所有分类都能在有限步内回溯到根节点
        for c in s.data.cats {
            let chain = s.path(of: c.id)
            XCTAssertEqual(chain.first?.id, "r1")
            XCTAssertEqual(chain.last?.id, c.id)
        }
    }

    func testDescendantCatCountAndSubCountIndexes() throws {
        let s = makeStore()
        try s.loadJSON(try testJSON())
        let work = s.data.cats.first { $0.name == "工作" }!
        let server = s.data.cats.first { $0.name == "服务器" }!
        _ = s.addCat("数据库", under: server.id)

        XCTAssertEqual(s.descendantCatCount(of: work.id), 2)
        XCTAssertEqual(s.descendantCatCount(of: server.id), 1)
        XCTAssertEqual(s.subCount(work.id), 3)
        XCTAssertEqual(s.subCount(server.id), 2)
    }

    func testReorderSelfDropIsNoOp() {
        let s = makeStore()
        let cat = s.addCat("测试", under: s.rootId).id
        s.addText(cat: cat, text: "a", title: "")
        s.addText(cat: cat, text: "b", title: "")
        s.addText(cat: cat, text: "c", title: "")
        let beforeIds = s.displayItems(catId: cat, kw: "").list.map(\.id)
        s.reorderItem(beforeIds[2], target: beforeIds[2], before: false, in: cat, kind: "card")
        let afterIds = s.displayItems(catId: cat, kw: "").list.map(\.id)
        XCTAssertEqual(beforeIds, afterIds)
    }
}

final class ClipboardHistoryTests: XCTestCase {
    private var suiteName: String!
    private var defaults: UserDefaults!

    override func setUp() {
        super.setUp()
        suiteName = "ClipBarHistoryTests-\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suiteName)!
    }

    override func tearDown() {
        defaults.removePersistentDomain(forName: suiteName)
        defaults = nil
        suiteName = nil
        super.tearDown()
    }

    func testAddDeduplicatesOlderTextAndPromotesToTop() {
        let h = ClipboardHistory(defaults: defaults)
        h.add(type: "text", content: "first")
        h.add(type: "text", content: "second")
        h.add(type: "text", content: "first")

        XCTAssertEqual(h.items.map(\.content), ["first", "second"])
    }

    func testAddDeduplicatesImageAndPromotesToTop() {
        let h = ClipboardHistory(defaults: defaults)
        h.add(type: "img", content: "img-a", width: 10, height: 10)
        h.add(type: "img", content: "img-b", width: 20, height: 20)
        h.add(type: "img", content: "img-a", width: 10, height: 10)

        XCTAssertEqual(h.items.map(\.content), ["img-a", "img-b"])
    }

    func testAddTopDuplicateDoesNotDuplicate() {
        let h = ClipboardHistory(defaults: defaults)
        h.add(type: "text", content: "alpha")
        let initialId = h.items.first?.id
        h.add(type: "text", content: "alpha")

        XCTAssertEqual(h.items.count, 1)
        XCTAssertEqual(h.items.first?.id, initialId)
    }

    func testPromoteMovesEntryToTopUpdatesTimestampAndDeduplicates() {
        let h = ClipboardHistory(defaults: defaults)
        let oldDate = Date(timeIntervalSince1970: 1000)
        let id1 = UUID()
        let id2 = UUID()
        let id3 = UUID()
        h.items = [
            ClipEntry(id: id3, type: "text", content: "newest", timestamp: oldDate, width: nil, height: nil),
            ClipEntry(id: id2, type: "text", content: "target", timestamp: oldDate, width: nil, height: nil),
            ClipEntry(id: id1, type: "text", content: "target", timestamp: oldDate, width: nil, height: nil),
        ]

        h.promote(id: id2)

        XCTAssertEqual(h.items.map(\.id), [id2, id3])
        XCTAssertGreaterThan(h.items[0].timestamp, oldDate)
    }

    func testPromoteTopEntryAndMissingId() {
        let h = ClipboardHistory(defaults: defaults)
        h.add(type: "text", content: "only")
        let topId = h.items[0].id

        h.promote(id: topId)
        XCTAssertEqual(h.items.map(\.id), [topId])

        h.promote(id: UUID())
        XCTAssertEqual(h.items.map(\.id), [topId])
    }

    func testFilePersistenceAndLegacyDefaultsMigration() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("clipbar-hist-test-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let fileURL = dir.appendingPathComponent("history.json")
        let legacyEntries = [
            ClipEntry(id: UUID(), type: "text", content: "from-legacy", timestamp: Date(), width: nil, height: nil)
        ]
        defaults.set(try JSONEncoder().encode(legacyEntries), forKey: "ClipBarHistoryData_v1")

        let h1 = ClipboardHistory(defaults: defaults, fileURL: fileURL)
        XCTAssertEqual(h1.items.map(\.content), ["from-legacy"])
        XCTAssertNil(defaults.data(forKey: "ClipBarHistoryData_v1"))
        XCTAssertTrue(FileManager.default.fileExists(atPath: fileURL.path))

        h1.add(type: "text", content: "new-entry")
        h1.flush()

        let h2 = ClipboardHistory(defaults: defaults, fileURL: fileURL)
        XCTAssertEqual(h2.items.map(\.content), ["new-entry", "from-legacy"])
    }

    func testShouldIgnoreConcealedAndTransientPasteboardTypes() {
        XCTAssertTrue(ClipboardManager.shouldIgnorePasteboardTypes([
            .string,
            NSPasteboard.PasteboardType(rawValue: "org.nspasteboard.ConcealedType")
        ]))
        XCTAssertTrue(ClipboardManager.shouldIgnorePasteboardTypes([
            NSPasteboard.PasteboardType(rawValue: "org.nspasteboard.TransientType")
        ]))
        XCTAssertTrue(ClipboardManager.shouldIgnorePasteboardTypes([
            NSPasteboard.PasteboardType(rawValue: "com.agilebits.onepassword")
        ]))
        XCTAssertFalse(ClipboardManager.shouldIgnorePasteboardTypes([.string, .png]))
        XCTAssertFalse(ClipboardManager.shouldIgnorePasteboardTypes(nil))
    }

    func testRequestScrollToTopIncrementsToken() {
        let h = ClipboardHistory(defaults: defaults)
        h.add(type: "text", content: "item")
        let beforeItems = h.items.map(\.id)
        XCTAssertEqual(h.scrollToTopToken, 0)

        h.requestScrollToTop()
        XCTAssertEqual(h.scrollToTopToken, 1)

        h.requestScrollToTop()
        XCTAssertEqual(h.scrollToTopToken, 2)
        XCTAssertEqual(h.items.map(\.id), beforeItems)
    }

    private func makePNGData(width: Int, height: Int, color: NSColor = .red) -> Data {
        let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: width,
            pixelsHigh: height,
            bitsPerSample: 8,
            samplesPerPixel: 4,
            hasAlpha: true,
            isPlanar: false,
            colorSpaceName: .deviceRGB,
            bytesPerRow: 0,
            bitsPerPixel: 0
        )!
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        color.setFill()
        NSRect(x: 0, y: 0, width: width, height: height).fill()
        NSGraphicsContext.restoreGraphicsState()
        return rep.representation(using: .png, properties: [:])!
    }

    func testFileBackedImageAddDedupPromoteAndDelete() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("clipbar-img-hist-test-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let fileURL = dir.appendingPathComponent("history.json")
        let imagesDir = dir.appendingPathComponent("images", isDirectory: true)
        let h = ClipboardHistory(defaults: defaults, fileURL: fileURL)

        let pngA = makePNGData(width: 64, height: 64, color: .red)
        let pngB = makePNGData(width: 64, height: 64, color: .blue)

        h.addImage(pngData: pngA, width: 64, height: 64)
        h.addImage(pngData: pngB, width: 64, height: 64)
        XCTAssertEqual(h.items.count, 2)
        XCTAssertEqual(h.items[0].content, "")
        XCTAssertEqual(h.items[1].content, "")
        XCTAssertNotNil(h.items[0].imageFile)
        XCTAssertNotNil(h.items[0].contentHash)
        XCTAssertNotEqual(h.items[0].contentHash, h.items[1].contentHash)

        let fileB = try XCTUnwrap(h.items[0].imageFile)
        let fileA = try XCTUnwrap(h.items[1].imageFile)
        XCTAssertTrue(FileManager.default.fileExists(atPath: imagesDir.appendingPathComponent(fileA).path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: imagesDir.appendingPathComponent(fileB).path))

        // 重新添加相同 PNG A：按 contentHash 去重并置顶，不产生孤立文件
        h.addImage(pngData: pngA, width: 64, height: 64)
        h.flush()
        XCTAssertEqual(h.items.count, 2)
        XCTAssertEqual(h.items[0].imageFile, fileA)
        let filesAfterDedup = try FileManager.default.contentsOfDirectory(atPath: imagesDir.path)
        XCTAssertEqual(Set(filesAfterDedup), Set([fileA, fileB]))

        // promote 另一张文件化图片 B：不能因 content 都为空串而误删 A
        let idB = h.items[1].id
        h.promote(id: idB)
        h.flush()
        XCTAssertEqual(h.items.count, 2)
        XCTAssertEqual(h.items[0].id, idB)
        XCTAssertEqual(h.items[0].imageFile, fileB)
        XCTAssertEqual(h.items[1].imageFile, fileA)

        // 删除 B 后磁盘文件同步清理
        let entryB = h.items[0]
        h.remove(entryB)
        h.flush()
        XCTAssertEqual(h.items.count, 1)
        XCTAssertFalse(FileManager.default.fileExists(atPath: imagesDir.appendingPathComponent(fileB).path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: imagesDir.appendingPathComponent(fileA).path))
    }

    func testFileBackedImageSetMaxDeletesEvictedFiles() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("clipbar-img-max-test-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let fileURL = dir.appendingPathComponent("history.json")
        let imagesDir = dir.appendingPathComponent("images", isDirectory: true)
        let h = ClipboardHistory(defaults: defaults, fileURL: fileURL)
        h.setMax(12)

        for i in 0..<11 {
            let png = makePNGData(width: 16, height: 16, color: NSColor(calibratedRed: CGFloat(i) / 12.0, green: 0.2, blue: 0.3, alpha: 1))
            h.addImage(pngData: png, width: 16, height: 16)
        }
        h.flush()
        let oldestFile = try XCTUnwrap(h.items.last?.imageFile)
        XCTAssertTrue(FileManager.default.fileExists(atPath: imagesDir.appendingPathComponent(oldestFile).path))

        h.setMax(10)
        h.flush()
        XCTAssertEqual(h.items.count, 10)
        XCTAssertFalse(FileManager.default.fileExists(atPath: imagesDir.appendingPathComponent(oldestFile).path))
    }

    func testLegacyBase64HistoryMigratesToFilesOnLoad() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("clipbar-img-migrate-test-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let fileURL = dir.appendingPathComponent("history.json")
        let png = makePNGData(width: 48, height: 32, color: .green)
        let base64 = png.base64EncodedString()
        let legacyId = UUID()
        let legacyEntries = [
            ClipEntry(id: legacyId, type: "img", content: base64, timestamp: Date(), width: 48, height: 32)
        ]
        try JSONEncoder().encode(legacyEntries).write(to: fileURL, options: .atomic)
        let oldSize = try Data(contentsOf: fileURL).count

        let h = ClipboardHistory(defaults: defaults, fileURL: fileURL)
        h.flush()

        XCTAssertEqual(h.items.count, 1)
        XCTAssertEqual(h.items[0].content, "")
        XCTAssertEqual(h.items[0].imageFile, "\(legacyId.uuidString).png")
        XCTAssertNotNil(h.items[0].contentHash)
        XCTAssertLessThan(try Data(contentsOf: fileURL).count, oldSize)

        let favBase64 = try XCTUnwrap(h.imageBase64ForFavorite(h.items[0]))
        XCTAssertEqual(Data(base64Encoded: favBase64), png)
    }
}

final class UpdateVersionTests: XCTestCase {
    func testParseAppcastVersionStandardXML() {
        let xml = """
        <?xml version="1.0" standalone="yes"?>
        <rss xmlns:sparkle="http://www.andymatuschak.org/xml-namespaces/sparkle" version="2.0">
          <channel>
            <title>ClipBar</title>
            <item>
              <title>ClipBar 2.3 (12)</title>
              <sparkle:version>12</sparkle:version>
              <sparkle:shortVersionString>2.3</sparkle:shortVersionString>
            </item>
          </channel>
        </rss>
        """
        let parsed = parseAppcastVersion(xml)
        XCTAssertEqual(parsed, AppVersion(shortVersion: "2.3", build: "12"))
        XCTAssertEqual(parsed?.display, "v2.3 (12)")
    }

    func testParseAppcastVersionFallbackAndInvalidXML() {
        let buildOnly = "<item><sparkle:version>15</sparkle:version></item>"
        XCTAssertEqual(parseAppcastVersion(buildOnly), AppVersion(shortVersion: "15", build: "15"))
        XCTAssertNil(parseAppcastVersion("<rss><channel></channel></rss>"))
    }

    func testParseAppcastVersionMultiItemAndEnclosureAttributes() {
        let xml = """
        <rss xmlns:sparkle="http://www.andymatuschak.org/xml-namespaces/sparkle" version="2.0">
          <channel>
            <item>
              <enclosure url="https://example.com/2.5.dmg" sparkle:version="5" sparkle:shortVersionString="2.5" />
            </item>
            <item>
              <sparkle:version>8</sparkle:version>
              <sparkle:shortVersionString>2.8</sparkle:shortVersionString>
            </item>
          </channel>
        </rss>
        """
        let parsed = parseAppcastVersion(xml)
        XCTAssertEqual(parsed, AppVersion(shortVersion: "2.8", build: "8"))
    }

    func testIsNewerComparesBuildAndSemanticVersion() {
        let v22 = AppVersion(shortVersion: "2.2", build: "11")
        let v23 = AppVersion(shortVersion: "2.3", build: "12")
        XCTAssertTrue(v23.isNewer(than: v22))
        XCTAssertFalse(v22.isNewer(than: v23))
        XCTAssertFalse(v23.isNewer(than: v23))

        let v210 = AppVersion(shortVersion: "2.10", build: "")
        let v23NoBuild = AppVersion(shortVersion: "2.3", build: "")
        XCTAssertTrue(v210.isNewer(than: v23NoBuild))
    }
}

final class CommonHelpersTests: XCTestCase {
    func testDecodeBase64ImageDataSupportsRawAndDataURL() {
        let raw = Data("hello-png".utf8).base64EncodedString()
        XCTAssertEqual(decodeBase64ImageData(raw), Data("hello-png".utf8))
        XCTAssertEqual(decodeBase64ImageData("data:image/png;base64,\(raw)"), Data("hello-png".utf8))
    }

    func testKeyNameTabAndGraveAreMappedCorrectly() {
        XCTAssertEqual(keyName(48), "⇥")
        XCTAssertEqual(keyName(50), "`")
    }

    func testImagePixelSizeAndThumbnailDownsampling() {
        let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: 1024,
            pixelsHigh: 1024,
            bitsPerSample: 8,
            samplesPerPixel: 4,
            hasAlpha: true,
            isPlanar: false,
            colorSpaceName: .deviceRGB,
            bytesPerRow: 0,
            bitsPerPixel: 0
        )!
        let png = rep.representation(using: .png, properties: [:])!
        let size = imagePixelSize(from: png)
        XCTAssertEqual(size?.width, 1024)
        XCTAssertEqual(size?.height, 1024)

        ImageCache.clear()
        let thumb = ImageCache.thumbnail(forKey: "test-thumb", raw: png.base64EncodedString(), maxPixelSize: 256)
        XCTAssertNotNil(thumb)
        if let thumb {
            XCTAssertLessThanOrEqual(max(thumb.size.width, thumb.size.height), 256)
        }
        ImageCache.clear()
    }

    func testHistoryPreviewTextTruncatesLongStrings() {
        let short = "hello clipbar"
        XCTAssertEqual(historyPreviewText(short), short)

        let long = String(repeating: "a", count: 10_000)
        XCTAssertEqual(historyPreviewText(long).count, 400)
    }
}

final class SplitLayoutTests: XCTestCase {
    func testClampedHistoryWidthRespectsBounds() {
        let total: CGFloat = 940
        let maxAllowed = total - RootView.minFavoritesWidth - RootView.dividerWidth

        XCTAssertEqual(RootView.clampedHistoryWidth(320, totalWidth: total), 320)
        XCTAssertEqual(RootView.clampedHistoryWidth(80, totalWidth: total), RootView.minHistoryWidth)
        XCTAssertEqual(RootView.clampedHistoryWidth(800, totalWidth: total), maxAllowed)
        XCTAssertEqual(RootView.clampedHistoryWidth(300, totalWidth: 300), RootView.minHistoryWidth)
    }
}

final class PanelWindowPolicyTests: XCTestCase {
    func testCollectionBehaviorDoesNotJoinAllSpacesAndSupportsActiveAndFullscreenSpace() {
        let behavior = PanelWindowPolicy.collectionBehavior
        XCTAssertTrue(behavior.contains(.moveToActiveSpace))
        XCTAssertTrue(behavior.contains(.fullScreenAuxiliary))
        XCTAssertFalse(behavior.contains(.canJoinAllSpaces))
    }

    func testWindowLevelMatchesPinnedState() {
        XCTAssertEqual(PanelWindowPolicy.windowLevel(pinned: true), .floating)
        XCTAssertEqual(PanelWindowPolicy.windowLevel(pinned: false), .normal)
    }

    func testShouldHideOnToggleBehavior() {
        XCTAssertFalse(PanelWindowPolicy.shouldHideOnToggle(
            isVisible: false, isOnActiveSpace: true, isPinned: true, isKeyWindow: true, isAppActive: true
        ))
        XCTAssertFalse(PanelWindowPolicy.shouldHideOnToggle(
            isVisible: true, isOnActiveSpace: false, isPinned: true, isKeyWindow: false, isAppActive: false
        ))
        XCTAssertTrue(PanelWindowPolicy.shouldHideOnToggle(
            isVisible: true, isOnActiveSpace: true, isPinned: true, isKeyWindow: false, isAppActive: false
        ))
        XCTAssertFalse(PanelWindowPolicy.shouldHideOnToggle(
            isVisible: true, isOnActiveSpace: true, isPinned: false, isKeyWindow: false, isAppActive: false
        ))
        XCTAssertTrue(PanelWindowPolicy.shouldHideOnToggle(
            isVisible: true, isOnActiveSpace: true, isPinned: false, isKeyWindow: true, isAppActive: false
        ))
        XCTAssertTrue(PanelWindowPolicy.shouldHideOnToggle(
            isVisible: true, isOnActiveSpace: true, isPinned: false, isKeyWindow: false, isAppActive: true
        ))
    }
}
