import Foundation

/// 语音识别 + 翻译的结果：一次请求同时拿到中文版和阿语版，切换键可即时切换
struct VoiceResult {
    let sourceLang: String      // zh / sq / other
    let sourceText: String      // 听写原文
    let chineseText: String
    let albanianText: String
}

/// 语音 Prompt 与请求体（音频 inlineData + 强制 JSON）
enum VoicePrompts {
    static let systemInstruction = """
    你是一名精通中文（普通话）和阿尔巴尼亚语（Shqip）的语音听写与翻译员，熟悉日常聊天口语。

    任务：听用户上传的一段录音（说话人说的可能是中文，也可能是阿尔巴尼亚语），然后：
    1. sourceLang：说话语言，中文填 zh，阿尔巴尼亚语填 sq，其他语言填 other。
    2. sourceText：逐字听写出说话内容（用说话的原语言，去掉"嗯、啊"等无意义口头语，加上合适的标点）。
    3. chineseText：简体中文版本。原话是中文就直接用整理后的听写文字；原话是其他语言就翻译成自然的简体中文。
    4. albanianText：阿尔巴尼亚语版本。原话是阿尔巴尼亚语就直接用整理后的听写文字；原话是中文或其他语言就翻译成自然地道的阿尔巴尼亚日常口语。绝对不要输出英文。
    5. 只有杂音、静音或完全听不清时，isEmpty 设为 true，其余文字字段设为空字符串。

    要求：保留语气、礼貌程度、数字、金额和时间；只做听写和翻译，不回答问题，不加解释、引号或前缀；严格只输出符合 schema 的 JSON。
    """

    static func buildResponseSchema() -> [String: Any] {
        let properties: [String: Any] = [
            "sourceLang": ["type": "STRING", "enum": [LangCode.chinese, LangCode.albanian, LangCode.other]],
            "sourceText": ["type": "STRING"],
            "chineseText": ["type": "STRING"],
            "albanianText": ["type": "STRING"],
            "isEmpty": ["type": "BOOLEAN"]
        ]
        return [
            "type": "OBJECT",
            "properties": properties,
            "required": ["sourceLang", "sourceText", "chineseText", "albanianText", "isEmpty"]
        ]
    }

    static func buildPayload(audioBase64: String, mimeType: String) -> [String: Any] {
        return [
            "systemInstruction": ["parts": [["text": systemInstruction]]],
            "contents": [
                ["role": "user", "parts": [
                    ["text": "请听写这段录音，并按要求同时给出中文版和阿尔巴尼亚语版，只输出 JSON。"],
                    ["inlineData": ["mimeType": mimeType, "data": audioBase64]]
                ]]
            ],
            "generationConfig": [
                "temperature": TranslationPrompts.temperature,
                "responseMimeType": "application/json",
                "responseSchema": buildResponseSchema()
            ]
        ]
    }
}

/// 主 App → 键盘 传递语音结果（不用 App Group，借助系统剪贴板的自定义类型）
/// 剪贴板里同时放：纯文本（中文，方便直接粘贴）+ 自定义类型（JSON，含中阿两版和一个 id）
enum VoiceTransfer {
    static let pasteboardType = "com.yijian.voice-result"
    /// 后台识别失败时，错误提示（UTF-8 文本）放在这个类型里
    static let errorType = "com.yijian.voice-error"
    static let plainTextType = "public.utf8-plain-text"
    /// 结果有效期：10 分钟内回到键盘才自动填入
    static let maxAgeSeconds: Double = 600

    struct Payload {
        let id: String
        let chinese: String
        let albanian: String
        let sourceLang: String
        let timestamp: Double
    }

    static func encode(_ r: VoiceResult) -> Data? {
        let dict: [String: Any] = [
            "id": UUID().uuidString,
            "zh": r.chineseText,
            "sq": r.albanianText,
            "source": r.sourceLang,
            "ts": Date().timeIntervalSince1970
        ]
        return try? JSONSerialization.data(withJSONObject: dict, options: [])
    }

    static func decode(_ data: Data) -> Payload? {
        guard let dict = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let id = dict["id"] as? String,
              let zh = dict["zh"] as? String else {
            return nil
        }
        return Payload(id: id, chinese: zh, albanian: (dict["sq"] as? String) ?? "",
                       sourceLang: (dict["source"] as? String) ?? "",
                       timestamp: (dict["ts"] as? Double) ?? 0)
    }
}
