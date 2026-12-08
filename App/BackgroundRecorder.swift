import AVFoundation

/// 麦克风常开的录音器（AVAudioEngine）。
/// - startEngine()：打开麦克风并保持运行（配合 Info.plist 的 UIBackgroundModes=audio，App 退到后台也不会被挂起）。
/// - beginCapture / endCapture：真正把声音写进文件（AAC m4a）。不在录音时，声音直接丢弃，不保存、不上传。
/// 注意：这个类不属于主线程，麦克风回调在音频线程里执行，文件读写用锁保护。
final class BackgroundRecorder {
    private let engine = AVAudioEngine()
    private let lock = NSLock()
    private var file: AVAudioFile?
    private(set) var isRunning = false

    func startEngine() throws {
        if isRunning && engine.isRunning {
            return
        }
        let session = AVAudioSession.sharedInstance()
        try session.setCategory(.playAndRecord, mode: .default, options: [.mixWithOthers, .defaultToSpeaker])
        try session.setActive(true)
        let input = engine.inputNode
        let format = input.outputFormat(forBus: 0)
        input.removeTap(onBus: 0)
        input.installTap(onBus: 0, bufferSize: 4096, format: format) { [weak self] buffer, _ in
            self?.write(buffer)
        }
        engine.prepare()
        try engine.start()
        isRunning = true
    }

    func stopEngine() {
        endCapture()
        engine.inputNode.removeTap(onBus: 0)
        engine.stop()
        isRunning = false
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }

    /// 被电话等打断后，系统会停掉引擎
    func markStopped() {
        endCapture()
        isRunning = false
    }

    func beginCapture(to url: URL) throws {
        try? FileManager.default.removeItem(at: url)
        let format = engine.inputNode.outputFormat(forBus: 0)
        let settings: [String: Any] = [
            AVFormatIDKey: Int(kAudioFormatMPEG4AAC),
            AVSampleRateKey: format.sampleRate,
            AVNumberOfChannelsKey: Int(format.channelCount),
            AVEncoderBitRateKey: 64000
        ]
        let f = try AVAudioFile(forWriting: url, settings: settings,
                                commonFormat: format.commonFormat, interleaved: format.isInterleaved)
        lock.lock()
        file = f
        lock.unlock()
    }

    /// 结束写入：释放 AVAudioFile 时文件会被正确收尾
    func endCapture() {
        lock.lock()
        file = nil
        lock.unlock()
    }

    private func write(_ buffer: AVAudioPCMBuffer) {
        lock.lock()
        defer { lock.unlock() }
        if let f = file {
            try? f.write(from: buffer)
        }
    }
}
