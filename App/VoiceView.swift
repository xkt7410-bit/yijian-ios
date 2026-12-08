import SwiftUI
import AVFoundation
import UIKit

/// 语音：录音 → Gemini 听写翻译 → 结果写入剪贴板（键盘自动读取）。
/// 两种用法：
///   1. 在 App 里点按钮录音；
///   2. 开启「后台语音」后，键盘长按 🎤 远程控制本 App 在后台录音（百度/搜狗输入法同款思路）。
@MainActor
final class VoiceRecorderModel: NSObject, ObservableObject {
    enum Phase {
        case idle, recording, working, done, failed
    }

    @Published var phase: Phase = .idle
    @Published var message = "点下面的按钮开始录音"
    @Published var chinese = ""
    @Published var albanian = ""
    @Published var seconds = 0
    @Published var backgroundOn = false

    static let maxSeconds: TimeInterval = 60
    static let minSeconds: TimeInterval = 0.5

    private let recorder = BackgroundRecorder()
    private let client = GeminiClient()
    private var timer: Timer?
    private var startedAt = Date()
    /// 本次录音是否由键盘发起（完成后要通知键盘）
    private var remote = false
    private var bridgeReady = false
    private var fileURL: URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("yijian_voice.m4a")
    }

    // MARK: - 与键盘的通信

    func setupBridge() {
        if bridgeReady {
            return
        }
        bridgeReady = true
        let bridge = DarwinBridge.shared
        bridge.observe(VoiceBridge.start) { [weak self] in
            self?.remoteStart()
        }
        bridge.observe(VoiceBridge.stop) { [weak self] in
            self?.stop()
        }
        bridge.observe(VoiceBridge.cancel) { [weak self] in
            self?.cancel()
        }
        NotificationCenter.default.addObserver(forName: AVAudioSession.interruptionNotification,
                                               object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in
                self?.handleInterruption()
            }
        }
    }

    private func handleInterruption() {
        recorder.markStopped()
        timer?.invalidate()
        timer = nil
        backgroundOn = false
        if phase == .recording {
            phase = .failed
            message = "录音被来电等打断了，请重新开启"
        }
    }

    // MARK: - 后台语音开关

    /// 打开麦克风并保持运行（屏幕右上角会出现橙色圆点）
    func ensureEngine() async -> Bool {
        if backgroundOn && recorder.isRunning {
            return true
        }
        let granted = await requestPermission()
        if !granted {
            phase = .failed
            message = "没有麦克风权限：请到 设置 → 译键 → 打开「麦克风」"
            return false
        }
        do {
            try recorder.startEngine()
            backgroundOn = true
            return true
        } catch {
            phase = .failed
            message = "无法打开麦克风：\(error.localizedDescription)"
            return false
        }
    }

    func enableBackground() {
        Task {
            if await ensureEngine() {
                message = "✓ 后台语音已开启：现在回到聊天，在键盘上按住 🎤 说话即可"
            }
        }
    }

    func disableBackground() {
        if phase == .recording {
            cancel()
        }
        recorder.stopEngine()
        backgroundOn = false
        message = "后台语音已关闭（键盘长按 🎤 时会再跳回来开启）"
    }

    private func requestPermission() async -> Bool {
        return await withCheckedContinuation { (cont: CheckedContinuation<Bool, Never>) in
            AVAudioSession.sharedInstance().requestRecordPermission { granted in
                cont.resume(returning: granted)
            }
        }
    }

    // MARK: - 录音

    /// App 内点按钮录音
    func start() {
        Task {
            await startCapture(remote: false)
        }
    }

    /// 键盘按下 🎤：只有后台语音已开启时才响应（否则键盘会超时并跳转过来开启）
    private func remoteStart() {
        if !(backgroundOn && recorder.isRunning) {
            return
        }
        Task {
            await startCapture(remote: true)
        }
    }

    private func startCapture(remote: Bool) async {
        if phase == .recording || phase == .working {
            return
        }
        guard await ensureEngine() else {
            if remote {
                reportFailure(message)
            }
            return
        }
        do {
            try recorder.beginCapture(to: fileURL)
        } catch {
            phase = .failed
            message = "无法开始录音：\(error.localizedDescription)"
            if remote {
                reportFailure(message)
            }
            return
        }
        self.remote = remote
        startedAt = Date()
        seconds = 0
        chinese = ""
        albanian = ""
        phase = .recording
        message = remote ? "键盘正在录音…（松开 🎤 结束）" : "正在录音…说完点「结束」（最长 60 秒）"
        timer?.invalidate()
        // 明确加到主线程的 RunLoop（在 async 函数里用 scheduledTimer 可能不触发）
        let t = Timer(timeInterval: 0.5, target: self, selector: #selector(tick), userInfo: nil, repeats: true)
        RunLoop.main.add(t, forMode: .common)
        timer = t
        if remote {
            DarwinBridge.shared.post(VoiceBridge.recording)
        }
    }

    @objc private func tick() {
        let elapsed = Date().timeIntervalSince(startedAt)
        seconds = Int(elapsed)
        if elapsed >= VoiceRecorderModel.maxSeconds {
            stop()
        }
    }

    func stop() {
        guard phase == .recording else {
            return
        }
        recorder.endCapture()
        timer?.invalidate()
        timer = nil
        Task {
            await process()
        }
    }

    func cancel() {
        guard phase == .recording else {
            return
        }
        recorder.endCapture()
        timer?.invalidate()
        timer = nil
        phase = .idle
        message = "录音太短或已取消"
    }

    private func process() async {
        let duration = Date().timeIntervalSince(startedAt)
        if duration < VoiceRecorderModel.minSeconds {
            phase = .idle
            message = "录音太短，已取消"
            return
        }
        guard let data = try? Data(contentsOf: fileURL), !data.isEmpty else {
            phase = .failed
            message = "读取录音文件失败，请重试"
            if remote {
                reportFailure(message)
            }
            return
        }
        phase = .working
        message = "识别翻译中…"
        let settings = SettingsStore.load()
        do {
            let result = try await client.translateAudio(data, mimeType: "audio/mp4",
                                                         apiKey: settings.apiKey, modelName: settings.modelName)
            chinese = result.chineseText
            albanian = result.albanianText
            putOnPasteboard(result)
            phase = .done
            let heard = result.sourceLang == LangCode.albanian ? "听到阿尔巴尼亚语" :
                (result.sourceLang == LangCode.chinese ? "听到中文" : "听到外语")
            if remote {
                DarwinBridge.shared.post(VoiceBridge.done)
                message = "✓ \(heard)，结果已发给键盘"
            } else {
                message = "✓ \(heard)。请点屏幕左上角「◀」返回聊天，键盘里会自动出现中文"
            }
        } catch let e as TranslationError {
            phase = .failed
            message = e.message
            if remote {
                reportFailure(e.message)
            }
        } catch {
            phase = .failed
            message = error.localizedDescription
            if remote {
                reportFailure(message)
            }
        }
    }

    private func putOnPasteboard(_ result: VoiceResult) {
        var item: [String: Any] = [VoiceTransfer.plainTextType: result.chineseText]
        if let data = VoiceTransfer.encode(result) {
            item[VoiceTransfer.pasteboardType] = data
        }
        let expiry = Date().addingTimeInterval(VoiceTransfer.maxAgeSeconds)
        UIPasteboard.general.setItems([item], options: [.expirationDate: expiry])
    }

    /// 把错误提示交给键盘显示
    private func reportFailure(_ text: String) {
        if let data = text.data(using: .utf8) {
            let expiry = Date().addingTimeInterval(60)
            UIPasteboard.general.setItems([[VoiceTransfer.errorType: data]], options: [.expirationDate: expiry])
        }
        DarwinBridge.shared.post(VoiceBridge.failed)
    }
}

