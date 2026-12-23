#if DEBUG
import AppKit
import WebKit
import ClipboardKit
import Network
import PasteCore
import SwiftUI

/// 调试构建的自检：`XPASTE_SELFTEST=1` 启动时在临时数据目录里跑一遍，把结果打印到标准输出后退出。
/// 覆盖计划里不便手工做的验收项：大数据量下的唤起耗时、反复开关后的资源数量、新内容到达时选中不变。
@MainActor
enum SelfTest {
    static var isRequested: Bool { ProcessInfo.processInfo.environment["XPASTE_SELFTEST"] == "1" }

    static func prepareSettingsVerification(store: HistoryStore) throws {
        guard try store.pinboards().isEmpty else { return }
        let board = try store.createPinboard(name: "设置验收", colorHex: "#4B8DF7")
        func record(_ value: String, daysAgo: Double) throws -> ClipSummary {
            try store.record(ClipSnapshot(items: [ClipItemSnapshot(representations: [
                ClipRepresentation(type: ClipType.plainText, data: Data(value.utf8))
            ])]), now: Date().addingTimeInterval(-daysAgo * 86_400))
        }
        let pinned = try record("已固定的旧历史", daysAgo: 15)
        try store.pin(ids: [pinned.id], to: board.id)
        _ = try record("未固定的旧历史", daysAgo: 15)
        _ = try record("最近的历史", daysAgo: 0)
        let environment = ProcessInfo.processInfo.environment
        if environment["XPASTE_SEED_KINDS"] == "1" { try seedAllKinds(store) }
        // 真机验证用：一批 Pinboard（页签滚动）、一条指定的链接（网页预览）。
        if let count = environment["XPASTE_SEED_PINBOARDS"].flatMap(Int.init), count > 0 {
            for index in 1...min(count, 60) { _ = try store.createPinboard(name: "页签 \(index)", colorHex: "#4B8DF7") }
        }
        // 筛选浮层的“更多”要来源应用超过 8 个：每个来源一条文本，用本机装着的应用。
        if let count = environment["XPASTE_SEED_SOURCES"].flatMap(Int.init), count > 0 {
            let candidates = ["com.apple.Safari", "com.apple.finder", "com.apple.Notes", "com.apple.mail", "com.apple.Terminal", "com.apple.Preview",
                              "com.apple.TextEdit", "com.apple.iCal", "com.apple.Maps", "com.apple.Music", "com.apple.Photos", "com.apple.reminders",
                              "com.apple.systempreferences", "com.apple.AppStore", "com.apple.FaceTime", "com.apple.Contacts"]
            let installed = candidates.filter { NSWorkspace.shared.urlForApplication(withBundleIdentifier: $0) != nil }
            for (index, bundleID) in installed.prefix(count).enumerated() {
                let name = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID).map { FileManager.default.displayName(atPath: $0.path) }
                    .map { $0.hasSuffix(".app") ? String($0.dropLast(4)) : $0 }
                _ = try store.record(ClipSnapshot(items: [ClipItemSnapshot(representations: [
                    ClipRepresentation(type: ClipType.plainText, data: Data("来源 \(index + 1) 的内容".utf8))])], sourceBundleID: bundleID, sourceName: name),
                    now: Date().addingTimeInterval(-Double(index) * 3_600))
            }
        }
        if let url = environment["XPASTE_SEED_URL"], !url.isEmpty {
            _ = try store.record(ClipSnapshot(items: [ClipItemSnapshot(representations: [ClipRepresentation(type: ClipType.plainText, data: Data(url.utf8))])],
                                              sourceBundleID: "com.apple.Safari", sourceName: "Safari"))
        }
        let capturing = ProcessInfo.processInfo.environment["XPASTE_TEST_CAPTURE"] == "1"
        print("SETTINGS TEST: \(AppPreferences.testProfile ?? "")；独立数据；\(capturing ? "采集剪贴板" : "不采集剪贴板")")
    }

    /// 外观验收用：每种类型各放一条（带透明区域的横图、很深的文件路径、颜色、链接），看卡片的各种版式。
    private static func seedAllKinds(_ store: HistoryStore) throws {
        func record(_ type: String, _ data: Data, source: String) throws {
            let name = NSWorkspace.shared.urlForApplication(withBundleIdentifier: source).map { FileManager.default.displayName(atPath: $0.path) }
            _ = try store.record(ClipSnapshot(items: [ClipItemSnapshot(representations: [ClipRepresentation(type: type, data: data)])],
                                              sourceBundleID: source, sourceName: name))
        }
        let image = NSImage(size: NSSize(width: 300, height: 120), flipped: false) { rect in
            NSColor.systemOrange.setFill()
            NSBezierPath(ovalIn: rect.insetBy(dx: 90, dy: 10)).fill()
            return true
        }
        if let tiff = image.tiffRepresentation, let png = NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:]) {
            try record(ClipType.png, png, source: "com.apple.Preview")
        }
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("XPaste-Settings-Test-kinds/Library/Containers/com.example.LongName/Data/Documents/projects/2026-11/report")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let file = folder.appendingPathComponent("季度报告.txt")
        try Data("测试".utf8).write(to: file)
        try record(ClipType.fileURL, Data(file.absoluteString.utf8), source: "com.apple.finder")
        try record(ClipType.plainText, Data("#3366CC".utf8), source: "com.apple.dt.Xcode")
        try record(ClipType.plainText, Data("https://example.com/xpaste/kinds".utf8), source: "com.apple.Safari")
        try record(ClipType.plainText, Data("终端里复制的一行".utf8), source: "com.apple.Terminal")
        // 带格式的文本：衬线体、写死黑色的一段，加粗放大的红字，斜体下划线的结尾。
        let rich = NSMutableAttributedString(string: "Rich plain ", attributes: [.font: NSFont(name: "Times New Roman", size: 13) ?? .systemFont(ofSize: 13), .foregroundColor: NSColor.black])
        rich.append(NSAttributedString(string: "BOLD RED", attributes: [.font: NSFont.boldSystemFont(ofSize: 22), .foregroundColor: NSColor.systemRed]))
        rich.append(NSAttributedString(string: " italic tail", attributes: [.font: NSFontManager.shared.convert(.systemFont(ofSize: 13), toHaveTrait: .italicFontMask), .underlineStyle: 1]))
        if let rtf = rich.rtf(from: NSRange(location: 0, length: rich.length), documentAttributes: [:]) {
            _ = try store.record(ClipSnapshot(items: [ClipItemSnapshot(representations: [
                ClipRepresentation(type: ClipType.plainText, data: Data(rich.string.utf8)), ClipRepresentation(type: ClipType.rtf, data: rtf),
            ])], sourceBundleID: "com.apple.TextEdit", sourceName: "文本编辑"))
        }
    }

    static func run() async {
        // 自检用的数据目录在结束时删掉（见文件末尾 `exit` 前）。不能只靠 defer：`exit` 直接结束进程，defer 不会执行，
        // 以前每跑一次都在临时目录里留下一份几十 MB 的库。
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("xpaste-selftest-\(UUID().uuidString)")
        var failures = 0
        func check(_ name: String, _ ok: Bool, _ detail: String = "") {
            print("\(ok ? "PASS" : "FAIL") \(name) \(detail)")
            if !ok { failures += 1 }
        }

        do {
            // 设置的迁移和持久化只用独立偏好域，不碰真实设置。偏好域名用数据目录里的绝对路径，plist 直接写在那里、
            // 随目录一起删除：普通名字的偏好域由 cfprefsd 写到 ~/Library/Preferences，removePersistentDomain
            // 只清空键，cfprefsd 还会在之后把空文件写回去，以前每跑一次自检就留下一个
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true,
                                                    attributes: [.posixPermissions: 0o700])
            let suite = directory.appendingPathComponent("selftest-defaults").path
            let defaults = UserDefaults(suiteName: suite)!
            let preferences = AppPreferences(defaults: defaults)
            check("通用设置默认值", preferences.soundEffectsEnabled && preferences.pasteToApplication
                  && !preferences.alwaysPastePlainText && preferences.retention == .month && !preferences.wheelScrollsCards)
            check("MCP 默认关闭、默认端口 39725", !preferences.mcpEnabled && preferences.mcpPort == 39725)
            defaults.set("week", forKey: "historyRetention")
            defaults.set(false, forKey: "soundEffectsEnabled")
            check("沿用已有偏好键", preferences.retention == .week && !preferences.soundEffectsEnabled)
            preferences.retention = .forever
            preferences.pasteToApplication = false
            preferences.alwaysPastePlainText = true
            let reloaded = AppPreferences(defaults: UserDefaults(suiteName: suite)!)
            check("设置写入后可重新读取", reloaded.retention == .forever && !reloaded.pasteToApplication && reloaded.alwaysPastePlainText)
            let privateTypes: Set<String> = ["org.nspasteboard.ConcealedType"]
            check("隐私默认过滤与默认忽略应用", preferences.showDuringScreenSharing && preferences.generateLinkPreviews
                  && preferences.capturePolicy.decide(types: privateTypes, sourceBundleID: nil) == .skip(.confidential)
                  && preferences.ignoredBundleIDs == ["com.apple.Passwords", "com.apple.keychainaccess"])
            preferences.ignoreConfidential = false
            preferences.ignoreTransient = false
            preferences.ignoredBundleIDs = ["com.example.ignored"]
            check("隐私偏好映射到实际采集策略", preferences.capturePolicy.decide(types: privateTypes, sourceBundleID: nil) == .capture
                  && preferences.capturePolicy.decide(types: ["org.nspasteboard.TransientType"], sourceBundleID: nil) == .capture
                  && preferences.capturePolicy.decide(types: [], sourceBundleID: "com.example.ignored") == .skip(.ignoredApp)
                  && preferences.capturePolicy.decide(types: [CapturePolicy.selfMarker], sourceBundleID: nil) == .skip(.ownWrite))
            preferences.showDuringScreenSharing = false
            let sharingProbe = NSWindow(contentRect: .zero, styleMask: .borderless, backing: .buffered, defer: true)
            WindowSharing.apply(to: sharingProbe, preferences: preferences)
            check("关闭共享可见时设置窗口标记", sharingProbe.sharingType == .none)
            preferences.showDuringScreenSharing = true
            WindowSharing.apply(to: sharingProbe, preferences: preferences)
            check("恢复共享可见时还原窗口标记", sharingProbe.sharingType == .readOnly)
            preferences.ignoreConfidential = true
            preferences.ignoreTransient = true

            PermissionSelfTest.run(preferences: preferences, check: check)
            try KeyboardSelfTest.run(preferences: preferences, check: check)
            try OnboardingSelfTest.run(preferences: preferences, check: check)
            try await MCPSelfTest.run(preferences: preferences, check: check)

            var retained: RetentionPeriod?
            var erased = false
            let settings = SettingsWindowController(preferences: preferences, savesFrame: false, onRetention: { retained = $0 }, onEraseHistory: { erased = true })
            let settingsContent = settings.window!.contentView!
            check("设置整窗尺寸 640 × 592", settings.window!.frame.size == NSSize(width: 640, height: 592))
            for _ in 0..<10 { settings.present(); settings.close() }
            check("设置窗口关闭后可重用", settings.window?.contentView === settingsContent && retained == nil && !erased)

            let store = try HistoryStore(directory: directory)
            let count = 10_000
            let base = Date().addingTimeInterval(-Double(count) * 60)
            let png = makePNG()
            for i in 0..<count {
                let rep: ClipRepresentation = i % 20 == 0
                    ? ClipRepresentation(type: ClipType.png, data: png + Data("\(i)".utf8))
                    : ClipRepresentation(type: ClipType.plainText, data: Data("自检条目 \(i) " .utf8) + Data(String(repeating: "lorem ipsum 填充 ", count: i % 30).utf8))
                try store.record(ClipSnapshot(items: [ClipItemSnapshot(representations: [rep])], sourceBundleID: "com.apple.finder", sourceName: "Finder"),
                                 now: base.addingTimeInterval(Double(i) * 60))
            }
            print("INFO 已写入 \(count) 条")

            let panel = PanelController(store: store, preferences: preferences)
            panel.animationsEnabled = false

            let privacyLink = try store.record(ClipSnapshot(items: [ClipItemSnapshot(representations: [
                ClipRepresentation(type: ClipType.plainText, data: Data("http://127.0.0.1/privacy-test".utf8))
            ])]))
            if let job = try store.nextLinkAwaitingMetadata() {
                _ = try store.setLinkMetadata(LinkMetadata(title: "已缓存的链接标题"), for: job)
            }
            panel.show()
            await panel.debugSettle()
            panel.debugPress(keyCode: 49, characters: " ")
            await panel.debugSettle()
            preferences.generateLinkPreviews = false
            panel.privacyDidChange()
            check("关闭链接开关立即关闭现有预览", panel.debugPreviewClipID == nil)
            check("关闭链接开关保留既有卡片元数据", try store.summary(id: privacyLink.id)?.linkTitle == "已缓存的链接标题")
            panel.hide()
            preferences.generateLinkPreviews = true

            var replayFlags: (plain: Bool, direct: Bool)?
            panel.onPaste = { _, plain, direct, _ in replayFlags = (plain, direct) }
            // 回放在面板收起动画结束后才调用，按键后要等它来，不能只等列表查询（L104：曾偶发读到上一次的参数）。
            func pressAndAwaitReplay(_ modifiers: NSEvent.ModifierFlags = []) async {
                replayFlags = nil
                panel.show()
                await panel.debugSettle()
                panel.debugPress(keyCode: 36, modifiers: modifiers)
                let start = ContinuousClock.now
                while replayFlags == nil, ContinuousClock.now - start < .seconds(2) { try? await Task.sleep(for: .milliseconds(10)) }
            }
            await pressAndAwaitReplay()
            check("剪贴板模式与默认纯文本即时生效", replayFlags?.plain == true && replayFlags?.direct == false)
            preferences.pasteToApplication = true
            preferences.alwaysPastePlainText = false
            await pressAndAwaitReplay()
            check("恢复直接粘贴即时生效", replayFlags?.plain == false && replayFlags?.direct == true)
            await pressAndAwaitReplay(.shift)
            check("临时纯文本粘贴仍可用", replayFlags?.plain == true && replayFlags?.direct == true)
            panel.show()
            await panel.debugSettle()
            panel.debugPress(keyCode: 8, characters: "c", modifiers: .command)
            await panel.debugSettle()
            check("复制命令仍然只复制", replayFlags?.direct == false)
            panel.onPaste = nil

            try await KeyboardSelfTest.checkPanel(store: store, preferences: preferences, check: check)

            // 1. 唤起到首帧布局完成的耗时
            var samples: [Double] = []
            for _ in 0..<30 {
                let start = CACurrentMediaTime()
                panel.show()
                await panel.debugSettle()
                panel.debugForceLayout()
                samples.append((CACurrentMediaTime() - start) * 1_000)
                panel.hide()
            }
            samples.sort()
            let p95 = samples[Int(Double(samples.count) * 0.95) - 1]
            check("热唤起到首帧 p95 ≤ 100 ms", p95 <= 100, String(format: "p50=%.1f ms p95=%.1f ms 最大=%.1f ms", samples[samples.count / 2], p95, samples.last!))

            // 2. 新内容到达时选中项不变
            panel.show()
            await panel.debugSettle()
            panel.debugSelect(index: 3)
            await panel.debugSettle()
            let selected = panel.debugSelectedID
            try store.record(ClipSnapshot(items: [ClipItemSnapshot(representations: [ClipRepresentation(type: ClipType.plainText, data: Data("新到达的内容".utf8))])]))
            panel.historyDidChange()
            await panel.debugSettle()
            check("新内容到达后选中项不变", selected != nil && panel.debugSelectedID == selected, "选中 ID \(selected.map(String.init) ?? "nil") → \(panel.debugSelectedID.map(String.init) ?? "nil")")
            check("新内容排在最前且原选中项后移一位", panel.debugSelectedIndex == 4, "选中序号 \(panel.debugSelectedIndex.map(String.init) ?? "nil")")
            panel.hide()

            // 2b. 查询在后台执行（L45）：主线程不等查询；只采用最后一次请求的结果；结果没回来就按回车，作用于新结果；收起后迟到的结果作废。
            panel.show()
            await panel.debugSettle()
            var searchCalls: [Double] = []
            for term in ["自检", "条目 9", "lorem", "填充"] {
                let start = CACurrentMediaTime()
                panel.debugSearch(term)
                searchCalls.append((CACurrentMediaTime() - start) * 1_000)
                await panel.debugSettle()
            }
            check("搜索时主线程不等查询", searchCalls.max()! < 5, String(format: "发起查询最长 %.2f ms", searchCalls.max()!))
            panel.debugSearch("条目 1 ")
            panel.debugSearch("新到达")
            await panel.debugSettle()
            check("连续搜索只采用最后一次的结果", panel.debugVisiblePreviews.first?.hasPrefix("新到达") == true && panel.debugVisiblePreviews.count == 1,
                  "\(panel.debugVisiblePreviews.prefix(3))")
            var pendingPaste: [String] = []
            panel.onPaste = { clips, _, _, _ in pendingPaste = clips.map(\.previewText) }
            panel.show()
            await panel.debugSettle()
            let oldFirst = panel.debugVisiblePreviews.first
            // 只有第 4242 条匹配；旧列表（未搜索）的第一条是别的内容。
            panel.debugSearch("自检条目 4242")
            let wasPending = panel.debugQueryPending
            panel.debugPress(keyCode: 36)
            await panel.debugSettle()
            for _ in 0..<200 where pendingPaste.isEmpty { try? await Task.sleep(for: .milliseconds(10)) }
            check("结果未到时按回车，粘贴的是新结果", wasPending && oldFirst?.hasPrefix("自检条目 4242 ") == false
                  && pendingPaste.count == 1 && pendingPaste.first?.hasPrefix("自检条目 4242 ") == true, "\(pendingPaste.map { String($0.prefix(12)) })")
            panel.onPaste = nil
            panel.show()
            await panel.debugSettle()
            panel.debugSearch("自检")
            panel.hide()
            await panel.debugSettle()
            check("收起后迟到的查询结果作废", panel.debugVisiblePreviews.isEmpty && !panel.debugQueryPending)

            // 2c. 定位原列表（⌘G）：只对搜索结果里的单条生效；回到历史并从目标前后一段开始显示，向前加载、
            // 有新复制时保持这一段；只在 Pinboard 的条目回到所属 Pinboard；输入法组字时不拦截。
            func note(_ text: String) -> ClipSnapshot {
                ClipSnapshot(items: [ClipItemSnapshot(representations: [ClipRepresentation(type: ClipType.plainText, data: Data(text.utf8))])])
            }
            panel.show()
            await panel.debugSettle()
            check("条目只在眼前的列表里时 ⌘G 不处理", !panel.debugPerformKeyEquivalent(keyCode: 5, modifiers: .command) && panel.debugWindowStart == 0)
            panel.debugSearch("自检条目 5001 ")
            await panel.debugSettle()
            let revealTarget = panel.debugSelectedID
            let revealTitles = panel.debugContextMenuTitles(index: 0)
            check("搜索结果的右键菜单最上面是“在剪贴板中显示”", panel.debugLoadedCount == 1 && revealTitles.first == String(localized: "在剪贴板中显示"), "\(revealTitles)")
            check("⌘G 在搜索框里也生效", panel.debugPerformKeyEquivalent(keyCode: 5, modifiers: .command))
            await panel.debugSettle()
            let historyIDs = try store.clipIDs(matching: ClipQuery())
            let revealPosition = revealTarget.flatMap { historyIDs.firstIndex(of: $0) } ?? -1
            // 已加载的这一段必须正好是完整列表里从窗口起点开始的那一段。集合视图会提前准备视口外的卡片，
            // 定位后可能马上又向前或向后加载了一页，所以只要求起点不晚于“目标前 24 条”、且包含目标前后各 24 条。
            func loadedMatchesHistory() -> Bool {
                let start = panel.debugWindowStart, ids = panel.debugVisibleIDs
                return start >= 0 && start + ids.count <= historyIDs.count && ids == Array(historyIDs[start..<(start + ids.count)])
            }
            let revealStart = revealPosition - PanelController.revealContext
            check("⌘G 退出搜索、回到历史并选中原卡片", panel.debugScope == .history && !panel.debugIsSearching && panel.debugSelectedID == revealTarget
                  && panel.debugWindowStart > 0 && panel.debugWindowStart <= revealStart
                  && panel.debugWindowStart + panel.debugLoadedCount > revealPosition + PanelController.revealContext && loadedMatchesHistory(),
                  "位次 \(revealPosition)，窗口起点 \(panel.debugWindowStart)，条数 \(panel.debugLoadedCount)")
            check("定位后目标卡片整张可见", panel.debugSelectedCardVisibility?.fullyVisible == true)
            let startBeforePrevious = panel.debugWindowStart
            panel.debugSelect(index: 3)
            panel.debugPress(keyCode: 123)
            await panel.debugSettle()
            let previousStart = max(0, startBeforePrevious - 50)
            check("接近开头时向前加载一页，选中项不变", panel.debugWindowStart == previousStart && loadedMatchesHistory()
                  && panel.debugSelectedID == historyIDs[startBeforePrevious + 2] && panel.debugSelectedCardVisibility?.fullyVisible == true
                  && panel.debugOnScreenIdentityMismatches.isEmpty,
                  "窗口起点 \(panel.debugWindowStart)，条数 \(panel.debugLoadedCount)")
            let windowBefore = panel.debugVisibleIDs
            let selectedBefore = panel.debugSelectedID
            let revealFresh = try store.record(note("定位后新复制的内容"))
            panel.historyDidChange()
            await panel.debugSettle()
            check("定位后有新复制，列表保持在原来这一段", panel.debugWindowStart == previousStart + 1 && panel.debugVisibleIDs == windowBefore
                  && panel.debugSelectedID == selectedBefore, "窗口起点 \(panel.debugWindowStart)")
            panel.hide()
            panel.show()
            await panel.debugSettle()
            check("重新打开面板从头显示", panel.debugWindowStart == 0 && panel.debugVisiblePreviews.first?.hasPrefix("定位后新复制") == true)

            let revealBoard = try store.createPinboard(name: "定位自检", colorHex: "#009BFF")
            let pinnedOnly = try store.createItem(note("只在板里的定位条目"), pinTo: revealBoard.id)
            // 历史里的搜索不含只在 Pinboard 的条目，在这个 Pinboard 里搜。
            panel.hide()
            panel.show()
            await panel.debugSettle()
            panel.debugSelect(scope: .pinboard(revealBoard.id))
            panel.debugSearch("只在板里的定位条目")
            await panel.debugSettle()
            let boardTitles = panel.debugContextMenuTitles(index: 0)
            check("只在 Pinboard 的条目只列出所属 Pinboard", boardTitles.contains(String(localized: "在“\(revealBoard.name)”中显示"))
                  && !boardTitles.contains(String(localized: "在剪贴板中显示")), "\(boardTitles)")
            _ = panel.debugPerformKeyEquivalent(keyCode: 5, modifiers: .command)
            await panel.debugSettle()
            check("在 Pinboard 里搜索时 ⌘G 回到这个 Pinboard 的完整列表", panel.debugScope == .pinboard(revealBoard.id) && !panel.debugIsSearching
                  && panel.debugSelectedID == pinnedOnly.id && panel.debugWindowStart == 0)
            // 不在搜索时也有（原版规则）：Pinboard 里同时在历史里的条目可去历史，历史里已固定的条目可去它的 Pinboard。
            let alsoInHistory = try store.record(note("板里也在历史的定位条目"))
            try store.pin(ids: [alsoInHistory.id], to: revealBoard.id)
            panel.hide()
            panel.debugSelect(scope: .history)
            panel.show()
            await panel.debugSettle()
            panel.debugSelect(index: panel.debugVisibleIDs.firstIndex(of: alsoInHistory.id) ?? 0)
            let historyTitles = panel.debugContextMenuTitles(index: panel.debugVisibleIDs.firstIndex(of: alsoInHistory.id) ?? 0)
            check("历史里已固定的条目，右键菜单最上面是“在“板名”中显示”", historyTitles.first == String(localized: "在“\(revealBoard.name)”中显示")
                  && !historyTitles.contains(String(localized: "在剪贴板中显示")), "\(historyTitles.prefix(3))")
            _ = panel.debugPerformKeyEquivalent(keyCode: 5, modifiers: .command)
            await panel.debugSettle()
            check("在历史里按 ⌘G 去它所在的 Pinboard", panel.debugScope == .pinboard(revealBoard.id) && panel.debugSelectedID == alsoInHistory.id)
            let boardTitles2 = panel.debugContextMenuTitles(index: panel.debugSelectedIndex ?? 0)
            check("Pinboard 里同时在历史里的条目，右键菜单最上面是“在剪贴板中显示”", boardTitles2.first == String(localized: "在剪贴板中显示"), "\(boardTitles2.prefix(3))")
            _ = panel.debugPerformKeyEquivalent(keyCode: 5, modifiers: .command)
            await panel.debugSettle()
            check("在 Pinboard 里按 ⌘G 回到历史", panel.debugScope == .history && panel.debugSelectedID == alsoInHistory.id)
            panel.debugSelect(scope: .pinboard(revealBoard.id))
            panel.debugSearch("只在板里")
            await panel.debugSettle()
            check("输入法组字时 ⌘G 不拦截", panel.debugBeginComposition("dingwei") && !panel.debugPerformKeyEquivalent(keyCode: 5, modifiers: .command))
            panel.hide()
            await panel.debugSettle()
            // 自检加的条目和 Pinboard 去掉，不影响后面的用例（只在板里的条目随 Pinboard 一起删除）。
            try store.deletePinboard(id: revealBoard.id)
            try store.removeFromHistory(ids: [revealFresh.id, alsoInHistory.id])

            // 2d. 锁定 Pinboard：系统验证换成假的。上锁后历史、搜索里没有它的条目；板里先显示锁定界面，验证通过才显示；
            // 锁定条目不能编辑、分享、加入 Stack，拖出只带 ID；⇧⌘L、收起面板都重新上锁；验证途中切走，结果作废；取消锁定后回到历史。
            let fakeAuth = FakeAuthenticator()
            panel.authenticator = fakeAuth
            panel.confirmLock = { _ in true }
            func awaitAuth() async {
                for _ in 0..<200 where panel.debugAuthPending { try? await Task.sleep(for: .milliseconds(5)) }
                await panel.debugSettle()
            }
            let lockBoard = try store.createPinboard(name: "锁定自检", colorHex: "#FF534C")
            let lockedHistory = try store.record(note("锁定自检 历史里的条目"))
            let lockedOnly = try store.createItem(note("锁定自检 只在板里"), pinTo: lockBoard.id)
            try store.pin(ids: [lockedHistory.id], to: lockBoard.id)
            let lockStackBoard = NSPasteboard(name: NSPasteboard.Name("xpaste-selftest-lock-stack"))
            let lockStack = StackController(store: store, pasteboard: lockStackBoard, interceptsPaste: false) { _ in }
            let lockStackPublic = try store.record(note("Stack 里的公开条目"))
            lockStack.add([lockedHistory, lockStackPublic])
            panel.onPinboardLocked = { lockStack.removeLockedItems() }
            panel.show()
            await panel.debugSettle()
            check("未锁定的 Pinboard 菜单有“锁定 Pinboard…”", panel.debugBoardMenu(lockBoard.id).contains(String(localized: "锁定 Pinboard…")))
            panel.debugBoardMenu(lockBoard.id, perform: String(localized: "锁定 Pinboard…"))
            await awaitAuth()
            check("锁定后历史里没有它的条目，页签带锁，Stack 里它的条目被移除",
                  try store.pinboards().first { $0.id == lockBoard.id }?.isLocked == true && fakeAuth.calls == 1
                  && !panel.debugVisibleIDs.contains(lockedHistory.id) && panel.debugToolbar.debugShowsLock(.pinboard(lockBoard.id))
                  && lockStack.debugTitles == ["Stack 里的公开条目"],
                  "已锁定 \((try? store.pinboards().first { $0.id == lockBoard.id }?.isLocked) ?? nil) 验证 \(fakeAuth.calls) 次 "
                  + "历史含它 \(panel.debugVisibleIDs.contains(lockedHistory.id)) 页签锁 \(panel.debugToolbar.debugShowsLock(.pinboard(lockBoard.id))) "
                  + "Stack \(lockStack.debugTitles)")
            panel.debugSearch("锁定自检")
            await panel.debugSettle()
            check("锁定后搜索不到它的条目", panel.debugLoadedCount == 0, "\(panel.debugVisiblePreviews.prefix(3))")
            panel.debugSearch("")
            panel.debugSelect(scope: .pinboard(lockBoard.id))
            await panel.debugSettle()
            check("进入锁定的 Pinboard 先显示锁定界面", panel.debugLockedViewVisible && panel.debugLoadedCount == 0)
            fakeAuth.answer = false
            panel.debugSubmitPassword("自检密码")
            await awaitAuth()
            check("密码不对时仍是锁定界面，密码框清空、留着重输", panel.debugLockedViewVisible && panel.debugLoadedCount == 0 && panel.debugUnlockedPinboards.isEmpty
                  && panel.debugEnteringPassword && panel.debugPasswordCleared)
            fakeAuth.answer = true
            panel.debugSubmitPassword("自检密码")
            await awaitAuth()
            check("在面板里输对密码后显示板里的条目，没有系统验证框", fakeAuth.calls == 1 && !panel.debugLockedViewVisible && Set(panel.debugVisibleIDs) == [lockedHistory.id, lockedOnly.id])
            let lockedIndex = panel.debugVisibleIDs.firstIndex(of: lockedHistory.id) ?? 0
            let lockedMenu = panel.debugContextMenuTitles(index: lockedIndex)
            check("锁定条目的右键菜单没有编辑、分享和 Stack", !lockedMenu.contains(String(localized: "编辑")) && !lockedMenu.contains(String(localized: "分享"))
                  && !lockedMenu.contains(String(localized: "创建 Stack")) && !lockedMenu.contains(String(localized: "添加到 Stack"))
                  && lockedMenu.contains(String(localized: "复制")), "\(lockedMenu)")
            let lockedDrag = panel.debugDragPasteboard(at: lockedIndex)
            check("锁定条目拖出时只带条目 ID", !lockedDrag.isEmpty && lockedDrag.allSatisfy { $0.types == [ClipDrag.idsType] }, "\(lockedDrag.map(\.types))")
            check("已解锁时板菜单有“立即锁定”", panel.debugBoardMenu(lockBoard.id).contains(String(localized: "立即锁定")))
            panel.debugPress(keyCode: 37, modifiers: [.command, .shift])
            await panel.debugSettle()
            check("⇧⌘L 立即重新锁定", panel.debugLockedViewVisible && panel.debugLoadedCount == 0 && panel.debugUnlockedPinboards.isEmpty)
            panel.debugSubmitPassword("自检密码")
            await awaitAuth()
            panel.hide()
            panel.show()
            await panel.debugSettle()
            check("在 Pinboard 里收起面板，重新打开回到剪贴板", panel.debugScope == .history && !panel.debugLockedViewVisible && panel.debugLoadedCount > 0)
            panel.debugSelect(scope: .pinboard(lockBoard.id))
            await panel.debugSettle()
            check("收起面板后重新上锁", panel.debugScope == .pinboard(lockBoard.id) && panel.debugLockedViewVisible && panel.debugUnlockedPinboards.isEmpty)
            fakeAuth.holds = true
            panel.debugSubmitPassword("自检密码")
            await panel.debugSettle()
            for _ in 0..<200 where !fakeAuth.isHolding { try? await Task.sleep(for: .milliseconds(5)) }
            let heldDuringSwitch = fakeAuth.isHolding
            panel.debugSelect(scope: .history)
            fakeAuth.release(true)
            await awaitAuth()
            panel.debugSelect(scope: .pinboard(lockBoard.id))
            await panel.debugSettle()
            check("验证途中换了列表，验证结果作废", heldDuringSwitch && !panel.debugAuthPending && panel.debugUnlockedPinboards.isEmpty && panel.debugLockedViewVisible)
            fakeAuth.holds = false

            // 照原版：锁定界面中间是带呼吸光圈的指纹，按一下就解锁、不弹验证框；“使用密码…”弹系统密码框，
            // 验证框关掉后一段时间内面板不因失焦收起（用户真机：验证通过后面板被收起、又上了锁）。
            fakeAuth.biometrics = true
            panel.debugSelect(scope: .history)
            await panel.debugSettle()
            panel.debugSelect(scope: .pinboard(lockBoard.id))
            await panel.debugSettle()
            check("锁定界面中间等指纹，光圈呼吸", panel.debugShowsFingerprint && fakeAuth.embeddedStarts == 1
                  && (NSWorkspace.shared.accessibilityDisplayShouldReduceMotion || panel.debugFingerprintBreathing))
            fakeAuth.finishEmbedded(.retry)
            await panel.debugSettle()
            check("指纹没对上就重新等", panel.debugShowsFingerprint && fakeAuth.embeddedStarts == 2 && panel.debugLockedViewVisible)
            panel.debugSelect(scope: .history)
            await panel.debugSettle()
            check("离开锁定的板就停止等指纹", fakeAuth.embeddedCancels >= 1 && !panel.debugShowsFingerprint)
            panel.debugSelect(scope: .pinboard(lockBoard.id))
            await panel.debugSettle()
            fakeAuth.finishEmbedded(.success)
            await panel.debugSettle()
            check("按指纹直接解锁，不弹验证框", !panel.debugLockedViewVisible && panel.debugLoadedCount == 2
                  && panel.debugUnlockedPinboards == [lockBoard.id] && panel.isVisible, "验证框 \(fakeAuth.calls) 次")
            panel.debugPress(keyCode: 37, modifiers: [.command, .shift])
            await panel.debugSettle()
            check("重新上锁后又开始等指纹", panel.debugLockedViewVisible && panel.debugShowsFingerprint)
            fakeAuth.finishEmbedded(.unavailable)
            await panel.debugSettle()
            check("指纹用不了时只留密码", panel.debugLockedViewVisible && !panel.debugShowsFingerprint)
            // 先等开头那次系统验证框（锁定 Pinboard）的焦点宽限过去，再看输密码不会把它重新打开。
            try? await Task.sleep(for: .seconds(PanelController.authFocusGrace + 0.2))
            let passwordsBefore = fakeAuth.passwordChecks
            panel.debugSubmitPassword("自检密码")
            await awaitAuth()
            check("指纹用不了时在面板里输密码解锁，不用失焦宽限", fakeAuth.passwordChecks == passwordsBefore + 1 && !panel.debugLockedViewVisible
                  && !panel.debugSuppressesHideOnResign && panel.isVisible,
                  "校验 \(fakeAuth.passwordChecks - passwordsBefore) 次，锁定界面 \(panel.debugLockedViewVisible)，宽限 \(panel.debugSuppressesHideOnResign)，可见 \(panel.isVisible)")
            fakeAuth.biometrics = false
            let dialogsBefore = fakeAuth.calls
            panel.debugBoardMenu(lockBoard.id, perform: String(localized: "取消锁定…"))
            await awaitAuth()
            let graceRight = panel.debugSuppressesHideOnResign
            try? await Task.sleep(for: .seconds(PanelController.authFocusGrace + 0.2))
            check("系统验证框关掉后一段时间内不因失焦收起，之后恢复", fakeAuth.calls == dialogsBefore + 1 && graceRight
                  && !panel.debugSuppressesHideOnResign && panel.isVisible)
            panel.debugSelect(scope: .history)
            await panel.debugSettle()
            check("取消锁定后条目回到历史，页签不再带锁", try store.pinboards().first { $0.id == lockBoard.id }?.isLocked == false
                  && panel.debugVisibleIDs.contains(lockedHistory.id) && !panel.debugToolbar.debugShowsLock(.pinboard(lockBoard.id)),
                  "面板可见 \(panel.isVisible) 验证 \(fakeAuth.calls) 次")
            panel.hide()
            await panel.debugSettle()
            lockStack.close()
            lockStackBoard.releaseGlobally()
            panel.onPinboardLocked = nil
            try store.deletePinboard(id: lockBoard.id)
            try store.removeFromHistory(ids: [lockedHistory.id, lockStackPublic.id])

            // 2e. 智能剪贴板：截图、模型和预检换成假的。点“建议”给出按场景和关键词挑出的几条，再点回到原列表；
            // 隐私拒绝、忽略的应用、模型不可用时不截图也不推理；没有屏幕录制权限时先说明；结果没回来就离开，旧结果不会提交。
            let fakeCapture = FakeCapturer()
            let fakeModel = FakeClassifier(context: SuggestionContext(scene: .code, keywords: ["自检建议关键词"]))
            panel.suggestions.capturer = fakeCapture
            var requestedProviders: [SuggestionProvider] = []
            panel.classifierFactory = { requestedProviders.append($0); return fakeModel }
            panel.suggestions.preflight.isSecureInputOn = { false }
            panel.suggestions.preflight.focusIsSecureField = { _ in false }
            var screenAsked = 0
            panel.confirmScreenAccess = { screenAsked += 1; return false }
            let orb = panel.debugOrb, glow = panel.debugGlow, spinner = panel.debugSpinner
            let reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
            let codeClip = try store.record(note("func 自检建议关键词() {\n    run()\n}"), now: Date().addingTimeInterval(-7200))
            func awaitSuggestions() async {
                for _ in 0..<400 where [.preflight, .loading].contains(panel.suggestions.state) { try? await Task.sleep(for: .milliseconds(5)) }
                await panel.debugSettle()
            }
            panel.show()
            await panel.debugSettle()
            panel.debugSetTarget(.current)
            check("面板左上角显示琥珀软胶球（帧图集用 Metal 播放），左侧暖光起伏", !orb.isHidden && orb.debugPlaysFrames && glow.state == .idle && (reduceMotion || (orb.isWobbling && glow.isAnimating)),
                  "隐藏 \(orb.isHidden) 播放帧 \(orb.debugPlaysFrames) 逐帧 \(orb.isWobbling) 光 \(glow.state) \(glow.isAnimating)")
            panel.debugDragHeight(by: 0, ended: false)
            let statusFrames = panel.debugStatusFrames
            check("拖上缘时的高度数值排在水滴右边，不重叠", panel.debugHeightTip.visible && !statusFrames.orb.intersects(statusFrames.height)
                  && statusFrames.height.minX >= statusFrames.orb.maxX, "\(statusFrames)")
            panel.debugDragHeight(by: 0, ended: true)
            panel.debugToggleSuggestions()
            let sweptRight = glow.state == .loading && glow.bandWidth == IntelligenceGlowView.loadingWidth
            await awaitSuggestions()
            check("点水滴：铺光进入加载光圈，再显示按场景和关键词挑出的条目", sweptRight && panel.debugIsShowingSuggestions
                  && panel.debugVisibleIDs.first == codeClip.id && panel.debugLoadedCount <= SuggestionRanker.limit
                  && fakeCapture.calls == 1 && fakeModel.calls == 1,
                  "条数 \(panel.debugLoadedCount)，截图 \(fakeCapture.calls) 次，推理 \(fakeModel.calls) 次，\(panel.suggestions.state)")
            check("出结果后：水滴藏起，光圈收窄并继续流动，没有页签被选中，不放提示卡片", orb.isHidden && glow.state == .results && !panel.debugShowsTips
                  && glow.bandWidth == IntelligenceGlowView.resultsWidth && (reduceMotion || glow.isAnimating)
                  && !panel.debugToolbar.debugAnyTabSelected,
                  "水滴藏 \(orb.isHidden) 状态 \(glow.state) 宽 \(glow.bandWidth) 动画 \(glow.isAnimating) 页签选中 \(panel.debugToolbar.debugAnyTabSelected)")
            check("出结果后转圈光点收掉（有动画时先缩回中心）", spinner.state == .hidden || spinner.state == .finishing, "\(spinner.state)")
            check("建议不改变历史", try store.summary(id: codeClip.id)?.timestamp == codeClip.timestamp && panel.debugSelectedID == codeClip.id)
            panel.historyDidChange()
            await panel.debugSettle()
            check("显示建议时有新复制，不替换建议", panel.debugIsShowingSuggestions && panel.debugVisibleIDs.first == codeClip.id)
            var pastedFromSuggestion: [Int64] = []
            panel.onPaste = { clips, _, _, _ in pastedFromSuggestion = clips.map(\.id) }
            // 泛光只在有动画时出现，这一步临时打开动画。
            panel.animationsEnabled = true
            panel.debugPress(keyCode: 36)
            let bloomed = panel.debugBloomingPaste
            for _ in 0..<300 where pastedFromSuggestion.isEmpty { try? await Task.sleep(for: .milliseconds(10)) }
            panel.animationsEnabled = false
            check("从建议粘贴：先在卡片上泛黄光，再收起面板粘贴，建议随之结束", (bloomed || reduceMotion) && pastedFromSuggestion == [codeClip.id]
                  && !panel.isVisible && !panel.debugIsShowingSuggestions && !panel.debugBloomingPaste)
            panel.onPaste = nil
            let capturesBeforeReopen = fakeCapture.calls
            panel.show()
            await panel.debugSettle()
            panel.debugSetTarget(.current)
            check("再次唤起是普通列表，不停留在建议，软胶球回来", !panel.debugIsShowingSuggestions && glow.state == .idle && !orb.isHidden
                  && panel.debugLoadedCount > SuggestionRanker.limit && fakeCapture.calls == capturesBeforeReopen)
            panel.debugToggleSuggestions()
            await awaitSuggestions()
            check("再点软胶球照常给出建议", fakeCapture.calls == capturesBeforeReopen + 1 && glow.state == .results && panel.debugLoadedCount > 0)
            panel.debugSelect(scope: .history)
            await panel.debugSettle()
            check("点页签回到列表，结束建议，软胶球回来", !panel.debugIsShowingSuggestions
                  && panel.debugLoadedCount > SuggestionRanker.limit && !orb.isHidden && glow.state == .idle && panel.debugToolbar.debugAnyTabSelected)
            panel.debugToggleSuggestions()
            await awaitSuggestions()
            let inSuggestionsBeforeEsc = panel.debugIsShowingSuggestions
            panel.debugPress(keyCode: 53)
            await panel.debugSettle()
            check("建议模式下按 Esc 退出建议回到列表，面板不收起", inSuggestionsBeforeEsc && !panel.debugIsShowingSuggestions && panel.isVisible
                  && panel.debugLoadedCount > SuggestionRanker.limit && !orb.isHidden && glow.state == .idle)
            panel.hide()
            await panel.debugSettle()
            panel.show()
            await panel.debugSettle()
            panel.debugSetTarget(.current)
            check("结束建议模式后再唤起是普通列表", !panel.debugIsShowingSuggestions && panel.debugLoadedCount > SuggestionRanker.limit)

            let baseCaptures = fakeCapture.calls, baseModels = fakeModel.calls
            panel.suggestions.preflight.isSecureInputOn = { true }
            panel.debugToggleSuggestions()
            await awaitSuggestions()
            check("正在输入密码时不截图也不推理", panel.debugLoadedCount == 0 && fakeCapture.calls == baseCaptures && fakeModel.calls == baseModels
                  && panel.debugEmptyMessage == SuggestionProblem.privateTarget.message && glow.state == .results)
            panel.debugToggleSuggestions()
            panel.suggestions.preflight.isSecureInputOn = { false }
            let savedIgnored = preferences.ignoredBundleIDs
            preferences.ignoredBundleIDs = savedIgnored.union([Bundle.main.bundleIdentifier ?? ""])
            panel.debugToggleSuggestions()
            await awaitSuggestions()
            check("忽略的应用不截图", fakeCapture.calls == baseCaptures && panel.debugEmptyMessage == SuggestionProblem.privateTarget.message)
            panel.debugToggleSuggestions()
            preferences.ignoredBundleIDs = savedIgnored
            fakeModel.modelStatus = .unavailable(.intelligenceOff)
            panel.debugToggleSuggestions()
            await awaitSuggestions()
            check("Apple Intelligence 没打开时给出说明，不截图", fakeCapture.calls == baseCaptures && fakeModel.calls == baseModels
                  && panel.debugEmptyMessage == SuggestionProblem.intelligenceOff.message)
            panel.debugToggleSuggestions()
            fakeModel.modelStatus = .ready
            fakeCapture.hasPermission = false
            panel.debugToggleSuggestions()
            check("没有屏幕录制权限时先说明，不进入建议", screenAsked == 1 && !panel.debugIsShowingSuggestions && fakeCapture.calls == baseCaptures && fakeCapture.requested == 0)
            fakeCapture.hasPermission = true
            await panel.debugSettle()

            fakeModel.delay = 0.3
            panel.debugToggleSuggestions()
            for _ in 0..<200 where panel.suggestions.state != .loading { try? await Task.sleep(for: .milliseconds(5)) }
            check("等待结果时光圈流动", glow.state == .loading && (reduceMotion || glow.isAnimating))
            for _ in 0..<100 where !spinner.debugIsShowing { try? await Task.sleep(for: .milliseconds(5)) }
            check("等待结果时卡片区中间在转圈（Metal 光点；减弱动态效果时是系统转圈）", [.appearing, .spinning].contains(spinner.state) && spinner.isAnimating
                  && (reduceMotion ? spinner.debugUsesSystemSpinner && !spinner.debugHasCanvas : spinner.debugHasCanvas),
                  "状态 \(spinner.state) 画面层 \(spinner.debugHasCanvas) 系统转圈 \(spinner.debugUsesSystemSpinner) 逐帧 \(spinner.isAnimating)")
            // 有动画时离开建议：转圈光点先缩回去，卡片区等它缩下去再淡入（不重叠）。光点要露面后才有缩回动画。
            panel.animationsEnabled = true
            let spinnerShown = spinner.debugIsShowing
            panel.debugSearch("自检条目 4242")
            let shrinking = spinner.state == .finishing, waiting = panel.debugCardsWaitForSpinner
            panel.animationsEnabled = false
            check("结果没回来就离开建议：转圈光点先缩回去，卡片区等它缩下去再出来", !spinnerShown || (shrinking && waiting),
                  "光点露面 \(spinnerShown) 缩回 \(shrinking) 卡片区等待 \(waiting)")
            await panel.debugSettle()
            try? await Task.sleep(for: .milliseconds(450))
            await panel.debugSettle()
            check("结果没回来就搜索：离开建议，旧结果不会提交", !panel.debugIsShowingSuggestions && panel.suggestions.state == .idle
                  && panel.debugVisiblePreviews.first?.hasPrefix("自检条目 4242") == true && glow.state == .idle
                  && fakeModel.calls == baseModels + 1,
                  "\(panel.suggestions.state) \(panel.debugVisiblePreviews.prefix(1))")
            panel.debugSearch("")
            // 本机模型不一定响应取消：点了马上 Esc 再点，第二次要等上一次推理收尾再开始，不报错、不叠着跑
            fakeModel.ignoresCancel = true
            fakeModel.delay = 0.4
            fakeModel.resetInFlight()
            let callsBeforeRestart = fakeModel.calls
            panel.debugToggleSuggestions()
            for _ in 0..<200 where fakeModel.calls == callsBeforeRestart { try? await Task.sleep(for: .milliseconds(5)) }
            panel.debugPress(keyCode: 53)
            await panel.debugSettle()
            let busyAfterEsc = panel.suggestions.modelBusy
            panel.debugToggleSuggestions()
            await Task.yield()
            await panel.debugSettle()
            let waitingNotRefused = panel.suggestions.state == .loading || panel.suggestions.state == .preflight
            await awaitSuggestions()
            let readyAfterWait: Bool = { if case .ready = panel.suggestions.state { return true } else { return false } }()
            check("点了马上 Esc 再点：等上一次推理收尾再开始，不提示“还在准备中”，推理不叠着跑", busyAfterEsc && waitingNotRefused && readyAfterWait
                  && fakeModel.calls == callsBeforeRestart + 2 && fakeModel.maxInFlight == 1,
                  "Esc 后模型忙 \(busyAfterEsc) 第二次在等 \(waitingNotRefused) 状态 \(panel.suggestions.state) 推理 \(fakeModel.calls - callsBeforeRestart) 次 同时最多 \(fakeModel.maxInFlight)")
            fakeModel.ignoresCancel = false
            fakeModel.delay = 0.3
            panel.debugToggleSuggestions()
            await panel.debugSettle()
            panel.debugToggleSuggestions()
            await awaitSuggestions()
            panel.hide()
            await panel.debugSettle()
            check("收起面板时光效停下，建议结束", !panel.debugIsShowingSuggestions && panel.suggestions.state == .idle && glow.state == .hidden)
            check("收起面板后转圈光点收掉，画面层拆掉、不逐帧画", spinner.state == .hidden && !spinner.debugIsShowing && !spinner.isAnimating)
            // 面板收起后系统发“是否被挡住”的通知，软胶球借它停掉逐帧画
            for _ in 0..<100 where orb.isWobbling { try? await Task.sleep(for: .milliseconds(10)) }
            check("收起面板后软胶球不再逐帧画，光效的画面层已拆掉", !orb.isWobbling && !glow.debugHasCanvas && !glow.isAnimating)
            // 出了问题（比如“暂时无法给出建议”）也一样：收起再唤起是普通列表。
            fakeModel.modelStatus = .unavailable(.intelligenceOff)
            panel.show()
            await panel.debugSettle()
            panel.debugToggleSuggestions()
            await awaitSuggestions()
            let problemShown = panel.debugIsShowingSuggestions && panel.debugEmptyMessage == SuggestionProblem.intelligenceOff.message
            panel.hide()
            await panel.debugSettle()
            panel.show()
            await panel.debugSettle()
            check("提示过问题后收起再唤起，是普通列表", problemShown && !panel.debugIsShowingSuggestions && panel.debugLoadedCount > SuggestionRanker.limit)
            panel.hide()
            await panel.debugSettle()
            fakeModel.modelStatus = .ready
            let savedProvider = preferences.suggestionProvider
            preferences.suggestionProvider = .claude
            panel.show()
            await panel.debugSettle()
            panel.debugToggleSuggestions()
            check("按设置里选的识别方式生成识别实现", requestedProviders.last == .claude && requestedProviders.first == savedProvider && panel.debugIsShowingSuggestions)
            await awaitSuggestions()
            panel.debugSelect(scope: .history)
            panel.hide()
            await panel.debugSettle()
            preferences.suggestionProvider = savedProvider
            // 关掉智能建议：唤起面板时不显示软胶球、不逐帧画，帧图集和光效管线都释放掉；再打开后照常显示
            preferences.suggestionsEnabled = false
            panel.show()
            await panel.debugSettle()
            check("关掉智能建议后软胶球不显示、不逐帧画，帧图集和光效管线已释放", orb.isHidden && !orb.isWobbling && glow.state == .hidden
                  && !IntelligenceOrbView.debugRendererLoaded && !IntelligenceGlowView.debugRendererLoaded && !IntelligenceSpinnerView.debugRendererLoaded)
            panel.hide()
            await panel.debugSettle()
            preferences.suggestionsEnabled = true
            panel.show()
            await panel.debugSettle()
            check("再打开智能建议，软胶球照常用 Metal 播放", !orb.isHidden && orb.debugPlaysFrames && (reduceMotion || orb.isWobbling))
            panel.hide()
            await panel.debugSettle()
            check("订阅 CLI 的问题说明带上服务名", SuggestionProblem.notLoggedIn(.claude).message.contains("Claude Code")
                  && SuggestionProblem.cliMissing(.codex).message.contains("codex"))

            // 2f. 订阅 CLI 的子进程：标准输入输出往返；超时和取消都在几百毫秒内结束子进程；私有临时目录用完即删。
            func cliDirectories() -> Int {
                ((try? FileManager.default.contentsOfDirectory(atPath: FileManager.default.temporaryDirectory.path)) ?? [])
                    .filter { $0.hasPrefix("xpaste-cli-") }.count
            }
            let cliBefore = cliDirectories()
            let workDirectory = try SubscriptionCLI.makeWorkDirectory()
            let workMode = (try FileManager.default.attributesOfItem(atPath: workDirectory.path)[.posixPermissions] as? NSNumber)?.intValue
            let echoed = try await SubscriptionCLI.run(URL(fileURLWithPath: "/bin/cat"), arguments: [], stdin: Data("往返 ok".utf8),
                                                       directory: workDirectory, timeout: 5)
            check("子进程的标准输入输出往返，工作目录只有自己可读写", String(decoding: echoed.stdout, as: UTF8.self) == "往返 ok" && echoed.status == 0 && workMode == 0o700)
            let sleepStart = CACurrentMediaTime()
            var timedOutProblem: SuggestionProblem?
            do {
                _ = try await SubscriptionCLI.run(URL(fileURLWithPath: "/bin/sleep"), arguments: ["30"], stdin: Data(), directory: workDirectory, timeout: 0.3)
            } catch let error as SuggestionError { timedOutProblem = error.problem }
            check("超时时结束子进程", timedOutProblem == .timedOut && CACurrentMediaTime() - sleepStart < 3, String(format: "%.2f 秒", CACurrentMediaTime() - sleepStart))
            let cancelStart = CACurrentMediaTime()
            let sleeping = Task { try await SubscriptionCLI.run(URL(fileURLWithPath: "/bin/sleep"), arguments: ["30"], stdin: Data(), directory: workDirectory, timeout: 60) }
            try? await Task.sleep(for: .milliseconds(200))
            sleeping.cancel()
            let cancelled = await sleeping.result
            let cancelledInTime = CACurrentMediaTime() - cancelStart < 3
            check("取消时结束子进程", { if case .failure(let error) = cancelled { error is CancellationError } else { false } }() && cancelledInTime)
            try FileManager.default.removeItem(at: workDirectory)
            check("订阅 CLI 的临时目录不留在系统临时目录里", cliDirectories() == cliBefore)
            fakeModel.delay = 0
            try store.removeFromHistory(ids: [codeClip.id])

            // 3. 预览浮层：空格开关、方向键跟随、Esc 只关预览、面板隐藏时一并关闭
            try store.record(ClipSnapshot(items: [ClipItemSnapshot(representations: [ClipRepresentation(type: ClipType.plainText, data: Data("#3366CC".utf8))])]))
            panel.show()
            await panel.debugSettle()
            panel.debugPress(keyCode: 49, characters: " ")
            await panel.debugSettle()
            check("空格打开所选条目的预览", panel.debugPreviewClipID != nil && panel.debugPreviewClipID == panel.debugSelectedID)
            panel.debugPress(keyCode: 124)
            await panel.debugSettle()
            check("预览打开时方向键切换条目，预览跟随", panel.debugSelectedIndex == 1 && panel.debugPreviewClipID == panel.debugSelectedID,
                  "选中序号 \(panel.debugSelectedIndex.map(String.init) ?? "nil")")
            panel.debugPress(keyCode: 53)
            await panel.debugSettle()
            check("Esc 只关预览，面板保留", panel.debugPreviewClipID == nil && panel.isVisible)
            panel.debugPress(keyCode: 49, characters: " ")
            await panel.debugSettle()
            panel.debugPress(keyCode: 49, characters: " ")
            await panel.debugSettle()
            check("再按空格关闭预览", panel.debugPreviewClipID == nil && panel.isVisible)
            // 开着大写锁定时空格照样开关预览，不转去搜索框（用户反馈，2026-11-30）。
            panel.debugPress(keyCode: 49, characters: " ", modifiers: .capsLock)
            await panel.debugSettle()
            let capsOpened = panel.debugPreviewClipID != nil && !panel.debugIsSearching
            panel.debugPress(keyCode: 49, characters: " ", modifiers: .capsLock)
            await panel.debugSettle()
            check("开着大写锁定时空格照样开关预览", capsOpened && panel.debugPreviewClipID == nil && !panel.debugIsSearching)
            panel.debugPress(keyCode: 49, characters: " ")
            await panel.debugSettle()
            panel.hide()
            check("面板隐藏时预览一并关闭", panel.debugPreviewClipID == nil && !panel.isVisible)

            // 3b. 文件和链接预览：大浮层；文件不存在、内网地址都不出错，也不发请求
            var large = NSSize.zero
            let note = directory.appendingPathComponent("selftest-note.txt")
            try Data("selftest file".utf8).write(to: note)
            func fileClip(_ urls: [URL]) -> ClipSnapshot {
                ClipSnapshot(items: urls.map { ClipItemSnapshot(representations: [ClipRepresentation(type: ClipType.fileURL, data: Data($0.absoluteString.utf8))]) })
            }
            // XPASTE_SELFTEST_SHOTS 指向一个目录时，顺便把各种卡片和预览离屏画出来。
            let shots = ProcessInfo.processInfo.environment["XPASTE_SELFTEST_SHOTS"].map { URL(fileURLWithPath: $0, isDirectory: true) }
            var shotIndex = 0
            func previewSize(of snapshot: ClipSnapshot) async throws -> NSSize? {
                try store.record(snapshot)
                // 面板按鼠标所在屏幕显示，不能假定它总在主屏；每次显示前重取。
                let screen = NSScreen.screens.first { $0.frame.contains(NSEvent.mouseLocation) } ?? NSScreen.main
                large = PanelMetrics.previewLargeSize(screenSize: screen?.frame.size ?? NSSize(width: 1800, height: 1169))
                panel.show()
                await panel.debugSettle()
                // 合成事件没有真实键盘事件前的布局周期，先让卡片锚点可用。
                panel.debugForceLayout()
                panel.debugPress(keyCode: 49, characters: " ")
                await panel.debugSettle()
                panel.debugForceLayout()
                defer { panel.hide() }
                if let shots { panel.debugSnapshot(to: shots, name: "preview-\(shotIndex)"); shotIndex += 1 }
                return panel.debugPreviewSize
            }
            // 第三项不为空的是文件列表预览，浮层按这些文件量；其余是大浮层。
            let gone = directory.appendingPathComponent("gone.pdf")
            let previewCases: [(String, ClipSnapshot, [URL]?)] = [
                ("单个文件", fileClip([note]), nil),
                ("已不存在的文件", fileClip([gone]), [gone]),
                ("多个文件", fileClip([note, gone]), [note, gone]),
                ("内网链接", ClipSnapshot(items: [ClipItemSnapshot(representations: [ClipRepresentation(type: ClipType.plainText, data: Data("http://192.168.1.1/admin".utf8))])]), nil),
            ]
            // 三种链接卡片：有配图、只有站点图标、什么都没取到。
            for (url, metadata) in [
                ("https://example.com/with-image", PasteCore.LinkMetadata(title: "有配图的页面标题，比较长需要截断", image: makeTextPNG("COVER"), imageKind: .image)),
                ("https://example.com/with-icon?query=a-rather-long-address-that-needs-truncation", PasteCore.LinkMetadata(title: "Icon Only", image: makeTextPNG("i"), imageKind: .icon)),
                ("https://example.com/nothing", PasteCore.LinkMetadata()),
            ] {
                try store.record(ClipSnapshot(items: [ClipItemSnapshot(representations: [ClipRepresentation(type: ClipType.plainText, data: Data(url.utf8))])]))
                if let job = try store.nextLinkAwaitingMetadata() { try store.setLinkMetadata(metadata, for: job) }
            }
            let linkCards = try store.clips(matching: ClipQuery(text: "example.com"), limit: 5)
            check("链接卡片的标题和配图类型已写入", linkCards.map(\.linkImage) == [.none, .icon, .image] && linkCards[1].linkTitle == "Icon Only")

            for (name, snapshot, listed) in previewCases {
                let size = try await previewSize(of: snapshot)
                let screen = NSScreen.screens.first { $0.frame.contains(NSEvent.mouseLocation) } ?? NSScreen.main
                let expected = listed.map { FileListPreview.popoverSize(for: $0, screenSize: screen?.frame.size ?? NSSize(width: 1800, height: 1169)) } ?? large
                check("\(name)的预览尺寸（\(listed == nil ? "大浮层" : "文件列表")）", size == expected, "\(size.map { "\($0)" } ?? "未打开")，应为 \(expected)")
            }

            // 3b. 图片预览：按空格时先按记录的像素数摆好浮层，原图在后台读出、解码后再放进来，不在主线程上读（L09）
            let imageClip = try store.record(ClipSnapshot(items: [ClipItemSnapshot(representations: [
                ClipRepresentation(type: ClipType.png, data: makeTextPNG("L09 preview"))])]))
            panel.show()
            await panel.debugSettle()
            panel.debugForceLayout()
            panel.debugPress(keyCode: 49, characters: " ")
            let awaitedImage = panel.debugPreviewAwaitsImage && !panel.debugPreviewShowsImage
            await panel.debugSettle()
            let imageOpened = panel.debugPreviewClipID == imageClip.id
            let imageShown = panel.debugPreviewShowsImage && !panel.debugPreviewAwaitsImage
            panel.hide()
            check("图片预览先摆好浮层，原图在后台解码后放入", imageOpened && awaitedImage && imageShown,
                  "打开 \(imageOpened) 按下时在等 \(awaitedImage) 之后已显示 \(imageShown)")

            // 3c. 编辑与新建：保存后位置和时间不变；没改动或取消不写库；新建排在最前
            func plain(_ string: String) -> ClipSnapshot {
                ClipSnapshot(items: [ClipItemSnapshot(representations: [ClipRepresentation(type: ClipType.plainText, data: Data(string.utf8))])])
            }
            let editor = panel.debugEditor
            let editTarget = try store.record(plain("待编辑的文本"))
            try store.record(plain("排在它前面的一条"))
            panel.show()
            await panel.debugSettle()
            panel.debugSelect(index: 1)
            await panel.debugSettle()
            panel.debugEditSelection()
            await panel.debugSettle()
            check("⌘E 打开 390 × 316 的编辑窗口，面板收起", editor.debugWindowSize == NSSize(width: 390, height: 316) && !panel.isVisible,
                  "\(editor.debugWindowSize.map { "\($0)" } ?? "未打开")")
            await editor.debugFinish(save: true)
            check("没有改动时保存不写库", try store.summary(id: editTarget.id) == editTarget)

            panel.show()
            await panel.debugSettle()
            panel.debugSelect(index: 1)
            await panel.debugSettle()
            panel.debugEditSelection()
            await panel.debugSettle()
            editor.debugTextView?.insertText("，已修改", replacementRange: NSRange(location: 6, length: 0))
            await editor.debugFinish(save: false)
            check("取消不写库", try store.summary(id: editTarget.id) == editTarget)

            panel.show()
            await panel.debugSettle()
            panel.debugSelect(index: 1)
            await panel.debugSettle()
            panel.debugEditSelection()
            await panel.debugSettle()
            editor.debugTextView?.insertText("，已修改", replacementRange: NSRange(location: 6, length: 0))
            await editor.debugFinish(save: true)
            let afterEdit = try store.clips(limit: 2)
            check("保存后内容更新，位置和时间不变", afterEdit[1].id == editTarget.id && afterEdit[1].previewText == "待编辑的文本，已修改"
                  && afterEdit[1].timestamp == editTarget.timestamp && !editor.isOpen, afterEdit[1].previewText)

            // 保存失败（写库抛错）：窗口留着、内容还在，改好后可以再保存（审查 15）。
            struct SaveFailure: Error {}
            var failNextSave = true
            var savedAfterRetry: EditorResult?
            editor.open(.newText, on: nil) { result in
                if failNextSave { failNextSave = false; throw SaveFailure() }
                savedAfterRetry = result
            }
            editor.debugTextView?.insertText("保存失败后重试", replacementRange: NSRange(location: 0, length: 0))
            await editor.debugFinish(save: true)
            let keptOpen = editor.isOpen && editor.debugTextView?.string == "保存失败后重试"
            await editor.debugFinish(save: true)
            check("编辑保存失败时窗口和内容留着，重试成功后关闭", keptOpen && !editor.isOpen && savedAfterRetry != nil)

            panel.show()
            await panel.debugSettle()
            panel.newTextItem()
            let newSize = editor.debugWindowSize
            editor.debugTextView?.insertText("新建的 bold 文本", replacementRange: NSRange(location: 0, length: 0))
            editor.debugTextView?.setSelectedRange(NSRange(location: 4, length: 4))
            editor.debugToggleBold()
            let boldButtonOn = editor.debugStyleStates == [true, false, false, false]
            editor.debugTextView?.setSelectedRange(NSRange(location: 1, length: 0))
            let boldButtonOff = editor.debugStyleStates == [false, false, false, false]
            check("格式按钮按选区和光标处的格式显示状态", boldButtonOn && boldButtonOff, "\(editor.debugStyleStates)")
            // 没有斜体样式的中文字体（Safari 复制来的苹方）：文字保持原样，底栏说明原因，按钮不亮。
            if let storage = editor.debugTextView?.textStorage, let pingFang = NSFont(name: "PingFangSC-Regular", size: 13) {
                storage.addAttribute(.font, value: pingFang, range: NSRange(location: 0, length: 3))
                editor.debugTextView?.setSelectedRange(NSRange(location: 0, length: 3))
                editor.debugToggleItalic()
                let unchanged = (storage.attribute(.font, at: 1, effectiveRange: nil) as? NSFont)?.fontName == pingFang.fontName
                    && storage.attribute(.obliqueness, at: 1, effectiveRange: nil) == nil
                let notice = editor.debugFooterText
                check("没有斜体样式的字体：文字不变，底栏说明原因，斜体按钮不亮", unchanged && notice == "所选文字的字体没有斜体样式" && !editor.debugStyleStates[1],
                      "\(notice) 按钮 \(editor.debugStyleStates)")
            }
            await editor.debugFinish(save: true)
            let created = try store.clips(limit: 1)[0]
            let createdRTF = try store.snapshot(id: created.id)?.items.first?.data(for: ClipType.rtf)
            let boldRange = createdRTF.flatMap { NSAttributedString(rtf: $0, documentAttributes: nil) }.map { rich -> Bool in
                let font = rich.attribute(.font, at: 5, effectiveRange: nil) as? NSFont
                let plainFont = rich.attribute(.font, at: 0, effectiveRange: nil) as? NSFont
                return font.map { NSFontManager.shared.traits(of: $0).contains(.boldFontMask) } == true
                    && plainFont.map { NSFontManager.shared.traits(of: $0).contains(.boldFontMask) } == false
            }
            check("新文本项窗口 500 × 360，创建后排在最前", newSize == NSSize(width: 500, height: 360) && created.previewText == "新建的 bold 文本")
            check("加粗的那一段存进了富文本表示", boldRange == true)
            await panel.debugSettle()
            check("创建后重新显示面板并选中新条目", panel.isVisible && panel.debugSelectedID == created.id)

            // 带 RTF 的文本条目按富文本预览（原版如此，L05）：加粗那段在预览里仍是粗体，没写颜色的部分用跟随外观的文字色。
            panel.debugPress(keyCode: 49, characters: " ")
            await panel.debugSettle()
            let shown = panel.debugPreviewText
            let shownBold = shown.flatMap { $0.length > 5 ? $0.attribute(.font, at: 5, effectiveRange: nil) as? NSFont : nil }
                .map { NSFontManager.shared.traits(of: $0).contains(.boldFontMask) } == true
            let shownColor = shown.flatMap { $0.length > 0 ? $0.attribute(.foregroundColor, at: 0, effectiveRange: nil) as? NSColor : nil }
            check("带格式的文本按富文本预览", shown?.string == "新建的 bold 文本" && shownBold && shownColor == .labelColor,
                  "\(shown?.string ?? "未显示") 粗体 \(shownBold)")
            panel.hide()
            let sample = NSMutableAttributedString(string: "黑", attributes: [.foregroundColor: NSColor.black])
            sample.append(NSAttributedString(string: "红", attributes: [.foregroundColor: NSColor.systemRed]))
            let prepared = RichTextDisplay.prepare(sample, font: .systemFont(ofSize: 13), keepsLinks: true)
            check("卡片按富文本显示：存了开头一段的富文本，字色原样保留，深色字为主时整块底色是白色",
                  try store.summary(id: created.id)?.richPreview != nil
                  && prepared.text.attribute(.foregroundColor, at: 0, effectiveRange: nil) as? NSColor == .black
                  && prepared.text.attribute(.foregroundColor, at: 1, effectiveRange: nil) as? NSColor == .systemRed
                  && RichTextDisplay.isLight(prepared.darkBackdrop) && RichTextDisplay.isLight(prepared.lightBackdrop))
            // 一次复制 1 万个文件（N07）：卡片、辅助功能名称都按全部路径算，面板仍要很快出来。
            let manyFiles = try store.record(ClipSnapshot(items: (0..<10_000).map {
                ClipItemSnapshot(representations: [ClipRepresentation(type: ClipType.fileURL, data: Data(URL(fileURLWithPath: "/tmp/xpaste-selftest-\($0).txt").absoluteString.utf8))])
            }))
            let filesStart = ContinuousClock.now
            panel.show()
            await panel.debugSettle()
            panel.debugForceLayout()
            let filesCard = panel.debugCardAccessibility(index: 0)
            let filesTime = ContinuousClock.now - filesStart
            check("1 万个文件的条目：面板显示和卡片的辅助功能名称在 0.5 秒内", filesCard?.label.hasPrefix("10,000 个文件") == true && filesTime < .milliseconds(500),
                  "\(filesTime) \(filesCard?.label.prefix(30) ?? "")")
            // 文件列表只建前 200 行，1 万个文件的预览也要很快打开。
            let filesPreviewStart = ContinuousClock.now
            panel.debugPress(keyCode: 49, characters: " ")
            await panel.debugSettle()
            let filesPreviewTime = ContinuousClock.now - filesPreviewStart
            check("1 万个文件的预览在 0.5 秒内打开", panel.debugPreviewClipID == manyFiles.id && filesPreviewTime < .milliseconds(500), "\(filesPreviewTime)")
            panel.hide()
            try store.removeFromHistory(ids: [manyFiles.id])

            // 一百万字符的文本（R06）：打开预览、切到下一张、再切回来，主线程都不能长时间卡住。
            let neighbour = try store.record(plain("下一条"))
            let million = (0..<20_000).map { "第 \($0) 行 " + String(repeating: "长文本内容", count: 9) }.joined(separator: "\n")
            let huge = try store.record(plain(million))
            panel.show()
            await panel.debugSettle()
            let openStart = ContinuousClock.now
            panel.debugPress(keyCode: 49, characters: " ")
            await panel.debugSettle()
            let openTime = ContinuousClock.now - openStart
            let hugeShown = panel.debugPreviewText?.length == million.utf16.count
            let switchStart = ContinuousClock.now
            panel.debugPress(keyCode: 124)
            await panel.debugSettle()
            panel.debugPress(keyCode: 123)
            await panel.debugSettle()
            let switchTime = ContinuousClock.now - switchStart
            check("一百万字符的文本：预览打开和来回切换都在 1 秒内", hugeShown && openTime < .seconds(1) && switchTime < .seconds(1),
                  "字符 \(million.utf16.count) 打开 \(openTime) 来回切换 \(switchTime)")
            panel.hide()
            try store.removeFromHistory(ids: [huge.id, neighbour.id])
            if let shots {
                panel.show()
                await panel.debugSettle()
                panel.debugForceLayout()
                panel.debugSnapshot(to: shots, name: "rich-card")
                panel.hide()
            }

            panel.show()
            await panel.debugSettle()
            panel.newTextItem()
            await editor.debugFinish(save: true)
            check("空的新文本项不创建", try store.clips(limit: 1)[0].id == created.id)

            // 面板开着时的局部更新（轻量化）：新复制、重新复制已有内容、改名，每次卡片都和数据对得上。
            panel.show()
            await panel.debugSettle()
            panel.debugForceLayout()
            let firstBefore = panel.debugVisiblePreviews.first
            try store.record(plain("局部更新 新复制"))
            panel.historyDidChange()
            await panel.debugSettle()
            panel.debugForceLayout()
            let insertedOK = panel.debugVisiblePreviews.prefix(2) == ["局部更新 新复制", firstBefore ?? ""][...] && panel.debugCardsMatchData
            if let older = try store.clips(limit: 5).last {
                try store.touch(id: older.id)
                try store.setTitle("局部更新 改名", for: older.id)
            }
            panel.historyDidChange()
            await panel.debugSettle()
            panel.debugForceLayout()
            check("面板开着时新复制、重新复制、改名都只局部更新，卡片和数据一致", insertedOK && panel.debugCardsMatchData,
                  "\(panel.debugVisiblePreviews.prefix(3))")
            panel.hide()


            let colorClip = try store.record(plain("#3366CC"))
            panel.show()
            await panel.debugSettle()
            panel.debugEditSelection()
            await panel.debugSettle()
            editor.debugPickColor("#112233")
            await editor.debugFinish(save: true)
            check("颜色编辑后色值更新，仍是颜色条目", try store.summary(id: colorClip.id).map { $0.previewText == "#112233" && $0.kind == .color } == true)

            let linkClip = try store.record(plain("http://192.168.1.1/old"))
            panel.show()
            await panel.debugSettle()
            panel.debugEditSelection()
            await panel.debugSettle()
            let linkSize = editor.debugWindowSize
            editor.debugTextView?.insertText("http://192.168.1.1/new", replacementRange: NSRange(location: 0, length: 22))
            await editor.debugFinish(save: true)
            let editedLink = try store.summary(id: linkClip.id)?.previewText
            check("链接编辑窗口 390 × 322，保存后地址更新", linkSize == NSSize(width: 390, height: 322) && editedLink == "http://192.168.1.1/new")

            // 3d. 图片编辑：旋转后宽高互换、位置不变、重新排队识别；有主体的图可以移除背景
            // 旋转保留原图的色彩空间和位深，写出的 PNG 带着色彩配置（L29）。
            func solidImage(space: CFString, bits: Int) -> CGImage? {
                let context = CGContext(data: nil, width: 6, height: 4, bitsPerComponent: bits, bytesPerRow: 0, space: CGColorSpace(name: space)!,
                                        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
                context?.setFillColor(CGColor(colorSpace: CGColorSpace(name: space)!, components: [1, 0, 0, 1])!)
                context?.fill(CGRect(x: 0, y: 0, width: 6, height: 4))
                return context?.makeImage()
            }
            let p3Turned = solidImage(space: CGColorSpace.displayP3, bits: 8).flatMap { ImageEditing.rotated($0, quarterTurns: 1) }
            let p3RoundTrip = p3Turned.flatMap(ImageEditing.png).flatMap(ImageEditing.decode)
            let deepTurned = solidImage(space: CGColorSpace.displayP3, bits: 16).flatMap { ImageEditing.rotated($0, quarterTurns: 1) }
            check("旋转保留色彩空间和位深，PNG 带色彩配置",
                  p3Turned?.colorSpace?.name == CGColorSpace.displayP3 && p3RoundTrip?.colorSpace?.name == CGColorSpace.displayP3
                  && p3RoundTrip?.width == 4 && deepTurned?.bitsPerComponent == 16,
                  "\(String(describing: p3RoundTrip?.colorSpace?.name)) \(deepTurned?.bitsPerComponent ?? 0) 位")
            let wide = try store.record(ClipSnapshot(items: [ClipItemSnapshot(representations: [ClipRepresentation(type: ClipType.png, data: makeTextPNG("ROTATE"))])]))
            if let job = try store.nextImageAwaitingOCR() { try store.setOCRResult("rotate me", for: job) }
            try store.record(plain("排在图片前面的一条"))
            panel.show()
            await panel.debugSettle()
            panel.debugSelect(index: 1)
            await panel.debugSettle()
            panel.debugEditSelection()
            await panel.debugSettle()
            let imageEditorSize = editor.debugWindowSize
            editor.debugRotateLeft()
            await editor.debugFinish(save: true)
            let turned = try store.clips(limit: 2)[1]
            check("图片编辑窗口 390 × 316，向左旋转保存后宽高互换、位置不变", imageEditorSize == NSSize(width: 390, height: 316) && turned.id == wide.id
                  && turned.pixelWidth == 240 && turned.pixelHeight == 640 && turned.timestamp == wide.timestamp,
                  "\(turned.pixelWidth ?? 0) × \(turned.pixelHeight ?? 0)")
            check("旋转后的图片重新排队识别，旧的识别文字不再可搜", try store.nextImageAwaitingOCR()?.id == wide.id
                  && (try store.clips(matching: ClipQuery(text: "rotate me"))).isEmpty)
            panel.show()
            await panel.debugSettle()
            panel.debugSelect(index: 1)
            await panel.debugSettle()
            panel.debugEditSelection()
            await panel.debugSettle()
            for _ in 0..<4 { editor.debugRotateLeft() }
            await editor.debugFinish(save: true)
            check("转满一圈等于没改，不写库", try store.summary(id: wide.id) == turned)

            // 用系统自带的一张动物头像测主体提取；这台机器上没有这张图就跳过。
            if let subject = NSImage(contentsOfFile: "/Library/User Pictures/Animals/Penguin.heic")?.cgImage(forProposedRect: nil, context: nil, hints: nil),
               let subjectPNG = ImageEditing.png(subject) {
                let animal = try store.record(ClipSnapshot(items: [ClipItemSnapshot(representations: [ClipRepresentation(type: ClipType.png, data: subjectPNG)])]))
                panel.show()
                await panel.debugSettle()
                panel.debugEditSelection()
                await panel.debugSettle()
                for _ in 0..<100 where !editor.debugCanRemoveBackground { try? await Task.sleep(for: .milliseconds(100)) }
                check("识别到主体后可以移除背景", editor.debugCanRemoveBackground)
                editor.debugToggleBackground()
                await editor.debugFinish(save: true)
                let lifted = try store.imageData(id: animal.id).flatMap(ImageEditing.decode)
                let corner = lifted.flatMap { image -> UInt8? in
                    // 左上角是背景，移除后应该是透明的。
                    guard let context = CGContext(data: nil, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
                    context.draw(image, in: CGRect(x: 0, y: -CGFloat(image.height - 1), width: CGFloat(image.width), height: CGFloat(image.height)))
                    return context.data?.load(fromByteOffset: 3, as: UInt8.self)
                }
                check("移除背景后尺寸不变，背景处变透明", lifted?.width == subject.width && lifted?.height == subject.height && corner == 0,
                      "左上角不透明度 \(corner.map(String.init) ?? "读不到")")
            } else {
                print("INFO 没有系统自带的测试图，跳过主体提取")
            }

            // 筛选浮层的键盘操作（照原版）：方向键移动焦点，回车选中焦点所在的项并收起浮层，字母不进搜索框。
            panel.show()
            await panel.debugSettle()
            panel.debugToggleFilter()
            let filter = panel.debugFilterPanel
            let insets = filter.debugChipInsets
            check("筛选浮层里选项离左右两边一样远", abs(insets.left - insets.right) < 1 && insets.left > 10, "左 \(insets.left) 右 \(insets.right)")
            let swallowedLetter = filter.debugPress(keyCode: 0, characters: "a")
            _ = filter.debugPress(keyCode: 125)
            let firstFocus = filter.debugFocusedIndex
            _ = filter.debugPress(keyCode: 124)
            let secondFocus = filter.debugFocusedIndex
            _ = filter.debugPress(keyCode: 36)
            check("筛选浮层：↓ 落到第一项，→ 到第二项，回车选中“图片”并收起",
                  swallowedLetter && firstFocus == 0 && secondFocus == 1 && panel.debugFilter.kinds == [.image] && !filter.isVisible,
                  "字母吞掉 \(swallowedLetter) 焦点 \(String(describing: firstFocus)) → \(String(describing: secondFocus)) 条件 \(panel.debugFilter.kinds) 浮层 \(filter.isVisible)")
            // 鼠标点选也是选中后立即收起、回到搜索框（原版如此）。
            panel.debugToggleFilter()
            filter.debugClick(index: 0)
            check("筛选浮层：点选“未知”后收起，焦点回到搜索框",
                  !filter.isVisible && panel.debugFilter.kinds == [.unknown, .image] && panel.debugSearchFocused,
                  "浮层 \(filter.isVisible) 条件 \(panel.debugFilter.kinds) 搜索框焦点 \(panel.debugSearchFocused)")
            // 退格：第一次只选中最后一个标记（“图片”），第二次才删掉。
            panel.debugSearchBackspace()
            let selectedFirst = panel.debugLastTokenSelected, kindsAfterFirst = panel.debugFilter.kinds
            panel.debugSearchBackspace()
            check("搜索框退格：先选中最后一个标记，再按一次才删除",
                  selectedFirst && kindsAfterFirst == [.unknown, .image] && panel.debugFilter.kinds == [.unknown] && !panel.debugLastTokenSelected,
                  "第一次选中 \(selectedFirst) 条件 \(kindsAfterFirst) → \(panel.debugFilter.kinds)")
            panel.hide()

            // 3e. 多选：⇧ 扩选、回缩、⌘A；批量粘贴按显示顺序交出；批量删除先确认，撤销时一起回来
            // 各隔 10 ms：时间戳只精确到毫秒，同一毫秒写入的几条按 id 排序，撤销删除重新插入后先后会变（L95）。
            let multiBase = Date()
            for (offset, name) in ["多选 D", "多选 C", "多选 B", "多选 A"].enumerated() {
                try store.record(plain(name), now: multiBase.addingTimeInterval(Double(offset) * 0.01))
            }
            var pasted: [[String]] = []
            panel.onPaste = { clips, _, _, _ in pasted.append(clips.map(\.previewText)) }
            panel.show()
            await panel.debugSettle()
            panel.debugPress(keyCode: 124)
            await panel.debugSettle()
            check("→ 之后集合视图里只有一条选中", panel.debugCollectionSelection == [1], "\(panel.debugCollectionSelection)")
            panel.debugPress(keyCode: 124, modifiers: .shift)
            await panel.debugSettle()
            panel.debugPress(keyCode: 124, modifiers: .shift)
            await panel.debugSettle()
            check("⇧→ 两次选中三条", panel.debugSelectedPreviews == ["多选 B", "多选 C", "多选 D"], "\(panel.debugSelectedPreviews)")
            panel.debugPress(keyCode: 123, modifiers: .shift)
            await panel.debugSettle()
            check("⇧← 回缩一条", panel.debugSelectedPreviews == ["多选 B", "多选 C"])
            if let b = panel.debugVisiblePreviews.firstIndex(of: "多选 B"), let c = panel.debugVisiblePreviews.firstIndex(of: "多选 C") {
                let dragged = panel.debugDragPasteboard(at: c)
                let first = dragged.first, second = dragged.dropFirst().first
                check("多选拖动：合并文本只在第一个 item 上，其余只带条目 ID",
                      first?.string(forType: .string) == "多选 B\n多选 C\n" && first?.data(forType: .rtf) != nil
                      && second?.string(forType: .string) == nil && second?.string(forType: ClipDrag.idsType) != nil,
                      "\(first?.string(forType: .string) ?? "nil") / \(second?.string(forType: .string) ?? "nil")")
            }
            check("⇧← 回缩后集合视图里的选中一致", panel.debugCollectionSelection == [1, 2], "\(panel.debugCollectionSelection)")
            // 鼠标手势（卡片拖拽闪烁与偶发起拖失败）：按在多选组里先保留整组，确认是单击才收拢；按到未选中的立即选中；
            // 按住期间的后台刷新延后到松手；双击在第二次松手、仍是同一条时才粘贴。
            if let b = panel.debugVisiblePreviews.firstIndex(of: "多选 B"), let c = panel.debugVisiblePreviews.firstIndex(of: "多选 C"),
               let a = panel.debugVisiblePreviews.firstIndex(of: "多选 A") {
                panel.debugMouse(.leftMouseDown, index: c)
                let keptGroup = panel.debugSelectedPreviews
                panel.debugMouse(.leftMouseDragged, index: c, offset: PanelController.dragThreshold - 1)
                let stillPressed = panel.debugCardPressed
                panel.debugMouse(.leftMouseUp, index: c)
                check("按在多选组里先保留整组，阈值内移动不起拖，松手后收拢成这一条",
                      keptGroup == ["多选 B", "多选 C"] && stillPressed && panel.debugSelectedPreviews == ["多选 C"] && !panel.debugCardPressed,
                      "按下 \(keptGroup) 仍按住 \(stillPressed) 松手 \(panel.debugSelectedPreviews)")
                panel.debugMouse(.leftMouseDown, index: b, modifiers: .command)
                panel.debugMouse(.leftMouseUp, index: b, modifiers: .command)
                check("⌘ 点按加入多选", panel.debugSelectedPreviews == ["多选 B", "多选 C"], "\(panel.debugSelectedPreviews)")
                panel.debugMouse(.leftMouseDown, index: a)
                let selectedOnDown = panel.debugSelectedPreviews
                panel.historyDidChange()
                let deferred = panel.debugPendingBackgroundReload
                panel.debugMouse(.leftMouseUp, index: a)
                check("按到未选中的卡片立即选中；按住期间的后台刷新延后到松手",
                      selectedOnDown == ["多选 A"] && deferred && !panel.debugPendingBackgroundReload,
                      "按下 \(selectedOnDown) 延后 \(deferred) 松手后 \(panel.debugPendingBackgroundReload)")
                await panel.debugSettle()
                // 第二次松手落在别的卡片上不算双击。
                panel.debugMouse(.leftMouseDown, index: a)
                panel.debugMouse(.leftMouseUp, index: a)
                panel.debugMouse(.leftMouseDown, index: a, clickCount: 2)
                panel.debugMouse(.leftMouseUp, index: b, clickCount: 2)
                try? await Task.sleep(for: .milliseconds(50))
                check("双击时第二次松手不在同一张卡片上，不粘贴", pasted.isEmpty && panel.isVisible, "\(pasted)")
                // 恢复成 B、C 两条、当前是 C，后面的检查接着用。
                panel.debugMouse(.leftMouseDown, index: b)
                panel.debugMouse(.leftMouseUp, index: b)
                panel.debugMouse(.leftMouseDown, index: c, modifiers: .command)
                panel.debugMouse(.leftMouseUp, index: c, modifiers: .command)
                check("恢复成两条多选", panel.debugSelectedPreviews == ["多选 B", "多选 C"] && panel.debugCollectionSelection == [b, c].sorted(),
                      "\(panel.debugSelectedPreviews) \(panel.debugCollectionSelection)")
            }
            // 辅助功能：整张卡片是一个元素，名称里有类型和内容，带选中状态和常用操作；焦点在当前那张（选中的最后一条）上。
            let card = panel.debugCardAccessibility(index: 2)
            check("卡片在辅助功能里是一个带名称、状态和操作的元素",
                  card.map { $0.label.hasPrefix("文本，") && $0.label.contains("多选 C") && $0.selected && $0.children == 0 && $0.focused
                      && $0.actions == ["以纯文本粘贴", "复制", "预览", "编辑", "删除"] } == true, "\(String(describing: card))")
            check("未选中的卡片不报已选中", panel.debugCardAccessibility(index: 0)?.selected == false)
            panel.debugPress(keyCode: 36)
            await panel.debugSettle()
            for _ in 0..<200 where pasted.isEmpty { try? await Task.sleep(for: .milliseconds(10)) }
            check("回车把选中的两条按显示顺序交给回放，面板收起", pasted == [["多选 B", "多选 C"]] && !panel.isVisible, "\(pasted)")
            // 双击一张卡片：只粘贴这一张（按“粘贴项目”的设置），面板收起。
            pasted = []
            panel.show()
            await panel.debugSettle()
            if let c = panel.debugVisiblePreviews.firstIndex(of: "多选 C") {
                panel.debugMouse(.leftMouseDown, index: c)
                panel.debugMouse(.leftMouseUp, index: c)
                panel.debugMouse(.leftMouseDown, index: c, clickCount: 2)
                let pastedOnDown = !pasted.isEmpty || !panel.isVisible
                panel.debugMouse(.leftMouseUp, index: c, clickCount: 2)
                for _ in 0..<200 where pasted.isEmpty { try? await Task.sleep(for: .milliseconds(10)) }
                check("双击在第二次松手时才粘贴", !pastedOnDown)
            }
            check("双击卡片把这一张交给回放，面板收起", pasted == [["多选 C"]] && !panel.isVisible, "\(pasted)")
            // 提示卡片和历史卡片一起横向滚动（原版如此）。没有提示时（已授权、已开登录项）跳过。
            panel.show()
            await panel.debugSettle()
            let before = panel.debugTipAndFirstCardFrames
            if let tip = before.tips.first, let card = before.card {
                let clip = panel.debugScrollView.contentView
                clip.scroll(to: NSPoint(x: 60, y: 0))
                panel.debugScrollView.reflectScrolledClipView(clip)
                let after = panel.debugTipAndFirstCardFrames
                check("提示卡片在第一张卡片左边，和卡片一起滚动",
                      tip.maxX < card.minX && abs((after.tips.first?.minX ?? 0) - (tip.minX - 60)) < 1 && abs((after.card?.minX ?? 0) - (card.minX - 60)) < 1,
                      "提示 \(tip) 卡片 \(card) 滚动后 \(String(describing: after.tips.first)) \(String(describing: after.card))")
                clip.scroll(to: .zero)
                panel.debugScrollView.reflectScrolledClipView(clip)
                // 提示容器是面板长期持有的同一个视图，不是分区头；第一张卡片不会被提示盖住（L141）。
                check("集合视图里只有一个提示容器，第一张卡片中心命中卡片自己",
                      panel.debugTipContainerCount == 1 && panel.debugFirstCardHitIsCard, "容器 \(panel.debugTipContainerCount)")
                // × 只关本次显示：历史卡片在同一次布局里前移；下次打开面板，条件仍成立的提示回来。
                let shown = panel.debugDisplayedTips
                let width = tip.width
                panel.debugCloseTip(shown[0])
                await panel.debugSettle()
                let closed = panel.debugTipAndFirstCardFrames
                let gap = panel.debugTipSpacing
                check("点 × 后这张提示消失，历史卡片前移一张提示的位置，第一张仍能点中",
                      panel.debugDisplayedTips == Array(shown.dropFirst()) && abs((closed.card?.minX ?? 0) - (card.minX - width - gap)) < 1
                          && panel.debugFirstCardHitIsCard && panel.debugTipContainerCount == 1,
                      "提示 \(panel.debugDisplayedTips) 卡片 \(String(describing: closed.card)) 原 \(card)")
                panel.hide()
                await panel.debugSettle()
                panel.show()
                await panel.debugSettle()
                let reopened = panel.debugTipAndFirstCardFrames
                check("下次打开面板时被 × 关掉的提示重新出现，卡片回到原位",
                      panel.debugDisplayedTips == shown && abs((reopened.card?.minX ?? 0) - card.minX) < 1 && panel.debugFirstCardHitIsCard,
                      "提示 \(panel.debugDisplayedTips) 卡片 \(String(describing: reopened.card))")
            } else {
                print("INFO 没有显示提示卡片，跳过提示随卡片滚动的检查")
            }
            panel.hide()

            panel.show()
            await panel.debugSettle()
            panel.debugPress(keyCode: 124)
            await panel.debugSettle()
            panel.debugPress(keyCode: 124, modifiers: .shift)
            await panel.debugSettle()
            var asked: [Int] = []
            panel.confirmBatchDelete = { count, _ in asked.append(count); return false }
            panel.debugPress(keyCode: 51)
            await panel.debugSettle()
            let leftAfterCancel = try store.clips(matching: ClipQuery(text: "多选")).count
            check("批量删除先确认，取消则不删", asked == [2] && panel.debugSelectedCount == 2 && leftAfterCancel == 4)
            panel.confirmBatchDelete = { count, _ in asked.append(count); return true }
            panel.debugPress(keyCode: 51)
            await panel.debugSettle()
            check("确认后两条一起删除，选中落到后面那一条", try store.clips(matching: ClipQuery(text: "多选")).map(\.previewText) == ["多选 A", "多选 D"]
                  && panel.debugSelectedPreviews == ["多选 D"], "\(panel.debugSelectedPreviews)")
            panel.debugPress(keyCode: 6, modifiers: .command)
            await panel.debugSettle()
            let restoredOrder = try store.clips(limit: 4).map(\.previewText)
            check("⌘Z 把两条一起恢复到原位", restoredOrder == ["多选 A", "多选 B", "多选 C", "多选 D"], "\(restoredOrder)")

            // 一次删除太多时不留撤销副本，确认框说明无法撤销（L102）。
            for index in 0..<201 { _ = try store.record(plain("批量撤销 \(index)")) }
            panel.debugSearch("批量撤销")
            await panel.debugSettle()
            panel.debugPress(keyCode: 0, characters: "a", modifiers: .command)
            await panel.debugSettle()
            var undoableAnswer: Bool?
            let undoDepth = panel.debugUndoDepth
            panel.confirmBatchDelete = { _, undoable in undoableAnswer = undoable; return true }
            panel.debugPress(keyCode: 51)
            await panel.debugSettle()
            let bulkLeft = try store.clips(matching: ClipQuery(text: "批量撤销"), limit: 300).count
            check("一次删除 201 条时确认框说明无法撤销，不留撤销副本", undoableAnswer == false && panel.debugUndoDepth == undoDepth && bulkLeft == 0,
                  "\(String(describing: undoableAnswer)) 剩 \(bulkLeft)")

            // 滚到后面、选中的一段从视口左边外面开始时删除：删除后选中的是这一段后面紧接着的那张，
            // 它停在第一张在眼前的被删卡片原来的位置，眼前还是原来那一带；只删掉那几张卡片，后面没加载的补到末尾（用户真机）。
            for index in 0..<80 { _ = try store.record(plain("滚动删除 \(index)")) }
            panel.debugSearch("滚动删除")
            await panel.debugSettle()
            panel.debugScroll(toCard: 30, offset: 100)
            await panel.debugSettle()
            // 卡片 30 离左边 100，前面的 29 也在选中范围里、露出一截，算作第一张在眼前的被删卡片，后面那张会放到左端。
            let shownOffset = panel.debugDeleteAnchorOffset(10...35) ?? -1
            let leading = PanelMetrics.cardLeadingInset - PanelMetrics.selectionOutset
            check("露出一截的被删卡片也算在眼前，位置限制在视口左端", abs(shownOffset - leading) < 1 && (panel.debugCardOffset(index: 29) ?? 0) < leading,
                  "\(shownOffset)")
            panel.debugSelect(indexes: 10...35, current: 35)
            panel.confirmBatchDelete = { _, _ in true }
            panel.debugPress(keyCode: 51)
            await panel.debugSettle()
            let afterRange = panel.debugSelectedIndex.flatMap { panel.debugCardOffset(index: $0) }
            check("多选一段滚动后删除，选中后面紧接着的那张，停在被删卡片原来的位置",
                  panel.debugSelectedPreviews == ["滚动删除 43"] && panel.debugSelectedIndex == 10
                      && abs((afterRange ?? 0) - shownOffset) < 1 && panel.debugScrollX > 0,
                  "选中 \(panel.debugSelectedPreviews) 第 \(String(describing: panel.debugSelectedIndex)) 张 位置 \(String(describing: afterRange)) 原 \(shownOffset)")
            check("删除后卡片和数据一一对应，空位由后面的条目补上",
                  panel.debugCardsMatchData && (50...54).contains(panel.debugLoadedCount) && panel.debugVisiblePreviews[9] == "滚动删除 70"
                      && panel.debugVisiblePreviews[10] == "滚动删除 43" && panel.debugVisiblePreviews.last == "滚动删除 \(54 - panel.debugLoadedCount)",
                  "已加载 \(panel.debugLoadedCount) \(panel.debugVisiblePreviews.suffix(3))")
            // 选中的一段从眼前的某张开始（不在左端）：后面那张停在这张原来的位置。
            panel.debugScroll(toCard: 20, offset: leading)
            let midOffset = panel.debugCardOffset(index: 22) ?? -1
            panel.debugSelect(indexes: 22...30, current: 30)
            panel.debugPress(keyCode: 51)
            await panel.debugSettle()
            check("选中的一段从眼前某张开始时，后面那张停在这张原来的位置",
                  panel.debugSelectedIndex == 22 && abs((panel.debugCardOffset(index: 22) ?? 0) - midOffset) < 1 && panel.debugCardsMatchData,
                  "选中 \(String(describing: panel.debugSelectedIndex)) 位置 \(String(describing: panel.debugCardOffset(index: 22))) 原 \(midOffset)")
            // 鼠标滚轮：开关打开时上下滚动换成左右滚动，和按住 ⇧ 一样；关着时不动；带手势阶段的（触控板、妙控鼠标）原样不动。
            func wheel(_ lines: Int32, phase: Int64 = 0, momentum: Int64 = 0, units: CGScrollEventUnit = .line, sourcePID: Int64 = 0) -> NSEvent? {
                guard let cg = CGEvent(scrollWheelEvent2Source: nil, units: units, wheelCount: 1, wheel1: lines, wheel2: 0, wheel3: 0) else { return nil }
                if phase != 0 { cg.setIntegerValueField(.scrollWheelEventScrollPhase, value: phase) }
                if momentum != 0 { cg.setIntegerValueField(.scrollWheelEventMomentumPhase, value: momentum) }
                cg.setIntegerValueField(.eventSourceUnixProcessID, value: sourcePID)
                return NSEvent(cgEvent: cg)
            }
            // 平滑滚动工具（Mac Mouse Fix 等）把滚轮转成带手势阶段和惯性的事件，来源是它的进程（用户真机实测）：也要换轴。
            // CG 的阶段编号和 NSEvent 不同：手势“进行中”是 2（NSEvent 里是 4），惯性“继续”是 2。
            if let smooth = wheel(-24, phase: 2, units: .pixel, sourcePID: 920), let smoothMomentum = wheel(-12, momentum: 2, units: .pixel, sourcePID: 920),
               let pad = wheel(-24, phase: 2, units: .pixel), let padMomentum = wheel(-12, momentum: 2, units: .pixel) {
                let swapped = BarelessScrollView.horizontalWheelEvent(from: smooth)
                let swappedMomentum = BarelessScrollView.horizontalWheelEvent(from: smoothMomentum)
                check("平滑滚动工具发来的带手势阶段的滚轮也换轴，阶段保留；触控板的原样不动",
                      swapped?.scrollingDeltaX == -24 && swapped?.scrollingDeltaY == 0 && swapped?.phase == .changed
                          && swappedMomentum?.scrollingDeltaX == -12 && swappedMomentum?.momentumPhase == .changed
                          && BarelessScrollView.horizontalWheelEvent(from: pad) == nil && BarelessScrollView.horizontalWheelEvent(from: padMomentum) == nil,
                      "工具 \(String(describing: swapped?.scrollingDeltaX)) 阶段 \(String(describing: swapped?.phase.rawValue)) 惯性 \(String(describing: swappedMomentum?.scrollingDeltaX)) 来源 \(smooth.cgEvent?.getIntegerValueField(.eventSourceUnixProcessID) ?? -1)")
            } else {
                check("能合成带手势阶段的滚轮事件", false)
            }
            if let down = wheel(-3), let trackpad = wheel(-3, phase: 1) {
                let converted = BarelessScrollView.horizontalWheelEvent(from: down)
                check("滚轮的上下滚动换成左右滚动，方向和按住 ⇧ 一样", converted?.scrollingDeltaX == down.scrollingDeltaY && converted?.scrollingDeltaY == 0
                          && BarelessScrollView.horizontalWheelEvent(from: trackpad) == nil,
                      "原 \(down.scrollingDeltaY) 换后 \(String(describing: converted?.scrollingDeltaX)) / \(String(describing: converted?.scrollingDeltaY)) 触控板阶段 \(trackpad.phase.rawValue)")
                // 高精度滚轮：按像素计、没有手势阶段。纵向 24 pt 要换成同方向的横向 24 pt，不能丢成 0（参考方案指出的换轴顺序问题）。
                if let precise = wheel(-24, units: .pixel) {
                    let swapped = BarelessScrollView.horizontalWheelEvent(from: precise)
                    check("高精度滚轮的纵向 24 pt 换成同方向的横向 24 pt", precise.hasPreciseScrollingDeltas && precise.scrollingDeltaY == -24
                              && swapped?.scrollingDeltaX == -24 && swapped?.scrollingDeltaY == 0 && swapped?.hasPreciseScrollingDeltas == true,
                          "原 \(precise.scrollingDeltaY) 换后 \(String(describing: swapped?.scrollingDeltaX)) / \(String(describing: swapped?.scrollingDeltaY))")
                }
                let wheelSetting = preferences.wheelScrollsCards
                panel.debugScroll(toCard: 10, offset: leading)
                let start = panel.debugScrollX
                // 滚动视图处理滚轮是异步的：不该动的等 0.3 秒再看，该动的最多等 1 秒。
                preferences.wheelScrollsCards = false
                panel.debugScrollView.scrollWheel(with: down)
                try? await Task.sleep(for: .milliseconds(300))
                let whenOff = panel.debugScrollX
                preferences.wheelScrollsCards = true
                panel.debugScrollView.scrollWheel(with: trackpad)
                try? await Task.sleep(for: .milliseconds(300))
                let trackpadOn = panel.debugScrollX
                panel.debugScrollView.scrollWheel(with: down)
                for _ in 0..<100 where abs(panel.debugScrollX - start) < 0.5 { try? await Task.sleep(for: .milliseconds(10)) }
                let whenOn = panel.debugScrollX
                // 一整段平滑滚动（开始 → 进行中 ×8 → 结束 → 惯性 ×6），模拟 Mac Mouse Fix 发来的：卡片要实际滚动；
                // 同样一段、来源进程为 0（触控板的竖向滑动）：卡片不动。
                func gesture(sourcePID: Int64) -> [NSEvent] {
                    var events: [NSEvent?] = [wheel(-1, phase: 1, units: .pixel, sourcePID: sourcePID)]
                    events += (0..<8).map { _ in wheel(-20, phase: 2, units: .pixel, sourcePID: sourcePID) }
                    events += [wheel(0, phase: 4, units: .pixel, sourcePID: sourcePID), wheel(-10, momentum: 1, units: .pixel, sourcePID: sourcePID)]
                    events += (0..<5).map { _ in wheel(-8, momentum: 2, units: .pixel, sourcePID: sourcePID) }
                    events.append(wheel(0, momentum: 3, units: .pixel, sourcePID: sourcePID))
                    return events.compactMap { $0 }
                }
                // 照真实节奏喂：每个事件带递增的时间戳，之间让出主线程 8 毫秒。系统按时间戳处理手势，
                // 一口气喂、时间戳都一样时它不会滚动（1.0.2 时据此误判“交给系统不滚”）。
                func feed(_ events: [NSEvent]) async {
                    var stamp = ProcessInfo.processInfo.systemUptime
                    for event in events {
                        guard let cg = event.cgEvent?.copy() else { continue }
                        cg.timestamp = CGEventTimestamp(stamp * 1_000_000_000)
                        stamp += 0.008
                        if let timed = NSEvent(cgEvent: cg) { panel.debugScrollView.scrollWheel(with: timed) }
                        try? await Task.sleep(for: .milliseconds(8))
                    }
                    try? await Task.sleep(for: .milliseconds(800))
                }
                panel.debugScroll(toCard: 10, offset: leading)
                try? await Task.sleep(for: .milliseconds(300))
                let gestureStart = panel.debugScrollX
                await feed(gesture(sourcePID: 0))
                let padGesture = panel.debugScrollX
                await feed(gesture(sourcePID: 920))
                let toolGesture = panel.debugScrollX
                check("平滑滚动工具的一整段滚动（含惯性）换轴后由系统处理、实际滚动卡片，方向和普通滚轮一样；触控板的竖向滑动不动",
                      abs(padGesture - gestureStart) < 0.5 && toolGesture > gestureStart + 100,
                      "起点 \(gestureStart) 触控板 \(padGesture) 工具 \(toolGesture)")
                preferences.wheelScrollsCards = wheelSetting
                check("开关关着时滚轮上下不动卡片；打开后滚轮能左右滚动，触控板的竖向滑动仍不动",
                      abs(whenOff - start) < 0.5 && abs(trackpadOn - start) < 0.5 && whenOn > start + 0.5,
                      "起点 \(start) 关 \(whenOff) 触控板 \(trackpadOn) 开 \(whenOn)")
            } else {
                check("能合成滚轮事件", false)
            }
            // 单条删除：视口不动，后面的那张挤到被删的位置。
            panel.debugScroll(toCard: 10, offset: leading)
            let scrollBefore = panel.debugScrollX
            let singleOffset = panel.debugCardOffset(index: 11) ?? -1
            panel.debugSelect(index: 11)
            panel.debugPress(keyCode: 51)
            await panel.debugSettle()
            // 视口不动时删除带动画（被删的收起、后面的滑过来），动画结束后卡片才和数据一一对应。
            for _ in 0..<150 where !panel.debugCardsMatchData { try? await Task.sleep(for: .milliseconds(10)) }
            check("单条删除时视口不动，后面的那张挤到原位并被选中",
                  panel.debugSelectedIndex == 11 && panel.debugSelectedPreviews == ["滚动删除 41"] && abs(panel.debugScrollX - scrollBefore) < 1
                      && abs((panel.debugCardOffset(index: 11) ?? 0) - singleOffset) < 1 && panel.debugCardsMatchData,
                  "选中 \(panel.debugSelectedPreviews) 滚动 \(panel.debugScrollX) 原 \(scrollBefore)")
            // 选中的一段都不在眼前（滚到后面再全选前面几张）：后面那张放到视口左端。
            panel.debugScroll(toCard: 30, offset: 100)
            panel.debugSelect(indexes: 2...4, current: 4)
            panel.debugPress(keyCode: 51)
            await panel.debugSettle()
            print(String(format: "INFO 删除耗时（毫秒）：带旧卡片重配 应用 %.2f 布局 %.2f", panel.debugLastApplyMs, panel.debugMeasureLayoutMs()))
            // 删除后滚过去，新进视口的卡片要等下一次布局才生成。上一步刚用代码滚到卡片 30、还没显示过，
            // 集合视图手里还留着卡片 10 附近的旧卡片，正好验证删除后会把它们按新数据重配。
            for _ in 0..<150 where !panel.debugCardsMatchData { try? await Task.sleep(for: .milliseconds(10)) }
            let leftOffset = panel.debugCardOffset(index: 2) ?? -1
            check("被删的卡片都不在眼前时，后面那张放到视口左端",
                  panel.debugSelectedIndex == 2 && abs(leftOffset - leading) < 1 && panel.debugCardsMatchData,
                  "位置 \(leftOffset) 选中 \(String(describing: panel.debugSelectedIndex)) \(panel.debugCardMismatches)")

            // 稳定性：删除后不等动画，立刻按 clipID 核对屏幕上的卡片身份，抓动画中短暂露出的旧卡片。
            // 1) 这次删除让视口往前挪；删完马上滚回删除前的位置，那里现在是原来更后面的卡片。
            panel.debugScroll(toCard: 25, offset: leading)
            panel.debugForceLayout()
            let oldX = panel.debugScrollX
            let beforeBack = panel.debugVisiblePreviews
            panel.debugSelect(indexes: 18...26, current: 26)
            panel.debugPress(keyCode: 51)
            await panel.debugSettle()
            let rightAfter = panel.debugOnScreenIdentityMismatches
            let rangeTiming = (panel.debugLastApplyMs, panel.debugMeasureLayoutMs())
            panel.debugScroll(toX: oldX)
            panel.debugForceLayout()
            let backNow = panel.debugOnScreenIdentityMismatches, backCount = panel.debugOnScreenItemCount
            try? await Task.sleep(for: .milliseconds(600))
            panel.debugForceLayout()
            let backLater = panel.debugOnScreenIdentityMismatches
            check("删除后马上滚回删除前的位置：删完那一刻、滚回那一刻、动画结束后，屏幕上每张卡片都是所在序号的那一条",
                  rightAfter.isEmpty && backNow.isEmpty && backLater.isEmpty && backCount > 0
                      && panel.debugVisiblePreviews == Array(beforeBack[..<18] + beforeBack[27...]),
                  "删完 \(rightAfter) 滚回 \(backNow)（\(backCount) 张） 之后 \(backLater)")

            // 2) 连续两次删除，第二次在第一次的动画还没结束时（视口不动，删除带动画）。
            panel.debugScroll(toCard: 3, offset: leading)
            panel.debugForceLayout()
            let twice = panel.debugVisiblePreviews
            panel.debugSelect(index: 5)
            panel.debugPress(keyCode: 51)
            await panel.debugSettle()
            let firstNow = panel.debugOnScreenIdentityMismatches
            let singleTiming = (panel.debugLastApplyMs, panel.debugMeasureLayoutMs())
            panel.debugPress(keyCode: 51)
            await panel.debugSettle()
            panel.debugForceLayout()
            let secondNow = panel.debugOnScreenIdentityMismatches
            try? await Task.sleep(for: .milliseconds(600))
            panel.debugForceLayout()
            let twiceLater = panel.debugOnScreenIdentityMismatches
            check("动画中连续删两次：每次删完那一刻和动画结束后卡片身份都对，选中落到再后面那张",
                  firstNow.isEmpty && secondNow.isEmpty && twiceLater.isEmpty && panel.debugSelectedIndex == 5
                      && panel.debugSelectedPreviews == [twice[7]] && panel.debugVisiblePreviews == Array(twice[..<5] + twice[7...]),
                  "第一次 \(firstNow) 第二次 \(secondNow) 之后 \(twiceLater) 选中 \(panel.debugSelectedPreviews) 应为 \(twice[7])")

            // 3) 连续两次删除，第二次在第一次的查询还没回来时（按键连按）：两次合成一次刷新。
            let rapid = panel.debugVisiblePreviews
            panel.debugSelect(index: 5)
            panel.debugPress(keyCode: 51)
            panel.debugPress(keyCode: 51)
            await panel.debugSettle()
            panel.debugForceLayout()
            let rapidNow = panel.debugOnScreenIdentityMismatches
            let rapidApply = panel.debugLastApplyMs
            try? await Task.sleep(for: .milliseconds(600))
            panel.debugForceLayout()
            let rapidLater = panel.debugOnScreenIdentityMismatches
            check("连按两次删除（第一次的刷新还没回来）：删掉相邻的两张，卡片身份都对，选中落到再后面那张",
                  rapidNow.isEmpty && rapidLater.isEmpty && panel.debugSelectedIndex == 5
                      && panel.debugSelectedPreviews == [rapid[7]] && panel.debugVisiblePreviews == Array(rapid[..<5] + rapid[7...]),
                  "删完 \(rapidNow) 之后 \(rapidLater) 选中 \(panel.debugSelectedPreviews) 应为 \(rapid[7]) 列表 \(panel.debugVisiblePreviews.prefix(8))")
            // 删除的主线程耗时（应用结果 + 一次布局和显示），和整表重载对照。
            let reloadMs = (0..<3).map { _ in panel.debugMeasureReloadDataMs() }
            print(String(format: "INFO 删除耗时（毫秒）：多选滚动删除 应用 %.2f 布局 %.2f；单条带动画 应用 %.2f 布局 %.2f；连按两次 应用 %.2f；整表重载加布局 %@",
                         rangeTiming.0, rangeTiming.1, singleTiming.0, singleTiming.1, rapidApply, reloadMs.map { String(format: "%.2f", $0) }.joined(separator: " / ")))
            panel.debugSearch("")
            await panel.debugSettle()
            panel.debugPress(keyCode: 51)
            await panel.debugSettle()
            check("单条删除不确认", asked.count == 2)
            panel.debugPress(keyCode: 6, modifiers: .command)
            await panel.debugSettle()
            panel.debugPress(keyCode: 0, characters: "a", modifiers: .command)
            await panel.debugSettle()
            let historyCount = try store.clipIDs().count
            check("⌘A 选中整个历史", panel.debugSelectedCount == historyCount && historyCount > panel.debugLoadedCount,
                  "选中 \(panel.debugSelectedCount) 共 \(historyCount)")
            panel.debugPress(keyCode: 124)
            await panel.debugSettle()
            check("不按 ⇧ 移动后回到单选", panel.debugSelectedCount == 1)

            // ⌘A 选中整个列表，包括还没加载的（L33）：60 条超过一页 50 条。
            for index in 0..<60 { try store.record(plain("全选 \(index)")) }
            panel.debugSearch("全选")
            await panel.debugSettle()
            let loadedBefore = panel.debugLoadedCount
            panel.debugPress(keyCode: 0, characters: "a", modifiers: .command)
            await panel.debugSettle()
            check("⌘A 选中整个列表，含未加载的条目", loadedBefore == 50 && panel.debugSelectedCount == 60 && panel.debugSelectedClipCount == 60,
                  "已加载 \(loadedBefore) 选中 \(panel.debugSelectedCount) 取到 \(panel.debugSelectedClipCount)")
            // ⌘A 后拖出（审查 08）：拖动项和合并文本覆盖同样的 60 条，含没加载的 10 条。
            let draggedAll = panel.debugDragPasteboard(at: 0)
            let draggedIDs = draggedAll.compactMap { $0.string(forType: ClipDrag.idsType) }
            let draggedLines = draggedAll.first?.string(forType: .string)?.split(separator: "\n") ?? []
            check("⌘A 后拖出：拖动项和合并文本都是完整的 60 条", draggedIDs.count == 60 && Set(draggedIDs).count == 60 && draggedLines.count == 60,
                  "拖动项 \(draggedIDs.count) 文本行 \(draggedLines.count)")
            panel.debugPress(keyCode: 124)
            await panel.debugSettle()
            check("整表选中后移动回到单选", panel.debugSelectedCount == 1 && panel.debugSelectedClipCount == 1)
            panel.debugSearch("")
            await panel.debugSettle()
            panel.hide()
            panel.onPaste = nil

            // 3f. Pinboard 里拖动排序的落点处理；面板内部拖动用的私有类型能读回条目 ID
            let board = try store.createPinboard(name: "排序", colorHex: "#4B8DF7")
            let pinned = try ["排序 1", "排序 2", "排序 3"].map { try store.record(plain($0)).id }
            try store.pin(ids: pinned, to: board.id)
            panel.show()
            await panel.debugSettle()
            panel.debugSelect(scope: .pinboard(board.id))
            await panel.debugSettle()
            let movedOK = panel.debugReorder(ids: [pinned[2]], before: 0)
            await panel.debugSettle()
            check("把第三条拖到最前，列表按新顺序显示", movedOK && panel.debugVisiblePreviews == ["排序 3", "排序 1", "排序 2"], "\(panel.debugVisiblePreviews)")
            // 横向一排时系统给的落点是 0×0，竖线不会出现；每个落点都要在相邻两张卡片之间（L36）。
            let drop = panel.debugDropGaps
            let gapsOK = drop.items.count == 3 && drop.gaps.count == 4 && drop.gaps.allSatisfy { $0.width > 0 && $0.height > 0 }
                && (1..<3).allSatisfy { abs(drop.gaps[$0].minX - drop.items[$0 - 1].maxX) < 1 && abs(drop.gaps[$0].maxX - drop.items[$0].minX) < 1 }
                && abs(drop.gaps[3].minX - drop.items[2].maxX) < 1
            check("Pinboard 排序的落点竖线在相邻卡片之间", gapsOK, "\(drop.gaps)")
            // 右键菜单的色块：菜单弹出时第一个色块不能被设成焦点、画出焦点环（用户截图）。
            let swatchFocus = panel.debugSwatchFocus(board.id)
            check("Pinboard 菜单的色块都不接收焦点、不画焦点环", swatchFocus.count == 8 && swatchFocus.noFocus, "\(swatchFocus)")
            // 改了 Pinboard 颜色，已经显示的卡片标题栏马上换成新颜色，不用切换一次分类（用户反馈）。
            let colorBefore = panel.debugCardHeaderHex(0)
            panel.debugSetPinboardColor(board.id, hex: "#FF534C")
            await panel.debugSettle()
            let pinboardColors = (0..<3).map { panel.debugCardHeaderHex($0) }
            check("Pinboard 里改颜色后卡片标题栏立即换色", colorBefore == "#4B8DF7" && pinboardColors.allSatisfy { $0 == "#FF534C" },
                  "改前 \(colorBefore ?? "nil") 改后 \(pinboardColors)")
            panel.debugSelect(scope: .history)
            await panel.debugSettle()
            // 历史里固定在这个 Pinboard 的条目同样用它的颜色。
            panel.debugSetPinboardColor(board.id, hex: "#29D060")
            await panel.debugSettle()
            let historyColors = (0..<3).map { panel.debugCardHeaderHex($0) }
            check("历史里改颜色后固定条目的标题栏立即换色，选中仍在首卡", historyColors.allSatisfy { $0 == "#29D060" } && panel.debugSelectedIndex == 0,
                  "\(historyColors) 选中 \(String(describing: panel.debugSelectedIndex))")
            // 卡片菜单“固定 ▸ 创建 Pinboard...”：建好后选中的卡片放进去，留在当前视图，标题栏换成新颜色（用户决定）。
            let boardsBefore = try store.pinboards().count
            let menuClip = panel.debugSelectedID
            let editingStarted = panel.debugCreatePinboardFromMenu()
            panel.debugToolbar.debugFinishNameField("菜单新建", commit: true)
            await panel.debugSettle()
            let menuBoard = try store.pinboards().first { $0.name == "菜单新建" }
            let menuBoardItems = try menuBoard.map { try store.clips(matching: ClipQuery(scope: .pinboard($0.id))).map(\.id) } ?? []
            // 新 Pinboard 的颜色是随机的，可能和原来那个相同：把原来的改成另一种颜色，首卡仍是新颜色、第二张跟着原来的走，才说明首卡确实归了新 Pinboard。
            let newColor = menuBoard?.colorHex ?? ""
            let otherColor = PanelController.pinboardColors.first { $0.caseInsensitiveCompare(newColor) != .orderedSame } ?? ""
            panel.debugSetPinboardColor(board.id, hex: otherColor)
            await panel.debugSettle()
            check("卡片菜单新建 Pinboard：选中的条目放进去，留在历史，选中不变，标题栏是新 Pinboard 的颜色",
                  editingStarted && menuClip != nil && menuBoardItems == [menuClip!] && panel.debugScope == .history
                      && panel.debugSelectedID == menuClip && PanelController.pinboardColors.contains(newColor)
                      && panel.debugCardHeaderHex(0) == newColor && panel.debugCardHeaderHex(1) == otherColor,
                  "新颜色 \(newColor) 第二张 \(panel.debugCardHeaderHex(1) ?? "nil") 编辑 \(editingStarted) 条目 \(menuBoardItems) 视图 \(panel.debugScope) 标题栏 \(panel.debugCardHeaderHex(0) ?? "nil")")
            // 新建颜色照原版随机取八种之一：抽 200 次八种都出现（漏掉任意一种的概率约 2×10⁻¹¹）。
            let drawn = Set((0..<200).map { _ in panel.debugRandomPinboardColor() })
            check("新建 Pinboard 的颜色在八种里随机取", drawn == Set(PanelController.pinboardColors), "抽到 \(drawn.count) 种")
            // Esc 取消：不建 Pinboard；之后工具栏“+”新建的仍是空的，并切过去。
            _ = panel.debugCreatePinboardFromMenu()
            panel.debugToolbar.debugFinishNameField("取消的", commit: false)
            await panel.debugSettle()
            let afterCancel = try store.pinboards().count
            panel.debugToolbar.beginCreatingPinboard()
            panel.debugToolbar.debugFinishNameField("加号新建", commit: true)
            await panel.debugSettle()
            let plusBoard = try store.pinboards().first { $0.name == "加号新建" }
            let plusItems = try plusBoard.map { try store.clips(matching: ClipQuery(scope: .pinboard($0.id))).count } ?? -1
            check("取消不建 Pinboard；工具栏“+”新建的是空 Pinboard 并切过去",
                  afterCancel == boardsBefore + 1 && plusItems == 0 && plusBoard.map { panel.debugScope == .pinboard($0.id) } == true,
                  "取消后 \(afterCancel)（之前 \(boardsBefore)）加号条目 \(plusItems) 视图 \(panel.debugScope)")
            // 在 Pinboard 里新建文本项：保存后自动重开的面板回到这个 Pinboard；收起后再新建（菜单栏图标的菜单）只进历史。
            if let plusBoard {
                func hideFully() async { await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in panel.hide { done.resume() } } }
                func createText(_ text: String) async throws -> Int64? {
                    panel.newTextItem()
                    await panel.debugSettle()
                    panel.debugEditor.debugTextView?.insertText(text, replacementRange: NSRange(location: 0, length: 0))
                    await panel.debugEditor.debugFinish(save: true)
                    await panel.debugSettle()
                    return try store.clips(limit: 1).first { $0.previewText == text }?.id
                }
                let inBoard = try await createText("板里新建的文本")
                check("在 Pinboard 里新建文本项，重新显示的面板回到这个 Pinboard 并选中它", inBoard != nil && panel.debugScope == .pinboard(plusBoard.id)
                      && panel.debugVisibleIDs == [inBoard!] && panel.debugSelectedID == inBoard, "视图 \(panel.debugScope) 条目 \(panel.debugVisibleIDs)")
                let second = try await createText("板里第二条新文本")
                check("Pinboard 里后新建的排在最前", second != nil && panel.debugVisibleIDs == [second!, inBoard!] && panel.debugSelectedID == second,
                      "条目 \(panel.debugVisibleIDs)")
                await hideFully()
                let afterHide = try await createText("收起后新建的文本")
                let boardIDs = try store.clips(matching: ClipQuery(scope: .pinboard(plusBoard.id))).map(\.id)
                check("在 Pinboard 里收起面板后新建文本项，只进历史", afterHide != nil && panel.debugScope == .history && boardIDs == [second!, inBoard!],
                      "视图 \(panel.debugScope) 板里 \(boardIDs)")
                try store.removeFromHistory(ids: [inBoard, second, afterHide].compactMap { $0 })
            }
            panel.debugSelect(scope: .history)
            await panel.debugSettle()
            for extra in [menuBoard, plusBoard].compactMap({ $0 }) { try store.deletePinboard(id: extra.id) }
            panel.hide()

            // 页签多到放不下时横向滚动（L50）：不压到“更多”按钮，选中的页签滚进可见范围。
            let manyBoards = try (1...25).map { try store.createPinboard(name: "很长的页签名称 \($0)", colorHex: "#4B8DF7") }
            panel.show()
            await panel.debugSettle()
            if let last = manyBoards.last { panel.debugSelect(scope: .pinboard(last.id)) }
            await panel.debugSettle()
            try? await Task.sleep(for: .milliseconds(100))
            let tabsLayout = panel.debugToolbar.debugTabsLayout
            let centerFrame = panel.debugToolbar.debugCenterFrame, moreFrame = panel.debugToolbar.debugMoreButtonFrame
            check("页签放不下时可横向滚动，不压到更多按钮，选中的页签可见",
                  tabsLayout.content > tabsLayout.visible && tabsLayout.visible > 100 && centerFrame.maxX <= moreFrame.minX && tabsLayout.selectedVisible,
                  "可见 \(tabsLayout.visible) 全部 \(tabsLayout.content) 选中可见 \(tabsLayout.selectedVisible)")
            if let shots {
                panel.debugForceLayout()
                panel.debugSnapshot(to: shots, name: "many-tabs")
            }
            panel.debugSelect(scope: .history)
            await panel.debugSettle()
            panel.hide()
            for board in manyBoards { try store.deletePinboard(id: board.id) }
            let dragBoard = NSPasteboard(name: NSPasteboard.Name("xpaste-selftest-drag"))
            dragBoard.clearContents()
            dragBoard.setString("12,7,12,x,3", forType: ClipDrag.idsType)
            check("拖动用的私有类型读回条目 ID，去重并忽略无效值", ClipDrag.ids(from: dragBoard) == [12, 7, 3])
            dragBoard.releaseGlobally()
            try store.deletePinboard(id: board.id)

            // 3f2. 面板高度：拖动时光标上方显示高度、不吸附，双击上缘恢复默认，锁定后拖不动也不还原、锁挂在右上角（偏好测完还原）
            let heightPrefs = panel.debugPreferences
            let savedHeight = heightPrefs.panelHeight
            let savedLock = heightPrefs.panelHeightLocked
            heightPrefs.panelHeightLocked = false
            panel.show()
            await panel.debugSettle()
            let defaultHeight = PanelMetrics.windowHeight
            check("默认高度 332，卡片边长 234", defaultHeight == 332 && PanelMetrics.cardSide(windowHeight: defaultHeight) == 234)
            let heightBefore = panel.debugPanelHeight
            // 按下上缘：同一个窗口向上扩展到屏幕顶，玻璃上缘留在原位；拖动中外框不变，只有玻璃上缘移动；松手恢复
            check("面板显式接收鼠标，透明区域也算面板的（拖上缘时扩展区不被下面的应用抢走光标）", !panel.debugPanelIgnoresMouseEvents)
            let geometryBefore = panel.debugHeightDragGeometry
            panel.debugBeginHeightDrag()
            let expanded = panel.debugHeightDragGeometry
            let screenTop = NSScreen.screens.first { $0.frame.contains(NSPoint(x: geometryBefore.window.midX, y: geometryBefore.window.minY + 1)) }?.frame.maxY ?? 0
            check("按下上缘时窗口扩展到屏幕顶、玻璃上缘不动、热区盖住扩展区，数字出现",
                  expanded.window.maxY == screenTop && expanded.window.minY == geometryBefore.window.minY && expanded.glassTop == geometryBefore.glassTop
                  && expanded.handleCoversExtension && panel.debugHeightTip == ("\(Int(heightBefore)) pt", true), "\(expanded) \(geometryBefore)")
            panel.debugDragHeight(by: 30, ended: false)
            let dragging = panel.debugHeightDragGeometry
            check("拖动中窗口外框不变，只有玻璃上缘跟着移动", dragging.window == expanded.window && dragging.glassTop == geometryBefore.glassTop + 30
                  && dragging.handleCoversExtension, "\(dragging)")
            panel.debugDragHeight(by: 30, ended: true)
            let afterRelease = panel.debugHeightDragGeometry
            check("松手后窗口恢复到面板高度，数字隐藏", afterRelease.window.height == heightBefore + 30 && afterRelease.window.maxY == afterRelease.glassTop
                  && !panel.debugHeightTip.visible, "\(afterRelease)")
            panel.debugDragHeight(by: -30, ended: true)
            panel.debugDragHeight(by: 380 - heightBefore, ended: false)
            check("拖动上缘到 380，光标上方显示当前高度", panel.debugPanelHeight == 380 && panel.debugWindowHeight == 380
                  && panel.debugHeightTip == ("380 pt", true), "\(panel.debugPanelHeight) \(panel.debugHeightTip)")
            panel.debugDragHeight(by: defaultHeight + 4 - heightBefore, ended: false)
            check("经过默认高度附近不吸附", panel.debugPanelHeight == defaultHeight + 4, "\(panel.debugPanelHeight)")
            panel.debugDragHeight(by: 380 - heightBefore, ended: true)
            check("松手后记住高度", panel.debugPanelHeight == 380 && heightPrefs.panelHeight == 380)
            check("中间高度时上缘光标上下都能拖", panel.debugResizeDirections == .all)
            func waitHeightAnimation() async {
                let begin = ContinuousClock.now
                while panel.debugHeightAnimating, ContinuousClock.now - begin < .seconds(1) { try? await Task.sleep(for: .milliseconds(20)) }
            }
            // 照原版：超出最高 80 只多伸 9（平方根），松手缓动收回最高再保存
            panel.debugDragHeight(by: PanelMetrics.maxWindowHeight + 80 - 380, ended: false)
            let stretchedUp = panel.debugPanelHeight
            let tipWhileStretched = panel.debugHeightTip
            panel.debugDragHeight(by: PanelMetrics.maxWindowHeight + 80 - 380, ended: true)
            await waitHeightAnimation()
            check("拖过最高按平方根少量伸出，提示显示最高，松手收回最高并记住", stretchedUp == PanelMetrics.maxWindowHeight + 9
                  && tipWhileStretched == ("412 pt", true) && panel.debugPanelHeight == PanelMetrics.maxWindowHeight
                  && heightPrefs.panelHeight == Double(PanelMetrics.maxWindowHeight), "\(stretchedUp) \(tipWhileStretched) \(panel.debugPanelHeight)")
            let atMax = panel.debugResizeDirections
            panel.debugDragHeight(by: PanelMetrics.minWindowHeight - 80 - PanelMetrics.maxWindowHeight, ended: false)
            let stretchedDown = panel.debugPanelHeight
            panel.debugDragHeight(by: PanelMetrics.minWindowHeight - 80 - PanelMetrics.maxWindowHeight, ended: true)
            await waitHeightAnimation()
            check("拖过最低按平方根少量缩进，松手收回最低并记住", stretchedDown == PanelMetrics.minWindowHeight - 9
                  && panel.debugPanelHeight == PanelMetrics.minWindowHeight && heightPrefs.panelHeight == Double(PanelMetrics.minWindowHeight),
                  "\(stretchedDown) \(panel.debugPanelHeight)")
            let atMin = panel.debugResizeDirections
            panel.debugDragHeight(by: 380 - PanelMetrics.minWindowHeight, ended: true)
            check("到了最高光标只剩向下，最低只剩向上", atMax == .inward && atMin == .outward && panel.debugPanelHeight == 380, "\(atMax) \(atMin)")
            check("指针不在上缘时没有柔光", !panel.debugEdgeGlowLit)
            panel.debugHoverEdge(true)
            check("没锁定、指针移到上缘时面板上方亮起柔光", panel.debugEdgeGlowLit)
            panel.togglePanelHeightLock()
            check("指针还在上缘时锁定，柔光马上熄灭", !panel.debugEdgeGlowLit)
            panel.debugHoverEdge(false)
            panel.debugHoverEdge(true)
            check("锁定时指针移到上缘不亮", !panel.debugEdgeGlowLit)
            panel.togglePanelHeightLock()
            check("指针在上缘时解锁，柔光亮起", panel.debugEdgeGlowLit)
            panel.debugHoverEdge(false)
            check("指针离开后柔光熄灭", !panel.debugEdgeGlowLit)
            check("不在默认高度时右键菜单可以恢复默认", panel.debugHeightMenu.map(\.title) == ["锁定面板高度", "恢复默认高度（332 pt）"]
                  && panel.debugHeightMenu[1].enabled && !panel.debugHeightMenu[0].on, "\(panel.debugHeightMenu)")
            check("“…”菜单里没有关于和帮助，有面板高度两项", !panel.debugMoreMenuTitles.contains("关于 XPaste") && !panel.debugMoreMenuTitles.contains("XPaste 帮助"),
                  "\(panel.debugMoreMenuTitles)")
            panel.debugDoubleClickHeightHandle()
            let resetStart = ContinuousClock.now
            while panel.debugHeightAnimating, ContinuousClock.now - resetStart < .seconds(1) { try? await Task.sleep(for: .milliseconds(20)) }
            check("双击上缘缓动回默认高度并记住", panel.debugPanelHeight == defaultHeight && panel.debugWindowHeight == defaultHeight
                  && heightPrefs.panelHeight == Double(defaultHeight), "\(panel.debugPanelHeight)")
            check("已经是默认高度时恢复默认置灰", !panel.debugHeightMenu[1].enabled)
            panel.debugDragHeight(by: 360 - defaultHeight, ended: true)
            check("没锁时右上角没有锁", !panel.debugLockBadgeVisible)
            panel.togglePanelHeightLock()
            panel.debugDragHeight(by: 40, ended: false)
            panel.debugDragHeight(by: 40, ended: true)
            panel.debugDoubleClickHeightHandle()
            try? await Task.sleep(for: .milliseconds(50))
            check("锁定后拖动和双击都不改高度，锁挂在右上角，菜单打勾、恢复默认置灰", panel.debugPanelHeight == 360 && heightPrefs.panelHeightLocked
                  && panel.debugLockBadgeVisible && panel.debugHeightMenu[0].on && !panel.debugHeightMenu[1].enabled,
                  "\(panel.debugPanelHeight) \(panel.debugHeightMenu)")
            panel.debugClickLockBadge()
            check("点右上角的锁就解锁，锁消失", !heightPrefs.panelHeightLocked && !panel.debugLockBadgeVisible && panel.debugHeightMenu[1].enabled)
            panel.hide()
            heightPrefs.panelHeightLocked = savedLock
            heightPrefs.panelHeight = savedHeight

            // 3f3. 文本预览尺寸按排版量（原版 6.6.2）：短文本 390 × 316；长文本宽高各到屏幕一半为止
            let previewScreen = NSSize(width: 1800, height: 1169)
            func textPreview(_ text: String) -> NSSize {
                PanelMetrics.previewSize(forContent: PanelMetrics.previewTextContentSize(PreviewContent.displayText(text), screenSize: previewScreen))
            }
            // 量尺寸只取开头 2000 个码元：每行 75 个字（排开约 975 点，超过一半屏宽要折行），2000 字里约 26 行、折成 50 多行，高过屏幕一半。
            let longLine = String(repeating: "很长的一行文字", count: 11) + "结尾"
            let longText = Array(repeating: longLine, count: 100).joined(separator: "\n")
            let longSize = textPreview(longText)
            let mediumText = Array(repeating: "第几行", count: 20).joined(separator: "\n")
            let mediumSize = textPreview(mediumText)
            check("文本预览：短文本 390 × 316", textPreview("你好") == NSSize(width: 390, height: 316), "\(textPreview("你好"))")
            check("文本预览：长文本宽高都到屏幕一半为止（高 661，宽接近 910）", longSize.height == 661 && longSize.width > 880 && longSize.width <= 910, "\(longSize)")
            check("文本预览：行多但不宽的文本只增高", mediumSize.width == 390 && mediumSize.height > 316 && mediumSize.height < 661, "\(mediumSize)")

            // 3f4. 每次打开预览都从头开始：滚动过、缩放过之后收起面板再打开、再按空格，回到开头（用户真机 2026-11-26）。
            // 三种文本：小纯文本、超过 256 KB 走后台读取的大纯文本、带图片的富文本（RTFD）；再加一张图片。
            do {
                func hideFully() async {
                    await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in panel.hide { done.resume() } }
                }
                func openPreviewOfFirst() async {
                    panel.show()
                    await panel.debugSettle()
                    panel.debugSelect(index: 0)
                    panel.debugPress(keyCode: 49, characters: " ")
                    await panel.debugSettle()
                    try? await Task.sleep(for: .milliseconds(300))
                }
                let lines = (1...3000).map { "第 \($0) 行，预览滚动位置测试" }.joined(separator: "\n")
                let picture = NSImage(size: NSSize(width: 300, height: 200), flipped: false) { rect in NSColor.systemTeal.setFill(); rect.fill(); return true }
                let png = picture.tiffRepresentation.flatMap { NSBitmapImageRep(data: $0)?.representation(using: .png, properties: [:]) } ?? Data()
                let wrapper = FileWrapper(regularFileWithContents: png)
                wrapper.preferredFilename = "picture.png"
                let richDoc = NSMutableAttributedString(string: "开头\n")
                richDoc.append(NSAttributedString(attachment: NSTextAttachment(fileWrapper: wrapper)))
                richDoc.append(NSAttributedString(string: "\n" + (1...800).map { "富文本第 \($0) 行" }.joined(separator: "\n")))
                let rtfd = richDoc.rtfd(from: NSRange(location: 0, length: richDoc.length), documentAttributes: [:]) ?? Data()
                let cases: [(String, [ClipRepresentation])] = [
                    ("小纯文本", [ClipRepresentation(type: ClipType.plainText, data: Data(lines.utf8))]),
                    ("超过 256 KB 的纯文本", [ClipRepresentation(type: ClipType.plainText, data: Data((lines + "\n" + String(repeating: "填充", count: 140_000)).utf8))]),
                    ("带图片的富文本", [ClipRepresentation(type: ClipType.plainText, data: Data(richDoc.string.utf8)), ClipRepresentation(type: ClipType.flatRTFD, data: rtfd)]),
                ]
                for (name, reps) in cases {
                    _ = try store.record(ClipSnapshot(items: [ClipItemSnapshot(representations: reps)]))
                    await openPreviewOfFirst()
                    let first = panel.debugPreviewTextScrollY
                    panel.debugScrollPreviewText(toY: 2000)
                    let scrolled = panel.debugPreviewTextScrollY
                    let scrolledKnob = panel.debugPreviewTextScrollerValue
                    await hideFully()
                    await openPreviewOfFirst()
                    let reopened = panel.debugPreviewTextScrollY
                    let knob = panel.debugPreviewTextScrollerValue
                    check("预览从头开始：\(name)再打开时滚动条滑块也在最上面", knob.map { $0 <= 0.001 } == true, "滑块 \(knob.map { "\($0)" } ?? "nil")")
                    check("预览从头开始：\(name)滚动后收起面板再打开，回到开头",
                          first.map { $0 <= 0 } == true && scrolled.map { $0 > 1000 } == true && reopened.map { $0 <= 0 } == true,
                          "滚动后滑块 \(scrolledKnob.map { "\($0)" } ?? "nil") 首次 \(first.map { "\($0)" } ?? "nil") 滚到 \(scrolled.map { "\($0)" } ?? "nil") 再开 \(reopened.map { "\($0)" } ?? "nil")")
                    await hideFully()
                }
                let big = NSImage(size: NSSize(width: 1600, height: 1200), flipped: false) { rect in NSColor.systemOrange.setFill(); rect.fill(); return true }
                if let tiff = big.tiffRepresentation, let bigPNG = NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:]) {
                    _ = try store.record(ClipSnapshot(items: [ClipItemSnapshot(representations: [ClipRepresentation(type: ClipType.png, data: bigPNG)])]))
                    await openPreviewOfFirst()
                    panel.debugZoomPreviewImage(4)
                    let zoomed = panel.debugPreviewImageZoom
                    await hideFully()
                    await openPreviewOfFirst()
                    let reopened = panel.debugPreviewImageZoom
                    check("预览从头开始：图片放大后收起面板再打开，缩放回到 1",
                          zoomed.map { $0.magnification > 3 } == true && reopened.map { $0.magnification == 1 } == true,
                          "放大 \(zoomed.map { "\($0)" } ?? "nil") 再开 \(reopened.map { "\($0)" } ?? "nil")")
                    await hideFully()
                }
            }

            // 3f5. 预览开着时用方向键往后走、越过屏幕边缘，列表要跟着滚，选中的卡片始终整张可见，浮层跟着它（用户真机 2026-11-27）。
            do {
                for i in 0..<30 {
                    _ = try store.record(ClipSnapshot(items: [ClipItemSnapshot(representations: [ClipRepresentation(type: ClipType.plainText, data: Data("方向键滚动测试 \(i)".utf8))])]))
                }
                panel.show()
                await panel.debugSettle()
                panel.debugSelect(index: 0)
                var plainTrace: [String] = []
                for step in 1...8 {
                    panel.debugPress(keyCode: 124)
                    await panel.debugSettle()
                    try? await Task.sleep(for: .milliseconds(80))
                    let v = panel.debugSelectedCardVisibility
                    plainTrace.append("\(step):\(v.map { "\($0.fullyVisible ? "见" : "外") \(Int($0.visibleX))/\(Int($0.cardX))" } ?? "nil")")
                }
                check("方向键越过屏幕边缘时列表跟着滚，选中的卡片整张可见", !plainTrace.contains { $0.contains("外") }, plainTrace.joined(separator: " "))
                await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in panel.hide { done.resume() } }
                panel.show()
                await panel.debugSettle()
                panel.debugSelect(index: 0)
                panel.debugPress(keyCode: 49, characters: " ")
                await panel.debugSettle()
                var trace: [String] = []
                var allVisible = true
                for step in 1...20 {
                    panel.debugPress(keyCode: 124)
                    await panel.debugSettle()
                    try? await Task.sleep(for: .milliseconds(80))
                    let v = panel.debugSelectedCardVisibility
                    try? await Task.sleep(for: .milliseconds(250))
                    let over = panel.debugPreviewOverSelectedCard
                    if v?.fullyVisible != true || panel.debugPreviewClipID != panel.debugSelectedID || over != true { allVisible = false }
                    trace.append("\(step):\(v.map { "\($0.fullyVisible ? "见" : "外") \(Int($0.visibleX))/\(Int($0.cardX))" } ?? "nil")\(panel.debugPreviewClipID == panel.debugSelectedID ? "" : " 浮层内容不对")\(over == true ? "" : " 浮层没跟上")")
                }
                check("预览开着时方向键越过屏幕边缘，列表跟着滚、浮层跟着选中", allVisible, trace.joined(separator: " "))
                await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in panel.hide { done.resume() } }
            }

            // 3f6. 方向键切换时列表带动画滚动（用户核对原版主程序，2026-11-27）：cubic-bezier(0.25, 0.1, 0.25, 1)，时长取距上次请求的间隔、上限 250 ms；
            // 目标卡片完全在视口外时预览等滚完再切，露出一部分时边滚边切；被新请求顶替的旧回调不再打开上一条。
            do {
                let mid = PanelController.cubicBezier(0.5, 0.25, 0.1, 0.25, 1)
                check("列表滚动缓动：cubic-bezier(0.25, 0.1, 0.25, 1) 在一半时约 0.802", abs(mid - 0.8024) < 0.002
                      && PanelController.cubicBezier(0, 0.25, 0.1, 0.25, 1) == 0 && PanelController.cubicBezier(1, 0.25, 0.1, 0.25, 1) == 1, "\(mid)")
                func hideFully() async { await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in panel.hide { done.resume() } } }
                let scrollX = { panel.debugScrollView.contentView.bounds.minX }
                // 选中卡片移到视口右缘外的下一张：返回下一张的序号。
                func selectLastFullyVisible() async -> Int {
                    panel.debugSelect(index: 0)
                    var index = 0
                    while let f = panel.debugCardFrame(index + 1), f.maxX <= panel.debugScrollView.contentView.bounds.maxX { index += 1 }
                    panel.debugSelect(index: index)
                    await panel.debugSettle()
                    return index + 1
                }
                // ① 不开预览：越过右缘时逐帧滑过去，中间有过渡，最后整张可见。
                panel.show()
                await panel.debugSettle()
                try? await Task.sleep(for: .milliseconds(300))
                _ = await selectLastFullyVisible()
                let start = scrollX()
                panel.debugPress(keyCode: 124)
                let afterPress = scrollX()
                let duration = panel.debugCardScrollDuration
                var samples: [CGFloat] = []
                while panel.debugCardScrollAnimating { samples.append(scrollX()); try? await Task.sleep(for: .milliseconds(16)) }
                let end = scrollX()
                let between = samples.filter { $0 > start + 1 && $0 < end - 1 }
                check("方向键越过屏幕边缘：列表逐帧滑过去（按下时还没动，中间有过渡，单调前进），最后整张可见",
                      afterPress == start && end > start && between.count >= 3 && zip(samples, samples.dropFirst()).allSatisfy { $0 <= $1 }
                      && duration.map { abs($0 - 0.25) < 0.001 } == true && panel.debugSelectedCardVisibility?.fullyVisible == true,
                      "起 \(Int(start)) 止 \(Int(end)) 时长 \(duration.map { "\($0)" } ?? "nil") 中间 \(between.map { Int($0) })")
                // ② 开着预览、目标完全在视口外：滚动期间浮层还是上一条，滚完才换成新的一条并跟着卡片。
                // 视口右缘停在第 next 张左缘之前 2 点：它完全在视口外，前一张整张可见；在前一张上打开预览。
                let next = 8
                if let f = panel.debugCardFrame(next) { panel.debugSetCardScrollX(f.minX - 2 - panel.debugScrollView.contentView.bounds.width) }
                panel.debugSelect(index: next - 1)
                panel.debugPress(keyCode: 49, characters: " ")
                await panel.debugSettle()
                try? await Task.sleep(for: .milliseconds(300))
                let before = panel.debugPreviewClipID
                panel.debugPress(keyCode: 124)
                let offscreen = panel.debugCardFrame(next).map { !panel.debugScrollView.contentView.bounds.intersects($0) } == true
                try? await Task.sleep(for: .milliseconds(60))
                let during = (panel.debugCardScrollAnimating, panel.debugPreviewClipID == before, panel.debugPreviewAwaitsScroll, panel.debugPreviewShown)
                await panel.debugSettle()
                try? await Task.sleep(for: .milliseconds(300))
                check("预览开着、目标卡片在视口外：滚动期间浮层留着上一条，滚完换成新的一条、锚到新卡片",
                      offscreen && during == (true, true, true, true) && panel.debugPreviewClipID == panel.debugSelectedID
                      && panel.debugPreviewOverSelectedCard == true && !panel.debugPreviewAwaitsScroll,
                      "在外 \(offscreen) 期间 \(during) 浮层对 \(panel.debugPreviewClipID == panel.debugSelectedID) 跟上 \(panel.debugPreviewOverSelectedCard.map { "\($0)" } ?? "nil")")
                // ③ 目标卡片露出一部分：按下后马上切预览，边滚边跟。
                if let f = panel.debugCardFrame(next + 1) {
                    // 第 next + 1 张露出一半，选中的第 next 张仍整张可见（浮层不会因为卡片出屏而关掉）。
                    panel.debugSetCardScrollX(f.minX + f.width / 2 - panel.debugScrollView.contentView.bounds.width)
                    try? await Task.sleep(for: .milliseconds(300))
                    panel.debugPress(keyCode: 124)
                    let animating = panel.debugCardScrollAnimating
                    let immediate = panel.debugPreviewClipID == panel.debugSelectedID
                    await panel.debugSettle()
                    try? await Task.sleep(for: .milliseconds(300))
                    check("预览开着、目标卡片露出一部分：按下后马上切预览，列表照样滑过去，浮层跟到卡片上",
                          animating && immediate && panel.debugPreviewClipID == panel.debugSelectedID && panel.debugPreviewOverSelectedCard == true
                          && panel.debugSelectedCardVisibility?.fullyVisible == true,
                          "滚动 \(animating) 立即切 \(immediate) 跟上 \(panel.debugPreviewOverSelectedCard.map { "\($0)" } ?? "nil")")
                }
                // ④ 连按：第二下顶替第一下的动画，时长变短；上一条的预览不会被打开，最后是最后选中的那一条。
                // 第 target 张完全在视口外，在前一张上重新打开预览；第一下滚向 target，第二下滚向 target + 1。
                panel.debugPress(keyCode: 53)
                await panel.debugSettle()
                try? await Task.sleep(for: .milliseconds(300))
                let target = 16
                if let f = panel.debugCardFrame(target) { panel.debugSetCardScrollX(f.minX - 2 - panel.debugScrollView.contentView.bounds.width) }
                panel.debugSelect(index: target - 1)
                panel.debugPress(keyCode: 49, characters: " ")
                await panel.debugSettle()
                try? await Task.sleep(for: .milliseconds(300))
                panel.debugPress(keyCode: 124)
                try? await Task.sleep(for: .milliseconds(40))
                panel.debugPress(keyCode: 124)
                let shortened = panel.debugCardScrollDuration
                var seen = Set<String>()
                while panel.debugCardScrollAnimating { if let id = panel.debugPreviewClipID { seen.insert("\(id)") }; try? await Task.sleep(for: .milliseconds(10)) }
                await panel.debugSettle()
                try? await Task.sleep(for: .milliseconds(300))
                let firstID = panel.debugClipID(at: target).map { "\($0)" }
                check("连按方向键：后一下顶替前一下的动画、时长变短，上一条的预览不打开，最后是最后选中的那条",
                      shortened.map { $0 < 0.1 } == true && panel.debugPreviewClipID == panel.debugSelectedID
                      && panel.debugClipID(at: target + 1) == panel.debugSelectedID && !(firstID.map(seen.contains) ?? false)
                      && panel.debugPreviewOverSelectedCard == true,
                      "时长 \(shortened.map { "\($0)" } ?? "nil") 期间浮层 \(seen) 第一下那条 \(firstID ?? "nil")")
                await hideFully()
            }

            // 3g. Stack：后复制的先粘，反转后先复制的先粘；长按不重复推进；粘完最后一项自动关闭
            let stackBoard = NSPasteboard(name: NSPasteboard.Name("xpaste-selftest-stack"))
            stackBoard.clearContents()
            var acknowledged = 0
            let stack = StackController(store: store, pasteboard: stackBoard, interceptsPaste: false) { _ in acknowledged += 1 }
            stack.open()
            // 指针在哪块屏（含贴着最上沿），Stack 和面板收着时的新文本项就在哪块屏打开；真实接着几块屏就试几块。
            let savedStackPosition = AppPreferences.shared.stackWindowTopLeft
            await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in panel.hide { done.resume() } }
            var misplaced: [String] = []
            for screen in NSScreen.screens + NSScreen.screens.prefix(1) {
                WindowPlacement.debugPointer = NSPoint(x: screen.frame.midX, y: screen.frame.maxY)
                stack.close()
                stack.open()
                panel.newTextItem()
                for (name, frame) in [("Stack", stack.debugWindowFrame), ("新文本项", panel.debugEditor.debugWindowFrame)]
                where frame.map({ screen.frame.contains($0) }) != true { misplaced.append("\(name) \(String(describing: frame)) 不在 \(screen.frame)") }
                await panel.debugEditor.debugFinish(save: false)
            }
            WindowPlacement.debugPointer = nil
            AppPreferences.shared.stackWindowTopLeft = savedStackPosition
            check("Stack 和新文本项在鼠标所在的屏幕打开", misplaced.isEmpty, "\(NSScreen.screens.count) 块屏 \(misplaced)")
            let emptyHeight = stack.debugWindowHeight ?? 0
            check("Stack 空窗口放得下标题栏和一行说明", emptyHeight >= StackController.headerHeight + StackListView.minRowHeight, "\(emptyHeight)")
            // 方向记在偏好里，测完恢复成原来的。
            let wasReversed = stack.debugIsReversed
            if wasReversed { stack.debugFlipDirection() }
            for name in ["栈 1", "栈 2", "栈 3", "栈 4"] {
                let snapshot = plain(name)
                stack.collect(snapshot, summary: try store.record(snapshot))
            }
            check("收集四条后最新的在最上面，窗口随行数变高", stack.debugTitles == ["栈 4", "栈 3", "栈 2", "栈 1"]
                  && (stack.debugWindowHeight ?? 0) > emptyHeight + 3 * StackListView.minRowHeight, "\(stack.debugTitles) \(stack.debugWindowHeight ?? 0)")
            let firstSwallowed = stack.debugPressPaste()
            check("第一次 ⌘V 写出最新的一条并放行按键", !firstSwallowed && stackBoard.string(forType: .string) == "栈 4" && stack.debugTitles == ["栈 3", "栈 2", "栈 1"])
            let repeatSwallowed = stack.debugPressPaste(isRepeat: true)
            check("长按的重复按键被吞掉，队列不推进", repeatSwallowed && stack.debugTitles == ["栈 3", "栈 2", "栈 1"] && stackBoard.string(forType: .string) == "栈 4")
            stack.debugFlipDirection()
            // 时间只精确到毫秒，同一毫秒的按 id 排（L95）；真实按键之间远不止 10 ms。
            try? await Task.sleep(for: .milliseconds(10))
            _ = stack.debugPressPaste()
            check("反转后写出最早的一条", stackBoard.string(forType: .string) == "栈 1" && stack.debugTitles == ["栈 2", "栈 3"], "\(stack.debugTitles)")
            try? await Task.sleep(for: .milliseconds(10))
            _ = stack.debugPressPaste()
            try? await Task.sleep(for: .milliseconds(10))
            _ = stack.debugPressPaste()
            try? await Task.sleep(for: .milliseconds(50))
            check("粘完最后一项后窗口自动关闭，每次写入都通知了监听器", !stack.isOpen && stackBoard.string(forType: .string) == "栈 3" && acknowledged == 4, "acknowledged=\(acknowledged)")
            // 写库在后台：最多等 2 秒，不靠固定等待（L146）。
            let touchStart = ContinuousClock.now
            while (try? store.clips(limit: 1).first?.previewText) != "栈 3", ContinuousClock.now - touchStart < .seconds(2) {
                try? await Task.sleep(for: .milliseconds(20))
            }
            let stackOrder = try store.clips(limit: 4).map(\.previewText)
            check("粘过的条目回到历史最前，顺序和粘贴顺序一致", stackOrder == ["栈 3", "栈 2", "栈 1", "栈 4"], "\(stackOrder)")
            check("关闭后的 ⌘V 原样放行", !stack.debugPressPaste())
            // 排在 Stack 里的条目中途被删：内容照样粘得出，但不会因此回到历史里（R22）
            stack.open()
            let doomed = plain("stackdoomed 9417")
            let doomedClip = try store.record(doomed)
            stack.collect(doomed, summary: doomedClip)
            try store.removeFromHistory(ids: [doomedClip.id])
            _ = stack.debugPressPaste()
            try? await Task.sleep(for: .milliseconds(50))
            let revived = try store.clips(matching: ClipQuery(text: "stackdoomed"), limit: 5)
            check("Stack 里的条目被删除后粘出，不回到历史", stackBoard.string(forType: .string) == "stackdoomed 9417" && revived.isEmpty)

            // 3g2. Stack 改版（Docs/归档/验收记录/Stack改版.md）：从面板加入、排序、插队、删除与撤销、全部粘贴、纯文本、行内容
            let wasPlain = AppPreferences.shared.stackPastePlainText
            AppPreferences.shared.stackPastePlainText = false
            // 上一段测完停在反转状态；这一段从默认方向（新的放最上面）开始。
            if stack.debugIsReversed { stack.debugFlipDirection() }
            let picked = try ["甲", "乙", "丙"].map { try store.record(plain("改版 \($0)")) }
            stack.add(picked)
            check("从面板加入按面板顺序排，Stack 随之打开", stack.isOpen && stack.debugTitles == ["改版 甲", "改版 乙", "改版 丙"], "\(stack.debugTitles)")
            let copiedLater = plain("改版 丁")
            stack.collect(copiedLater, summary: try store.record(copiedLater))
            check("之后复制的放最上面", stack.debugTitles == ["改版 丁", "改版 甲", "改版 乙", "改版 丙"], "\(stack.debugTitles)")
            stack.move(uid: stack.debugUIDs[0], to: 3)
            check("拖动排序：最上面一行挪到最下面", stack.debugTitles == ["改版 甲", "改版 乙", "改版 丙", "改版 丁"], "\(stack.debugTitles)")
            check("没有可撤销的操作时不显示撤销", !stack.debugUndoVisible)
            stack.pasteOutOfTurn(uid: stack.debugUIDs[1])
            check("双击插队：写出这一行，它离开 Stack，撤销出现", stackBoard.string(forType: .string) == "改版 乙"
                  && stack.debugTitles == ["改版 甲", "改版 丙", "改版 丁"] && stack.debugUndoVisible, "\(stack.debugTitles)")
            stack.remove(uid: stack.debugUIDs[0])
            check("× 删除一行", stack.debugTitles == ["改版 丙", "改版 丁"])
            stack.undo()
            stack.undo()
            check("撤销两次，两行都回到原来的位置，撤销消失", stack.debugTitles == ["改版 甲", "改版 乙", "改版 丙", "改版 丁"] && !stack.debugUndoVisible,
                  "\(stack.debugTitles)")
            // ⌘V 逐项粘出的也能撤销（原版视频 00:19）
            _ = stack.debugPressPaste()
            try? await Task.sleep(for: .milliseconds(30))
            let afterPasteUndo = stack.debugUndoVisible
            stack.undo()
            check("⌘V 粘出最上面一行后出现撤销，撤销放回最上面", afterPasteUndo && stack.debugTitles == ["改版 甲", "改版 乙", "改版 丙", "改版 丁"]
                  && !stack.debugUndoVisible, "\(stack.debugTitles)")
            // × 压在卡片右上角，有一半露在卡片外面（原版视频 00:16、00:18）
            let stackList = stack.debugList
            let removeFrame = stackList.debugHover(row: 1) ?? .zero
            let hoveredRow = stackList.debugRowFrames[1]
            check("× 叠在指针所在那一行的右上角", removeFrame.maxX > hoveredRow.maxX && removeFrame.midX < hoveredRow.maxX
                  && removeFrame.minY < hoveredRow.minY && removeFrame.midY > hoveredRow.minY, "× \(removeFrame) 行 \(hoveredRow)")
            let hoverEmphasis = stackList.debugHoverEmphasis(row: 1)
            check("指针所在的卡片略微放大、换成悬停的样子", hoverEmphasis?.grown == true && hoverEmphasis?.emphasis == .hover, "\(String(describing: hoverEmphasis))")
            check("× 是 14 点的小圆", removeFrame.width == StackListView.removeSide, "\(removeFrame)")
            let hoverRemove = stackList.debugHoverRemoveButton()
            check("指针移到 × 上它放大、变暗红", hoverRemove.hovering && hoverRemove.frame.width > StackListView.removeSide)
            stackList.debugClickRemove()
            check("点 × 移除的是这一行", stack.debugTitles == ["改版 甲", "改版 丙", "改版 丁"], "\(stack.debugTitles)")
            stack.undo()
            // 拖出一行：对方收下就离开 Stack；取消、没放下、按了 Esc 都留在原处并冒云团
            let draggedUID = stack.debugUIDs[1]
            let cancelPoof = stackList.debugEndDrag(uid: draggedUID, operation: [])
            let escapePoof = stackList.debugEndDrag(uid: draggedUID, operation: .copy, escaped: true)
            check("拖出取消或按 Esc：这一行留在原处，冒云团", cancelPoof && escapePoof
                  && stack.debugTitles == ["改版 甲", "改版 乙", "改版 丙", "改版 丁"] && !stack.debugUndoVisible, "\(stack.debugTitles)")
            let acceptedPoof = stackList.debugEndDrag(uid: draggedUID, operation: .copy)
            check("拖出被别的应用收下：这一行离开 Stack，不冒云团，可以撤销", !acceptedPoof
                  && stack.debugTitles == ["改版 甲", "改版 丙", "改版 丁"] && stack.debugUndoVisible, "\(stack.debugTitles)")
            stack.undo()
            // 窗口里拖动排序：拖的是卡片本身，浮在最上层；按它的中线算位置，松手后顺序跟着变
            let liftFrames = stackList.debugRowFrames
            let lift = stackList.debugLiftDrag(row: 0, toMiddle: liftFrames[2].midY + 2)
            check("拖动排序时卡片浮起、在最上层，拖过第三张的中线后落在它后面", lift.liftedOnTop && lift.dropIndex == 2
                  && stack.debugTitles == ["改版 乙", "改版 丙", "改版 甲", "改版 丁"], "\(lift) \(stack.debugTitles)")
            stack.move(uid: stack.debugUIDs[2], to: 0)
            check("“…”菜单有全部粘贴、反转顺序、以纯文本粘贴", stack.debugMenuTitles().filter { !$0.isEmpty } == ["全部粘贴", "反转顺序", "以纯文本粘贴"],
                  "\(stack.debugMenuTitles())")
            let stackPicture = try store.record(ClipSnapshot(items: [ClipItemSnapshot(representations: [
                ClipRepresentation(type: ClipType.png, data: makeTextPNG("STACK"))])]))
            stack.add([stackPicture])
            check("图片行写类型名，右侧有缩略图", stack.debugRowTexts.first == ClipCardItem.typeTitle(for: stackPicture)
                  && stack.debugRowHasCover == [true, false, false, false, false], "\(stack.debugRowTexts) \(stack.debugRowHasCover)")
            // 要看窗口的样子时（XPASTE_SELFTEST_STACK_HOLD=秒数），停在这里，由外面按窗口编号截图。
            if let hold = ProcessInfo.processInfo.environment["XPASTE_SELFTEST_STACK_HOLD"].flatMap(Double.init) {
                print("STACKWINDOW \(stack.debugWindowNumber ?? 0)")
                if let shots {
                    stack.debugSnapshot(to: shots.appendingPathComponent("stack-light.png"), appearance: NSAppearance(named: .aqua))
                    stack.debugSnapshot(to: shots.appendingPathComponent("stack-dark.png"), appearance: NSAppearance(named: .darkAqua))
                }
                fflush(stdout)
                try? await Task.sleep(for: .seconds(hold))
            }
            stack.pasteAll()
            check("全部粘贴：文本项按顺序每项一行一次写出、末尾不带换行，图片留下", stackBoard.string(forType: .string) == "改版 甲\n改版 乙\n改版 丙\n改版 丁"
                  && stack.debugTitles.count == 1 && stack.debugUndoVisible, "\(stackBoard.string(forType: .string) ?? "") \(stack.debugTitles)")
            if let shots = ProcessInfo.processInfo.environment["XPASTE_SELFTEST_SHOTS"].map({ URL(fileURLWithPath: $0, isDirectory: true) }) {
                stack.debugSnapshot(to: shots.appendingPathComponent("stack-undo.png"), appearance: NSAppearance(named: .darkAqua))
            }
            check("Stack 关闭按钮在指针移入时变亮，移出后还原", closeButtonHoverWorks(stack))
            stack.undo()
            check("撤销全部粘贴，文本项回到原位", stack.debugTitles.count == 5 && stack.debugTitles.suffix(4) == ["改版 甲", "改版 乙", "改版 丙", "改版 丁"],
                  "\(stack.debugTitles)")
            stack.debugFlipDirection()
            check("反转顺序整列翻过来", stack.debugTitles.prefix(4) == ["改版 丁", "改版 丙", "改版 乙", "改版 甲"], "\(stack.debugTitles)")
            stack.close()
            // 文件行：加进来时在后台检查文件；能访问的文件按 ⌘V 照常写出文件地址（用户真机：文件粘不出来）
            let stackFileURL = FileManager.default.temporaryDirectory.appendingPathComponent("xpaste-stack-\(UUID().uuidString).txt")
            try Data("stack file".utf8).write(to: stackFileURL)
            defer { try? FileManager.default.removeItem(at: stackFileURL) }
            let stackFile = ClipSnapshot(items: [ClipItemSnapshot(representations: [
                ClipRepresentation(type: ClipType.fileURL, data: Data(stackFileURL.absoluteString.utf8))])])
            stack.add([try store.record(stackFile)])
            let fileCheckStart = ContinuousClock.now
            while stack.debugFileAccess(row: 0) == nil, ContinuousClock.now - fileCheckStart < .seconds(2) { try? await Task.sleep(for: .milliseconds(20)) }
            check("文件行加进来就检查过文件，能用", stack.debugFileAccess(row: 0)?.isUsable == true)
            _ = stack.debugPressPaste()
            let pastedFiles = (stackBoard.readObjects(forClasses: [NSURL.self]) as? [URL]) ?? []
            check("文件行按 ⌘V 写出文件地址", pastedFiles.map(\.standardizedFileURL) == [stackFileURL.standardizedFileURL], "\(pastedFiles)")
            try? FileManager.default.removeItem(at: stackFileURL)
            try? await Task.sleep(for: .milliseconds(50))
            stack.close()
            // 带格式的文本：行里按富文本显示；打开“以纯文本粘贴”后只写出文本
            let styled = NSAttributedString(string: "改版 粗体", attributes: [.font: NSFont.boldSystemFont(ofSize: 13)])
            let styledRTF = try styled.data(from: NSRange(location: 0, length: styled.length), documentAttributes: [.documentType: NSAttributedString.DocumentType.rtf])
            let styledClip = try store.record(ClipSnapshot(items: [ClipItemSnapshot(representations: [
                ClipRepresentation(type: ClipType.plainText, data: Data("改版 粗体".utf8)), ClipRepresentation(type: ClipType.rtf, data: styledRTF)])]))
            stack.add([styledClip, picked[0]])
            AppPreferences.shared.stackPastePlainText = true
            _ = stack.debugPressPaste()
            check("以纯文本粘贴：只写出文本，不带 RTF", stackBoard.string(forType: .string) == "改版 粗体" && stackBoard.data(forType: .rtf) == nil)
            AppPreferences.shared.stackPastePlainText = false
            _ = stack.debugPressPaste()
            try? await Task.sleep(for: .milliseconds(50))
            check("粘完最后一项照旧关闭", !stack.isOpen)
            AppPreferences.shared.stackPastePlainText = wasPlain
            if stack.debugIsReversed != wasReversed { stack.debugFlipDirection() }
            stackBoard.releaseGlobally()

            // 3h. 音效：关着时不创建任何声音；开着时同一种不叠加；播完释放
            var soundOn = false
            let effects = SoundEffects { soundOn }
            effects.volume = 0
            effects.play(.copy)
            effects.play(.paste)
            check("音效关闭时不创建声音", effects.debugCreatedCount == 0 && effects.debugPlayingCount == 0)
            let wavesOK = SoundEffects.Effect.allCases.allSatisfy { effect in
                // 两个声音文件都打进了应用，能解码，时长不超过 0.5 秒。
                guard let data = SoundEffects.soundData(for: effect), let sound = NSSound(data: data) else { return false }
                return sound.duration > 0.03 && sound.duration < 0.5
            }
            check("两个提示音是有效的短音", wavesOK)

            // 图片卡片的棋盘格改成图案填充后（轻量化），方格仍从视图左上角开始：左上第一格是深的那种颜色，右边一格是底色。
            let checkerboard = CardCheckerboardView(frame: NSRect(x: 0, y: 0, width: 40, height: 24))
            checkerboard.appearance = NSAppearance(named: .darkAqua)
            let host = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 60, height: 40), styleMask: .borderless, backing: .buffered, defer: false)
            // 默认关闭时自己释放一次，加上作用域结束时 Swift 的释放就多放了一次，偶发崩溃（2026-11-24 查明）。
            host.isReleasedWhenClosed = false
            host.contentView?.addSubview(checkerboard)
            checkerboard.setFrameOrigin(NSPoint(x: 7, y: 5))
            var boardPixels: [Int] = []
            if let rep = checkerboard.bitmapImageRepForCachingDisplay(in: checkerboard.bounds) {
                checkerboard.cacheDisplay(in: checkerboard.bounds, to: rep)
                let scale = CGFloat(rep.pixelsWide) / checkerboard.bounds.width
                for point in [NSPoint(x: 2, y: 2), NSPoint(x: 10, y: 2), NSPoint(x: 10, y: 10), NSPoint(x: 2, y: 10)] {
                    let color = rep.colorAt(x: Int(point.x * scale), y: Int(point.y * scale))?.usingColorSpace(.deviceGray)
                    boardPixels.append(Int(((color?.whiteComponent ?? 0) * 255).rounded()))
                }
            }
            host.close()
            check("棋盘格图案从卡片左上角开始", boardPixels.count == 4 && boardPixels[0] == boardPixels[2] && boardPixels[1] == boardPixels[3]
                  && boardPixels[0] > boardPixels[1], "\(boardPixels)")

            // 用到时才建、关掉就放的窗口（轻量化）：关闭后控制器和窗口都被释放，下次再要是新的一个。
            let helpWindows = OnDemandWindow { HelpWindowController(preferences: preferences) }
            weak var firstHelp = helpWindows.controller
            firstHelp?.window?.orderFront(nil)
            firstHelp?.close()
            try? await Task.sleep(for: .milliseconds(100))
            let released = helpWindows.current == nil && firstHelp == nil
            let reopened = helpWindows.controller
            check("帮助窗口关闭后释放，再打开是新建的", released && reopened.window != nil, "释放 \(released)")
            reopened.close()

            // 屏幕布局变化后的窗口位置（审查 09）：大半跑到屏幕外的窗口挪回来，放不下就缩小；还在屏幕里的不动。
            let visibleArea = NSRect(x: 0, y: 0, width: 1440, height: 875)
            let offscreen = NSRect(x: 2000, y: 300, width: 640, height: 592)
            let movedBack = WindowPlacement.clamped(offscreen, to: visibleArea)
            let tooBig = WindowPlacement.clamped(NSRect(x: -100, y: -100, width: 2000, height: 1200), to: visibleArea)
            check("屏幕变化后窗口挪回可用区域", !WindowPlacement.isUsable(offscreen, in: visibleArea) && visibleArea.contains(movedBack)
                  && movedBack.size == offscreen.size && tooBig == visibleArea
                  && WindowPlacement.isUsable(NSRect(x: 100, y: 100, width: 640, height: 592), in: visibleArea), "\(movedBack)")

            // 多显示器：Stack 在鼠标所在屏打开。同一块屏原样恢复，换了屏按相对位置换算并留在可用区域，原来的屏不在了用默认位置。
            let mainScreen = (frame: NSRect(x: 0, y: 0, width: 1800, height: 1169), visible: NSRect(x: 0, y: 0, width: 1800, height: 1130))
            let sideScreen = (frame: NSRect(x: -1920, y: 0, width: 1920, height: 1200), visible: NSRect(x: -1920, y: 0, width: 1920, height: 1170))
            let smallScreen = (frame: NSRect(x: 1800, y: 0, width: 800, height: 600), visible: NSRect(x: 1800, y: 0, width: 800, height: 570))
            let allScreens = [mainScreen, sideScreen, smallScreen]
            let savedStack = NSRect(x: 1400, y: 900, width: 264, height: 40)
            let onSame = WindowPlacement.moved(savedStack, to: mainScreen, screens: allScreens)
            let onSide = WindowPlacement.moved(savedStack, to: sideScreen, screens: allScreens)
            let onSmall = WindowPlacement.moved(savedStack, to: smallScreen, screens: allScreens)
            let unplugged = WindowPlacement.moved(savedStack.offsetBy(dx: 5000, dy: 0), to: mainScreen, screens: allScreens)
            check("记住的窗口位置换算到鼠标所在的屏幕", onSame == savedStack && onSide == NSRect(x: -520, y: 940, width: 264, height: 40)
                  && onSmall.map { smallScreen.visible.contains($0) } == true && unplugged == nil,
                  "\(String(describing: onSide)) \(String(describing: onSmall))")

            // 检查更新交给 Sparkle：自检里不启动更新，不联网；更新源和公钥写在 Info.plist，定时检查关着。
            let info = Bundle.main.infoDictionary ?? [:]
            check("更新源指向正式 Release 附带的 appcast，带公钥，关掉定时检查",
                  info["SUFeedURL"] as? String == "https://github.com/davie-01/Xpaste/releases/latest/download/appcast.xml"
                  && (info["SUPublicEDKey"] as? String)?.isEmpty == false && info["SUEnableAutomaticChecks"] as? Bool == false
                  && !Updates.shared.canCheckForUpdates, "\(info["SUFeedURL"] ?? "nil")")
            // 帮助窗口能排出来，快捷键按当前设置显示。
            let help = NSHostingView(rootView: HelpView(preferences: preferences))
            help.frame = NSRect(x: 0, y: 0, width: 560, height: 640)
            help.layoutSubtreeIfNeeded()
            check("帮助窗口能排版", help.fittingSize.height > 100, "\(help.fittingSize)")
            // 每个主题一页，在固定大小的窗口里放得下，不用滚动（用户真机）。
            let pageWidth = HelpWindowController.size.width - HelpView.sidebarWidth - 1
            let pageHeights = HelpView(preferences: preferences).topics.map { topic -> CGFloat in
                let page = NSHostingView(rootView: HelpPage(topic: topic).frame(width: pageWidth))
                return page.fittingSize.height
            }
            check("帮助的每一页都放得下，不用滚动", pageHeights.count == 8 && pageHeights.allSatisfy { $0 <= HelpWindowController.size.height },
                  "\(pageHeights.map { Int($0) })")
            soundOn = true
            let threadsIdle = threadCount()
            for _ in 0..<100 {
                effects.play(.copy)
                effects.play(.paste)
            }
            let threadsBusy = threadCount()
            check("连续 100 次请求，每种只有一个声音在播", effects.debugCreatedCount == 2 && effects.debugPlayingCount == 2,
                  "创建 \(effects.debugCreatedCount) 在播 \(effects.debugPlayingCount)")
            // 播放结束的回调来自系统音频线程，机器忙时会晚到；最多等 3 秒，不靠固定等待（L83）。
            let releaseStart = ContinuousClock.now
            while effects.debugPlayingCount > 0, ContinuousClock.now - releaseStart < .seconds(3) {
                try? await Task.sleep(for: .milliseconds(20))
            }
            check("播完后声音对象已释放", effects.debugPlayingCount == 0, "用时 \(ContinuousClock.now - releaseStart)")
            try? await Task.sleep(for: .seconds(4))
            print("INFO 音效前后的线程数：空闲 \(threadsIdle)，播放中 \(threadsBusy)，播完 5 秒后 \(threadCount())")

            // 3i. 本机起一个只计连接数的监听端口，确认预览和取链接信息都不会碰本机地址（R24），带脚本的 HTML 不被执行（R25）
            let hits = HitCounter()
            let listener = try NWListener(using: .tcp, on: .any)
            listener.newConnectionHandler = { connection in
                hits.value += 1
                connection.cancel()
            }
            listener.stateUpdateHandler = { if case .ready = $0 { hits.isReady = true } }
            listener.start(queue: .main)
            for _ in 0..<100 where !hits.isReady { try? await Task.sleep(for: .milliseconds(20)) }
            if hits.isReady, let port = listener.port?.rawValue, port != 0 {
                let control = NWConnection(host: "127.0.0.1", port: NWEndpoint.Port(rawValue: port)!, using: .tcp)
                control.start(queue: .main)
                try? await Task.sleep(for: .milliseconds(300))
                control.cancel()
                check("监听端口能数到连接（对照）", hits.value == 1, "\(hits.value)")
                hits.value = 0

                for host in ["127.0.0.1", "localhost"] {
                    _ = try? await LinkMetadataFetcher.fetch(URL(string: "http://\(host):\(port)/once")!)
                }
                try store.record(plain("http://127.0.0.1:\(port)/once"))
                let links = LinkIndexer(store: store) { try await LinkMetadataFetcher.fetch($0) }
                await links.kick()
                let localLinkSize = try await previewSize(of: plain("http://localhost:\(port)/once"))
                try? await Task.sleep(for: .milliseconds(1_000))
                check("本机地址的链接：取页面信息和预览都没有发请求", hits.value == 0 && localLinkSize == large, "连接数 \(hits.value)，预览尺寸 \(String(describing: localLinkSize))，应为 \(large)")

                // 跳转到本机地址（L11）：放行第一跳去一个只会回 302 的本机服务，它把请求跳到计数端口；计数端口不应收到连接。
                let redirects = HitCounter()
                let redirector = try NWListener(using: .tcp, on: .any)
                redirector.newConnectionHandler = { connection in
                    redirects.value += 1
                    connection.start(queue: .main)
                    connection.receive(minimumIncompleteLength: 1, maximumLength: 65_536) { _, _, _, _ in
                        let reply = "HTTP/1.1 302 Found\r\nLocation: http://127.0.0.1:\(port)/redirected\r\nContent-Length: 0\r\nConnection: close\r\n\r\n"
                        connection.send(content: Data(reply.utf8), completion: .contentProcessed { _ in connection.cancel() })
                    }
                }
                redirector.stateUpdateHandler = { if case .ready = $0 { redirects.isReady = true } }
                redirector.start(queue: .main)
                for _ in 0..<100 where !redirects.isReady { try? await Task.sleep(for: .milliseconds(20)) }
                if let redirectPort = redirector.port?.rawValue, let first = URL(string: "http://127.0.0.1:\(redirectPort)/start") {
                    LinkMetadataFetcher.debugAllowedFirstHop = first
                    let fetched = try? await LinkMetadataFetcher.fetch(first)
                    LinkMetadataFetcher.debugAllowedFirstHop = nil
                    try? await Task.sleep(for: .milliseconds(300))
                    check("取页面信息时跳转到本机地址被拦下", redirects.value == 1 && hits.value == 0 && fetched == nil,
                          "跳转服务 \(redirects.value) 次，计数端口 \(hits.value) 次")
                }
                redirector.cancel()

                // 检查时是公网、连接时被换成本机地址（DNS rebinding，L100）：放行事先检查去一个会正常回页面的本机服务，
                // 看实际连上的地址后应丢掉结果。
                let rebound = HitCounter()
                let pageServer = try NWListener(using: .tcp, on: .any)
                pageServer.newConnectionHandler = { connection in
                    rebound.value += 1
                    connection.start(queue: .main)
                    connection.receive(minimumIncompleteLength: 1, maximumLength: 65_536) { _, _, _, _ in
                        let body = "<html><head><title>内网页面</title></head></html>"
                        let reply = "HTTP/1.1 200 OK\r\nContent-Type: text/html; charset=utf-8\r\nContent-Length: \(body.utf8.count)\r\nConnection: close\r\n\r\n\(body)"
                        connection.send(content: Data(reply.utf8), completion: .contentProcessed { _ in connection.cancel() })
                    }
                }
                pageServer.stateUpdateHandler = { if case .ready = $0 { rebound.isReady = true } }
                pageServer.start(queue: .main)
                for _ in 0..<100 where !rebound.isReady { try? await Task.sleep(for: .milliseconds(20)) }
                if let pagePort = pageServer.port?.rawValue, let page = URL(string: "http://127.0.0.1:\(pagePort)/page") {
                    LinkMetadataFetcher.debugAllowedFirstHop = page
                    let fetched = try? await LinkMetadataFetcher.fetch(page)
                    LinkMetadataFetcher.debugAllowedFirstHop = nil
                    check("取页面信息时实际连上本机地址，结果被丢掉", rebound.value == 1 && fetched == nil,
                          "本机服务 \(rebound.value) 次，标题 \(fetched?.title ?? "无")")
                }
                pageServer.cancel()

                // 网页预览里的子资源（L11）：装上拦截规则后，页面里指向本机地址的图片不发请求；不装规则作对照。
                let webRules: WKContentRuleList? = await withCheckedContinuation { continuation in
                    PreviewWebRules.withPrivateAddressRules { continuation.resume(returning: $0) }
                }
                func subresourceHits(withRules: Bool) async -> Int {
                    hits.value = 0
                    let configuration = WKWebViewConfiguration()
                    configuration.websiteDataStore = .nonPersistent()
                    if withRules, let webRules { configuration.userContentController.add(webRules) }
                    let web = WKWebView(frame: NSRect(x: 0, y: 0, width: 200, height: 200), configuration: configuration)
                    web.loadHTMLString("<img src=\"http://127.0.0.1:\(port)/a\"><img src=\"http://localhost:\(port)/b\">", baseURL: URL(string: "http://example.com/"))
                    try? await Task.sleep(for: .milliseconds(1_500))
                    web.stopLoading()
                    return hits.value
                }
                let blockedHits = await subresourceHits(withRules: true)
                let controlHits = await subresourceHits(withRules: false)
                hits.value = 0
                check("网页预览里指向本机地址的子资源被拦下", webRules != nil && blockedHits == 0 && controlHits > 0,
                      "装规则 \(blockedHits) 次，对照 \(controlHits) 次")

                let html = Data("<html><body><script>new Image().src='http://127.0.0.1:\(port)/script'</script><img src=\"http://127.0.0.1:\(port)/img\">selftest html</body></html>".utf8)
                let htmlSnapshot = ClipSnapshot(items: [ClipItemSnapshot(representations: [
                    ClipRepresentation(type: ClipType.plainText, data: Data("selftest html".utf8)), ClipRepresentation(type: ClipType.html, data: html)])])
                let htmlClip = try store.record(htmlSnapshot)
                panel.show()
                await panel.debugSettle()
                panel.debugPress(keyCode: 49, characters: " ")
                await panel.debugSettle()
                panel.debugForceLayout()
                try? await Task.sleep(for: .milliseconds(1_000))
                let htmlPreviewed = panel.debugPreviewClipID == htmlClip.id
                // L146 现场：失败时看选中的、预览的、列表最前面几条是什么。
                let htmlScene = "选中 \(String(describing: panel.debugSelectedID)) 预览 \(String(describing: panel.debugPreviewClipID)) 应为 \(htmlClip.id) 可见 \(panel.isVisible) 前几条 \(panel.debugVisiblePreviews.prefix(3))"
                panel.hide()
                let storedHTML = try store.snapshot(id: htmlClip.id)?.items.first?.representations.first { $0.type == ClipType.html }?.data
                check("带脚本和远程图片的 HTML：预览时不执行、不请求，原始数据不变", htmlPreviewed && hits.value == 0 && storedHTML == html, "连接数 \(hits.value) \(htmlScene)")
            } else {
                check("监听端口已就绪", false)
            }
            listener.cancel()

            // 3j. 文件已不存在：回放前的检查认得出来，不把路径当成还能读的文件（R29）
            let access = await FileAccess.check([note, directory.appendingPathComponent("gone.pdf")])
            check("回放前检查出已不存在的文件", access.missing.map(\.lastPathComponent) == ["gone.pdf"] && access.denied.isEmpty && !access.isUsable)

            // 4. 图片文字识别：真实的 Vision 识别结果进搜索索引；预览尺寸规则
            let textImage = try store.record(ClipSnapshot(items: [ClipItemSnapshot(representations: [
                ClipRepresentation(type: ClipType.png, data: makeTextPNG("XPaste Selftest 4821\n季度报告"))])]))
            let pending = try store.nextImageAwaitingOCR()
            check("新图片排在识别队列最前", pending?.id == textImage.id)
            if let pending, let data = try store.imageData(id: pending.id) {
                let recognized = try await TextRecognition.recognize(data)
                try store.setOCRResult(recognized, for: pending)
                let hits = try store.clips(matching: ClipQuery(text: "4821"), limit: 5).map(\.id)
                let hitsChinese = try store.clips(matching: ClipQuery(text: "季度报告"), limit: 5).map(\.id)
                check("识别出的英文和数字可搜索", hits.contains(textImage.id), "识别结果：\(recognized.replacingOccurrences(of: "\n", with: " / "))")
                check("识别出的中文可搜索", hitsChinese.contains(textImage.id))
            }
            let screen = NSSize(width: 1800, height: 1169)
            func visible(_ w: CGFloat, _ h: CGFloat) -> NSSize {
                PanelMetrics.previewSize(forContent: PanelMetrics.previewImageContentSize(pixelSize: NSSize(width: w, height: h), screenSize: screen))
            }
            // 五组都是原版实测的 AX frame 减去四周各 13 的阴影边距。
            let sizesOK = visible(3000, 2000) == NSSize(width: 887, height: 661) && visible(800, 600) == NSSize(width: 790, height: 661)
                && visible(100, 80) == NSSize(width: 390, height: 316) && visible(300, 1200) == NSSize(width: 390, height: 661)
                && visible(1200, 300) == NSSize(width: 910, height: 316)
            check("图片预览尺寸与原版实测一致", sizesOK, "\(visible(3000, 2000)) \(visible(800, 600)) \(visible(1200, 300))")

            // 来源应用不在本机时用存下的图标，不退回通用图标（L42）。
            try store.record(ClipSnapshot(items: [ClipItemSnapshot(representations: [ClipRepresentation(type: ClipType.plainText, data: Data("卸载的应用".utf8))])],
                                          sourceBundleID: "com.example.uninstalled-app", sourceName: "Gone"))
            let iconPNG = AppAppearanceCache.png(of: NSImage(systemSymbolName: "star.fill", accessibilityDescription: nil) ?? NSImage(), side: 128) ?? Data()
            try store.setAppIconIfMissing(bundleID: "com.example.uninstalled-app", png: iconPNG)
            let cacheBefore = (AppAppearanceCache.shared.storedIcon, AppAppearanceCache.shared.onIconAvailable)
            AppAppearanceCache.shared.storedIcon = { try? store.appIcon(bundleID: $0) }
            AppAppearanceCache.shared.debugForget("com.example.uninstalled-app")
            let goneIcon = AppAppearanceCache.shared.appearance(for: "com.example.uninstalled-app").icon
            check("已卸载应用的卡片用存下的图标", goneIcon.map { Int($0.size.width) } == 128)
            AppAppearanceCache.shared.debugForget("com.example.uninstalled-app")
            (AppAppearanceCache.shared.storedIcon, AppAppearanceCache.shared.onIconAvailable) = cacheBefore

            // 没有鲜艳颜色的系统应用各有各的灰，排在一起分得开；亮度不超过 0.6，白字看得清（L96）。
            let neutralApps = ["com.apple.Terminal", "com.apple.TextEdit", "com.apple.calculator", "com.apple.ScriptEditor2"]
            let neutralColors = neutralApps.compactMap { id -> NSColor? in
                guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: id) else { return nil }
                return NSWorkspace.shared.icon(forFile: url.path).dominantColor.usingColorSpace(.sRGB)
            }
            let neutralDistinct = neutralColors.indices.allSatisfy { i in
                neutralColors.indices.allSatisfy { j in
                    let a = neutralColors[i], b = neutralColors[j]
                    let distance = abs(a.redComponent - b.redComponent) + abs(a.greenComponent - b.greenComponent) + abs(a.blueComponent - b.blueComponent)
                    return i == j || distance * 255 >= 12
                }
            }
            check("无彩色图标的应用各有自己的灰", neutralColors.count >= 2 && neutralDistinct && neutralColors.allSatisfy { $0.brightnessComponent <= 0.61 },
                  neutralColors.compactMap(\.hexString).joined(separator: " "))

            // 图片另存成文件附上地址（L32、L34）：PNG 原样写，TIFF 转成 PNG；已有文件地址的不动。
            let tiffImage = NSImage(size: NSSize(width: 4, height: 4), flipped: false) { rect in NSColor.red.setFill(); rect.fill(); return true }
            let pngData = makeTextPNG("FILE")
            let withFiles = ImageFiles.attachingFiles(to: ClipSnapshot(items: [
                ClipItemSnapshot(representations: [ClipRepresentation(type: ClipType.png, data: pngData)]),
                ClipItemSnapshot(representations: [ClipRepresentation(type: ClipType.tiff, data: tiffImage.tiffRepresentation ?? Data())]),
            ]), name: "预览")
            let written = withFiles.fileURLs
            let filesOK = written.count == 2 && written.allSatisfy { $0.path.hasPrefix(ImageFiles.folder.path) && $0.pathExtension == "png" }
                && (try? Data(contentsOf: written[0])) == pngData
                && written.last.flatMap { NSImage(contentsOf: $0) } != nil
                && written[0].lastPathComponent.hasPrefix("预览 ")
            let untouched = ImageFiles.attachingFiles(to: withFiles, name: "预览").fileURLs == written
            check("图片另存成临时 PNG 并附上文件地址", filesOK && untouched, written.map(\.lastPathComponent).joined(separator: ", "))
            written.forEach { try? FileManager.default.removeItem(at: $0) }

            // 5. 反复开关后资源数量不增长。分三批各 1000 次：第一批用来预热缓存，比较后两批之间的增长。
            func cycle(_ times: Int) async {
                for i in 0..<times {
                    autoreleasepool { panel.show(); panel.hide() }
                    // 让出主线程，临时对象和窗口服务器的回调才有机会处理。
                    if i % 25 == 24 { try? await Task.sleep(for: .milliseconds(5)) }
                }
                try? await Task.sleep(for: .milliseconds(500))
            }
            await cycle(1_000)
            let windowsBefore = NSApp.windows.count
            let memory1 = footprint()
            await cycle(1_000)
            let memory2 = footprint()
            await cycle(1_000)
            let memory3 = footprint()
            let windowsAfter = NSApp.windows.count
            check("开关 2000 次后窗口数不变", windowsAfter == windowsBefore, "\(windowsBefore) → \(windowsAfter)")
            check("没有残留的刷新定时器", !panel.debugHasRefreshTimer)
            check("面板已隐藏且不保留列表数据", !panel.isVisible && panel.debugLoadedCount == 0, "isVisible=\(panel.isVisible) 已加载=\(panel.debugLoadedCount)")
            func mb(_ bytes: Int64) -> String { String(format: "%.1f", Double(bytes) / 1_048_576) }
            let growth = Double(memory3 - memory2) / 1_048_576
            check("第 3 个 1000 次的内存增长 < 5 MB", growth < 5, "三批后分别为 \(mb(memory1)) / \(mb(memory2)) / \(mb(memory3)) MB")
        } catch {
            check("自检过程无异常", false, "\(error)")
        }
        print(failures == 0 ? "SELFTEST OK" : "SELFTEST FAILED (\(failures))")
        try? FileManager.default.removeItem(at: directory)
        exit(failures == 0 ? 0 : 1)
    }

    /// 单独成一个函数：`run()` 是很长的异步函数，编译时每个 await 都要复制一遍整个函数体，往里加代码会明显拖慢编译。
    private static func closeButtonHoverWorks(_ stack: StackController) -> Bool {
        guard let button = stack.debugCloseButton else { return false }
        button.debugHover(true)
        let lit = button.hovering && button.contentTintColor == .labelColor
        if let shots = ProcessInfo.processInfo.environment["XPASTE_SELFTEST_SHOTS"].map({ URL(fileURLWithPath: $0, isDirectory: true) }) {
            stack.debugSnapshot(to: shots.appendingPathComponent("stack-close-hover-dark.png"), appearance: NSAppearance(named: .darkAqua))
            stack.debugSnapshot(to: shots.appendingPathComponent("stack-close-hover-light.png"), appearance: NSAppearance(named: .aqua))
        }
        button.debugHover(false)
        return lit && !button.hovering && button.contentTintColor == .secondaryLabelColor
    }

    private static func makeTextPNG(_ text: String) -> Data {
        let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 640, pixelsHigh: 240, bitsPerSample: 8, samplesPerPixel: 4,
                                   hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        NSColor.white.setFill()
        NSRect(x: 0, y: 0, width: 640, height: 240).fill()
        (text as NSString).draw(in: NSRect(x: 20, y: 20, width: 600, height: 200),
                                withAttributes: [.font: NSFont.systemFont(ofSize: 48, weight: .medium), .foregroundColor: NSColor.black])
        NSGraphicsContext.restoreGraphicsState()
        return rep.representation(using: .png, properties: [:]) ?? Data()
    }

    private static func makePNG() -> Data {
        let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 64, pixelsHigh: 48, bitsPerSample: 8, samplesPerPixel: 4,
                                   hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
        return rep.representation(using: .png, properties: [:]) ?? Data()
    }

    /// 当前进程的线程数。
    private static func threadCount() -> Int {
        var threads: thread_act_array_t?
        var count = mach_msg_type_number_t(0)
        guard task_threads(mach_task_self_, &threads, &count) == KERN_SUCCESS, let threads else { return 0 }
        vm_deallocate(mach_task_self_, vm_address_t(UInt(bitPattern: threads)), vm_size_t(Int(count) * MemoryLayout<thread_act_t>.stride))
        return Int(count)
    }

    /// 进程的物理内存占用（phys_footprint）。
    private static func footprint() -> Int64 {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
        let result = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count) }
        }
        return result == KERN_SUCCESS ? Int64(info.phys_footprint) : 0
    }
}
/// 监听端口收到的连接数。只在主队列上读写。
private final class HitCounter: @unchecked Sendable {
    var value = 0
    var isReady = false
}
/// 自检用的假系统验证：按 `answer` 立即回答，`holds` 时挂起到 `release` 才回答。
@MainActor
final class FakeAuthenticator: PinboardAuthenticating {
    var answer = true
    var holds = false
    private(set) var calls = 0
    private var held: CheckedContinuation<Bool, Never>?
    var isHolding: Bool { held != nil }

