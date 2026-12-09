import Foundation
import os

/// Gemini REST 客户端（移植自鸿蒙版 GeminiTranslatorClient.ets）。
/// - Endpoint: v1beta/models/{model}:generateContent
/// - 鉴权：请求头 x-goog-api-key（不拼接在 URL 里）
/// - systemInstruction + generationConfig(temperature 0.2 + responseMimeType JSON + responseSchema)
/// - 单次请求，不静默重试；记录耗时 / HTTP 码 / 原因；中文友好错误映射
final class GeminiClient {
    static let apiBase = "https://generativelanguage.googleapis.com/v1beta/models/"

    private let session: URLSession
    private let logger = Logger(subsystem: "com.yijian.translate", category: "GeminiTranslator")

    /// 最近一次请求的日志（给界面显示，便于排查）
    private(set) var lastLog: RequestLogEntry?

    init() {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 60
        config.timeoutIntervalForResource = 90
        config.waitsForConnectivity = false
        session = URLSession(configuration: config)
    }

    /// - foreignTarget：原文是中文时译成哪种外语（sq 阿尔巴尼亚语 / en 英语）；原文是阿语或英语时一律译成中文
    func translateText(_ inputText: String, apiKey: String, modelName: String,
                       foreignTarget: String = LangCode.albanian) async throws -> TranslationResult {
        let cleanKey = apiKey.trimmed
        if cleanKey.isEmpty {
            throw TranslationError("还没有保存 API Key：请点键盘左上角 ⚙️，从剪贴板粘贴 Key")
        }
        let cleanText = inputText.trimmed
        if cleanText.isEmpty {
            throw TranslationError("没有要翻译的文字：先在聊天框里打字，再点翻译键")
        }
        var targetLang = LanguageDetector.decideTarget(cleanText)
        if targetLang == LangCode.albanian && foreignTarget == LangCode.english {
            targetLang = LangCode.english
        }
        let payload = TranslationPrompts.buildTranslatePayload(cleanText, targetLang: targetLang)
        return try await executeSingleRequest(requestType: "文字", apiKey: cleanKey, modelName: modelName,
                                              payload: payload) { body, durationMs, model in
            try GeminiClient.parseTranslation(body, sourceText: cleanText, targetLang: targetLang,
                                              modelName: model, durationMs: durationMs)
        }
    }

    /// 语音：录音文件 → 听写 + 同时输出中文版和阿语版
    func translateAudio(_ audio: Data, mimeType: String, apiKey: String, modelName: String) async throws -> VoiceResult {
        let cleanKey = apiKey.trimmed
        if cleanKey.isEmpty {
            throw TranslationError("还没有保存 API Key：请先在本页上方填写 Key 并点「保存并测试」")
        }
        if audio.isEmpty {
            throw TranslationError("录音是空的，请重试")
        }
        let payload = VoicePrompts.buildPayload(audioBase64: audio.base64EncodedString(), mimeType: mimeType)
        return try await executeSingleRequest(requestType: "语音", apiKey: cleanKey, modelName: modelName,
                                              payload: payload) { body, _, _ in
            try GeminiClient.parseVoice(body)
        }
    }

    static func parseVoice(_ data: Data) throws -> VoiceResult {
        guard let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else {
            throw TranslationError("解析语音结果失败，请重试")
        }
        if let feedback = root["promptFeedback"] as? [String: Any],
           let reason = feedback["blockReason"] as? String, !reason.isEmpty {
            throw TranslationError("内容被 Gemini 安全策略拦截（\(reason)）")
        }
        let candidateText = extractCandidateText(root)
        guard let jsonData = candidateText.data(using: .utf8),
              let json = (try? JSONSerialization.jsonObject(with: jsonData)) as? [String: Any] else {
            throw TranslationError("模型返回的不是有效 JSON，请重试")
        }
        let zh = ((json["chineseText"] as? String) ?? "").trimmed
        let sq = ((json["albanianText"] as? String) ?? "").trimmed
        let isEmpty = (json["isEmpty"] as? Bool) ?? false
        if isEmpty || zh.isEmpty {
            throw TranslationError("没听清，请靠近手机再说一遍")
        }
        return VoiceResult(sourceLang: ((json["sourceLang"] as? String) ?? "").lowercased(),
                           sourceText: ((json["sourceText"] as? String) ?? "").trimmed,
                           chineseText: zh, albanianText: sq)
    }

