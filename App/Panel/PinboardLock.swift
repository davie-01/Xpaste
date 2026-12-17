import AppKit
import LocalAuthentication
import LocalAuthenticationEmbeddedUI
import OpenDirectory

/// 嵌在锁定界面里的一次指纹验证的结果。
enum EmbeddedAuthenticationResult: Equatable {
    case success
    /// 指纹没对上：换一个新的验证继续等。
    case retry
    /// 指纹用不了（被锁定、没有录入、不在可交互状态）：只留“使用密码…”。
    case unavailable
    /// 被取消（离开这块板、面板收起）。
    case cancelled
}

/// 一次嵌在界面里的指纹验证：`view` 放进锁定界面后调用 `begin`，结果经回调给出；`cancel` 结束它。
@MainActor
final class EmbeddedAuthentication {
    let view: NSView
    private let starter: (@escaping @MainActor (EmbeddedAuthenticationResult) -> Void) -> Void
    private let canceller: () -> Void

    init(view: NSView, begin: @escaping (@escaping @MainActor (EmbeddedAuthenticationResult) -> Void) -> Void, cancel: @escaping () -> Void) {
        self.view = view
        starter = begin
        canceller = cancel
    }

    func begin(_ completion: @escaping @MainActor (EmbeddedAuthenticationResult) -> Void) { starter(completion) }
    func cancel() { canceller() }
}

/// 锁定 Pinboard 用的系统验证。自检换成假的实现，不弹系统验证框。
@MainActor
protocol PinboardAuthenticating {
    /// 系统验证框（Touch ID 或密码，由系统决定）。用户通过返回 true，取消、失败或设备不支持返回 false。
    func authenticate(reason: String) async -> Bool
    /// 嵌在锁定界面里的指纹验证（原版如此：中间的指纹按一下就解锁，不弹验证框）。没有可用的 Touch ID 时返回 nil。
    func makeEmbeddedAuthentication(reason: String) -> EmbeddedAuthentication?
    /// 校验在锁定界面里输入的当前用户登录密码（用户要求：不弹系统框，在面板里输入后回车）。
    func verifyPassword(_ password: String) async -> Bool
}

/// Touch ID 或登录密码。每次验证用新的 context，不复用上一次的结果。
struct SystemPinboardAuthenticator: PinboardAuthenticating {
    func authenticate(reason: String) async -> Bool {
        let context = LAContext()
        var error: NSError?
        guard context.canEvaluatePolicy(.deviceOwnerAuthentication, error: &error) else {
            Log.panel.error("无法进行系统验证: \(String(describing: error))")
            return false
        }
        do {
            return try await context.evaluatePolicy(.deviceOwnerAuthentication, localizedReason: reason)
        } catch {
            // 取消、失败都只记类别，不弹额外的提示：停在锁定界面，用户可以再试。
            Log.panel.notice("系统验证未通过: \((error as? LAError)?.code.rawValue ?? -1, privacy: .public)")
            return false
        }
    }

    /// `LAAuthenticationView` 和它的 context 配对后，这个 context 的验证就显示在视图里，不再弹系统验证框；
    /// 只支持指纹（或配对的手表），所以策略用 `.deviceOwnerAuthenticationWithBiometrics`，密码走“使用密码…”。
    func makeEmbeddedAuthentication(reason: String) -> EmbeddedAuthentication? {
        let context = LAContext()
        var error: NSError?
        guard context.canEvaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, error: &error) else { return nil }
        // 常规尺寸是 64 点；大尺寸 128 点，比原版的指纹大一倍，压过外圈光圈（用户真机）。
        let view = LAAuthenticationView(context: context, controlSize: .regular)
        return EmbeddedAuthentication(view: view, begin: { completion in
            context.evaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, localizedReason: reason) { passed, error in
                let code = (error as? LAError)?.code
                DispatchQueue.main.async {
                    MainActor.assumeIsolated {
                        if passed { return completion(.success) }
                        Log.panel.notice("指纹验证未通过: \(code?.rawValue ?? -1, privacy: .public)")
                        switch code {
                        case .authenticationFailed?: completion(.retry)
                        case .userCancel?, .appCancel?, .systemCancel?: completion(.cancelled)
                        default: completion(.unavailable)
                        }
                    }
                }
            }
        }, cancel: { context.invalidate() })
    }

    /// 用目录服务校验当前用户的登录密码，不弹任何界面。密码只在这次调用里用到，不保存、不记日志。
    /// 输错会计入系统的登录失败次数，和在登录窗口输错一样。
    func verifyPassword(_ password: String) async -> Bool {
        await Task.detached(priority: .userInitiated) {
            do {
                let node = try ODNode(session: ODSession.default(), type: ODNodeType(kODNodeTypeAuthentication))
                let record = try node.record(withRecordType: kODRecordTypeUsers, name: NSUserName(), attributes: nil)
                try record.verifyPassword(password)
                return true
            } catch {
                Log.panel.notice("密码校验未通过: \((error as NSError).code, privacy: .public)")
                return false
            }
        }.value
    }
}


