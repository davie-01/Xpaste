import Foundation
import Testing
@testable import PasteCore

/// 订阅 CLI 的回答解析与错误识别。样本照 claude 2.1、codex 0.169 实际输出的结构写。
@Suite struct SubscriptionOutputTests {
    @Test func schemaIsValidJSONWithAllCases() throws {
        let object = try #require(try JSONSerialization.jsonObject(with: Data(SubscriptionOutput.schema.utf8)) as? [String: Any])
        let properties = try #require(object["properties"] as? [String: Any])
        let scene = try #require(properties["scene"] as? [String: Any])
        #expect((scene["enum"] as? [String])?.count == SuggestionScene.allCases.count)
    }

    @Test func parsesContextAndClampsIt() {
        let json = #"{"scene":"mail","contentTypes":["link","bogus","text","number","code"],"keywords":[" Q3 ","revenue report","","a","b","c","d"]}"#
        let context = SubscriptionOutput.context(fromJSON: Data(json.utf8))
        #expect(context == SuggestionContext(scene: .mail, contentTypes: [.link, .text, .number], keywords: ["Q3", "revenue report", "a", "b", "c"]))
        #expect(SubscriptionOutput.context(fromJSON: Data(#"{"scene":"weird"}"#.utf8))?.scene == .unknown)
        #expect(SubscriptionOutput.context(fromJSON: Data("not json".utf8)) == nil)
    }

    @Test func readsClaudeStreamJSON() throws {
        let ok = """
            {"type":"system","subtype":"init"}
            {"type":"assistant","message":{}}
            {"type":"result","subtype":"success","is_error":false,"result":"","structured_output":{"scene":"code","contentTypes":["code"],"keywords":["Payment"]}}
            """
        #expect(try SubscriptionOutput.claudeContext(stdout: Data(ok.utf8), stderr: "").get() == SuggestionContext(scene: .code, contentTypes: [.code], keywords: ["Payment"]))
        let quota = #"{"type":"result","subtype":"success","is_error":true,"result":"You've hit your usage limit · resets 5pm"}"#
        #expect(SubscriptionOutput.claudeContext(stdout: Data(quota.utf8), stderr: "") == .failure(.quotaExceeded))
        #expect(SubscriptionOutput.claudeContext(stdout: Data(), stderr: "Not logged in · Please run /login") == .failure(.notLoggedIn))
        #expect(SubscriptionOutput.claudeContext(stdout: Data("garbage".utf8), stderr: "boom") == .failure(.failed))
    }

    @Test func readsCodexResult() throws {
        let json = Data(#"{"scene":"terminal","contentTypes":["command"],"keywords":["git"]}"#.utf8)
        #expect(try SubscriptionOutput.codexContext(result: json, exitStatus: 0, stderr: "").get().scene == .terminal)
        #expect(SubscriptionOutput.codexContext(result: nil, exitStatus: 1, stderr: "ERROR: 401 Unauthorized") == .failure(.notLoggedIn))
        #expect(SubscriptionOutput.codexContext(result: nil, exitStatus: 1, stderr: "ERROR: Too Many Requests (429)") == .failure(.quotaExceeded))
        #expect(SubscriptionOutput.codexContext(result: json, exitStatus: 2, stderr: "") == .failure(.failed))
    }
}
