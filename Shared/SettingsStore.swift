import Foundation

/// 设置存储（UserDefaults）。
///
/// 注意：免费 Apple ID + Sideloadly 签名下不使用 App Group，
/// 所以主 App 和键盘扩展各自有一份独立的 UserDefaults，互相读不到。
/// 键盘用的 Key 必须在键盘 ⚙️ 里从剪贴板粘贴保存；主 App 里保存的 Key 只用于主 App 自己测试。
enum SettingsStore {
    private static let keyApiKey = "api_key"
    private static let keyModelName = "model_name"

    static func load() -> AppSettings {
        let defaults = UserDefaults.standard
        let apiKey = (defaults.string(forKey: keyApiKey) ?? "").trimmed
        let model = ModelConfig.normalize(defaults.string(forKey: keyModelName) ?? "")
        return AppSettings(apiKey: apiKey, modelName: model)
    }

    static func save(_ settings: AppSettings) {
        let defaults = UserDefaults.standard
        defaults.set(settings.apiKey.trimmed, forKey: keyApiKey)
        defaults.set(ModelConfig.normalize(settings.modelName), forKey: keyModelName)
    }

    static func saveApiKey(_ apiKey: String) {
        var s = load()
        s.apiKey = apiKey.trimmed
        save(s)
    }

    static func saveModel(_ modelName: String) {
        var s = load()
        s.modelName = modelName
        save(s)
    }

    static func clearApiKey() {
        UserDefaults.standard.removeObject(forKey: keyApiKey)
    }

    /// 粗略判断剪贴板文字像不像一个 API Key
    static func looksLikeApiKey(_ text: String) -> Bool {
        let t = text.trimmed
        if t.count < 20 || t.count > 200 {
            return false
        }
        return t.rangeOfCharacter(from: .whitespacesAndNewlines) == nil
    }
}
