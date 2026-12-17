import ClipboardKit
import Foundation
import Testing
@testable import PasteCore

private func note(_ string: String, source: String? = "com.example.editor") -> ClipSnapshot {
    ClipSnapshot(items: [ClipItemSnapshot(representations: [ClipRepresentation(type: ClipType.plainText, data: Data(string.utf8))])],
                 sourceBundleID: source, sourceName: source.map { _ in "Editor" })
}

private let now = Date(timeIntervalSinceReferenceDate: 800_000_000)

private func candidate(_ id: Int64, _ text: String, kind: ClipKind = .text, hoursAgo: Double = 1, source: String? = nil, hits: Int = 0) -> SuggestionCandidate {
    SuggestionCandidate(id: id, kind: kind, timestamp: now.addingTimeInterval(-hoursAgo * 3600), sourceBundleID: source, text: text, keywordHits: hits)
}

/// 智能剪贴板的候选分类与本地排序。
@Suite struct SuggestionRankerTests {
    @Test func classifiesCandidatesByRules() {
        #expect(candidate(1, "https://x", kind: .link).contentType == .link)
        #expect(candidate(1, "git status").contentType == .command)
        #expect(candidate(1, "func run() {\n  go()\n}").contentType == .code)
        #expect(candidate(1, "1,234.50").contentType == .number)
        #expect(candidate(1, "name@example.com").contentType == .address)
        #expect(candidate(1, "上海市长宁区仙霞路 99 号").contentType == .address)
        #expect(candidate(1, "see you tomorrow").contentType == .text)
    }

    @Test func secretsAreNeverSuggested() {
        let context = SuggestionContext(scene: .message)
        let ids = SuggestionRanker.rank([
            candidate(1, "sk-abcdefghijklmnop1234567890"),
            candidate(2, "-----BEGIN PRIVATE KEY-----\nabc"),
            candidate(3, "a8f3k2l9q0w1e2r3t4y5u6i7o8p9z0x1c2v3"),
            candidate(4, "hello there"),
        ], for: context, now: now)
        #expect(ids == [4])
    }

    /// 写代码时代码排在前面，终端里命令排在前面。
    @Test func sceneDecidesTheOrder() {
        let pool = [candidate(1, "see you tomorrow", hoursAgo: 0.5), candidate(2, "func run() {\n}", hoursAgo: 2), candidate(3, "git push", hoursAgo: 3)]
        #expect(SuggestionRanker.rank(pool, for: SuggestionContext(scene: .code), now: now).first == 2)
        #expect(SuggestionRanker.rank(pool, for: SuggestionContext(scene: .terminal), now: now).first == 3)
        #expect(SuggestionRanker.rank(pool, for: SuggestionContext(scene: .message), now: now).first == 1)
    }

    /// 写邮件时，为这封邮件复制的链接（命中关键词）排在更新的无关文字前面。
    @Test func keywordRelevanceLiftsOlderItems() {
        let pool = [candidate(1, "lunch?", hoursAgo: 0.1), candidate(2, "https://example.com/q3-report", kind: .link, hoursAgo: 30, hits: 2)]
        let context = SuggestionContext(scene: .mail, keywords: ["Q3", "report"])
        #expect(SuggestionRanker.rank(pool, for: context, now: now) == [2, 1])
    }

    @Test func atMostFiveAndUnreliableOnesAreDropped() {
        let pool = (1...9).map { candidate(Int64($0), "note \($0)", hoursAgo: Double($0)) } + [candidate(99, "ancient", hoursAgo: 24 * 30)]
        let ids = SuggestionRanker.rank(pool, for: SuggestionContext(scene: .message), now: now)
        #expect(ids == [1, 2, 3, 4, 5])
        #expect(SuggestionRanker.rank([candidate(99, "ancient", hoursAgo: 24 * 30)], for: SuggestionContext(scene: .unknown), now: now).isEmpty)
    }

    @Test func targetAppAndHintsAddWeight() {
        let pool = [candidate(1, "plain words", hoursAgo: 1), candidate(2, "plain other", hoursAgo: 1.1, source: "com.apple.mail")]
        #expect(SuggestionRanker.rank(pool, for: SuggestionContext(scene: .message, targetBundleID: "com.apple.mail"), now: now).first == 2)
        let numbers = [candidate(1, "plain words", hoursAgo: 1), candidate(2, "42", hoursAgo: 1.1)]
        #expect(SuggestionRanker.rank(numbers, for: SuggestionContext(scene: .message, contentTypes: [.number]), now: now).first == 2)
    }
}

@Suite struct SuggestionCandidateTests {
    /// 最近的公开历史加上关键词命中的较早条目；锁定 Pinboard 和只在 Pinboard 的条目不在内；命中次数按关键词计。
    @Test func candidatesComeFromPublicHistory() throws {
        let temp = try TempStore()
        let store = temp.store
        let old = try store.record(note("quarterly report draft"), now: now.addingTimeInterval(-10_000))
        let recent = try (0..<5).map { try store.record(note("recent \($0)"), now: now.addingTimeInterval(Double($0))) }
        let secret = try store.record(note("report password"), now: now.addingTimeInterval(10))
        let board = try store.createPinboard(name: "Vault", colorHex: "#FF534C", pinning: [secret.id])
        try store.setPinboardLocked(true, id: board.id)
        let open = try store.createPinboard(name: "Open", colorHex: "#009BFF")
        _ = try store.createItem(note("report pinned only"), pinTo: open.id)

        let found = try store.suggestionCandidates(keywords: ["report", "quarterly", "REPORT", " "], recentLimit: 3, keywordLimit: 5)
        #expect(found.map(\.id) == [recent[4].id, recent[3].id, recent[2].id, old.id])
        #expect(found.last?.keywordHits == 2)
        #expect(found.last?.text == "quarterly report draft")
        #expect(found.first?.sourceBundleID == "com.example.editor")
    }

    @Test func olderKeywordMatchesAreCapped() throws {
        let temp = try TempStore()
        let store = temp.store
        _ = try (0..<6).map { try store.record(note("match \($0)"), now: now.addingTimeInterval(Double($0))) }
        // 最近 1 条是 match 5；关键词只取前 2 条命中（match 5、match 4），新加入的较早条目只有 match 4。
        let found = try store.suggestionCandidates(keywords: ["match", "item"], recentLimit: 1, keywordLimit: 2)
        #expect(found.map(\.text) == ["match 5", "match 4"])
        #expect(found.map(\.keywordHits) == [1, 1])
    }
}
