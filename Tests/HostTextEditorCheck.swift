import Foundation

/// 用模拟聊天框检查 HostTextEditor（编译 IPA 之前在 GitHub 的 Mac 上运行，不会打进 App）。
/// 模拟 iOS 的几种表现：只给当前段落、只给最近若干字、更新有延迟、按 UTF-16 移动、不支持移动光标。
@MainActor
final class FakeDocument: HostDocument {
    enum Visible { case all, paragraph, window(Int) }

    private var units: [UInt16]
    private var cursor: Int
    private let visible: Visible
    private let utf16Moves: Bool
    private let movable: Bool
    private let latency: TimeInterval
    private var shown: (String, String) = ("", "")
    private var pending: [(Date, (String, String))] = []

    init(_ text: String, cursor: Int? = nil, visible: Visible, utf16Moves: Bool = true,
         movable: Bool = true, latencyMs: Double = 30) {
        units = Array(text.utf16)
        self.cursor = cursor ?? units.count
        self.visible = visible
        self.utf16Moves = utf16Moves
        self.movable = movable
        latency = latencyMs / 1000
        shown = compute()
    }

    var text: String { return String(decoding: units, as: UTF16.self) }
    var hasText: Bool { return !units.isEmpty }
    var before: String { refresh(); return shown.0 }
    var after: String { refresh(); return shown.1 }

    private func compute() -> (String, String) {
        let b = String(decoding: units[..<cursor], as: UTF16.self)
        let a = String(decoding: units[cursor...], as: UTF16.self)
        switch visible {
        case .all:
            return (b, a)
        case .paragraph:
            return (b.components(separatedBy: "\n").last ?? "", a.components(separatedBy: "\n").first ?? "")
        case .window(let n):
            return (String(b.suffix(n)), String(a.prefix(n)))
        }
    }

    private func refresh() {
        while let first = pending.first, first.0 <= Date() {
            shown = first.1
            pending.removeFirst()
        }
    }

    private func changed() {
        pending.append((Date().addingTimeInterval(latency), compute()))
    }

    func move(_ offset: Int) {
        if !movable {
            return
        }
        var target = cursor + offset
        if !utf16Moves {
            let head = String(decoding: units[..<cursor], as: UTF16.self)
            let tail = String(decoding: units[cursor...], as: UTF16.self)
            target = offset < 0 ? head.dropLast(-offset).utf16.count : cursor + tail.prefix(offset).utf16.count
        }
        cursor = min(max(target, 0), units.count)
        changed()
    }

    func deleteBackward() {
        let head = String(decoding: units[..<cursor], as: UTF16.self)
        guard let last = head.last else {
            return
        }
        let n = String(last).utf16.count
        units.removeSubrange((cursor - n)..<cursor)
        cursor -= n
        changed()
    }
}

@main
struct HostTextEditorCheck {
    @MainActor static var failures = 0

    @MainActor
    static func expect(_ ok: Bool, _ name: String, _ detail: String = "") {
        print(ok ? "通过  \(name)" : "失败  \(name)  \(detail)")
        if !ok {
            failures += 1
        }
    }

    @MainActor
    static func main() async {
        let samples: [(String, String)] = [
            ("短句", "你好，明天几点到？"),
            ("多段列表", "请提供以下文件：\n车辆完整技术参数表（英文版最好，含长宽高、续航等）\n中国整车出厂合格证样本\n能否提供出口用的英文版技术参数"),
            ("连续空行", "第一段\n\n\n第二段\n\n第三段"),
            ("重复段落", "好的\n好的\n好的"),
            ("表情", "你好😀😀请看👨‍👩‍👧图片\n谢谢👍🏻再见\n😀好"),
            ("长文", (1...30).map { "第\($0)句，这是一段比较长的测试文字。" }.joined(separator: ""))
        ]
        let modes: [(String, FakeDocument.Visible)] = [("全文", .all), ("按段", .paragraph), ("按窗口", .window(25))]
        for (name, text) in samples {
            for (mode, visible) in modes {
                for utf16 in [true, false] {
                    let label = "\(name)/\(mode)/\(utf16 ? "UTF16" : "按字")"
                    let doc = FakeDocument(text, visible: visible, utf16Moves: utf16)
                    let editor = HostTextEditor(doc)
                    let result = await editor.readAll()
                    expect(result.complete && result.text == text, "读取 \(label)",
                           "complete=\(result.complete) 读到：\(result.text.debugDescription)")
                    expect(doc.text == text, "读取不改原文 \(label)")
                    let cleared = await editor.clearAll(expected: result.text)
                    expect(cleared && doc.text.isEmpty, "清空 \(label)",
                           "cleared=\(cleared) 剩余：\(doc.text.debugDescription)")
                }
            }
        }

        let middle = FakeDocument(samples[1].1, cursor: 12, visible: .paragraph)
        let middleResult = await HostTextEditor(middle).readAll()
        expect(middleResult.complete && middleResult.text == samples[1].1, "光标在中间也能读全",
               middleResult.text.debugDescription)

        let fixed = FakeDocument(samples[1].1, visible: .paragraph, movable: false)
        let fixedResult = await HostTextEditor(fixed).readAll()
        expect(!fixedResult.complete && fixed.text == samples[1].1, "不能移动光标时报告没读全，且不动原文")

        let empty = FakeDocument("", visible: .all)
        let emptyResult = await HostTextEditor(empty).readAll()
        expect(emptyResult.text.isEmpty, "空聊天框")

        print(failures == 0 ? "全部通过" : "有 \(failures) 项失败")
        exit(failures == 0 ? 0 : 1)
    }
}
