import ClipboardKit
import Foundation
import Testing
@testable import PasteCore

private func note(_ string: String, source: String? = "com.example.editor") -> ClipSnapshot {
    ClipSnapshot(items: [ClipItemSnapshot(representations: [ClipRepresentation(type: ClipType.plainText, data: Data(string.utf8))])],
                 sourceBundleID: source, sourceName: source.map { _ in "Editor" })
}

private let base = Date(timeIntervalSinceReferenceDate: 800_000_000)

/// 锁定收藏板的存储规则：可见条件、重复复制与回放、取消锁定后的恢复。
@Suite struct LockTests {
    /// 一块板：一条同时在历史里，一条只在板里；另有两条公开历史。
    private struct Fixture {
        let temp: TempStore
        let board: Pinboard
        let inHistory: ClipSummary
        let pinnedOnly: ClipSummary
        let publicIDs: [Int64]
        var store: HistoryStore { temp.store }
    }

    private func fixture() throws -> Fixture {
        let temp = try TempStore()
        let store = temp.store
        let first = try store.record(note("public first"), now: base)
        let inHistory = try store.record(note("secret in history", source: "com.example.vault"), now: base.addingTimeInterval(1))
        let last = try store.record(note("public last"), now: base.addingTimeInterval(2))
        let board = try store.createPinboard(name: "Secrets", colorHex: "#FF534C", pinning: [inHistory.id])
        let pinnedOnly = try store.createItem(note("secret pinned only", source: "com.example.vault"), pinTo: board.id, now: base.addingTimeInterval(3))
        try store.setPinboardLocked(true, id: board.id)
        return Fixture(temp: temp, board: board, inHistory: inHistory, pinnedOnly: pinnedOnly, publicIDs: [last.id, first.id])
    }

    @Test func lockStateIsStoredOnThePinboard() throws {
        let f = try fixture()
        #expect(try f.store.pinboards().first { $0.id == f.board.id }?.isLocked == true)
        try f.temp.reopen()
        #expect(try f.store.pinboards().first { $0.id == f.board.id }?.isLocked == true)
        try f.store.setPinboardLocked(false, id: f.board.id)
        #expect(try f.store.pinboards().first { $0.id == f.board.id }?.isLocked == false)
    }

    /// 历史、搜索、⌘A、来源筛选都不含锁定板的条目；没解锁时板本身也查不到。
    @Test func lockedItemsStayOutOfPublicQueries() throws {
        let f = try fixture()
        let store = f.store
        #expect(try store.clips().map(\.id) == f.publicIDs)
        #expect(try store.clipIDs(matching: ClipQuery()) == f.publicIDs)
        #expect(try store.clips(matching: ClipQuery(text: "secret")).isEmpty)
        var pinnedToo = ClipQuery()
        pinnedToo.includePinnedOnly = true
        #expect(try store.clips(matching: pinnedToo).map(\.id) == f.publicIDs)
        var byBoard = ClipQuery()
        byBoard.pinboardIDs = [f.board.id]
        #expect(try store.clips(matching: byBoard).isEmpty)
        #expect(try store.clips(matching: ClipQuery(scope: .pinboard(f.board.id))).isEmpty)
        #expect(try !store.sourceApps().contains { $0.bundleID == "com.example.vault" })
        #expect(try store.integrityReport().isClean)
    }

    /// 解锁只对这块板本身生效：板里能看、能搜，历史里仍然没有。
    @Test func unlockedBoardShowsOnlyInItself() throws {
        let f = try fixture()
        let store = f.store
        var board = ClipQuery(scope: .pinboard(f.board.id))
        board.unlockedPinboardIDs = [f.board.id]
        #expect(Set(try store.clips(matching: board).map(\.id)) == [f.inHistory.id, f.pinnedOnly.id])
        board.text = "pinned only"
        #expect(try store.clips(matching: board).map(\.id) == [f.pinnedOnly.id])
        var history = ClipQuery()
        history.unlockedPinboardIDs = [f.board.id]
        #expect(try store.clips(matching: history).map(\.id) == f.publicIDs)
        #expect(try store.summary(id: f.inHistory.id)?.isLocked == true)
        #expect(try store.summary(id: f.publicIDs[0])?.isLocked == false)
    }

    /// 再复制锁定板里已有的内容、或回放它：时间不变，仍然不出现在历史里；不会被 createItem 挪到别的板。
    @Test func recopyAndReplayDoNotExposeLockedItems() throws {
        let f = try fixture()
        let store = f.store
        let later = base.addingTimeInterval(100)
        let again = try store.record(note("secret in history", source: "com.example.vault"), now: later)
        #expect(again.id == f.inHistory.id && again.isLocked)
        try store.touch(ids: [f.inHistory.id], now: later)
        try store.touch(id: f.inHistory.id, now: later)
        #expect(try store.summary(id: f.inHistory.id)?.timestamp == f.inHistory.timestamp)
        #expect(try store.clips().map(\.id) == f.publicIDs)

        let other = try store.createPinboard(name: "Other", colorHex: "#009BFF")
        let created = try store.createItem(note("secret pinned only", source: "com.example.vault"), pinTo: other.id, now: later)
        #expect(created.id == f.pinnedOnly.id && created.listID == f.board.id && created.isLocked)
    }

    /// 取消锁定：原本在历史里的条目按原来的时间回来，只在板里的仍只在板里。
    @Test func unlockingRestoresHistoryMembers() throws {
        let f = try fixture()
        let store = f.store
        try store.setPinboardLocked(false, id: f.board.id)
        #expect(try store.clips().map(\.id) == [f.publicIDs[0], f.inHistory.id, f.publicIDs[1]])
        #expect(try store.clips(matching: ClipQuery(text: "pinned only")).isEmpty)
        #expect(try store.clips(matching: ClipQuery(scope: .pinboard(f.board.id))).count == 2)
        #expect(try store.summary(id: f.inHistory.id)?.isLocked == false)
    }

    /// 定位原列表：锁定条目在历史里定位不到；解锁的板里可以。
    @Test func locateRespectsTheLock() throws {
        let f = try fixture()
        let store = f.store
        #expect(try store.locateClip(id: f.inHistory.id, uuid: f.inHistory.uuid, in: [.history, .pinboard(f.board.id)]) == nil)
        let located = try store.locateClip(id: f.pinnedOnly.id, uuid: f.pinnedOnly.uuid, in: [.history, .pinboard(f.board.id)],
                                           unlockedPinboardIDs: [f.board.id])
        #expect(located?.scope == .pinboard(f.board.id))
        #expect(located?.clips.count == 2)
    }
}
