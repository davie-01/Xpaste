import ClipboardKit
import Foundation
import Testing
@testable import PasteCore

private func note(_ string: String) -> ClipSnapshot {
    ClipSnapshot(items: [ClipItemSnapshot(representations: [ClipRepresentation(type: ClipType.plainText, data: Data(string.utf8))])])
}

private let base = Date(timeIntervalSinceReferenceDate: 800_000_000)

/// 定位原列表（⌘G）的存储接口。
@Suite struct LocateTests {
    /// 记录 `count` 条，第 i 条比第 i-1 条晚一秒；返回按写入顺序的 ID。
    private func fill(_ store: HistoryStore, count: Int, sameTime: Bool = false) throws -> [Int64] {
        try (0..<count).map { try store.record(note("item \($0)"), now: base.addingTimeInterval(sameTime ? 0 : Double($0))).id }
    }

    /// 定位到的一段与整个列表里对应的一段完全一致，目标在中间。
    @Test func historyWindowMatchesTheFullList() throws {
        let temp = try TempStore()
        let store = temp.store
        let ids = try fill(store, count: 100)
        let full = try store.clips(limit: 1000).map(\.id)
        let target = try #require(try store.summary(id: ids[40]))
        let location = try #require(try store.locateClip(id: target.id, uuid: target.uuid, in: [.history], contextCount: 5))
        let position = try #require(full.firstIndex(of: target.id))
        #expect(location.scope == .history)
        #expect(location.startOffset == position - 5)
        #expect(location.clips.map(\.id) == Array(full[(position - 5)...(position + 5)]))
        #expect(location.hasMoreAfter)
    }

    /// 靠近两端时由另一侧补齐，条数不变。
    @Test func windowIsFilledFromTheOtherSideNearTheEdges() throws {
        let temp = try TempStore()
        let store = temp.store
        let ids = try fill(store, count: 30)
        let full = try store.clips(limit: 1000).map(\.id)

        let newest = try #require(try store.summary(id: ids.last!))
        let head = try #require(try store.locateClip(id: newest.id, uuid: newest.uuid, in: [.history], contextCount: 5))
        #expect(head.startOffset == 0)
        #expect(head.clips.map(\.id) == Array(full[0..<11]))
        #expect(head.hasMoreAfter)

        let oldest = try #require(try store.summary(id: ids.first!))
        let tail = try #require(try store.locateClip(id: oldest.id, uuid: oldest.uuid, in: [.history], contextCount: 5))
        #expect(tail.startOffset == 19)
        #expect(tail.clips.map(\.id) == Array(full[19..<30]))
        #expect(!tail.hasMoreAfter)
    }

    /// 列表比一段还短：从头取全部。
    @Test func shortListIsReturnedWhole() throws {
        let temp = try TempStore()
        let store = temp.store
        let ids = try fill(store, count: 3)
        let target = try #require(try store.summary(id: ids[1]))
        let location = try #require(try store.locateClip(id: target.id, uuid: target.uuid, in: [.history], contextCount: 24))
        #expect(location.startOffset == 0)
        #expect(location.clips.count == 3)
        #expect(!location.hasMoreAfter)
    }

    /// 时间完全相同的条目按 id 降序排，每一条算出的位次都和整个列表一致。
    @Test func sameTimestampsAreOrderedStably() throws {
        let temp = try TempStore()
        let store = temp.store
        _ = try fill(store, count: 12, sameTime: true)
        let full = try store.clips(limit: 1000)
        for (index, clip) in full.enumerated() {
            let location = try #require(try store.locateClip(id: clip.id, uuid: clip.uuid, in: [.history], contextCount: 0))
            #expect(location.startOffset == index)
            #expect(location.clips.map(\.id) == [clip.id])
        }
    }

    /// 只在 Pinboard 的条目不在历史里：按顺序试下一个范围，落到所属 Pinboard，位次按 Pinboard 里的排序。
    @Test func pinnedOnlyItemFallsBackToItsPinboard() throws {
        let temp = try TempStore()
        let store = temp.store
        let board = try store.createPinboard(name: "Board", colorHex: "#009BFF")
        let pinned = try (0..<6).map { try store.createItem(note("pinned \($0)"), pinTo: board.id, now: base.addingTimeInterval(Double($0))) }
        try store.movePinned(ids: [pinned[4].id], in: board.id, before: pinned[1].id)
        let order = try store.clips(matching: ClipQuery(scope: .pinboard(board.id))).map(\.id)
        let target = pinned[4]
        #expect(target.timestamp == nil)

        let location = try #require(try store.locateClip(id: target.id, uuid: target.uuid, in: [.history, .pinboard(board.id)], contextCount: 1))
        #expect(location.scope == .pinboard(board.id))
        let position = try #require(order.firstIndex(of: target.id))
        #expect(location.startOffset == position - 1)
        #expect(location.clips.map(\.id) == Array(order[(position - 1)...(position + 1)]))
    }

    /// 同时在历史和 Pinboard 里：按调用方给的顺序选位置。
    @Test func preferredScopeWinsWhenTheItemIsInBoth() throws {
        let temp = try TempStore()
        let store = temp.store
        let ids = try fill(store, count: 5)
        let board = try store.createPinboard(name: "Board", colorHex: "#009BFF", pinning: [ids[2]])
        let target = try #require(try store.summary(id: ids[2]))
        #expect(try store.locateClip(id: target.id, uuid: target.uuid, in: [.pinboard(board.id), .history])?.scope == .pinboard(board.id))
        #expect(try store.locateClip(id: target.id, uuid: target.uuid, in: [.history, .pinboard(board.id)])?.scope == .history)
    }

    /// 记录已删除、uuid 对不上、哪个列表都不含它：返回 nil。
    @Test func staleTargetsAreNotLocated() throws {
        let temp = try TempStore()
        let store = temp.store
        let ids = try fill(store, count: 3)
        let target = try #require(try store.summary(id: ids[1]))
        #expect(try store.locateClip(id: target.id, uuid: UUID().uuidString, in: [.history]) == nil)
        #expect(try store.locateClip(id: target.id, uuid: target.uuid, in: [.pinboard("missing")]) == nil)
        try store.removeFromHistory(ids: [target.id])
        #expect(try store.locateClip(id: target.id, uuid: target.uuid, in: [.history]) == nil)
    }

    /// 从中间开始的一页：以第一条仍在列表里的锚点开头；前面新增的记录让位次后移，这一页的内容不变。
    @Test func anchoredPageKeepsItsPlace() throws {
        let temp = try TempStore()
        let store = temp.store
        let ids = try fill(store, count: 40)
        let full = try store.clips(limit: 1000).map(\.id)
        let window = Array(full[10..<20])

        _ = try store.record(note("newer"), now: base.addingTimeInterval(1000))
        let shifted = try #require(try store.page(anchoredAt: window, matching: ClipQuery(), limit: 10))
        #expect(shifted.offset == 11)
        #expect(shifted.clips.map(\.id) == window)

        try store.removeFromHistory(ids: [window[0]])
        let next = try #require(try store.page(anchoredAt: window, matching: ClipQuery(), limit: 9))
        #expect(next.offset == 11)
        #expect(next.clips.map(\.id) == Array(window.dropFirst()))
        #expect(try store.page(anchoredAt: [ids[0] + 10_000], matching: ClipQuery(), limit: 5) == nil)
    }
}
