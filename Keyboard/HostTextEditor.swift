import Foundation

/// 聊天框的最小操作接口（真机上由 textDocumentProxy 实现，自动检查里用模拟聊天框实现）
@MainActor
protocol HostDocument: AnyObject {
    /// 光标前 / 后能看到的文字：iOS 往往只给当前段落或最近一两句，不是全文
    var before: String { get }
    var after: String { get }
    var hasText: Bool { get }
    func move(_ offset: Int)
    func deleteBackward()
}

/// 读取、删除聊天框全文。
/// iOS 每次只给光标附近一小段，所以要移动光标一段一段地读，删除时也要越过分段继续删。
@MainActor
final class HostTextEditor {
    struct ReadResult {
        let text: String
        /// false：没能确认读到了开头（聊天 App 不配合移动光标，或文字太长）
        let complete: Bool
    }

    private struct Context: Equatable {
        let before: String
        let after: String
    }

    private let doc: HostDocument
    private let maxCharacters = 10_000
    private let maxSteps = 1_000
    /// 移动光标的单位：默认按"字"；发现 App 按 UTF-16 计算（表情占 2 格以上）时切换
    private var usesUTF16 = false

    init(_ doc: HostDocument) {
        self.doc = doc
    }

    private var context: Context {
        return Context(before: doc.before, after: doc.after)
    }

    // MARK: - 读取全文

    /// 从末尾往前逐段读取，读完把光标放回末尾
    func readAll() async -> ReadResult {
        let visible = context
        guard await moveToEnd() else {
            return ReadResult(text: visible.before + visible.after, complete: false)
        }
        var text = ""
        var separator = ""
        var misses = 0
        var complete = false
        for _ in 0..<maxSteps {
            let now = context
            if !now.before.isEmpty {
                text = now.before + separator + text
                separator = ""
                misses = 0
                if text.count > maxCharacters {
                    break
                }
                doc.move(-length(now.before))
                guard await waitForChange(from: now, timeoutMs: 400) else {
                    break
                }
                guard await fixShortMove(chunk: now.before) else {
                    break
                }
                continue
            }
            // 光标前看不到字：可能是真正的开头，也可能只是某一段的开头。试着再往前走一格
            doc.move(-1)
            if await waitForChange(from: now, timeoutMs: 200) {
                // 连续空行时上下文不变，之前没看出变化的那几次也是换行
                separator = String(repeating: "\n", count: misses) + crossed(from: now, to: context) + separator
                misses = 0
            } else {
                misses += 1
                // 后面有字时，越过换行一定会看到变化，试一次就够；在空行上则要多试几次
                if !now.after.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || misses >= 3 {
                    complete = true
                    break
                }
            }
        }
        let backAtEnd = await moveToEnd()
        return ReadResult(text: text, complete: complete && backAtEnd)
    }

    /// 刚才往前走的那一格是什么字符（看不出来时就是换行）
    private func crossed(from old: Context, to new: Context) -> String {
        if let c = new.after.first, !c.isNewline, new.after == String(c) + old.after {
            return String(c)
        }
        return "\n"
    }

    /// 段落里有表情时，按"字"移动可能走得不够远，这里检查并补足，避免重复读到同样的字
    private func fixShortMove(chunk: String) async -> Bool {
        let missing = chunk.utf16.count - chunk.count
        if usesUTF16 || missing <= 0 {
            return true
        }
        let head = String(decoding: chunk.utf16.prefix(missing), as: UTF16.self)
        let now = context
        if !now.before.hasSuffix(head) {
            return true
        }
        usesUTF16 = true
        doc.move(-missing)
        return await waitForChange(from: now, timeoutMs: 400)
    }

    // MARK: - 删除全文

    /// 删光聊天框。expected 是之前读到的全文，用来核对删掉的字数够不够。
    /// 返回 false 表示没能确认删干净，调用方不要再填入新内容。
    func clearAll(expected: String = "") async -> Bool {
        guard await moveToEnd() else {
            return false
        }
        let target = visibleCount(expected)
        var deleted = 0
        var probes = 0
        var stuck = 0
        for _ in 0..<maxSteps {
            let now = context
            let enough = deleted * 10 >= target * 9
            if !now.before.isEmpty {
                probes = 0
                for _ in 0..<now.before.count {
                    doc.deleteBackward()
                }
                deleted += visibleCount(now.before)
                if await waitForChange(from: now, timeoutMs: 400) {
                    stuck = 0
                } else {
                    stuck += 1
                    if stuck >= 3 {
                        return false
                    }
                }
            } else if !now.after.isEmpty {
                guard await moveToEnd() else {
                    return false
                }
            } else {
                // 看不到字不等于删完了：再按几次退格，越过换行或空行看看上面还有没有
                let limit = doc.hasText || !enough ? 8 : 2
                if probes >= limit {
                    return enough
                }
                probes += 1
                doc.deleteBackward()
                _ = await waitForChange(from: now, timeoutMs: 100)
            }
        }
        return false
    }

    // MARK: - 工具

    private func moveToEnd() async -> Bool {
        var misses = 0
        for _ in 0..<maxSteps {
            let now = context
            if !now.after.isEmpty {
                misses = 0
                doc.move(length(now.after))
                guard await waitForChange(from: now, timeoutMs: 400) else {
                    return false
                }
                continue
            }
            doc.move(1)
            if await waitForChange(from: now, timeoutMs: 200) {
                misses = 0
            } else {
                misses += 1
                if !now.before.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || misses >= 3 {
                    return true
                }
            }
        }
        return false
    }

    private func length(_ text: String) -> Int {
        return usesUTF16 ? text.utf16.count : text.count
    }

    private func visibleCount(_ text: String) -> Int {
        return text.filter { !$0.isWhitespace }.count
    }

    /// 聊天 App 更新上下文有延迟：等到内容变化并且稳定下来
    private func waitForChange(from old: Context, timeoutMs: Int) async -> Bool {
        var waited = 0
        while waited < timeoutMs {
            await pause()
            waited += 20
            var last = context
            if last == old {
                continue
            }
            for _ in 0..<10 {
                await pause()
                let next = context
                if next == last {
                    break
                }
                last = next
            }
            return true
        }
        return false
    }

    private func pause() async {
        try? await Task.sleep(nanoseconds: 20_000_000)
    }
}
