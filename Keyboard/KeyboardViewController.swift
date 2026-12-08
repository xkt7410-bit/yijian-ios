import UIKit

/// 译键 键盘扩展（布局与鸿蒙版一致）：
///   ┌ 状态栏（方向 / 耗时 / 错误）        ↶原文  ⚙️ ┐
///   │            大输入框（原文 / 译文）                │
///   │ [粘贴] [读取输入框] [清空] [复制]                │
///   │ [      转 换      ] [上屏] [替换原文]             │
///   └ [🌐] [⌫ 退格] [⏎ 发送] [收起]                    ┘
/// ⚙️ 页：从剪贴板粘贴 API Key、切换模型、清除 Key。
final class KeyboardViewController: UIInputViewController {

    // MARK: - 状态

    private let client = GeminiClient()
    private var content: String = "" {
        didSet { textView.text = content; updatePlaceholder() }
    }
    private var lastSource: String = "" {
        didSet { restoreButton.isHidden = lastSource.isEmpty }
    }
    private var translating = false
    /// 同一段内容的中文版 / 阿语版（键：zh / sq），供「中⇄Shqip」即时切换
    private var versions: [String: String] = [:]
    private let lastVoiceIdKey = "last_voice_id"
    // 🎤 按住说话的状态
    private var micButton: UIButton?
    private var micHolding = false
    private var micAcked = false
    private var micWorking = false
    private var micPressedAt = Date()
    private var micPressId = 0

    // MARK: - 颜色

    private let colorPrimary = UIColor.systemBlue
    private let colorOK = UIColor.systemGreen
    private let colorError = UIColor.systemRed
    private let colorSub = UIColor.secondaryLabel
    private let colorKey = UIColor { trait in
        trait.userInterfaceStyle == .dark ? UIColor(white: 0.42, alpha: 1) : UIColor.white
    }
    private let colorKeyLight = UIColor { trait in
        trait.userInterfaceStyle == .dark ? UIColor(red: 0.16, green: 0.27, blue: 0.45, alpha: 1)
            : UIColor(red: 0.91, green: 0.94, blue: 1.0, alpha: 1)
    }

    // MARK: - 主界面控件

    private let mainStack = UIStackView()
    private let statusLabel = UILabel()
    private let restoreButton = UIButton(type: .system)
    private let gearButton = UIButton(type: .system)
    private let textView = UITextView()
    private let placeholderLabel = UILabel()
    private var translateButton: UIButton!
    private var nextKeyboardButton: UIButton!

    // MARK: - ⚙️ 设置页控件

    private let settingsStack = UIStackView()
    private let settingsInfoLabel = UILabel()
    private let settingsStatusLabel = UILabel()
    private var modelButton: UIButton!

    private var heightConstraint: NSLayoutConstraint?

    // MARK: - 生命周期

    override func viewDidLoad() {
        super.viewDidLoad()
        buildMainView()
        buildSettingsView()
        settingsStack.isHidden = true
        setStatus("粘贴或读取输入框文字后，点「转换」；按住 🎤 可语音输入", colorSub)
        // 从「译键」App 录音回来时，检查剪贴板里的语音结果
        NotificationCenter.default.addObserver(self, selector: #selector(hostWillEnterForeground),
                                               name: .NSExtensionHostWillEnterForeground, object: nil)
        setupVoiceBridge()
    }

    /// 接收后台「译键」App 发来的录音状态
    private func setupVoiceBridge() {
        let bridge = DarwinBridge.shared
        bridge.observe(VoiceBridge.recording) { [weak self] in
            self?.onRemoteRecording()
        }
        bridge.observe(VoiceBridge.done) { [weak self] in
            self?.micWorking = false
            self?.checkVoiceResult()
        }
        bridge.observe(VoiceBridge.failed) { [weak self] in
            self?.onRemoteFailed()
        }
    }

    @objc private func hostWillEnterForeground() {
        checkVoiceResult()
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        if heightConstraint == nil {
            let c = view.heightAnchor.constraint(equalToConstant: 330)
            c.priority = UILayoutPriority(999)
            c.isActive = true
            heightConstraint = c
        }
        if !hasFullAccess {
            setStatus("请先到 设置 → 通用 → 键盘 → 键盘 → 译键，打开「允许完全访问」，否则无法联网和粘贴", colorError)
        } else if !SettingsStore.load().hasApiKey {
            setStatus("还没有 API Key：点右上角 ⚙️，从剪贴板粘贴 Key", colorError)
        }
        checkVoiceResult()
    }

