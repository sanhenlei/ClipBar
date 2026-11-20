import XCTest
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

    func testImportMergeDedup() throws {
        let s = makeStore()
        let json = try testJSON()
        try s.importJSON(json)
        try s.importJSON(json) // 重复导入不得产生重复
        XCTAssertEqual(s.data.items.count, 3)
        XCTAssertEqual(s.data.cats.count, 3) // 自身根 + 工作 + 服务器（同名同路径判重）
        let server = s.data.cats.first { $0.name == "服务器" }
        XCTAssertEqual(s.pathName(server!.id), "全部分类 / 工作 / 服务器")
    }

    func testDelCatCascades() throws {
        let s = makeStore()
        try s.importJSON(try testJSON())
        let work = s.data.cats.first { $0.name == "工作" }!
        s.delCat(work.id) // 连带子分类与内容
        XCTAssertEqual(s.data.items.count, 0)
        XCTAssertEqual(s.data.cats.count, 1)
    }

    func testCanMoveRejectsDescendantAndRoot() throws {
        let s = makeStore()
        try s.importJSON(try testJSON())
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
        try s.importJSON(try testJSON())
        let (list, isRecent) = s.displayItems(catId: s.rootId, kw: "")
        XCTAssertTrue(isRecent)
        XCTAssertFalse(list.contains { $0.isCred }) // 根分类最近视图不含凭据
        for i in 0..<(list.count - 1) {
            XCTAssertGreaterThanOrEqual(list[i].created, list[i + 1].created)
        }
    }
}
