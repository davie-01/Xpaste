import AppKit
import SwiftUI

/// 设置里的“智能”页：建议按钮的开关、识别方式（本机 Apple Intelligence、Claude Code、Codex CLI），
/// 所选方式和屏幕录制的状态，以及屏幕内容怎样处理（技术设计“智能剪贴板”）。
struct IntelligenceSettingsView: View {
    let preferences: AppPreferences
    @State private var enabled: Bool
    @State private var provider: SuggestionProvider
    @State private var login: CLILoginStatus?
    private var status: TrustStatus { TrustStatus.shared }
    private let model = FoundationModelClassifier().status()

    init(preferences: AppPreferences) {
        self.preferences = preferences
        _enabled = State(initialValue: preferences.suggestionsEnabled)
        _provider = State(initialValue: preferences.suggestionProvider)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .leading, spacing: 12) {
                HStack(alignment: .top) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(String(localized: "建议"))
                        Text(String(localized: "在面板工具栏显示“建议”按钮。点它时，XPaste 看一眼你要粘贴到的窗口，从历史里挑出最可能用到的几条。"))
                            .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer()
                    Toggle(String(localized: "建议"), isOn: $enabled).labelsHidden().toggleStyle(.switch).controlSize(.small)
                        .onChange(of: enabled) { _, value in preferences.suggestionsEnabled = value }
                }
                Divider()
                Picker(String(localized: "识别方式"), selection: Binding(get: { provider }, set: choose)) {
                    ForEach(SuggestionProvider.allCases) { Text($0.title).tag($0) }
                }
            }
            .padding(12)
            .background(.quaternary.opacity(0.4), in: RoundedRectangle(cornerRadius: 12))

            if provider == .appleIntelligence {
                requirement(title: "Apple Intelligence", granted: model == .ready, detail: modelDetail) { EmptyView() }
            } else {
                requirement(title: provider.serviceName, granted: isLoggedIn, detail: cliDetail) {
                    Button(String(localized: "重新检查")) { Task { await refreshLogin() } }
                }
                .task(id: provider) { await refreshLogin() }
            }
            requirement(title: String(localized: "屏幕录制"), granted: status.hasScreenRecording,
                        detail: String(localized: "用来看到你要粘贴到的那个窗口。授权后需要重新打开 XPaste。")) {
                if !status.hasScreenRecording {
                    Button(String(localized: "允许屏幕访问…")) { _ = CGRequestScreenCaptureAccess() }
                }
                Button(String(localized: "打开系统设置")) { SystemSettings.openPrivacy("Privacy_ScreenCapture") }
            }
            Text(privacyNote).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
    }

    /// 改用云端方式前确认：截图会离开这台 Mac。取消就留在原来的方式。
    private func choose(_ new: SuggestionProvider) {
        guard new != provider else { return }
        if new.isCloud {
            let confirmed = SettingsActions.confirm(
                title: String(localized: "改用 \(new.serviceName)？"),
                detail: String(localized: "点“建议”时，要粘贴到的那个窗口的截图会通过本机已登录的 \(new.serviceName) 发给 \(new == .claude ? "Anthropic" : "OpenAI")，由它判断场景，并计入你的订阅用量。截图不保存在这台 Mac 上，XPaste 不读取你的登录凭据。忽略的应用和正在输入密码时不会截图。"),
                action: String(localized: "改用 \(new.serviceName)"), preferences: preferences)
            guard confirmed else { return }
        }
        provider = new
        preferences.suggestionProvider = new
        login = nil
    }

    private func refreshLogin() async {
        login = nil
        login = await SubscriptionCLI.loginStatus(for: provider)
    }

    private var isLoggedIn: Bool { if case .loggedIn = login { true } else { false } }

    private var cliDetail: String {
        let speed = provider == .codex ? String(localized: "每次约 30 秒。") : String(localized: "每次约 10 秒。")
        switch login {
        case nil: return String(localized: "正在检查…")
        case .missing: return String(localized: "没有找到 \(provider.command ?? "") 命令。请先安装 \(provider.serviceName) 并在终端登录。")
        case .notLoggedIn: return String(localized: "还没有登录。请在终端运行 \(provider == .claude ? "claude auth login" : "codex login")。")
        case .loggedIn(let plan): return (plan.isEmpty ? String(localized: "已登录。") : String(localized: "已登录（\(plan)）。")) + speed
        case .unknown: return String(localized: "无法读取登录状态。") + speed
        }
    }

    private var modelDetail: String {
        switch model {
        case .ready: String(localized: "可以使用。")
        case .unavailable(.intelligenceOff): String(localized: "在“系统设置 › Apple Intelligence 与 Siri”中打开后可用。")
        case .unavailable(let problem): problem.message
        }
    }

    private var privacyNote: String {
        provider.isCloud
            ? String(localized: "只在你点“建议”时截取目标窗口的一帧，交给 \(provider.serviceName) 判断场景；剪贴板内容不会发出去，挑选在这台 Mac 上完成。截图不保存，不经 MCP。“忽略应用”里的应用和正在输入密码时不会截图。剪贴板历史不会因为建议而改变。")
            : String(localized: "只在你点“建议”时截取目标窗口的一帧，在这台 Mac 上由 Apple Intelligence 判断场景，截图不保存、不上传、不经 MCP。“忽略应用”里的应用和正在输入密码时不会截图。剪贴板历史不会因为建议而改变。")
    }

    private func requirement(title: String, granted: Bool, detail: String, @ViewBuilder actions: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline) {
                Text(title).fontWeight(.semibold)
                Spacer()
                if granted {
                    Label(String(localized: "已就绪"), systemImage: "checkmark.circle.fill").foregroundStyle(.green)
                } else {
                    Label(String(localized: "未就绪"), systemImage: "circle").foregroundStyle(.secondary)
                }
            }
            Text(detail).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 8) { actions() }.padding(.top, 2)
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.quaternary.opacity(0.4), in: RoundedRectangle(cornerRadius: 12))
        .accessibilityElement(children: .contain)
    }
}