    override func viewWillLayoutSubviews() {
        nextKeyboardButton?.isHidden = !needsInputModeSwitchKey
        super.viewWillLayoutSubviews()
    }

    // MARK: - 构建主界面

    private func buildMainView() {
        mainStack.axis = .vertical
        mainStack.spacing = 6
        mainStack.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(mainStack)
        pin(mainStack)

        // 状态栏
        statusLabel.font = .systemFont(ofSize: 12)
        statusLabel.numberOfLines = 2
        statusLabel.adjustsFontSizeToFitWidth = true
        statusLabel.minimumScaleFactor = 0.8
        statusLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        configurePill(restoreButton, title: "↶ 原文")
        restoreButton.addTarget(self, action: #selector(restoreSource), for: .touchUpInside)
        restoreButton.isHidden = true

        configurePill(gearButton, title: "⚙️")
        gearButton.addTarget(self, action: #selector(openSettings), for: .touchUpInside)

        let topRow = UIStackView(arrangedSubviews: [statusLabel, restoreButton, gearButton])
        topRow.axis = .horizontal
        topRow.spacing = 6
        topRow.alignment = .center
        topRow.heightAnchor.constraint(equalToConstant: 32).isActive = true

        // 大输入框（键盘不能给自己打字，所以只读，可滚动和选择）
        textView.isEditable = false
        textView.isSelectable = true
        textView.font = .systemFont(ofSize: 16)
        textView.backgroundColor = colorKey
        textView.layer.cornerRadius = 12
        textView.textContainerInset = UIEdgeInsets(top: 8, left: 6, bottom: 8, right: 6)
        textView.setContentHuggingPriority(.defaultLow, for: .vertical)
        textView.setContentCompressionResistancePriority(.defaultLow, for: .vertical)

        placeholderLabel.text = "粘贴剪贴板 / 读取聊天输入框文字，然后点「转换」"
        placeholderLabel.font = .systemFont(ofSize: 14)
        placeholderLabel.textColor = .placeholderText
        placeholderLabel.numberOfLines = 2
        placeholderLabel.translatesAutoresizingMaskIntoConstraints = false
        textView.addSubview(placeholderLabel)
        NSLayoutConstraint.activate([
            placeholderLabel.topAnchor.constraint(equalTo: textView.topAnchor, constant: 8),
            placeholderLabel.leadingAnchor.constraint(equalTo: textView.leadingAnchor, constant: 11),
            placeholderLabel.widthAnchor.constraint(equalTo: textView.widthAnchor, constant: -22)
        ])

        // 第一行
        let row1 = makeRow([
            makeKey("粘贴", bg: colorKeyLight, fg: colorPrimary, action: #selector(pasteFromClipboard)),
            makeKey("读取输入框", bg: colorKeyLight, fg: colorPrimary, action: #selector(readFromHost)),
            makeKey("清空", bg: colorKey, fg: .label, action: #selector(clearContent)),
            makeKey("复制", bg: colorKey, fg: .label, action: #selector(copyToClipboard))
        ])

        // 第二行：转换占两份宽度
        translateButton = makeKey("转 换", bg: colorPrimary, fg: .white, action: #selector(translateTapped))
        translateButton.titleLabel?.font = .boldSystemFont(ofSize: 17)
        let toggleButton = makeKey("中⇄Shqip", bg: colorKeyLight, fg: colorPrimary, action: #selector(toggleLanguage))
        let commitButton = makeKey("上屏", bg: .systemGreen, fg: .white, action: #selector(commitText))
        let replaceButton = makeKey("替换原文", bg: colorKey, fg: .label, action: #selector(replaceHost))
        let row2 = makeRow([translateButton, toggleButton, commitButton, replaceButton], equal: false)
        translateButton.widthAnchor.constraint(equalTo: commitButton.widthAnchor, multiplier: 1.5).isActive = true
        toggleButton.widthAnchor.constraint(equalTo: commitButton.widthAnchor, multiplier: 1.2).isActive = true
        replaceButton.widthAnchor.constraint(equalTo: commitButton.widthAnchor, multiplier: 1.2).isActive = true

        // 第三行：🌐 是苹果强制要求的"切换键盘"键
        nextKeyboardButton = makeKey("🌐", bg: colorKey, fg: .label, action: nil)
        nextKeyboardButton.addTarget(self, action: #selector(handleInputModeList(from:with:)), for: .allTouchEvents)
        let backspace = makeKey("⌫ 退格", bg: colorKey, fg: .label, action: #selector(backspaceTapped))
        let enter = makeKey("⏎ 发送", bg: colorKey, fg: .label, action: #selector(enterTapped))
        let hide = makeKey("收起 ⌄", bg: colorKey, fg: .label, action: #selector(hideTapped))
        let mic = makeKey("🎤 按住说", bg: colorKeyLight, fg: colorPrimary, action: nil)
        mic.addTarget(self, action: #selector(micDown), for: .touchDown)
        mic.addTarget(self, action: #selector(micUp), for: [.touchUpInside, .touchUpOutside, .touchCancel])
        micButton = mic
        let row3 = makeRow([nextKeyboardButton, mic, backspace, enter, hide], equal: false)
        mic.widthAnchor.constraint(equalTo: enter.widthAnchor).isActive = true
        backspace.widthAnchor.constraint(equalTo: enter.widthAnchor).isActive = true
        hide.widthAnchor.constraint(equalTo: enter.widthAnchor).isActive = true
        nextKeyboardButton.widthAnchor.constraint(equalToConstant: 48).isActive = true

        // 退格支持长按连续删除
        let longPress = UILongPressGestureRecognizer(target: self, action: #selector(backspaceLongPress(_:)))
        backspace.addGestureRecognizer(longPress)

        for v in [topRow, textView, row1, row2, row3] as [UIView] {
            mainStack.addArrangedSubview(v)
        }
    }

    // MARK: - 构建 ⚙️ 设置页

    private func buildSettingsView() {
        settingsStack.axis = .vertical
        settingsStack.spacing = 8
        settingsStack.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(settingsStack)
        pin(settingsStack)

        let title = UILabel()
        title.text = "⚙️ 键盘设置"
        title.font = .boldSystemFont(ofSize: 16)
        let back = UIButton(type: .system)
        configurePill(back, title: "返回")
        back.addTarget(self, action: #selector(closeSettings), for: .touchUpInside)
        let header = UIStackView(arrangedSubviews: [title, back])
        header.axis = .horizontal
        header.alignment = .center
        header.heightAnchor.constraint(equalToConstant: 32).isActive = true

        settingsInfoLabel.font = .systemFont(ofSize: 13)
        settingsInfoLabel.numberOfLines = 2

        settingsStatusLabel.font = .systemFont(ofSize: 13)
        settingsStatusLabel.numberOfLines = 0
        settingsStatusLabel.setContentHuggingPriority(.defaultLow, for: .vertical)
        settingsStatusLabel.setContentCompressionResistancePriority(.defaultLow, for: .vertical)

        let help = UILabel()
        help.text = "第 1 步：在「译键」App 里点「复制 Key」（或在别处复制你的 API Key）。\n第 2 步：回到这里点「粘贴 Key」，Key 会保存在键盘里。"
        help.font = .systemFont(ofSize: 12)
        help.textColor = colorSub
        help.numberOfLines = 0

        let pasteKey = makeKey("粘贴 Key", bg: colorPrimary, fg: .white, action: #selector(pasteApiKey))
        let clearKey = makeKey("清除 Key", bg: colorKey, fg: colorError, action: #selector(clearApiKey))
        let row1 = makeRow([pasteKey, clearKey], equal: false)
        pasteKey.widthAnchor.constraint(equalTo: clearKey.widthAnchor, multiplier: 2).isActive = true

        modelButton = makeKey("模型：", bg: colorKey, fg: .label, action: #selector(cycleModel))
        modelButton.titleLabel?.font = .systemFont(ofSize: 13)
        let row2 = makeRow([modelButton])

        for v in [header, settingsInfoLabel, settingsStatusLabel, help, row1, row2] as [UIView] {
            settingsStack.addArrangedSubview(v)
        }
    }

    // MARK: - 布局工具

    private func pin(_ v: UIView) {
        NSLayoutConstraint.activate([
            v.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 8),
            v.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -8),
            v.topAnchor.constraint(equalTo: view.topAnchor, constant: 6),
            v.bottomAnchor.constraint(equalTo: view.bottomAnchor, constant: -6)
        ])
    }

    private func makeKey(_ title: String, bg: UIColor, fg: UIColor, action: Selector?) -> UIButton {
        let b = UIButton(type: .system)
        b.setTitle(title, for: .normal)
        b.setTitleColor(fg, for: .normal)
        b.titleLabel?.font = .systemFont(ofSize: 15)
        b.titleLabel?.adjustsFontSizeToFitWidth = true
        b.titleLabel?.minimumScaleFactor = 0.7
        b.backgroundColor = bg
        b.layer.cornerRadius = 10
        b.layer.shadowColor = UIColor.black.cgColor
        b.layer.shadowOpacity = 0.12
        b.layer.shadowOffset = CGSize(width: 0, height: 1)
        b.layer.shadowRadius = 0.5
        if let action = action {
            b.addTarget(self, action: action, for: .touchUpInside)
        }
        return b
    }

    private func makeRow(_ buttons: [UIButton], equal: Bool = true) -> UIStackView {
        let row = UIStackView(arrangedSubviews: buttons)
        row.axis = .horizontal
        row.spacing = 6
        row.distribution = equal ? .fillEqually : .fill
        row.heightAnchor.constraint(equalToConstant: 42).isActive = true
        return row
    }

    private func configurePill(_ b: UIButton, title: String) {
        b.setTitle(title, for: .normal)
        b.titleLabel?.font = .systemFont(ofSize: 13)
        b.setTitleColor(colorPrimary, for: .normal)
        b.backgroundColor = colorKeyLight
        b.layer.cornerRadius = 13
        b.contentEdgeInsets = UIEdgeInsets(top: 4, left: 10, bottom: 4, right: 10)
        b.setContentHuggingPriority(.required, for: .horizontal)
        b.setContentCompressionResistancePriority(.required, for: .horizontal)
    }

    private func setStatus(_ text: String, _ color: UIColor) {
        statusLabel.text = text
        statusLabel.textColor = color
    }

    private func updatePlaceholder() {
        placeholderLabel.isHidden = !content.isEmpty
    }

    // MARK: - 主界面动作

    @objc private func translateTapped() {
        Task { await doTranslate() }
    }

    private func doTranslate() async {
        if translating {
            return
        }
        let source = content.trimmed
        if source.isEmpty {
            setStatus("输入框是空的：先粘贴或读取文字", colorError)
            return
        }
        if !hasFullAccess {
            setStatus("没有联网权限：请到 设置 → 通用 → 键盘 → 键盘 → 译键，打开「允许完全访问」", colorError)
            return
        }
        let settings = SettingsStore.load()
        translating = true
        translateButton.setTitle("翻译中…", for: .normal)
        translateButton.isEnabled = false
        translateButton.alpha = 0.6
        setStatus("翻译中…", colorPrimary)
        defer {
            translating = false
            translateButton.setTitle("转 换", for: .normal)
            translateButton.isEnabled = true
            translateButton.alpha = 1
        }
        do {
            let result = try await client.translateText(source, apiKey: settings.apiKey, modelName: settings.modelName)
            lastSource = source
            content = result.translatedText
            var v: [String: String] = [:]
            if result.targetLang == LangCode.albanian {
                v[LangCode.chinese] = source
                v[LangCode.albanian] = result.translatedText
            } else {
                v[LangCode.chinese] = result.translatedText
                if result.sourceLang == LangCode.albanian {
                    v[LangCode.albanian] = source
                }
            }
            versions = v
            let seconds = String(format: "%.1f", Double(result.durationMs) / 1000)
            setStatus("✓ \(result.directionLabel) · \(seconds)s · \(result.modelName)", colorOK)
        } catch let e as TranslationError {
            var message = e.message
            if e.httpCode > 0 {
                message += " [HTTP \(e.httpCode)]"
            }
            message += "\n（\(settings.summary)）"
            setStatus(message, colorError)
        } catch {
            setStatus("翻译失败：\(error.localizedDescription)", colorError)
        }
    }

    // MARK: - 中⇄Shqip 切换

    /// 在同一段内容的中文版和阿语版之间切换；没有现成的另一版本时，按规则翻译一次补齐
    @objc private func toggleLanguage() {
        let current = content.trimmed
        if current.isEmpty {
            setStatus("输入框是空的：先粘贴、读取或语音输入", colorError)
            return
        }
        if let zh = versions[LangCode.chinese], let sq = versions[LangCode.albanian] {
            if current == zh.trimmed {
                showVersion(sq, label: "Shqip（阿尔巴尼亚语）")
                return
            }
            if current == sq.trimmed {
                showVersion(zh, label: "中文")
                return
            }
        }
        // 内容被改过 / 只有一种版本：中文→阿语，阿语/英语→中文
        Task { await doTranslate() }
    }

    private func showVersion(_ text: String, label: String) {
        content = text
        lastSource = ""
        setStatus("当前显示：\(label)。再按「中⇄Shqip」切回", colorOK)
    }

    // MARK: - 🎤 语音
    // 苹果不允许键盘使用麦克风，所以由后台的「译键」App 录音（百度/搜狗输入法同款思路）：
    // 按下 → 通知 App 开始录；松开 → 通知 App 结束并识别；App 把结果放进剪贴板后通知键盘。
    // 如果 0.7 秒内 App 没回应（后台语音没开），就跳到 App 开启，并在 App 里录这一段。

    @objc private func micDown() {
        if !hasFullAccess {
            setStatus("语音需要先打开「允许完全访问」：设置 → 通用 → 键盘 → 键盘 → 译键", colorError)
            return
        }
        if micWorking {
            setStatus("上一段还在识别中，请稍等…", colorPrimary)
            return
        }
        micHolding = true
        micAcked = false
        micPressedAt = Date()
        micPressId += 1
        let pressId = micPressId
        micButton?.backgroundColor = UIColor.systemRed
        micButton?.setTitleColor(.white, for: .normal)
        setStatus("正在连接语音…", colorPrimary)
        DarwinBridge.shared.post(VoiceBridge.start)
        Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 700_000_000)
            self?.checkMicAck(pressId)
        }
    }

    @objc private func micUp() {
        resetMicButton()
        if !micHolding {
            return
        }
        micHolding = false
        if !micAcked {
            // 还没连上：等 checkMicAck 决定是否跳转
            return
        }
        if Date().timeIntervalSince(micPressedAt) < 0.6 {
            DarwinBridge.shared.post(VoiceBridge.cancel)
            setStatus("请按住 🎤 说话，说完再松开", colorSub)
            return
        }
        DarwinBridge.shared.post(VoiceBridge.stop)
        micWorking = true
        setStatus("识别翻译中…", colorPrimary)
        let pressId = micPressId
        Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 75_000_000_000)
            guard let self = self, self.micWorking, self.micPressId == pressId else {
                return
            }
            self.micWorking = false
            self.setStatus("等待语音结果超时：可能「译键」被系统关闭了，请再按住 🎤 试一次", self.colorError)
        }
    }

    private func resetMicButton() {
        micButton?.backgroundColor = colorKeyLight
        micButton?.setTitleColor(colorPrimary, for: .normal)
    }

    /// App 已开始录音
    private func onRemoteRecording() {
        micAcked = true
        if micHolding {
            setStatus("🔴 正在录音…说完松开（最长 60 秒）", colorError)
        } else {
            // 用户已经松手了：这一段太短，取消
            DarwinBridge.shared.post(VoiceBridge.cancel)
            setStatus("请按住 🎤 说话，说完再松开", colorSub)
        }
    }

    private func onRemoteFailed() {
        micWorking = false
        var text = "语音识别失败，请重试"
        if hasFullAccess, let data = UIPasteboard.general.data(forPasteboardType: VoiceTransfer.errorType),
           let message = String(data: data, encoding: .utf8), !message.isEmpty {
            text = message
        }
        setStatus("🎤 \(text)", colorError)
    }

    /// 0.7 秒内没收到 App 回应：后台语音没开 → 跳到 App 开启并录音
    private func checkMicAck(_ pressId: Int) {
        if micAcked || pressId != micPressId {
            return
        }
        micHolding = false
        resetMicButton()
        guard let url = URL(string: "yijian://voice") else {
            return
        }
        if openMainApp(url) {
            setStatus("正在打开「译键」开启后台语音：说完点「结束」，再点左上角「◀」返回。之后就能直接按住 🎤 说话了", colorPrimary)
        } else {
            setStatus("请手动打开「译键」App →「🎤 语音翻译」→ 开启后台语音，之后回来按住 🎤 说话", colorError)
        }
    }

    /// 键盘扩展没有 openURL 接口：沿响应链找到宿主的 UIApplication，
    /// 再通过 Objective-C 运行时调用 openURL:options:completionHandler:（编译期不直接引用受限 API）
    private func openMainApp(_ url: URL) -> Bool {
        let selector = NSSelectorFromString("openURL:options:completionHandler:")
        typealias OpenURLFunction = @convention(c) (AnyObject, Selector, NSURL, NSDictionary, AnyObject?) -> Void
        var responder: UIResponder? = self
        while let r = responder {
            if r is UIApplication && r.responds(to: selector) {
                guard let imp = r.method(for: selector) else {
                    return false
                }
                let function = unsafeBitCast(imp, to: OpenURLFunction.self)
                function(r, selector, url as NSURL, NSDictionary(), nil)
                return true
            }
            responder = r.next
        }
        return false
    }

    /// 读取「译键」App 放进剪贴板的语音结果（只读一次、10 分钟内有效）
    private func checkVoiceResult() {
        if !hasFullAccess {
            return
        }
        let board = UIPasteboard.general
        guard board.contains(pasteboardTypes: [VoiceTransfer.pasteboardType]),
              let data = board.data(forPasteboardType: VoiceTransfer.pasteboardType),
              let payload = VoiceTransfer.decode(data) else {
            return
        }
        let defaults = UserDefaults.standard
        if defaults.string(forKey: lastVoiceIdKey) == payload.id {
            return
        }
        if Date().timeIntervalSince1970 - payload.timestamp > VoiceTransfer.maxAgeSeconds {
            return
        }
        defaults.set(payload.id, forKey: lastVoiceIdKey)
        content = payload.chinese
        lastSource = ""
        var v: [String: String] = [LangCode.chinese: payload.chinese]
        if !payload.albanian.isEmpty {
            v[LangCode.albanian] = payload.albanian
        }
        versions = v
        let heard = payload.sourceLang == LangCode.albanian ? "阿尔巴尼亚语" :
            (payload.sourceLang == LangCode.chinese ? "中文" : "外语")
        setStatus("🎤 听到\(heard)，已转成中文。按「中⇄Shqip」可切到阿语", colorOK)
    }

    @objc private func pasteFromClipboard() {
        if !hasFullAccess {
            setStatus("读取剪贴板需要打开「允许完全访问」", colorError)
            return
        }
        let text = UIPasteboard.general.string ?? ""
        if text.isEmpty {
            setStatus("剪贴板里没有文字", colorError)
            return
        }
        content = text
        lastSource = ""
        setStatus("已粘贴 \(text.count) 个字符", colorSub)
    }

    @objc private func readFromHost() {
        let text = hostText()
        if text.isEmpty {
            setStatus("聊天输入框里没有文字（或该 App 不允许读取）", colorError)
            return
        }
        content = text
        lastSource = ""
        setStatus("已读取输入框 \(text.count) 个字符（iOS 只能读到光标附近的一部分）", colorSub)
    }

    /// 光标前 + 光标后（iOS 只提供光标附近的一段，长文本可能读不全）
    private func hostText() -> String {
        let before = textDocumentProxy.documentContextBeforeInput ?? ""
        let after = textDocumentProxy.documentContextAfterInput ?? ""
        return before + after
    }

    @objc private func clearContent() {
        content = ""
        lastSource = ""
        setStatus("已清空", colorSub)
    }

    @objc private func copyToClipboard() {
        if content.isEmpty {
            setStatus("没有可复制的内容", colorError)
            return
        }
        if !hasFullAccess {
            setStatus("写入剪贴板需要打开「允许完全访问」", colorError)
            return
        }
        UIPasteboard.general.string = content
        setStatus("已复制到剪贴板", colorOK)
    }

    @objc private func commitText() {
        if content.isEmpty {
            setStatus("没有可上屏的内容", colorError)
            return
        }
        textDocumentProxy.insertText(content)
        setStatus("已填入输入框", colorOK)
    }

    /// 用大输入框内容替换聊天框里光标前后的文字
    @objc private func replaceHost() {
        let before = textDocumentProxy.documentContextBeforeInput ?? ""
        let after = textDocumentProxy.documentContextAfterInput ?? ""
        if !after.isEmpty {
            textDocumentProxy.adjustTextPosition(byCharacterOffset: after.count)
        }
        let total = before.count + after.count
        if total > 0 {
            for _ in 0..<total {
                textDocumentProxy.deleteBackward()
            }
        }
        if !content.isEmpty {
            textDocumentProxy.insertText(content)
        }
        setStatus("已替换输入框原有内容", colorOK)
    }

    @objc private func backspaceTapped() {
        textDocumentProxy.deleteBackward()
    }

    private var backspaceTimer: Timer?

    @objc private func backspaceLongPress(_ g: UILongPressGestureRecognizer) {
        switch g.state {
        case .began:
            backspaceTimer?.invalidate()
            backspaceTimer = Timer.scheduledTimer(timeInterval: 0.08, target: self,
                                                  selector: #selector(backspaceTapped), userInfo: nil, repeats: true)
        case .ended, .cancelled, .failed:
            backspaceTimer?.invalidate()
            backspaceTimer = nil
        default:
            break
        }
    }

    @objc private func enterTapped() {
        textDocumentProxy.insertText("\n")
    }

    @objc private func hideTapped() {
        dismissKeyboard()
    }

    @objc private func restoreSource() {
        if lastSource.isEmpty {
            return
        }
        content = lastSource
        lastSource = ""
        setStatus("已还原原文", colorSub)
    }

    // MARK: - ⚙️ 设置页动作

    @objc private func openSettings() {
        mainStack.isHidden = true
        settingsStack.isHidden = false
        refreshSettingsInfo()
        if hasFullAccess {
            setSettingsStatus("如果还没有 Key：先复制 API Key，再点「粘贴 Key」", colorSub)
        } else {
            setSettingsStatus("⚠️ 还没有打开「允许完全访问」：键盘无法联网，也读不了剪贴板。\n请到 设置 → 通用 → 键盘 → 键盘 → 译键 打开。", colorError)
        }
    }

    @objc private func closeSettings() {
        settingsStack.isHidden = true
        mainStack.isHidden = false
        let s = SettingsStore.load()
        if s.hasApiKey {
            setStatus("\(s.summary)。粘贴或读取文字后点「转换」", colorSub)
        }
    }

    private func refreshSettingsInfo() {
        let s = SettingsStore.load()
        settingsInfoLabel.text = "当前：\(s.summary)"
        modelButton.setTitle("模型：\(s.modelName)（点击切换）", for: .normal)
    }

    private func setSettingsStatus(_ text: String, _ color: UIColor) {
        settingsStatusLabel.text = text
        settingsStatusLabel.textColor = color
    }

    @objc private func pasteApiKey() {
        if !hasFullAccess {
            setSettingsStatus("读取剪贴板需要先打开「允许完全访问」", colorError)
            return
        }
        let text = (UIPasteboard.general.string ?? "").trimmed
        if text.isEmpty {
            setSettingsStatus("剪贴板里没有文字，请先复制 API Key", colorError)
            return
        }
        if !SettingsStore.looksLikeApiKey(text) {
            setSettingsStatus("剪贴板内容不像 API Key（\(text.count) 个字符），请重新复制", colorError)
            return
        }
        SettingsStore.saveApiKey(text)
        // 保存后清空剪贴板，避免 Key 留在剪贴板里
        UIPasteboard.general.string = ""
        refreshSettingsInfo()
        setSettingsStatus("✓ 已保存到键盘（\(text.count) 位），剪贴板已清空。点「返回」就可以翻译了", colorOK)
    }

    @objc private func clearApiKey() {
        SettingsStore.clearApiKey()
        refreshSettingsInfo()
        setSettingsStatus("已清除键盘里保存的 Key", colorSub)
    }

    @objc private func cycleModel() {
        let current = SettingsStore.load().modelName
        let list = ModelConfig.recommended
        let index = list.firstIndex(of: current) ?? -1
        let next = list[(index + 1) % list.count]
        SettingsStore.saveModel(next)
        refreshSettingsInfo()
        setSettingsStatus("已切换模型为 \(next)", colorSub)
    }
}
