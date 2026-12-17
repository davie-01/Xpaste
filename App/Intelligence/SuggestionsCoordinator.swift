import AppKit
import PasteCore

/// 一次“建议”请求的状态机（技术设计“智能剪贴板”）：预检 → 截图 → 端侧模型分类 → 读候选、本地排序。
/// 同一时间只有一个请求；新请求、取消、面板收起都让旧请求作废，旧结果不会提交到界面。
/// 截图和模型会话只在请求的任务里持有，任务结束就释放；状态单向交给面板和按钮。
@MainActor
final class SuggestionsCoordinator {
    enum State: Equatable {
        case idle
        /// 刚点下，正在做预检（权限、隐私）。
        case preflight
        case loading
        case ready([Int64])
        case problem(SuggestionProblem)
    }

    private(set) var state: State = .idle {
        didSet { if state != oldValue { onState?(state) } }
    }
    var onState: ((State) -> Void)?

    var capturer: WindowCapturing
    var classifier: ContextClassifying
    var preflight: SuggestionPreflight
    private let store: HistoryStore

    /// 截图的长边上限（像素）。
    static let maxImageDimension: CGFloat = 768
    /// 截图的时间上限。第一次取窗口列表可能较慢，比设计初值 450 ms 放宽。
    static let captureTimeout = 1.0

    private var request = 0
    private var task: Task<Void, Never>?
    /// 进行中的识别。离开建议、超时时取消它：订阅 CLI 的子进程随之结束（本机模型不一定响应取消）。
    private var classifyTask: Task<SuggestionContext, Error>?
    /// 还没真正结束的那次推理（取消、超时只是不再等它，本机模型不一定马上停）。
    /// 新请求先等它收尾再推理，不在模型上叠着跑；等的时间算在这次的超时里（2026-12-17 用户定：
    /// 原来是直接拦下并借用“还在准备中”的提示，快速点、Esc、再点时会冒出来，让人以为 Apple Intelligence 有问题）。
    private var running: Task<SuggestionContext, Error>?
    /// 上一次推理还没真正结束。
    var modelBusy: Bool { running != nil }

    init(store: HistoryStore, capturer: WindowCapturing, classifier: ContextClassifying, preflight: SuggestionPreflight) {
        self.store = store
        self.capturer = capturer
        self.classifier = classifier
        self.preflight = preflight
    }

    /// 为粘贴目标 `target` 求一次建议。结果通过 `state` 给出。
    func start(target: NSRunningApplication?) {
        cancel()
        request += 1
        let id = request
        state = .preflight
        guard let target, !target.isTerminated else { return finish(id, .problem(.noTarget)) }
        if case .unavailable(let problem) = classifier.status() { return finish(id, .problem(problem)) }
        guard capturer.hasPermission else { return finish(id, .problem(.noScreenPermission)) }
        if let problem = preflight.problem(bundleID: target.bundleIdentifier, pid: target.processIdentifier) {
            return finish(id, .problem(problem))
        }
        let pid = target.processIdentifier, bundleID = target.bundleIdentifier
        let capturer = capturer, classifier = classifier, store = store
        let started = ContinuousClock.now, budget = classifier.timeout
        task = Task { [weak self] in
            // 预检的回弹先显示出来，再进入等待动画。
            await Task.yield()
            guard let self, id == self.request else { return }
            self.state = .loading
            let signpost = Log.signposter.beginInterval("suggest", id: Log.signposter.makeSignpostID())
            defer { Log.signposter.endInterval("suggest", signpost) }
            do {
                // 上一次推理还在收尾：转圈继续，等它结束再开始（不超过这次的时间预算，超时按“用时太久”处理）
                if let previous = self.running {
                    let drained = Task<Void, Error> { _ = try? await previous.value }
                    try await Self.value(of: drained, within: max(0.1, budget - (ContinuousClock.now - started).seconds))
                    guard id == self.request else { return }
                }
                let capture = Task { @MainActor in try await capturer.capture(pid: pid, maxDimension: Self.maxImageDimension) }
                let image = try await Self.value(of: capture, within: Self.captureTimeout)
                guard id == self.request else { return }
                let classify = Task.detached(priority: .userInitiated) { try await classifier.classify(image) }
                self.classifyTask = classify
                self.running = classify
                Task { [weak self] in
                    _ = try? await classify.value
                    if self?.running == classify { self?.running = nil }
                }
                let remaining = budget - (ContinuousClock.now - started).seconds
                var context: SuggestionContext
                do {
                    context = try await Self.value(of: classify, within: max(0.1, remaining))
                } catch {
                    classify.cancel()
                    throw error
                }
                guard id == self.request else { return }
                context.targetBundleID = bundleID
                let reading = context
                let ranked = try await Task.detached(priority: .userInitiated) {
                    SuggestionRanker.rank(try store.suggestionCandidates(keywords: reading.keywords), for: reading)
                }.value
                guard id == self.request else { return }
                Log.panel.notice("建议：场景 \(context.scene.rawValue, privacy: .public)，\(context.keywords.count) 个关键词，\(ranked.count) 条")
                self.finish(id, ranked.isEmpty ? .problem(.nothingRelevant) : .ready(ranked))
            } catch let error as SuggestionError {
                Log.panel.notice("建议没有结果：\(String(describing: error.problem), privacy: .public)")
                self.finish(id, .problem(error.problem))
            } catch is CancellationError {
                return
            } catch {
                // 只记错误类别，不记内容。
                Log.panel.error("建议失败：\(String(describing: type(of: error)), privacy: .public)")
                self.finish(id, .problem(.failed))
            }
        }
    }

    /// 离开建议：作废进行中的请求，回到空闲。
    func cancel() {
        request += 1
        task?.cancel()
        task = nil
        classifyTask?.cancel()
        classifyTask = nil
        state = .idle
    }

    private func finish(_ id: Int, _ result: State) {
        guard id == request else { return }
        task = nil
        classifyTask = nil
        state = result
    }

    /// 等 `task` 的结果，最多 `seconds` 秒。超时抛 `.timedOut`，不等任务真正结束（模型推理不一定响应取消）。
    private static func value<T: Sendable>(of task: Task<T, Error>, within seconds: Double) async throws -> T {
        let gate = ResumeOnce<T>()
        return try await withCheckedThrowingContinuation { continuation in
            gate.set(continuation)
            Task {
                do { gate.resume(.success(try await task.value)) } catch { gate.resume(.failure(error)) }
            }
            Task {
                try? await Task.sleep(for: .seconds(seconds))
                gate.resume(.failure(SuggestionError(problem: .timedOut)))
            }
        }
    }
}

/// 只让续体恢复一次：结果和超时谁先到用谁。
private final class ResumeOnce<T: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<T, Error>?

    func set(_ continuation: CheckedContinuation<T, Error>) { lock.withLock { self.continuation = continuation } }

    func resume(_ result: Result<T, Error>) {
        let pending: CheckedContinuation<T, Error>? = lock.withLock {
            defer { continuation = nil }
            return continuation
        }
        pending?.resume(with: result)
    }
}

private extension Duration {
    var seconds: Double { Double(components.seconds) + Double(components.attoseconds) / 1e18 }
}