/// 卡片区里锁定 Pinboard 的样子（照原版）：中间是带呼吸光圈的指纹，按一下 Touch ID 就解锁；
/// 点“使用密码…”原地换成密码框，输入登录密码后回车解锁，不弹系统框（用户要求）。没有可用的 Touch ID 时中间换成锁图标。
@MainActor
final class LockedPinboardView: NSView, NSTextFieldDelegate {
    /// 在密码框里回车，参数是输入的密码。
    var onSubmitPassword: ((String) -> Void)?

    private let glyph = NSView()
    private let halo = CALayer()
    private let disc = CALayer()
    private let lockIcon = NSImageView()
    private let title = NSTextField(labelWithString: "")
    private let detail = NSTextField(labelWithString: "")
    private let button = NSButton(title: String(localized: "使用密码…"), target: nil, action: nil)
    private let passwordField = NSSecureTextField()
    private weak var fingerprint: NSView?

    /// 外圈光圈的直径；中间圆底和指纹分别是 76 点、64 点（指纹用系统的常规尺寸）。
    private static let glyphSide: CGFloat = 112
    private static let discSide: CGFloat = 76
    private static let fingerprintSide: CGFloat = 64

    override init(frame: NSRect) {
        super.init(frame: frame)
        glyph.wantsLayer = true
        glyph.layer?.addSublayer(halo)
        glyph.layer?.addSublayer(disc)
        glyph.translatesAutoresizingMaskIntoConstraints = false
        lockIcon.image = NSImage(systemSymbolName: "lock.fill", accessibilityDescription: nil)
        lockIcon.symbolConfiguration = .init(pointSize: 30, weight: .regular)
        lockIcon.contentTintColor = .secondaryLabelColor
        lockIcon.translatesAutoresizingMaskIntoConstraints = false
        glyph.addSubview(lockIcon)
        title.font = .systemFont(ofSize: 15, weight: .semibold)
        title.textColor = .labelColor
        detail.font = .systemFont(ofSize: 13)
        detail.textColor = .secondaryLabelColor
        button.bezelStyle = .push
        button.controlSize = .large
        button.target = self
        button.action = #selector(passwordTapped)
        passwordField.placeholderString = String(localized: "输入登录密码")
        passwordField.bezelStyle = .roundedBezel
        passwordField.controlSize = .large
        passwordField.focusRingType = .none
        passwordField.delegate = self
        passwordField.isHidden = true
        passwordField.translatesAutoresizingMaskIntoConstraints = false
        passwordField.setAccessibilityLabel(String(localized: "登录密码"))

        let stack = NSStackView(views: [glyph, title, detail, button, passwordField])
        stack.orientation = .vertical
        stack.alignment = .centerX
        stack.spacing = 8
        stack.setCustomSpacing(10, after: glyph)
        stack.setCustomSpacing(14, after: detail)
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        NSLayoutConstraint.activate([
            glyph.widthAnchor.constraint(equalToConstant: Self.glyphSide),
            glyph.heightAnchor.constraint(equalToConstant: Self.glyphSide),
            lockIcon.centerXAnchor.constraint(equalTo: glyph.centerXAnchor),
            lockIcon.centerYAnchor.constraint(equalTo: glyph.centerYAnchor),
            passwordField.widthAnchor.constraint(equalToConstant: 220),
            stack.centerXAnchor.constraint(equalTo: centerXAnchor),
            stack.centerYAnchor.constraint(equalTo: centerYAnchor),
            stack.leadingAnchor.constraint(greaterThanOrEqualTo: leadingAnchor),
            stack.topAnchor.constraint(greaterThanOrEqualTo: topAnchor),
        ])
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        let bounds = glyph.bounds
        halo.frame = bounds
        halo.cornerRadius = bounds.width / 2
        let side = Self.discSide
        disc.frame = CGRect(x: bounds.midX - side / 2, y: bounds.midY - side / 2, width: side, height: side)
        disc.cornerRadius = side / 2
        CATransaction.commit()
    }

