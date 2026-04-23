//
//  ScriptCacheStore.swift
//  AskAIHost
//
//  缓存脚本仓库：
//  - 将 python -c 的代码落盘到缓存目录再运行，避免引号/换行导致脚本不完整
//  - 记录脚本元信息，便于在设置页查看/复跑/删除/清空
//

import Foundation
import Combine

// MARK: - 脚本记录

struct CachedScriptRecord: Identifiable, Codable, Equatable {
    var id: UUID
    /// 用于“同一脚本”复用的稳定键（去掉 -c 代码后的命令形态 + 工作目录 + 解释器）
    var stableKey: String
    /// 任务 ID：同一次任务执行产生的多个脚本会归档到同一文件夹
    var taskId: String
    var name: String
    var fileName: String
    var interpreter: String
    var createdAt: Date
    var lastRunAt: Date?
    var lastExitCode: Int?
    var lastErrorSnippet: String?
    var workingDirectory: String?
    var originalCommand: String
    var wrappedCommand: String
    var snippet: String

    var filePath: String {
        ScriptCacheStore.shared.scriptsDirectory
            .appendingPathComponent(taskId, isDirectory: true)
            .appendingPathComponent(fileName).path
    }

    private enum CodingKeys: String, CodingKey {
        case id, stableKey, taskId, name, fileName, interpreter, createdAt, lastRunAt,
             lastExitCode, lastErrorSnippet, workingDirectory, originalCommand, wrappedCommand, snippet
    }

    init(
        id: UUID,
        stableKey: String,
        taskId: String,
        name: String,
        fileName: String,
        interpreter: String,
        createdAt: Date,
        lastRunAt: Date?,
        lastExitCode: Int?,
        lastErrorSnippet: String?,
        workingDirectory: String?,
        originalCommand: String,
        wrappedCommand: String,
        snippet: String
    ) {
        self.id = id
        self.stableKey = stableKey
        self.taskId = taskId
        self.name = name
        self.fileName = fileName
        self.interpreter = interpreter
        self.createdAt = createdAt
        self.lastRunAt = lastRunAt
        self.lastExitCode = lastExitCode
        self.lastErrorSnippet = lastErrorSnippet
        self.workingDirectory = workingDirectory
        self.originalCommand = originalCommand
        self.wrappedCommand = wrappedCommand
        self.snippet = snippet
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = (try? c.decode(UUID.self, forKey: .id)) ?? UUID()
        stableKey = (try? c.decode(String.self, forKey: .stableKey)) ?? ""
        taskId = (try? c.decode(String.self, forKey: .taskId)) ?? "legacy"
        name = (try? c.decode(String.self, forKey: .name)) ?? "Python 脚本"
        fileName = (try? c.decode(String.self, forKey: .fileName)) ?? "unknown.py"
        interpreter = (try? c.decode(String.self, forKey: .interpreter)) ?? "python3"
        createdAt = (try? c.decode(Date.self, forKey: .createdAt)) ?? Date()
        lastRunAt = try? c.decode(Date.self, forKey: .lastRunAt)
        lastExitCode = try? c.decode(Int.self, forKey: .lastExitCode)
        lastErrorSnippet = try? c.decode(String.self, forKey: .lastErrorSnippet)
        workingDirectory = try? c.decode(String.self, forKey: .workingDirectory)
        originalCommand = (try? c.decode(String.self, forKey: .originalCommand)) ?? ""
        wrappedCommand = (try? c.decode(String.self, forKey: .wrappedCommand)) ?? ""
        snippet = (try? c.decode(String.self, forKey: .snippet)) ?? ""
    }
}

// MARK: - 仓库

final class ScriptCacheStore: ObservableObject {
    static let shared = ScriptCacheStore()

    @Published private(set) var records: [CachedScriptRecord] = []

    fileprivate let scriptsDirectory: URL
    private let indexURL: URL
    private let fm = FileManager.default
    private let queue = DispatchQueue(label: "supermouse.script-cache-store", qos: .userInitiated)

