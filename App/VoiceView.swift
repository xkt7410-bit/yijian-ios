import SwiftUI
import AVFoundation
import UIKit

/// 录音 → Gemini 听写翻译 → 结果写入剪贴板（键盘回来后自动读取）
@MainActor
final class VoiceRecorderModel: NSObject, ObservableObject, AVAudioRecorderDelegate {
    enum Phase {
        case idle, recording, working, done, failed
    }

    @Published var phase: Phase = .idle
    @Published var message = "点下面的按钮开始录音"
    @Published var chinese = ""
    @Published var albanian = ""
    @Published var seconds = 0

    static let maxSeconds: TimeInterval = 60
    static let minSeconds: TimeInterval = 0.5

    private var recorder: AVAudioRecorder?
    private var timer: Timer?
    private var startedAt = Date()
    private let client = GeminiClient()
    private var fileURL: URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("yijian_voice.m4a")
    }

    func start() {
        if phase == .recording || phase == .working {
            return
        }
        let session = AVAudioSession.sharedInstance()
        session.requestRecordPermission { [weak self] granted in
            Task { @MainActor in
                guard let self = self else { return }
                if granted {
                    self.beginRecording()
                } else {
                    self.phase = .failed
                    self.message = "没有麦克风权限：请到 设置 → 译键 → 打开「麦克风」"
                }
            }
        }
    }

    private func beginRecording() {
        do {
            let session = AVAudioSession.sharedInstance()
            try session.setCategory(.record, mode: .default, options: [])
            try session.setActive(true)
            try? FileManager.default.removeItem(at: fileURL)
            let settings: [String: Any] = [
                AVFormatIDKey: Int(kAudioFormatMPEG4AAC),
                AVSampleRateKey: 16000,
                AVNumberOfChannelsKey: 1,
                AVEncoderAudioQualityKey: AVAudioQuality.medium.rawValue
            ]
            let r = try AVAudioRecorder(url: fileURL, settings: settings)
            r.delegate = self
            guard r.record(forDuration: VoiceRecorderModel.maxSeconds) else {
                throw TranslationError("无法开始录音")
            }
            recorder = r
            startedAt = Date()
            seconds = 0
            chinese = ""
            albanian = ""
            phase = .recording
            message = "正在录音…说完点「结束」（最长 60 秒）"
            timer?.invalidate()
            timer = Timer.scheduledTimer(timeInterval: 0.5, target: self, selector: #selector(tick),
                                         userInfo: nil, repeats: true)
        } catch {
            phase = .failed
            message = "无法开始录音：\(error.localizedDescription)"
        }
    }

    @objc private func tick() {
        seconds = Int(Date().timeIntervalSince(startedAt))
    }

    func stop() {
        guard phase == .recording, let r = recorder else {
            return
        }
        r.stop()   // 会触发 audioRecorderDidFinishRecording
    }

    nonisolated func audioRecorderDidFinishRecording(_ recorder: AVAudioRecorder, successfully flag: Bool) {
        Task { @MainActor in
            await self.finish(success: flag)
        }
    }

    private func finish(success: Bool) async {
        timer?.invalidate()
        timer = nil
        recorder = nil
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        let duration = Date().timeIntervalSince(startedAt)
        if !success {
            phase = .failed
            message = "录音失败，请重试"
            return
        }
        if duration < VoiceRecorderModel.minSeconds {
            phase = .idle
            message = "录音太短，已取消"
            return
        }
        guard let data = try? Data(contentsOf: fileURL) else {
            phase = .failed
            message = "读取录音文件失败，请重试"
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
            let from = result.sourceLang == LangCode.albanian ? "听到阿尔巴尼亚语" :
                (result.sourceLang == LangCode.chinese ? "听到中文" : "听到外语")
            message = "✓ \(from)。结果已准备好：请点屏幕左上角「◀」返回聊天，键盘里会自动出现中文"
        } catch let e as TranslationError {
            phase = .failed
            message = e.message
        } catch {
            phase = .failed
            message = error.localizedDescription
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
}

struct VoiceView: View {
    @ObservedObject var model: VoiceRecorderModel
    var onClose: () -> Void

    var body: some View {
        VStack(spacing: 20) {
            HStack {
                Text("🎤 语音翻译").font(.title2.bold())
                Spacer()
                Button("关闭") {
                    model.stop()
                    onClose()
                }
            }

            Text("说中文或阿尔巴尼亚语都可以，结果会同时给出中文版和阿语版。")
                .font(.subheadline)
                .foregroundColor(.secondary)
                .frame(maxWidth: .infinity, alignment: .leading)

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
                        .font(.system(size: 44))
                    Text(buttonTitle).font(.headline)
                }
                .foregroundColor(.white)
                .frame(width: 180, height: 180)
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