    func show(boardName: String, color: NSColor) {
        title.stringValue = String(localized: "“\(boardName)”已锁定")
        halo.backgroundColor = color.withAlphaComponent(0.22).cgColor
        disc.backgroundColor = color.withAlphaComponent(0.32).cgColor
        setAccessibilityLabel(title.stringValue)
        updateDetail()
    }

    /// 放上指纹验证控件；传 nil 表示没有可用的 Touch ID，中间显示锁图标、只能用密码。
    func setFingerprint(_ view: NSView?) {
        fingerprint?.removeFromSuperview()
        if let view {
            view.translatesAutoresizingMaskIntoConstraints = false
            glyph.addSubview(view)
            NSLayoutConstraint.activate([
                view.centerXAnchor.constraint(equalTo: glyph.centerXAnchor),
                view.centerYAnchor.constraint(equalTo: glyph.centerYAnchor),
                view.widthAnchor.constraint(equalToConstant: Self.fingerprintSide),
                view.heightAnchor.constraint(equalToConstant: Self.fingerprintSide),
            ])
        }
        fingerprint = view
        lockIcon.isHidden = view != nil
        updateDetail()
        updateBreathing()
    }

    var showsFingerprint: Bool { fingerprint != nil }
    var isEnteringPassword: Bool { !passwordField.isHidden }

    /// 校验密码期间密码框不可编辑，免得连按回车校验好几次。
    var isVerifying = false { didSet { passwordField.isEnabled = !isVerifying } }

    /// 换一块板或重新显示时回到“使用密码…”按钮，清掉输入。
    func resetPasswordEntry() {
        passwordField.stringValue = ""
        passwordField.isHidden = true
        button.isHidden = false
        isVerifying = false
    }

    /// 密码不对：清空、抖一下，焦点留在密码框里。
    func passwordRejected() {
        isVerifying = false
        passwordField.stringValue = ""
        window?.makeFirstResponder(passwordField)
        guard !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion, let layer = passwordField.layer ?? { passwordField.wantsLayer = true; return passwordField.layer }() else { return }
        let shake = CAKeyframeAnimation(keyPath: "transform.translation.x")
        shake.values = [0, -8, 8, -6, 6, -3, 3, 0]
        shake.duration = 0.35
        layer.add(shake, forKey: "shake")
    }

    override var isHidden: Bool { didSet { updateBreathing() } }

    var isBreathing: Bool { halo.animation(forKey: "breathe") != nil }

    private func updateDetail() {
        detail.stringValue = fingerprint != nil
            ? String(localized: "用 Touch ID 或输入密码查看锁定的 Pinboard。")
            : String(localized: "输入密码查看锁定的 Pinboard。")
    }

    /// 等指纹时外圈光圈缓慢呼吸；没有指纹、界面隐藏或减弱动态效果时不留动画。
    private func updateBreathing() {
        halo.removeAnimation(forKey: "breathe")
        halo.isHidden = fingerprint == nil
        disc.isHidden = fingerprint == nil
        guard fingerprint != nil, !isHidden, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else { return }
        let breathe = CABasicAnimation(keyPath: "transform.scale")
        breathe.fromValue = 0.82
        breathe.toValue = 1.0
        breathe.duration = 1.2
        breathe.autoreverses = true
        breathe.repeatCount = .infinity
        breathe.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
        halo.add(breathe, forKey: "breathe")
    }

    @objc private func passwordTapped() {
        button.isHidden = true
        passwordField.isHidden = false
        window?.makeFirstResponder(passwordField)
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        switch selector {
        case #selector(NSResponder.insertNewline(_:)):
            let password = passwordField.stringValue
            guard !password.isEmpty, !isVerifying else { return true }
            isVerifying = true
            onSubmitPassword?(password)
            return true
        case #selector(NSResponder.cancelOperation(_:)):
            // Esc 先收起密码框，回到按钮；再按一次才由面板处理。
            resetPasswordEntry()
            window?.makeFirstResponder(nil)
            return true
        default:
            return false
        }
    }

    #if DEBUG
    func debugTapPassword() { passwordTapped() }
    func debugSubmit(_ password: String) {
        passwordField.stringValue = password
        _ = control(passwordField, textView: NSTextView(), doCommandBy: #selector(NSResponder.insertNewline(_:)))
    }
    var debugPasswordIsEmpty: Bool { passwordField.stringValue.isEmpty }
    #endif
}