    private init() {
        let base = fm.urls(for: .cachesDirectory, in: .userDomainMask).first
            ?? fm.temporaryDirectory
        let dir = base.appendingPathComponent("SuperMouse", isDirectory: true)
            .appendingPathComponent("scripts", isDirectory: true)
        scriptsDirectory = dir
        indexURL = dir.appendingPathComponent("index.json")
        ensureDirectories()
        loadIndex()
    }

    // MARK: - 对外 API

    func reload() {
        loadIndex()
    }

    func clearAll() {
        queue.async {
            self.ensureDirectories()
            if let items = try? self.fm.contentsOfDirectory(at: self.scriptsDirectory, includingPropertiesForKeys: nil) {
                for u in items where u.lastPathComponent != self.indexURL.lastPathComponent {
                    try? self.fm.removeItem(at: u)
                }
            }
            self.saveIndex([])
        }
    }

    func delete(id: UUID) {
        queue.async {
            let cur = self.readIndex()
            guard let rec = cur.first(where: { $0.id == id }) else { return }
            let fileURL = self.scriptsDirectory
                .appendingPathComponent(rec.taskId, isDirectory: true)
                .appendingPathComponent(rec.fileName)
            try? self.fm.removeItem(at: fileURL)
            self.saveIndex(cur.filter { $0.id != id })
        }
    }

    func markRan(id: UUID) {
        queue.async {
            var cur = self.readIndex()
            guard let idx = cur.firstIndex(where: { $0.id == id }) else { return }
            cur[idx].lastRunAt = Date()
            self.saveIndex(cur)
        }
    }

    func markRunResult(id: UUID, exitCode: Int, errorSnippet: String?) {
        queue.async {
            var cur = self.readIndex()
            guard let idx = cur.firstIndex(where: { $0.id == id }) else { return }
            cur[idx].lastRunAt = Date()
            cur[idx].lastExitCode = exitCode
            cur[idx].lastErrorSnippet = errorSnippet
            self.saveIndex(cur)
        }
    }

    /// 若命令中包含 python -c / python3 -c，将其代码落盘为脚本并返回替换后的命令 + 记录
    func wrapPythonOneLinerIfNeeded(fullCommand: String, workingDirectory: String?, taskId: String) -> (command: String, record: CachedScriptRecord?) {
        let cmd = fullCommand.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cmd.isEmpty else { return (fullCommand, nil) }

        // 找到第一个 python(-ish) -c 位置（尽量简单可控）
        guard let hit = findPythonDashC(in: cmd) else { return (fullCommand, nil) }
        guard let extracted = extractDashCString(from: cmd, dashCRange: hit.dashCRange) else { return (fullCommand, nil) }

        let interpreter = hit.interpreter
        let stableKey = makeStableKey(fullCommand: cmd,
                                      dashCRange: hit.dashCRange,
                                      extractedArgRange: extracted.argRange,
                                      interpreter: interpreter,
                                      workingDirectory: workingDirectory)

        // 若最近一次同 key 的脚本执行失败（常见 SyntaxError），且属于同一任务：复用同一脚本文件并覆盖内容
        if let reused = reuseIfRecentFailed(stableKey: stableKey, taskId: taskId, newCode: extracted.code, workingDirectory: workingDirectory, interpreter: interpreter, originalCommand: cmd) {
            return (reused.wrappedCommand, reused)
        }

        let id = UUID()
        let ts = Int(Date().timeIntervalSince1970)
        let fileName = "sm_py_\(ts)_\(id.uuidString.prefix(8)).py"
        let taskDir = scriptsDirectory.appendingPathComponent(taskId, isDirectory: true)
        try? fm.createDirectory(at: taskDir, withIntermediateDirectories: true)
        let scriptURL = taskDir.appendingPathComponent(fileName)

        // 写入脚本（保留原样；不额外注入打印，避免改变语义）
        do {
            ensureDirectories()
            try extracted.code.write(to: scriptURL, atomically: true, encoding: .utf8)
        } catch {
            return (fullCommand, nil)
        }

        let scriptPathQuoted = "\"\(scriptURL.path)\""

        // 用脚本路径替换 -c "..."
        let wrapped = replaceDashCArgument(in: cmd, dashCRange: hit.dashCRange, replacement: "\(interpreter) \(scriptPathQuoted)")

        let snippet = extracted.code
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .components(separatedBy: .newlines)
            .prefix(12)
            .joined(separator: "\n")

        let rec = CachedScriptRecord(
            id: id,
            stableKey: stableKey,
            taskId: taskId,
            name: "Python 脚本 \(Date().formatted(date: .abbreviated, time: .shortened))",
            fileName: fileName,
            interpreter: interpreter,
            createdAt: Date(),
            lastRunAt: nil,
            lastExitCode: nil,
            lastErrorSnippet: nil,
            workingDirectory: workingDirectory,
            originalCommand: cmd,
            wrappedCommand: wrapped,
            snippet: snippet
        )

        // 异步落索引（不阻塞命令执行）
        queue.async { self.append(rec) }

        return (wrapped, rec)
    }