struct VoiceView: View {
    @ObservedObject var model: VoiceRecorderModel
    var onClose: () -> Void

    var body: some View {
        VStack(spacing: 16) {
            HStack {
                Text("🎤 语音翻译").font(.title2.bold())
                Spacer()
                Button("关闭") {
                    if model.phase == .recording {
                        model.cancel()
                    }
                    onClose()
                }
            }

            Text("说中文或阿尔巴尼亚语都可以，结果会同时给出中文版和阿语版。")
                .font(.subheadline)
                .foregroundColor(.secondary)
                .frame(maxWidth: .infinity, alignment: .leading)

            // 后台语音开关
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Circle()
                        .fill(model.backgroundOn ? Color.green : Color.gray)
                        .frame(width: 10, height: 10)
                    Text(model.backgroundOn ? "后台语音：已开启" : "后台语音：未开启").font(.subheadline.bold())
                    Spacer()
                    Button(model.backgroundOn ? "关闭" : "开启") {
                        if model.backgroundOn {
                            model.disableBackground()
                        } else {
                            model.enableBackground()
                        }
                    }
                }
                Text("开启后回到聊天，在键盘上按住「🎤」说话、松开结束，不用再跳过来。开启期间屏幕右上角会有橙色麦克风圆点（只有按住 🎤 时才真正录音）。手机重启或被系统清理后需要重新开启。")
                    .font(.caption)
                    .foregroundColor(.secondary)
            }
            .padding()
            .background(RoundedRectangle(cornerRadius: 12).fill(Color(.secondarySystemBackground)))

            Text(model.message)
                .font(.body)
                .foregroundColor(model.phase == .failed ? .red : (model.phase == .done ? .green : .primary))
                .frame(maxWidth: .infinity, alignment: .leading)

            if !model.chinese.isEmpty {
                VStack(alignment: .leading, spacing: 8) {
                    Text("中文").font(.caption).foregroundColor(.secondary)
                    Text(model.chinese).textSelection(.enabled)
                    if !model.albanian.isEmpty {
                        Text("Shqip").font(.caption).foregroundColor(.secondary)
                        Text(model.albanian).textSelection(.enabled)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding()
                .background(RoundedRectangle(cornerRadius: 12).fill(Color(.secondarySystemBackground)))
            }

            Spacer()

            Button(action: {
                if model.phase == .recording {
                    model.stop()
                } else {
                    model.start()
                }
            }) {
                VStack(spacing: 6) {
                    Image(systemName: model.phase == .recording ? "stop.fill" : "mic.fill")
                        .font(.system(size: 40))
                    Text(buttonTitle).font(.headline)
                }
                .foregroundColor(.white)
                .frame(width: 160, height: 160)
                .background(Circle().fill(model.phase == .recording ? Color.red : Color.blue))
            }
            .disabled(model.phase == .working)
            .opacity(model.phase == .working ? 0.5 : 1)

            Spacer()
        }
        .padding()
    }

    private var buttonTitle: String {
        switch model.phase {
        case .recording: return "结束（\(model.seconds)s）"
        case .working: return "识别中…"
        case .done, .failed: return "再录一段"
        case .idle: return "开始录音"
        }
    }
}