    func authenticate(reason: String) async -> Bool {
        calls += 1
        guard holds else { return answer }
        return await withCheckedContinuation { held = $0 }
    }

    /// 锁定界面里输入的密码：和系统验证框一样按 `answer`、`holds` 回答，另外计数。
    private(set) var passwordChecks = 0
    func verifyPassword(_ password: String) async -> Bool {
        passwordChecks += 1
        guard holds else { return answer }
        return await withCheckedContinuation { held = $0 }
    }

    func release(_ value: Bool) {
        held?.resume(returning: value)
        held = nil
    }

    /// 假装有 Touch ID：锁定界面会放上指纹并开始等。
    var biometrics = false
    private(set) var embeddedStarts = 0
    private(set) var embeddedCancels = 0
    private var embeddedCompletion: (@MainActor (EmbeddedAuthenticationResult) -> Void)?

    func makeEmbeddedAuthentication(reason: String) -> EmbeddedAuthentication? {
        guard biometrics else { return nil }
        return EmbeddedAuthentication(view: NSView(frame: NSRect(x: 0, y: 0, width: 40, height: 40)), begin: { [weak self] completion in
            self?.embeddedStarts += 1
            self?.embeddedCompletion = completion
        }, cancel: { [weak self] in
            self?.embeddedCancels += 1
            self?.embeddedCompletion = nil
        })
    }

