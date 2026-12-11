import SwiftUI
import UIKit

private let enableSteps: [String] = [
    "在下面填写 Google AI Studio API Key，点「保存并测试」，确认能正常翻译。",
    "打开 iPhone「设置」→ 通用 → 键盘 → 键盘 → 添加新键盘…，选择「YiJian」。",
    "在键盘列表里点「译键」，打开「允许完全访问」（不打开就无法联网翻译、无法读剪贴板）。",
    "回到本页点「复制 Key」。",
    "在任意聊天框里按住 🌐 切换到「YiJian」，点左上角 ⚙️ →「粘贴 Key」。键盘和本 App 的存储是分开的，所以键盘里必须单独粘贴一次。",
    "发消息：用其他键盘在聊天框打中文 → 切到译键 → 点「中文→阿语」或「中文→英语」，聊天框里的中文会直接换成译文 → 点 App 的发送箭头。",
    "看消息：复制对方的阿语 / 英语 → 在键盘上点「翻译」，中文直接显示在大框里（可上下滑动）。第一次会询问是否允许粘贴，点「允许粘贴」后自动翻译。想不再询问：「设置」→ App → YiJian →「从其他 App 粘贴」→ 选「允许」。",
    "语音：在本页上方点「🎤 语音翻译」录音，结果会自动出现在键盘的大输入框里。"
]

struct ContentView: View {
    @State private var apiKey: String = ""
    @State private var modelName: String = ModelConfig.defaultModel
    @State private var showKey = false
    @State private var testInput = "你好，明天下午三点见可以吗？😊"
    @State private var testOutput = ""
    @State private var status = ""
    @State private var statusIsError = false
    @State private var testing = false
    @State private var showVoice = false
    @StateObject private var voiceModel = VoiceRecorderModel()

    private let client = GeminiClient()

    var body: some View {
        NavigationView {
            Form {
                Section {
                    Text("中文 → 阿尔巴尼亚语（Shqip）或英语（English）\n阿尔巴尼亚语 / 英语 → 中文")
                        .font(.subheadline)
                        .foregroundColor(.secondary)
                    Button("🎤 语音翻译（说中文或阿语）") {
                        showVoice = true
                    }
                }

                Section(header: Text("① 在系统中启用键盘")) {
                    ForEach(Array(enableSteps.enumerated()), id: \.offset) { item in
                        HStack(alignment: .top, spacing: 8) {
                            Text("\(item.offset + 1)")
                                .font(.caption.bold())
                                .foregroundColor(.white)
                                .frame(width: 20, height: 20)
                                .background(Circle().fill(Color.blue))
                            Text(item.element).font(.subheadline)
                        }
                    }
                    Button("打开 iPhone 设置") {
                        if let url = URL(string: UIApplication.openSettingsURLString) {
                            UIApplication.shared.open(url)
                        }
                    }
                }

                Section(header: Text("② Gemini API 配置"),
                        footer: Text("默认 \(ModelConfig.defaultModel)；禁止使用已下线模型：\(ModelConfig.deprecated.joined(separator: "、"))")) {
                    HStack {
                        if showKey {
                            TextField("AIza…", text: $apiKey)
                                .textInputAutocapitalization(.never)
                                .disableAutocorrection(true)
                        } else {
                            SecureField("AIza…", text: $apiKey)
                        }
                        Button(showKey ? "隐藏" : "显示") { showKey.toggle() }
                            .buttonStyle(.borderless)
                    }
                    Picker("模型", selection: $modelName) {
                        ForEach(ModelConfig.recommended, id: \.self) { name in
                            Text(name).tag(name)
                        }
                    }
                    Button("复制 Key（去键盘 ⚙️ 里粘贴）") { copyKey() }
                        .disabled(apiKey.trimmed.isEmpty)
                }

                Section(header: Text("③ 测试翻译"),
                        footer: Text("点「保存并测试」会先保存，再读回保存的配置去测试。")) {
                    TextEditor(text: $testInput)
                        .frame(minHeight: 80)
                    Button(testing ? "请求中…" : "保存并测试") {
                        Task { await runTest() }
                    }
                    .disabled(testing)
                    if !status.isEmpty {
                        Text(status)
                            .font(.footnote)
                            .foregroundColor(statusIsError ? .red : .green)
                    }
                    if !testOutput.isEmpty {
                        Text(testOutput)
                            .textSelection(.enabled)
                    }
                }
            }
            .navigationTitle("译键 · 翻译输入法")
        }
        .navigationViewStyle(.stack)
        .onAppear {
            loadSettings()
            voiceModel.setupBridge()
        }
        // 键盘上按 🎤 而后台语音没开时，会打开 yijian://voice：开启后台语音并立即开始录这一段
        .onOpenURL { url in
            if url.scheme == "yijian" && url.host == "voice" {
                voiceModel.setupBridge()
                showVoice = true
                voiceModel.start()
            }
        }
        .fullScreenCover(isPresented: $showVoice) {
            VoiceView(model: voiceModel) {
                showVoice = false
            }
        }
    }

    private func loadSettings() {
        let s = SettingsStore.load()
        apiKey = s.apiKey
        modelName = ModelConfig.recommended.contains(s.modelName) ? s.modelName : ModelConfig.defaultModel
    }

    private func copyKey() {
        let key = apiKey.trimmed
        if key.isEmpty {
            return
        }
        UIPasteboard.general.string = key
        status = "已复制 Key。现在去聊天框切换到「YiJian」，点 ⚙️ →「粘贴 Key」"
        statusIsError = false
    }

    private func runTest() async {
        let key = apiKey.trimmed
        if key.isEmpty {
            status = "请先填写 API Key"
            statusIsError = true
            return
        }
        SettingsStore.save(AppSettings(apiKey: key, modelName: modelName))
        let stored = SettingsStore.load()
        if !stored.hasApiKey {
            status = "保存后读回的 Key 为空，保存没有成功"
            statusIsError = true
            return
        }
        testing = true
        testOutput = ""
        status = "已保存并读回（\(stored.summary)），请求中…"
        statusIsError = false
        defer { testing = false }
        do {
            let result = try await client.translateText(testInput, apiKey: stored.apiKey, modelName: stored.modelName)
            testOutput = result.translatedText
            let log = client.lastLog?.summary ?? ""
            status = "✓ \(result.directionLabel)\n\(log)"
            statusIsError = false
        } catch let e as TranslationError {
            let log = client.lastLog?.summary ?? ""
            status = log.isEmpty ? e.message : "\(e.message)\n\(log)"
            statusIsError = true
        } catch {
            status = error.localizedDescription
            statusIsError = true
        }
    }
}