    // MARK: - 单次请求

    private func executeSingleRequest<T>(requestType: String, apiKey: String, modelName: String,
                                         payload: [String: Any],
                                         parser: (Data, Int, String) throws -> T) async throws -> T {
        let model = ModelConfig.normalize(modelName)
        guard let url = URL(string: "\(GeminiClient.apiBase)\(model):generateContent") else {
            throw TranslationError("模型名称不正确：\(model)")
        }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/json; charset=utf-8", forHTTPHeaderField: "Content-Type")
        request.setValue(apiKey, forHTTPHeaderField: "x-goog-api-key")
        request.httpBody = try JSONSerialization.data(withJSONObject: payload, options: [])

        let start = Date()
        func elapsed() -> Int { Int(Date().timeIntervalSince(start) * 1000) }

        let pair: (Data, URLResponse)
        do {
            pair = try await session.data(for: request)
        } catch {
            let friendly = GeminiClient.mapNetworkError(error)
            record(requestType, model, elapsed(), false, 0, "\(friendly)（\(error.localizedDescription)）")
            throw TranslationError(friendly)
        }

        let data = pair.0
        let response = pair.1
        let durationMs = elapsed()
        let httpCode = (response as? HTTPURLResponse)?.statusCode ?? 0
        if httpCode < 200 || httpCode >= 300 {
            let detail = GeminiClient.extractApiErrorMessage(data)
            let friendly = GeminiClient.mapHttpError(httpCode, detail: detail)
            record(requestType, model, durationMs, false, httpCode,
                   detail.isEmpty ? friendly : "\(friendly)\n原始信息：\(detail)")
            throw TranslationError(friendly, httpCode: httpCode)
        }

        do {
            let value = try parser(data, durationMs, model)
            record(requestType, model, durationMs, true, httpCode, "")
            return value
        } catch let e as TranslationError {
            record(requestType, model, durationMs, false, httpCode, e.message)
            throw TranslationError(e.message, httpCode: httpCode)
        }
    }

    private func record(_ type: String, _ model: String, _ ms: Int, _ ok: Bool, _ code: Int, _ reason: String) {
        let entry = RequestLogEntry(requestType: type, modelName: model, durationMs: ms,
                                    success: ok, httpCode: code, errorReason: reason)
        lastLog = entry
        // 注意：日志里绝不输出 API Key
        logger.info("\(entry.summary, privacy: .public)")
    }

    // MARK: - 解析

    static func parseTranslation(_ data: Data, sourceText: String, targetLang: String,
                                 modelName: String, durationMs: Int) throws -> TranslationResult {
        guard let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else {
            throw TranslationError("解析翻译结果失败，请重试")
        }
        if let feedback = root["promptFeedback"] as? [String: Any],
           let reason = feedback["blockReason"] as? String, !reason.isEmpty {
            throw TranslationError("内容被 Gemini 安全策略拦截（\(reason)），请修改后重试")
        }
        let candidateText = extractCandidateText(root)
        if candidateText.isEmpty {
            throw TranslationError("模型未返回翻译结果，请重试")
        }
        guard let jsonData = candidateText.data(using: .utf8),
              let json = (try? JSONSerialization.jsonObject(with: jsonData)) as? [String: Any] else {
            throw TranslationError("模型返回的不是有效 JSON，请重试")
        }
        let translated = ((json["translatedText"] as? String) ?? "").trimmed
        let isEmpty = (json["isEmpty"] as? Bool) ?? false
        if isEmpty || translated.isEmpty {
            throw TranslationError("没有可翻译的内容")
        }
        var sourceLang = ((json["sourceLang"] as? String) ?? "").lowercased()
        if targetLang == LangCode.albanian || targetLang == LangCode.english {
            sourceLang = LangCode.chinese
        } else if sourceLang != LangCode.albanian && sourceLang != LangCode.english {
            sourceLang = LanguageDetector.guessSource(sourceText, target: targetLang)
        }
        return TranslationResult(sourceLang: sourceLang, targetLang: targetLang, sourceText: sourceText,
                                 translatedText: translated, modelName: modelName, durationMs: durationMs)
    }