    /// 模拟按下指纹的结果。
    func finishEmbedded(_ result: EmbeddedAuthenticationResult) {
        let completion = embeddedCompletion
        embeddedCompletion = nil
        completion?(result)
    }
}
/// 自检用的假截图：不碰屏幕，记下调用次数。
@MainActor
final class FakeCapturer: WindowCapturing {
    var hasPermission = true
    private(set) var calls = 0
    private(set) var requested = 0

    func requestPermission() { requested += 1 }

    func capture(pid: pid_t, maxDimension: CGFloat) async throws -> CGImage {
        calls += 1
        let context = CGContext(data: nil, width: 4, height: 4, bitsPerComponent: 8, bytesPerRow: 0,
                                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        return context.makeImage()!
    }
}

/// 自检用的假模型：给出固定的结果，可设延迟和可用状态，记下调用次数。
final class FakeClassifier: ContextClassifying, @unchecked Sendable {
    let timeout = 4.0
    private let lock = NSLock()
    private var _status: SuggestionModelStatus = .ready
    private var _delay: Double = 0
    private var _calls = 0
    private var _ignoresCancel = false
    private var _inFlight = 0
    private var _maxInFlight = 0
    let context: SuggestionContext

    init(context: SuggestionContext) { self.context = context }

    var modelStatus: SuggestionModelStatus {
        get { lock.withLock { _status } }
        set { lock.withLock { _status = newValue } }
    }
    var delay: Double {
        get { lock.withLock { _delay } }
        set { lock.withLock { _delay = newValue } }
    }
    var calls: Int { lock.withLock { _calls } }
    /// 像本机模型那样不理会取消：取消后照样等满 `delay` 才结束。
    var ignoresCancel: Bool {
        get { lock.withLock { _ignoresCancel } }
        set { lock.withLock { _ignoresCancel = newValue } }
    }
    /// 同时在跑的推理最多有几个（核对不叠着跑）。
    var maxInFlight: Int { lock.withLock { _maxInFlight } }
    func resetInFlight() { lock.withLock { _maxInFlight = _inFlight } }

    func status() -> SuggestionModelStatus { modelStatus }

    func classify(_ image: CGImage) async throws -> SuggestionContext {
        let (wait, stubborn) = lock.withLock { () -> (Double, Bool) in
            _calls += 1
            _inFlight += 1
            _maxInFlight = max(_maxInFlight, _inFlight)
            return (_delay, _ignoresCancel)
        }
        defer { lock.withLock { _inFlight -= 1 } }
        if wait > 0 {
            if stubborn {
                await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in
                    DispatchQueue.global().asyncAfter(deadline: .now() + wait) { done.resume() }
                }
            } else {
                try? await Task.sleep(for: .seconds(wait))
            }
        }
        return context
    }
}
#endif
