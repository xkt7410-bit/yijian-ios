import Foundation

/// 键盘 ⇄ 主 App 之间的信号（系统 Darwin 通知，不需要 App Group）。
/// 通知本身不带数据；识别结果通过剪贴板的自定义类型传递（见 VoiceTransfer）。
///
/// 流程（与百度/搜狗等输入法相同的思路）：
///   1. 主 App 开启「后台语音」：麦克风常开，App 留在后台。
///   2. 键盘按下 🎤 → 发 start；App 开始录音并回 recording。
///   3. 键盘松开 → 发 stop；App 识别翻译 → 写剪贴板 → 发 done（失败发 failed）。
///   4. 键盘 0.7 秒内没收到 recording，说明后台语音没开 → 跳到 App 开启。
enum VoiceBridge {
    static let start = "com.yijian.voice.start"
    static let stop = "com.yijian.voice.stop"
    static let cancel = "com.yijian.voice.cancel"
    static let recording = "com.yijian.voice.recording"
    static let done = "com.yijian.voice.done"
    static let failed = "com.yijian.voice.failed"
}

/// Darwin 通知的收发（跨进程）。回调统一切回主线程执行。
@MainActor
final class DarwinBridge {
    static let shared = DarwinBridge()

    private var handlers: [String: @MainActor () -> Void] = [:]

    private init() {}

    func post(_ name: String) {
        let center = CFNotificationCenterGetDarwinNotifyCenter()
        CFNotificationCenterPostNotification(center, CFNotificationName(name as CFString), nil, nil, true)
    }

    func observe(_ name: String, handler: @escaping @MainActor () -> Void) {
        let isNew = handlers[name] == nil
        handlers[name] = handler
        if !isNew {
            return
        }
        let center = CFNotificationCenterGetDarwinNotifyCenter()
        let observer = Unmanaged.passUnretained(self).toOpaque()
        CFNotificationCenterAddObserver(center, observer, { _, observer, cfName, _, _ in
            guard let observer = observer, let cfName = cfName else {
                return
            }
            let key = cfName.rawValue as String
            let bridge = Unmanaged<DarwinBridge>.fromOpaque(observer).takeUnretainedValue()
            Task { @MainActor in
                bridge.fire(key)
            }
        }, name as CFString, nil, .deliverImmediately)
    }

    private func fire(_ name: String) {
        handlers[name]?()
    }
}
