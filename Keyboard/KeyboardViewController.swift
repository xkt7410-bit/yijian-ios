import UIKit

/// 译键 键盘扩展：
///   ┌ [⚙️]          [↶原文] [清空聊天框] [⌫ 退格] ┐
///   │ 状态栏（方向 / 耗时 / 错误）                  │
///   │       大输入框（只读，内容长时可上下滑动）      │
///   │ [  中文→阿语  ]   [  中文→英语  ]             │
///   │ [             翻译              ]             │
///   └ [🌐] [清空] [中⇄外] [   发送   ] [收起]       ┘
/// 中文→阿语 / 中文→英语：读取聊天框 → 翻译 → 直接替换聊天框里的原文。
/// 翻译：读取剪贴板（阿语 / 英语）→ 译成中文，只显示在大输入框里，不动聊天框。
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
    /// 同一段内容的各语言版本（键：zh / sq / en），供「中⇄外」即时切换
    private var versions: [String: String] = [:]
    /// 最近一次选择的外语（sq / en）
    private var lastForeign = LangCode.albanian
    private let lastVoiceIdKey = "last_voice_id"
    /// 最近一次替换聊天框：原文 / 填进去的译文（供「↶原文」把聊天框换回来）
    private var hostOriginal = ""
    private var hostReplacement = ""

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
    private let backspaceButton = UIButton(type: .system)
    private let clearHostButton = UIButton(type: .system)
    private let textView = UITextView()
    private let placeholderLabel = UILabel()
    private var translateButtons: [UIButton] = []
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
        setStatus("在聊天框打中文 → 点「中文→阿语 / 中文→英语」；看外语消息 → 复制后点「翻译」", colorSub)
        // 从「译键」App 的语音翻译回来时，检查剪贴板里的语音结果
        NotificationCenter.default.addObserver(self, selector: #selector(hostWillEnterForeground),
                                               name: .NSExtensionHostWillEnterForeground, object: nil)
    }

    @objc private func hostWillEnterForeground() {
        checkVoiceResult()
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        if heightConstraint == nil {
            let c = view.heightAnchor.constraint(equalToConstant: 350)
            c.priority = UILayoutPriority(999)
            c.isActive = true
            heightConstraint = c
        }
        if !hasFullAccess {
            setStatus("请先到 设置 → 通用 → 键盘 → 键盘 → YiJian，打开「允许完全访问」，否则无法联网", colorError)
        } else if !SettingsStore.load().hasApiKey {
            setStatus("还没有 API Key：点左上角 ⚙️，从剪贴板粘贴 Key", colorError)
        }
        checkVoiceResult()
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        resumePendingClipboard()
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

        // 顶部一行：左上角 ⚙️；右边 ↶原文、清空聊天框、⌫ 退格
        configurePill(gearButton, title: "⚙️")
        gearButton.addTarget(self, action: #selector(openSettings), for: .touchUpInside)

        configurePill(restoreButton, title: "↶ 原文")
        restoreButton.addTarget(self, action: #selector(restoreSource), for: .touchUpInside)
        restoreButton.isHidden = true

        configurePill(clearHostButton, title: "清空聊天框")
        clearHostButton.setTitleColor(colorError, for: .normal)
        clearHostButton.backgroundColor = colorKey
        clearHostButton.addTarget(self, action: #selector(clearHostText), for: .touchUpInside)

        configurePill(backspaceButton, title: "⌫ 退格")
        backspaceButton.titleLabel?.font = .systemFont(ofSize: 15)
        backspaceButton.setTitleColor(.label, for: .normal)
        backspaceButton.backgroundColor = colorKey
        backspaceButton.addTarget(self, action: #selector(backspaceTapped), for: .touchUpInside)
        // 退格支持长按连续删除
        let longPress = UILongPressGestureRecognizer(target: self, action: #selector(backspaceLongPress(_:)))
        longPress.minimumPressDuration = 0.3
        backspaceButton.addGestureRecognizer(longPress)

        let spacer = UIView()
        spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
        spacer.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        let topRow = UIStackView(arrangedSubviews: [gearButton, spacer, restoreButton, clearHostButton, backspaceButton])
        topRow.axis = .horizontal
        topRow.spacing = 6
        topRow.alignment = .fill
        topRow.heightAnchor.constraint(equalToConstant: 34).isActive = true

        // 状态栏单独一行
        statusLabel.font = .systemFont(ofSize: 12)
        statusLabel.numberOfLines = 2
        statusLabel.adjustsFontSizeToFitWidth = true
        statusLabel.minimumScaleFactor = 0.8
        statusLabel.heightAnchor.constraint(equalToConstant: 30).isActive = true

        // 大输入框（iOS 键盘里的输入框无法接收任何键盘输入，所以只读，可滚动和长按选择）
        textView.isEditable = false
        textView.isSelectable = true
        textView.isScrollEnabled = true
        textView.alwaysBounceVertical = true
        textView.showsVerticalScrollIndicator = true
        textView.font = .systemFont(ofSize: 16)
        textView.backgroundColor = colorKey
        textView.layer.cornerRadius = 12
        textView.textContainerInset = UIEdgeInsets(top: 8, left: 6, bottom: 8, right: 6)
        textView.setContentHuggingPriority(.defaultLow, for: .vertical)
        textView.setContentCompressionResistancePriority(.defaultLow, for: .vertical)

        placeholderLabel.text = "译文会显示在这里，内容长时可上下滑动"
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

        // 第一行：读取聊天框 → 翻译 → 替换原文
        let toSq = makeKey("中文→阿语", bg: colorPrimary, fg: .white, action: #selector(replaceAlbanian))
        let toEn = makeKey("中文→英语", bg: colorPrimary, fg: .white, action: #selector(replaceEnglish))
        toSq.titleLabel?.font = .boldSystemFont(ofSize: 16)
        toEn.titleLabel?.font = .boldSystemFont(ofSize: 16)
        let row1 = makeRow([toSq, toEn])

        // 第二行：读取剪贴板里的外语 → 译成中文，只显示
        let toZh = makeKey("翻译", bg: colorKeyLight, fg: colorPrimary, action: #selector(translateClipboard))
        toZh.titleLabel?.font = .boldSystemFont(ofSize: 16)
        let row2 = makeRow([toZh])
        translateButtons = [toSq, toEn, toZh]

        // 第三行：🌐 是苹果强制要求的"切换键盘"键
        nextKeyboardButton = makeKey("🌐", bg: colorKey, fg: .label, action: nil)
        nextKeyboardButton.addTarget(self, action: #selector(handleInputModeList(from:with:)), for: .allTouchEvents)
        let clear = makeKey("清空", bg: colorKey, fg: .label, action: #selector(clearContent))
        let toggle = makeKey("中⇄外", bg: colorKeyLight, fg: colorPrimary, action: #selector(toggleLanguage))
        let send = makeKey("发送", bg: .systemGreen, fg: .white, action: #selector(sendTapped))
        send.titleLabel?.font = .boldSystemFont(ofSize: 16)
        let hide = makeKey("收起 ⌄", bg: colorKey, fg: .label, action: #selector(hideTapped))
        let row3 = makeRow([nextKeyboardButton, clear, toggle, send, hide], equal: false)
        nextKeyboardButton.widthAnchor.constraint(equalToConstant: 44).isActive = true
        toggle.widthAnchor.constraint(equalTo: clear.widthAnchor).isActive = true
        hide.widthAnchor.constraint(equalTo: clear.widthAnchor).isActive = true
        send.widthAnchor.constraint(equalTo: clear.widthAnchor, multiplier: 2).isActive = true

        for v in [topRow, statusLabel, textView, row1, row2, row3] as [UIView] {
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
        b.titleLabel?.minimumScaleFactor = 0.6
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
        row.heightAnchor.constraint(equalToConstant: 44).isActive = true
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

    private static func isMostlyChinese(_ text: String) -> Bool {
        return LanguageDetector.decideTarget(text) == LangCode.albanian
    }

    // MARK: - 翻译

    @objc private func replaceAlbanian() {
        readTranslateReplace(foreign: LangCode.albanian)
    }

    @objc private func replaceEnglish() {
        readTranslateReplace(foreign: LangCode.english)
    }

    /// 一键：读取聊天框里的中文 → 译成 foreign（阿语 / 英语）→ 替换聊天框里的原文。
    /// 聊天框里还是上一次替换进去的译文时，改用当时的原中文重新翻译（阿语 ⇄ 英语 来回切换）。
    private func readTranslateReplace(foreign: String) {
        if translating || clearing {
            return
        }
        // 读全文要移动光标，需要一点时间；期间锁住其他按键
        clearing = true
        setTranslateButtonsEnabled(false)
        setStatus("正在读取聊天框全文…", colorPrimary)
        Task {
            let read = await hostEditor.readAll()
            clearing = false
            setTranslateButtonsEnabled(true)
            await translateAndReplace(read, foreign: foreign)
        }
    }

    private func translateAndReplace(_ read: HostTextEditor.ReadResult, foreign: String) async {
        let text = read.text
        if text.trimmed.isEmpty {
            setStatus("聊天框里没有文字：先用其他键盘打中文，再切回译键点「中文→\(foreignShortName(foreign))」", colorError)
            return
        }
        var original = text
        if isLastReplacement(text) {
            original = hostOriginal
        } else if !KeyboardViewController.isMostlyChinese(text) {
            setStatus("聊天框里不是中文，没有替换。看外语消息请复制后点「翻译」", colorError)
            return
        }
        content = original
        lastSource = ""
        let snapshot = hostText()
        guard let translated = await doTranslate(foreign: foreign) else {
            return
        }
        if !read.complete {
            setStatus("没能读到聊天框全文，所以没有替换。大框里只是读到的那部分的译文", colorError)
            return
        }
        // 翻译期间聊天框被改动过（比如切了聊天），就不替换，避免填错地方
        if hostText() != snapshot {
            setStatus("聊天框内容已经变了，没有替换。译文在大输入框里", colorError)
            return
        }
        clearing = true
        setTranslateButtonsEnabled(false)
        setStatus("正在替换聊天框…", colorPrimary)
        let replaced = await replaceHostText(with: translated, expected: text)
        clearing = false
        setTranslateButtonsEnabled(true)
        if !replaced {
            setStatus("聊天框没能删干净，所以没有填入译文。译文在大框里，可长按复制；点「↶ 原文」看原文", colorError)
            return
        }
        hostOriginal = original
        hostReplacement = translated
        restoreButton.isHidden = false
        setStatus("✓ 已替换成\(foreignShortName(foreign))。确认无误后点 App 的发送箭头；不满意点「↶ 原文」", colorOK)
    }

    /// 聊天框里是否还是上一次替换进去的译文（分段处的空白可能有出入，比较时忽略）
    private func isLastReplacement(_ text: String) -> Bool {
        func squash(_ t: String) -> String {
            return t.filter { !$0.isWhitespace }
        }
        return !hostOriginal.isEmpty && squash(text) == squash(hostReplacement)
    }

    // MARK: - 翻译剪贴板

    /// 剪贴板翻译的待办记录：系统弹出「允许粘贴」时键盘可能被收起甚至重建，
    /// 记下来，等键盘重新出现后自动接着读，不用再点一次「翻译」。
    private let clipboardPendingKey = "clipboard_pending_since"
    private let clipboardAttemptsKey = "clipboard_pending_attempts"
    private let clipboardPendingSeconds: TimeInterval = 60
    /// 点一次「翻译」最多读几次剪贴板（用户选了「不允许」时，避免反复弹窗）
    private let clipboardMaxAttempts = 2
    private var readingClipboard = false

    /// 一键：读取剪贴板 → 译成中文，显示在大输入框（不动聊天框）
    @objc private func translateClipboard() {
        if translating || clearing || readingClipboard {
            return
        }
        if !hasFullAccess {
            setStatus("读取剪贴板和联网需要权限：请到 设置 → 通用 → 键盘 → 键盘 → YiJian，打开「允许完全访问」", colorError)
            return
        }
        // 只判断有没有文字，不会触发系统的粘贴询问
        if !UIPasteboard.general.hasStrings {
            setStatus("剪贴板里没有文字：先复制对方的消息，再点「翻译」", colorError)
            return
        }
        let defaults = UserDefaults.standard
        defaults.set(Date().timeIntervalSince1970, forKey: clipboardPendingKey)
        defaults.set(0, forKey: clipboardAttemptsKey)
        readClipboardAndTranslate()
    }

    /// 键盘重新出现时，接着做被「允许粘贴」弹窗打断的翻译
    private func resumePendingClipboard() {
        let defaults = UserDefaults.standard
        let since = defaults.double(forKey: clipboardPendingKey)
        if since <= 0 || readingClipboard {
            return
        }
        let age = Date().timeIntervalSince1970 - since
        if age < 0 || age > clipboardPendingSeconds || !hasFullAccess || translating || clearing
            || defaults.integer(forKey: clipboardAttemptsKey) >= clipboardMaxAttempts {
            finishPendingClipboard()
            return
        }
        readClipboardAndTranslate()
    }

    private func finishPendingClipboard() {
        UserDefaults.standard.removeObject(forKey: clipboardPendingKey)
        UserDefaults.standard.removeObject(forKey: clipboardAttemptsKey)
    }

    private func readClipboardAndTranslate() {
        readingClipboard = true
        setTranslateButtonsEnabled(false)
        setStatus("正在读取剪贴板…如果弹出询问，请点「允许粘贴」，会自动翻译", colorPrimary)
        Task {
            let defaults = UserDefaults.standard
            var text = ""
            while text.isEmpty && defaults.integer(forKey: clipboardAttemptsKey) < clipboardMaxAttempts {
                let attempts = defaults.integer(forKey: clipboardAttemptsKey)
                if attempts > 0 {
                    // 刚点完「允许」时系统可能仍返回空，稍等再自动读一次
                    try? await Task.sleep(nanoseconds: 400_000_000)
                }
                defaults.set(attempts + 1, forKey: clipboardAttemptsKey)
                text = await KeyboardViewController.readClipboardText().trimmed
                if view.window == nil {
                    break
                }
            }
            readingClipboard = false
            setTranslateButtonsEnabled(!translating)
            // 等待授权期间键盘被收起：保留待办，重新出现时由 viewDidAppear 接着做
            if view.window == nil {
                if !text.isEmpty {
                    // 已经读到内容说明已授权，重新出现时至少还能再读一次
                    defaults.set(clipboardMaxAttempts - 1, forKey: clipboardAttemptsKey)
                }
                return
            }
            finishPendingClipboard()
            if translating || clearing {
                return
            }
            await translateClipboardText(text)
        }
    }

    /// 在后台线程读取：系统询问「允许粘贴」时，这个调用会一直等到用户选择为止，不能卡住键盘界面
    nonisolated private static func readClipboardText() async -> String {
        return await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                continuation.resume(returning: UIPasteboard.general.string ?? "")
            }
        }
    }

    private func translateClipboardText(_ text: String) async {
        if text.isEmpty {
            setStatus("没有读到剪贴板。想不再询问：设置 → App → YiJian → 从其他 App 粘贴 → 选「允许」", colorError)
            return
        }
        // 防止把刚复制的 API Key 当成消息发出去
        if text.hasPrefix("AIza") || text == SettingsStore.load().apiKey {
            setStatus("剪贴板里是 API Key，没有翻译。请先复制对方的消息", colorError)
            return
        }
        if KeyboardViewController.isMostlyChinese(text) {
            setStatus("剪贴板里是中文，不用翻译。请先复制对方的阿语 / 英语消息", colorError)
            return
        }
        content = text
        lastSource = ""
        _ = await doTranslate(foreign: lastForeign)
        textView.setContentOffset(.zero, animated: false)
    }

    private func foreignShortName(_ code: String) -> String {
        return code == LangCode.english ? "英语" : "阿语"
    }

    /// 翻译大输入框里的内容：中文 → foreign（sq / en）；阿尔巴尼亚语 / 英语 → 中文。
    /// 成功时返回译文，失败返回 nil（错误已显示在状态栏）。
    @discardableResult
    private func doTranslate(foreign: String) async -> String? {
        if translating {
            return nil
        }
        let source = content.trimmed
        if source.isEmpty {
            setStatus("大输入框是空的", colorError)
            return nil
        }
        if !hasFullAccess {
            setStatus("没有联网权限：请到 设置 → 通用 → 键盘 → 键盘 → YiJian，打开「允许完全访问」", colorError)
            return nil
        }
        // 已经有现成的版本就直接显示，不重复请求
        if let zh = versions[LangCode.chinese], zh.trimmed == source,
           let ready = versions[foreign], !ready.isEmpty {
            lastForeign = foreign
            lastSource = source
            showVersion(ready, label: LangCode.label(foreign))
            return ready
        }
        let settings = SettingsStore.load()
        translating = true
        setTranslateButtonsEnabled(false)
        setStatus("翻译中…", colorPrimary)
        defer {
            translating = false
            setTranslateButtonsEnabled(true)
        }
        do {
            let result = try await client.translateText(source, apiKey: settings.apiKey,
                                                        modelName: settings.modelName, foreignTarget: foreign)
            lastSource = source
            content = result.translatedText
            var v: [String: String] = [:]
            if result.targetLang == LangCode.chinese {
                v[LangCode.chinese] = result.translatedText
                if result.sourceLang == LangCode.albanian || result.sourceLang == LangCode.english {
                    v[result.sourceLang] = source
                    lastForeign = result.sourceLang
                }
            } else {
                // 同一段中文再译成另一种外语时，保留之前的版本
                if let zh = versions[LangCode.chinese], zh.trimmed == source {
                    v = versions
                }
                v[LangCode.chinese] = source
                v[result.targetLang] = result.translatedText
                lastForeign = result.targetLang
            }
            versions = v
            let seconds = String(format: "%.1f", Double(result.durationMs) / 1000)
            setStatus("✓ \(result.directionLabel) · \(seconds)s · \(result.modelName)", colorOK)
            return result.translatedText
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
        return nil
    }

    private func setTranslateButtonsEnabled(_ enabled: Bool) {
        for b in translateButtons {
            b.isEnabled = enabled
            b.alpha = enabled ? 1 : 0.5
        }
    }

    // MARK: - 中⇄外 切换

    /// 在同一段内容的中文版和外语版（阿语 / 英语）之间切换；没有现成的另一版本时，翻译一次补齐
    @objc private func toggleLanguage() {
        let current = content.trimmed
        if current.isEmpty {
            setStatus("大输入框是空的：先点「中文→阿语 / 中文→英语」或「翻译」", colorError)
            return
        }
        var foreignKey = lastForeign
        if versions[foreignKey] == nil {
            foreignKey = versions[LangCode.albanian] != nil ? LangCode.albanian : LangCode.english
        }
        if let zh = versions[LangCode.chinese], let foreignText = versions[foreignKey] {
            if current == zh.trimmed {
                showVersion(foreignText, label: LangCode.label(foreignKey))
                return
            }
            if current == foreignText.trimmed {
                showVersion(zh, label: "中文")
                return
            }
        }
        // 内容没有现成的另一版本：中文→最近用的外语，阿语/英语→中文
        Task { await doTranslate(foreign: lastForeign) }
    }

    private func showVersion(_ text: String, label: String) {
        content = text
        lastSource = ""
        setStatus("当前显示：\(label)。按「中⇄外」可切换", colorOK)
    }

    // MARK: - 发送 / 聊天框操作

    /// 键盘没有办法按 App 的发送按钮，只能输入一个"回车"：
    /// 回车键声明为「发送」的 App（如微信）会发出去；其余 App 不输入，避免多出空行。
    @objc private func sendTapped() {
        if clearing {
            return
        }
        if textDocumentProxy.returnKeyType == .send {
            textDocumentProxy.insertText("\n")
            setStatus("已按回车发送。如果只是换行了，说明这个 App 不支持键盘发送，请点 App 的发送箭头", colorOK)
        } else {
            setStatus("这个 App 的回车不是「发送」，键盘没法替你发送，请点 App 自己的发送箭头", colorSub)
        }
    }

    /// 正在读取或改写聊天框（期间光标会移动，不响应其他会动聊天框的按键）
    private var clearing = false
    private lazy var hostEditor = HostTextEditor(ProxyDocument(self))

    /// 清空聊天框里的全部文字
    @objc private func clearHostText() {
        if clearing {
            return
        }
        if hostText().isEmpty && !textDocumentProxy.hasText {
            setStatus("聊天框已经是空的", colorSub)
            return
        }
        clearing = true
        setStatus("正在清空聊天框…", colorSub)
        Task {
            let cleared = await hostEditor.clearAll()
            clearing = false
            hostOriginal = ""
            hostReplacement = ""
            setStatus(cleared && hostText().isEmpty ? "✓ 已清空聊天框" : "聊天框可能还有剩余，请再点一次「清空聊天框」", colorSub)
        }
    }

    /// 清空聊天框，确认删干净后再填入 text；没删干净就不填，避免新旧文字混在一起
    private func replaceHostText(with text: String, expected: String) async -> Bool {
        guard await hostEditor.clearAll(expected: expected) else {
            return false
        }
        if !text.isEmpty {
            textDocumentProxy.insertText(text)
        }
        return true
    }

    /// 光标附近能看到的一段（不是全文；要全文用 hostEditor.readAll()）
    private func hostText() -> String {
        let before = textDocumentProxy.documentContextBeforeInput ?? ""
        let after = textDocumentProxy.documentContextAfterInput ?? ""
        return before + after
    }

    // MARK: - 其他按键

    @objc private func clearContent() {
        content = ""
        lastSource = ""
        versions = [:]
        setStatus("已清空", colorSub)
    }

    @objc private func backspaceTapped() {
        if clearing {
            return
        }
        textDocumentProxy.deleteBackward()
    }

    private var backspaceTimer: Timer?
    private var backspaceTicks = 0

    /// 长按退格：每 0.04 秒删一次；按住超过约 1 秒后每次删 3 个字，超过 2 秒每次删 6 个字
    @objc private func backspaceRepeat() {
        if clearing {
            return
        }
        backspaceTicks += 1
        let count = backspaceTicks > 50 ? 6 : (backspaceTicks > 25 ? 3 : 1)
        for _ in 0..<count {
            textDocumentProxy.deleteBackward()
        }
    }

    @objc private func backspaceLongPress(_ g: UILongPressGestureRecognizer) {
        switch g.state {
        case .began:
            backspaceTimer?.invalidate()
            backspaceTicks = 0
            backspaceTimer = Timer.scheduledTimer(timeInterval: 0.04, target: self,
                                                  selector: #selector(backspaceRepeat), userInfo: nil, repeats: true)
        case .ended, .cancelled, .failed:
            backspaceTimer?.invalidate()
            backspaceTimer = nil
        default:
            break
        }
    }

    @objc private func hideTapped() {
        dismissKeyboard()
    }

    @objc private func restoreSource() {
        if translating || clearing {
            return
        }
        if hostOriginal.isEmpty {
            restoreContentOnly()
            return
        }
        // 刚刚替换过聊天框、且之后没再改动：把聊天框也换回原文
        clearing = true
        setTranslateButtonsEnabled(false)
        setStatus("正在换回原文…", colorPrimary)
        Task {
            let original = hostOriginal
            let read = await hostEditor.readAll()
            let unchanged = read.complete && isLastReplacement(read.text)
            var restored = false
            if unchanged {
                restored = await replaceHostText(with: original, expected: read.text)
            }
            clearing = false
            setTranslateButtonsEnabled(true)
            hostOriginal = ""
            hostReplacement = ""
            if !unchanged {
                restoreContentOnly()
                return
            }
            content = original
            lastSource = ""
            setStatus(restored ? "已把聊天框换回原文" : "聊天框没能删干净，没有填回原文。原文在大框里，可长按复制",
                      restored ? colorSub : colorError)
        }
    }

    /// 只把大输入框换回原文，不动聊天框
    private func restoreContentOnly() {
        if lastSource.isEmpty {
            return
        }
        content = lastSource
        lastSource = ""
        setStatus("已还原原文", colorSub)
    }

    // MARK: - 「译键」App 语音翻译的结果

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
            lastForeign = LangCode.albanian
        }
        versions = v
        setStatus("🎤 语音结果已填入。按「中⇄外」可切到阿语", colorOK)
    }

    // MARK: - ⚙️ 设置页动作

    @objc private func openSettings() {
        mainStack.isHidden = true
        settingsStack.isHidden = false
        refreshSettingsInfo()
        if hasFullAccess {
            setSettingsStatus("如果还没有 Key：先复制 API Key，再点「粘贴 Key」", colorSub)
        } else {
            setSettingsStatus("⚠️ 还没有打开「允许完全访问」：键盘无法联网，也读不了剪贴板。\n请到 设置 → 通用 → 键盘 → 键盘 → YiJian 打开。", colorError)
        }
    }

    @objc private func closeSettings() {
        settingsStack.isHidden = true
        mainStack.isHidden = false
        let s = SettingsStore.load()
        if s.hasApiKey {
            setStatus("\(s.summary)。在聊天框打中文后点「中文→阿语 / 中文→英语」", colorSub)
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

/// 把 textDocumentProxy 包装成 HostTextEditor 能操作的聊天框
@MainActor
private final class ProxyDocument: HostDocument {
    private weak var controller: UIInputViewController?

    init(_ controller: UIInputViewController) {
        self.controller = controller
    }

    private var proxy: UITextDocumentProxy? { return controller?.textDocumentProxy }

    var before: String { return proxy?.documentContextBeforeInput ?? "" }
    var after: String { return proxy?.documentContextAfterInput ?? "" }
    var hasText: Bool { return proxy?.hasText ?? false }

    func move(_ offset: Int) {
        proxy?.adjustTextPosition(byCharacterOffset: offset)
    }

    func deleteBackward() {
        proxy?.deleteBackward()
    }
}
