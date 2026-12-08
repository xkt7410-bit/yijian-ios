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
        setStatus("粘贴或读取输入框文字后，点「转换」", colorSub)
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
        let commitButton = makeKey("上屏", bg: .systemGreen, fg: .white, action: #selector(commitText))
        let replaceButton = makeKey("替换原文", bg: colorKey, fg: .label, action: #selector(replaceHost))
        let row2 = makeRow([translateButton, commitButton, replaceButton], equal: false)
        translateButton.widthAnchor.constraint(equalTo: commitButton.widthAnchor, multiplier: 2).isActive = true
        replaceButton.widthAnchor.constraint(equalTo: commitButton.widthAnchor).isActive = true

        // 第三行：🌐 是苹果强制要求的"切换键盘"键
        nextKeyboardButton = makeKey("🌐", bg: colorKey, fg: .label, action: nil)
        nextKeyboardButton.addTarget(self, action: #selector(handleInputModeList(from:with:)), for: .allTouchEvents)
        let backspace = makeKey("⌫ 退格", bg: colorKey, fg: .label, action: #selector(backspaceTapped))
        let enter = makeKey("⏎ 发送", bg: colorKey, fg: .label, action: #selector(enterTapped))
        let hide = makeKey("收起 ⌄", bg: colorKey, fg: .label, action: #selector(hideTapped))
        let row3 = makeRow([nextKeyboardButton, backspace, enter, hide], equal: false)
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
