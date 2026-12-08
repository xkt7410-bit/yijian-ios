import Foundation

/// 本地确定翻译方向（不依赖模型自行判断，从根源上杜绝"中文被翻成英文"）：
/// - 含中文且以中文为主 → 目标：阿尔巴尼亚语
/// - 阿尔巴尼亚语 / 英语（拉丁字母为主）→ 目标：中文
enum LanguageDetector {
    static func isHan(_ v: UInt32) -> Bool {
        return (v >= 0x4E00 && v <= 0x9FFF) ||
            (v >= 0x3400 && v <= 0x4DBF) ||
            (v >= 0xF900 && v <= 0xFAFF) ||
            (v >= 0x20000 && v <= 0x2A6DF)
    }

    static func isLatinLetter(_ v: UInt32) -> Bool {
        return (v >= 0x41 && v <= 0x5A) ||
            (v >= 0x61 && v <= 0x7A) ||
            (v >= 0xC0 && v <= 0x24F && v != 0xD7 && v != 0xF7)
    }

    /// 返回本次翻译的目标语言代码："sq" 或 "zh"
    static func decideTarget(_ text: String) -> String {
        var han = 0
        var latin = 0
        for scalar in text.unicodeScalars {
            let v = scalar.value
            if isHan(v) {
                han += 1
            } else if isLatinLetter(v) {
                latin += 1
            }
        }
        if han == 0 {
            return LangCode.chinese
        }
        // 一个汉字约等于一个词，一个拉丁单词约 4~6 个字母，按 1:3 衡量谁占主导
        return han * 3 >= latin ? LangCode.albanian : LangCode.chinese
    }

    /// 目标为中文时，原文推断为阿语或英语（仅用于显示，最终以模型返回为准）
    static func guessSource(_ text: String, target: String) -> String {
        if target == LangCode.albanian {
            return LangCode.chinese
        }
        let lower = text.lowercased()
        if lower.contains("ë") || lower.contains("ç") {
            return LangCode.albanian
        }
        return LangCode.other
    }
}