    // MARK: - 内部：索引读写

    private func ensureDirectories() {
        try? fm.createDirectory(at: scriptsDirectory, withIntermediateDirectories: true)
    }

    private func loadIndex() {
        queue.async {
            let cur = self.readIndex()
            DispatchQueue.main.async {
                self.records = cur.sorted(by: { $0.createdAt > $1.createdAt })
            }
        }
    }

    private func readIndex() -> [CachedScriptRecord] {
        guard let data = try? Data(contentsOf: indexURL) else { return [] }
        return (try? JSONDecoder().decode([CachedScriptRecord].self, from: data)) ?? []
    }

    private func saveIndex(_ records: [CachedScriptRecord]) {
        let data = (try? JSONEncoder().encode(records)) ?? Data()
        try? data.write(to: indexURL, options: .atomic)
        DispatchQueue.main.async {
            self.records = records.sorted(by: { $0.createdAt > $1.createdAt })
        }
    }

    private func append(_ rec: CachedScriptRecord) {
        var cur = readIndex()
        cur.insert(rec, at: 0)
        // 控制最大数量，防止缓存无限增长
        if cur.count > 200 { cur = Array(cur.prefix(200)) }
        saveIndex(cur)
    }

    private func update(_ rec: CachedScriptRecord) {
        var cur = readIndex()
        if let idx = cur.firstIndex(where: { $0.id == rec.id }) {
            cur[idx] = rec
        } else {
            cur.insert(rec, at: 0)
        }
        if cur.count > 200 { cur = Array(cur.prefix(200)) }
        saveIndex(cur)
    }

    // MARK: - 内部：解析/替换 python -c

    private struct DashCHit {
        var interpreter: String
        var dashCRange: Range<String.Index>
    }

    /// 返回 interpreter 字符串（python3/python）及其后紧随的 "-c" 所在范围（包含 python 与 -c 以及其后的空白）
    private func findPythonDashC(in cmd: String) -> DashCHit? {
        // 仅做最常见两种；更复杂的交给提示词/AI 生成 write_file
        let patterns = ["python3 -c", "python -c"]
        for p in patterns {
            if let r = cmd.range(of: p) {
                let interpreter = p.hasPrefix("python3") ? "python3" : "python"
                // dashCRange 覆盖到 -c 之后的空白，便于后续提取参数
                var end = r.upperBound
                while end < cmd.endIndex, cmd[end].isWhitespace { end = cmd.index(after: end) }
                return DashCHit(interpreter: interpreter, dashCRange: r.lowerBound..<end)
            }
        }
        return nil
    }

    private struct DashCExtracted {
        var code: String
        var argRange: Range<String.Index>
    }

