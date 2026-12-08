import Foundation

/// 纯数据模型与模型配置常量（移植自鸿蒙版 core/model/TranslationModels.ets）

enum LangCode {
    static let chinese = "zh"
    static let albanian = "sq"
    static let english = "en"
    static let other = "other"

    static func label(_ code: String) -> String {
        switch code {
        case chinese: return "中文"
        case albanian: return "阿尔巴尼亚语"
        case english: return "英语"
        default: return "外语"
        }
    }
}

/// 模型配置：默认模型、推荐模型、已下线黑名单（实测会 404）
enum ModelConfig {
    static let defaultModel = "gemini-4-hydrogen"
    static let recommended: [String] = [
        "gemini-4-hydrogen",
        "gemini-3.5-flash-lite",
        "gemini-flash-latest",
        "gemini-3.6-flash"
    ]
    static let deprecated: [String] = [
        "gemini-2.5-flash",
        "gemini-2.5-flash-lite",
        "gemini-2.0-flash"
    ]

    static func isDeprecated(_ name: String) -> Bool {
        return deprecated.contains(name.trimmed.lowercased())
    }

    /// 空值或已下线模型一律回落到默认模型，避免 404
    static func normalize(_ name: String) -> String {
        let clean = name.trimmed
        if clean.isEmpty || isDeprecated(clean) {
            return defaultModel
        }
        return clean
    }
}

/// 持久化设置
struct AppSettings {
    var apiKey: String
    var modelName: String

    var hasApiKey: Bool { !apiKey.trimmed.isEmpty }

    /// 一句话描述（不含 Key 本身），用于报错时帮助排查
    var summary: String {
        let keyText = hasApiKey ? "已保存（\(apiKey.count) 位）" : "未保存"
        return "Key：\(keyText) · 模型 \(modelName)"
    }
}

/// 一次翻译的结果
struct TranslationResult {
    let sourceLang: String
    let targetLang: String
    let sourceText: String
    let translatedText: String
    let modelName: String
    let durationMs: Int

    var directionLabel: String {
        return "\(LangCode.label(sourceLang)) → \(LangCode.label(targetLang))"
    }
}

/// 翻译失败：message 是给用户看的中文提示
struct TranslationError: Error {
    let message: String
    let httpCode: Int

    init(_ message: String, httpCode: Int = 0) {
        self.message = message
        self.httpCode = httpCode
    }
}

/// 单次请求日志（耗时、HTTP 码、失败原因），绝不包含 API Key
struct RequestLogEntry {
    let requestType: String
    let modelName: String
    let durationMs: Int
    let success: Bool
    let httpCode: Int
    let errorReason: String

    var summary: String {
        let status = success ? "成功" : "失败"
        let code = httpCode > 0 ? "HTTP \(httpCode)" : "无响应"
        let reason = errorReason.isEmpty ? "" : "｜\(errorReason)"
        return "[\(requestType)] \(modelName) \(status) \(code) \(durationMs)ms\(reason)"
    }
}

extension String {
    var trimmed: String {
        return trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
