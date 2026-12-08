import UIKit

/// 译键 键盘扩展：
///   ┌ 状态栏（方向 / 耗时 / 错误）     ↶原文  ⚙️  ⌫ ┐
///   │            大输入框（原文 / 译文，只读）          │
///   │ [读取并译 → Shqip]   [读取并译 → English]         │
///   │ [翻译 → Shqip]       [翻译 → English]             │
///   └ [🌐] [清空] [中⇄外] [  替换原文并发送  ] [收起]   ┘
/// 翻译规则：中文 → 阿尔巴尼亚语 / 英语（看按的是哪个键）；阿尔巴尼亚语 / 英语 → 中文。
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
        setStatus("先在聊天框里打字，再点「读取并译」", colorSub)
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
            let c = view.heightAnchor.constraint(equalToConstant: 330)
            c.priority = UILayoutPriority(999)
            c.isActive = true
            heightConstraint = c
        }
        if !hasFullAccess {
            setStatus("请先到 设置 → 通用 → 键盘 → 键盘 → 译键，打开「允许完全访问」，否则无法联网", colorError)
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

        // 状态栏：右上角是 ⚙️ 和 ⌫ 退格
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

        configurePill(backspaceButton, title: "⌫ 退格")
        backspaceButton.titleLabel?.font = .systemFont(ofSize: 15)
        backspaceButton.setTitleColor(.label, for: .normal)
        backspaceButton.backgroundColor = colorKey
        backspaceButton.addTarget(self, action: #selector(backspaceTapped), for: .touchUpInside)
        // 退格支持长按连续删除
        let longPress = UILongPressGestureRecognizer(target: self, action: #selector(backspaceLongPress(_:)))
        backspaceButton.addGestureRecognizer(longPress)

        let topRow = UIStackView(arrangedSubviews: [statusLabel, restoreButton, gearButton, backspaceButton])
        topRow.axis = .horizontal
        topRow.spacing = 6
        topRow.alignment = .fill
        topRow.heightAnchor.constraint(equalToConstant: 36).isActive = true

        // 大输入框（iOS 键盘里的输入框无法接收任何键盘输入，所以只读，可滚动和长按选择）
        textView.isEditable = false
        textView.isSelectable = true
        textView.font = .systemFont(ofSize: 16)
        textView.backgroundColor = colorKey
        textView.layer.cornerRadius = 12
        textView.textContainerInset = UIEdgeInsets(top: 8, left: 6, bottom: 8, right: 6)
        textView.setContentHuggingPriority(.defaultLow, for: .vertical)
        textView.setContentCompressionResistancePriority(.defaultLow, for: .vertical)

        placeholderLabel.text = "在聊天框打字 →「读取并译」，译文会显示在这里"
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

        // 第一行：读取聊天框并翻译
        let readSq = makeKey("读取并译 → Shqip", bg: colorPrimary, fg: .white, action: #selector(readTranslateAlbanian))
        let readEn = makeKey("读取并译 → English", bg: colorPrimary, fg: .white, action: #selector(readTranslateEnglish))
        readSq.titleLabel?.font = .boldSystemFont(ofSize: 15)
        readEn.titleLabel?.font = .boldSystemFont(ofSize: 15)
        let row1 = makeRow([readSq, readEn])

        // 第二行：翻译大输入框里的内容
        let transSq = makeKey("翻译 → Shqip", bg: colorKeyLight, fg: colorPrimary, action: #selector(translateAlbanian))
        let transEn = makeKey("翻译 → English", bg: colorKeyLight, fg: colorPrimary, action: #selector(translateEnglish))
        let row2 = makeRow([transSq, transEn])
        translateButtons = [readSq, readEn, transSq, transEn]

        // 第三行：🌐 是苹果强制要求的"切换键盘"键
        nextKeyboardButton = makeKey("🌐", bg: colorKey, fg: .label, action: nil)
        nextKeyboardButton.addTarget(self, action: #selector(handleInputModeList(from:with:)), for: .allTouchEvents)
        let clear = makeKey("清空", bg: colorKey, fg: .label, action: #selector(clearContent))
        let toggle = makeKey("中⇄外", bg: colorKeyLight, fg: colorPrimary, action: #selector(toggleLanguage))
        let replaceSend = makeKey("替换原文并发送", bg: .systemGreen, fg: .white, action: #selector(replaceAndSend))
        replaceSend.titleLabel?.font = .boldSystemFont(ofSize: 15)
        let hide = makeKey("收起 ⌄", bg: colorKey, fg: .label, action: #selector(hideTapped))
        let row3 = makeRow([nextKeyboardButton, clear, toggle, replaceSend, hide], equal: false)
        nextKeyboardButton.widthAnchor.constraint(equalToConstant: 44).isActive = true
        toggle.widthAnchor.constraint(equalTo: clear.widthAnchor).isActive = true
        hide.widthAnchor.constraint(equalTo: clear.widthAnchor).isActive = true
        replaceSend.widthAnchor.constraint(equalTo: clear.widthAnchor, multiplier: 2).isActive = true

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

    @objc private func readTranslateAlbanian() {
        readAndTranslate(foreign: LangCode.albanian)
    }

    @objc private func readTranslateEnglish() {
        readAndTranslate(foreign: LangCode.english)
    }

    @objc private func translateAlbanian() {
        Task { await doTranslate(foreign: LangCode.albanian) }
    }

    @objc private func translateEnglish() {
        Task { await doTranslate(foreign: LangCode.english) }
    }

    /// 一键：读取聊天框文字 → 放进大输入框 → 翻译
    private func readAndTranslate(foreign: String) {
        if translating {
            return
        }
        let text = hostText()
        if text.trimmed.isEmpty {
            setStatus("聊天框里没有文字：先用其他键盘打字，再切回译键点「读取并译」", colorError)
            return
        }
        content = text
        lastSource = ""
        Task { await doTranslate(foreign: foreign) }
    }

    /// 翻译大输入框里的内容：中文 → foreign（sq / en）；阿尔巴尼亚语 / 英语 → 中文
    private func doTranslate(foreign: String) async {
        if translating {
            return
        }
        let source = content.trimmed
        if source.isEmpty {
            setStatus("大输入框是空的：先在聊天框打字，再点「读取并译」", colorError)
            return
        }
        if !hasFullAccess {
            setStatus("没有联网权限：请到 设置 → 通用 → 键盘 → 键盘 → 译键，打开「允许完全访问」", colorError)
            return
        }
        // 已经有现成的版本就直接显示，不重复请求
        if let zh = versions[LangCode.chinese], zh.trimmed == source,
           let ready = versions[foreign], !ready.isEmpty {
            lastForeign = foreign
            showVersion(ready, label: LangCode.label(foreign))
            return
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
            setStatus("大输入框是空的：先「读取并译」", colorError)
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

    // MARK: - 替换原文并发送

    /// 规则：
    /// - 大输入框是阿语 / 英语：删掉聊天框原文，填入大输入框内容，然后发送（聊天框是空的也照样填入并发送）。
    /// - 大输入框是空的或是中文：不替换，只发送聊天框里原有的内容（防止把中文发出去）。
    /// 注意：键盘只能发一个"回车"。回车键是「发送」的 App（如微信）会直接发出；
    ///       回车是换行的 App（如 WhatsApp）不插入回车，请点 App 自己的发送按钮。
    @objc private func replaceAndSend() {
        let text = content.trimmed
        if text.isEmpty || KeyboardViewController.isMostlyChinese(text) {
            let sent = sendReturn()
            let why = text.isEmpty ? "大输入框是空的" : "大输入框是中文，不会替换"
            setStatus(sent ? "\(why)，已发送聊天框原有内容" : "\(why)。这个 App 的回车不是发送，请点 App 的发送按钮",
                      sent ? colorOK : colorSub)
            return
        }
        replaceHostText(with: text)
        let sent = sendReturn()
        setStatus(sent ? "✓ 已替换并发送" : "✓ 已替换原文。这个 App 的回车不是发送，请点 App 的发送按钮", colorOK)
    }

    /// 回车键类型是「发送」时插入回车（等于按发送）；否则不插入，避免多出空行
    private func sendReturn() -> Bool {
        if textDocumentProxy.returnKeyType == .send {
            textDocumentProxy.insertText("\n")
            return true
        }
        return false
    }

    /// 删除聊天框里光标前后的文字，再填入 text
    private func replaceHostText(with text: String) {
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
        textDocumentProxy.insertText(text)
    }

    /// 光标前 + 光标后（iOS 只提供光标附近的一段，长文本可能读不全）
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
            setSettingsStatus("⚠️ 还没有打开「允许完全访问」：键盘无法联网，也读不了剪贴板。\n请到 设置 → 通用 → 键盘 → 键盘 → 译键 打开。", colorError)
        }
    }

    @objc private func closeSettings() {
        settingsStack.isHidden = true
        mainStack.isHidden = false
        let s = SettingsStore.load()
        if s.hasApiKey {
            setStatus("\(s.summary)。在聊天框打字后点「读取并译」", colorSub)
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