    /// 从 "-c" 之后提取引号包裹的代码字符串（支持单/双引号与反斜杠转义）
    private func extractDashCString(from cmd: String, dashCRange: Range<String.Index>) -> DashCExtracted? {
        var i = dashCRange.upperBound
        guard i < cmd.endIndex else { return nil }

        let quote = cmd[i]
        guard quote == "\"" || quote == "'" else { return nil }
        let startQuote = i
        i = cmd.index(after: i)
        var inEscape = false
        var buf = ""

        while i < cmd.endIndex {
            let ch = cmd[i]
            if inEscape {
                buf.append(ch)
                inEscape = false
            } else if ch == "\\" {
                inEscape = true
            } else if ch == quote {
                let endQuote = i
                let argRange = startQuote...endQuote
                return DashCExtracted(code: buf, argRange: argRange.lowerBound..<cmd.index(after: argRange.upperBound))
            } else {
                buf.append(ch)
            }
            i = cmd.index(after: i)
        }
        return nil
    }

    /// 将 python -c "..." 这段替换成 python "script.py"（保留前后命令）
    private func replaceDashCArgument(in cmd: String, dashCRange: Range<String.Index>, replacement: String) -> String {
        var out = cmd
        // replacement 覆盖 python -c 以及参数本身（引号部分）
        if let extracted = extractDashCString(from: cmd, dashCRange: dashCRange) {
            let fullRange = dashCRange.lowerBound..<extracted.argRange.upperBound
            out.replaceSubrange(fullRange, with: replacement)
        }
        return out
    }

    // MARK: - 去重复用逻辑

    private func makeStableKey(
        fullCommand: String,
        dashCRange: Range<String.Index>,
        extractedArgRange: Range<String.Index>,
        interpreter: String,
        workingDirectory: String?
    ) -> String {
        // 将 -c 的代码参数替换为占位符，得到稳定命令形态
        var normalized = fullCommand
        let fullRange = dashCRange.lowerBound..<extractedArgRange.upperBound
        normalized.replaceSubrange(fullRange, with: "\(interpreter) -c <CODE>")
        let wd = workingDirectory ?? ""
        return "\(interpreter)||\(wd)||\(normalized)"
    }

    private func reuseIfRecentFailed(
        stableKey: String,
        taskId: String,
        newCode: String,
        workingDirectory: String?,
        interpreter: String,
        originalCommand: String
    ) -> CachedScriptRecord? {
        let cur = readIndex()
        guard let rec = cur.first(where: { $0.stableKey == stableKey && $0.taskId == taskId }) else { return nil }

        // 仅在“最近且失败”的情况下复用，避免覆盖用户想保留的历史
        let now = Date()
        let recent = now.timeIntervalSince(rec.createdAt) < 30 * 60
        let failed = (rec.lastExitCode ?? 0) != 0
        if !recent || !failed { return nil }

        let taskDir = scriptsDirectory.appendingPathComponent(rec.taskId, isDirectory: true)
        try? fm.createDirectory(at: taskDir, withIntermediateDirectories: true)
        let scriptURL = taskDir.appendingPathComponent(rec.fileName)
        do {
            ensureDirectories()
            try newCode.write(to: scriptURL, atomically: true, encoding: .utf8)
        } catch {
            return nil
        }

        let snippet = newCode
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .components(separatedBy: .newlines)
            .prefix(12)
            .joined(separator: "\n")

        let scriptPathQuoted = "\"\(scriptURL.path)\""
        // 复跑命令用“解释器 + 脚本路径”即可
        let wrapped = "\(interpreter) \(scriptPathQuoted)"

        var updated = rec
        updated.workingDirectory = workingDirectory
        updated.originalCommand = originalCommand
        updated.wrappedCommand = wrapped
        updated.snippet = snippet
        updated.lastExitCode = nil
        updated.lastErrorSnippet = nil

        queue.async { self.update(updated) }
        return updated
    }
}