    /// 读取 candidates[0].content.parts[*].text 并拼接，剥离 ``` 代码块
    static func extractCandidateText(_ root: [String: Any]) -> String {
        guard let candidates = root["candidates"] as? [[String: Any]],
              let first = candidates.first,
              let content = first["content"] as? [String: Any],
              let parts = content["parts"] as? [[String: Any]] else {
            return ""
        }
        var text = ""
        for part in parts {
            if let t = part["text"] as? String {
                text += t
            }
        }
        return stripCodeFence(text.trimmed)
    }

    static func stripCodeFence(_ text: String) -> String {
        guard text.hasPrefix("```") else {
            return text
        }
        guard let newLine = text.firstIndex(of: "\n") else {
            return text.trimmingCharacters(in: CharacterSet(charactersIn: "`")).trimmed
        }
        let rest = String(text[text.index(after: newLine)...])
        if let end = rest.range(of: "```", options: .backwards) {
            return String(rest[..<end.lowerBound]).trimmed
        }
        return rest.trimmed
    }

    static func extractApiErrorMessage(_ data: Data) -> String {
        guard let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let error = root["error"] as? [String: Any],
              let message = error["message"] as? String else {
            return ""
        }
        return message.trimmed
    }

    // MARK: - 错误映射

    static func mapHttpError(_ code: Int, detail: String) -> String {
        switch code {
        case 400:
            if detail.lowercased().contains("api key") {
                return "API Key 格式不正确，请检查 ⚙️ 里保存的 Key"
            }
            return "请求参数有误（400），请检查模型名称或稍后重试"
        case 401, 403:
            return "API Key 无效或没有权限，请检查 Google AI Studio API Key"
        case 402:
            return "当前 API Key 结算余额不足或额度受限（402），请检查 Google AI Studio 结算设置，或换用免费项目的 API Key"
        case 404:
            return "找不到该模型，请在 ⚙️ 里改用 \(ModelConfig.defaultModel)"
        case 429:
            return "请求太频繁或免费额度暂时用完，请稍等片刻再试"
        case 500...599:
            return "Google 服务器暂时繁忙（\(code)），请稍后重试"
        default:
            return "翻译请求失败（错误码 \(code)）"
        }
    }

    static func mapNetworkError(_ error: Error) -> String {
        guard let e = error as? URLError else {
            return "翻译请求发生异常：\(error.localizedDescription)"
        }
        switch e.code {
        case .timedOut:
            return "网络响应超时，请稍后重试"
        case .cannotFindHost, .dnsLookupFailed:
            return "无法连接 Google 服务器（域名解析失败），请检查手机网络"
        case .notConnectedToInternet, .dataNotAllowed, .internationalRoamingOff:
            return "系统不允许联网（\(e.code.rawValue)）：请到 设置 → YiJian → 无线数据，选「无线局域网与蜂窝网络」；并确认手机有网、需要的话开着 VPN"
        case .cannotConnectToHost, .networkConnectionLost:
            return "无法连接 Google 服务器，请检查手机网络或代理"
        case .secureConnectionFailed, .serverCertificateUntrusted, .serverCertificateHasBadDate,
             .serverCertificateNotYetValid, .serverCertificateHasUnknownRoot, .clientCertificateRejected:
            return "HTTPS 安全连接失败，请检查网络环境"
        default:
            return "网络连接异常，请检查网络后重试（\(e.code.rawValue)）"
        }
    }
}
