//
//  SessionStore.swift
//  AskAIHost
//
//  管理所有对话会话，负责驱动 LLM 调用、执行器、调度器

import Foundation
import Combine

@MainActor
class SessionStore: ObservableObject {
    static let shared = SessionStore()

    @Published var sessions: [Session] = []
    @Published var currentSession: Session?

    private let persistenceURL: URL = {
        let dir = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".supermouse", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("sessions.json")
    }()

    private init() {
        loadFromDisk()
    }

    // MARK: - 创建新会话（由 Finder 扩展或菜单触发）

    @discardableResult
    func createSession(with selection: SelectionContext) -> Session {
        let session = Session(selection: selection)
        sessions.insert(session, at: 0)
        currentSession = session
        saveToDisk()
        return session
    }

    // MARK: - 发送用户消息，驱动完整的 AI → 执行 流程

    func sendMessage(_ text: String, in session: Session) async {
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        guard !session.isLoading else { return }

        let userMsg = ChatMessage(role: .user, content: text)
        session.messages.append(userMsg)
        let preprocess = preprocessUserInput(text, in: session)
        if !preprocess.notice.isEmpty {
            session.messages.append(ChatMessage(role: .assistant, content: preprocess.notice))
        }
        session.isLoading = true

        defer { session.isLoading = false }

        do {
            session.messages.append(ChatMessage(role: .assistant, content: "🧭 已进入规划阶段", isThinking: false))
            let thinkingId = UUID()
            session.messages.append(ChatMessage(
                id: thinkingId,
                role: .assistant,
                content: "思考中...",
                isThinking: true
            ))

            var llmMessages = session.messages
            if let lastUserIndex = llmMessages.lastIndex(where: { $0.role == .user }) {
                llmMessages[lastUserIndex].content = preprocess.llmText
            }

            let response = try await LLMClient.shared.chatStreaming(
                messages: llmMessages,
                selection: session.selection
            ) { streamText in
                if let idx = session.messages.firstIndex(where: { $0.id == thinkingId }) {
                    session.messages[idx].content = streamText.isEmpty ? "思考中..." : streamText
                }
            }
            if let idx = session.messages.firstIndex(where: { $0.id == thinkingId }) {
                session.messages[idx].content += "\n\n（思考完成，可折叠查看）"
            }

            // AI 分析文字写入会话
            let aiMsg = ChatMessage(role: .assistant, content: response.analysis)
            session.messages.append(aiMsg)

            session.messages.append(ChatMessage(role: .assistant, content: "⚙️ 已进入执行阶段"))
            let hasPendingSensitive = await executePlan(response, in: session, fromReview: false)
            if !hasPendingSensitive {
                session.messages.append(ChatMessage(role: .assistant, content: "🔍 已进入复盘阶段"))
                await runReviewLoop(in: session)
            }
            saveToDisk()

        } catch {
            session.messages.append(ChatMessage(
                role: .assistant,
                content: "❌ 出错了：\(error.localizedDescription)"
            ))
            saveToDisk()
        }
    }

    // MARK: - 用户确认执行高敏感操作

    func confirmSensitiveOperations(in session: Session) async {
        let ops = session.pendingSensitive
        guard !ops.isEmpty else { return }
        session.pendingSensitive = []

        session.isLoading = true
        defer { session.isLoading = false }

        let results = await FileExecutor.shared.execute(operations: ops, rootPath: session.rootPath)
        session.executionResults.append(contentsOf: results)
        session.messages.append(ChatMessage(
            role: .assistant,
            content: buildExecutionSummary(results, title: "✅ 已执行确认操作")
        ))
        if session.shouldContinueReviewAfterSensitive {
            session.shouldContinueReviewAfterSensitive = false
            await runReviewLoop(in: session)
        }
        saveToDisk()
    }

    // MARK: - 删除会话

    func deleteSession(_ session: Session) {
        sessions.removeAll { $0.id == session.id }
        if currentSession?.id == session.id {
            currentSession = sessions.first
        }
        saveToDisk()
    }

    // MARK: - 执行结果反馈文案

    private func buildExecutionSummary(_ results: [ExecutionResult], title: String) -> String {
        guard !results.isEmpty else { return "\(title)\n（无执行项）" }
        let success = results.filter(\.success).count
        let failed = results.count - success
        let lines = results.prefix(6).map { r in
            let mark = r.success ? "•" : "• ❌"
            return "\(mark) \(r.message)"
        }
        let more = results.count > 6 ? "\n…其余 \(results.count - 6) 条请查看执行结果面板" : ""
        return "\(title)：\(success) 成功 / \(failed) 失败\n" + lines.joined(separator: "\n") + more
    }

    // MARK: - 计划执行 + 自动复盘

    /// 执行 AI 计划，返回是否有待确认高敏感操作
    private func executePlan(_ response: AIPlanResponse, in session: Session, fromReview: Bool) async -> Bool {
        let safeOps      = response.operations.filter { !$0.type.isSensitive }
        let sensitiveOps = response.operations.filter {  $0.type.isSensitive }

        if !safeOps.isEmpty {
            let results = await FileExecutor.shared.execute(operations: safeOps, rootPath: session.rootPath)
            session.executionResults.append(contentsOf: results)
            session.messages.append(ChatMessage(
                role: .assistant,
                content: buildExecutionSummary(results, title: fromReview ? "🔧 修复执行结果" : "✅ 已执行操作")
            ))
        }

        if !sensitiveOps.isEmpty {
            session.pendingSensitive = sensitiveOps
            session.shouldContinueReviewAfterSensitive = fromReview
            let warning = "⚠️ 以下高敏感操作需要确认后执行：\n" +
                sensitiveOps.compactMap { op in
                    "• \(op.type.displayName)：\(op.targetPath ?? "")"
                }.joined(separator: "\n")
            session.messages.append(ChatMessage(role: .assistant, content: warning))
            return true
        }

        if let jobs = response.scheduledJobs, !jobs.isEmpty {
            for def in jobs { SchedulerManager.shared.addJob(def) }
            let names = jobs.map(\.name).joined(separator: "、")
            session.messages.append(ChatMessage(
                role: .assistant,
                content: "⏰ 已为你创建 \(jobs.count) 个定时任务：\(names)"
            ))
        }
        saveToDisk()
        return false
    }

    /// 多轮复盘，最多 3 轮：达成目标则停止；未达成则继续修复
    private func runReviewLoop(in session: Session, maxRounds: Int = 3) async {
        for round in 1...maxRounds {
            let recentResults = Array(session.executionResults.suffix(20))
            if recentResults.isEmpty { return }

            do {
                let review = try await LLMClient.shared.reviewAfterExecution(
                    messages: session.messages,
                    selection: session.selection,
                    executionResults: recentResults
                )
                let reviewText = review.analysis.trimmingCharacters(in: .whitespacesAndNewlines)
                if !reviewText.isEmpty {
                    session.messages.append(ChatMessage(
                        role: .assistant,
                        content: "🔍 第 \(round) 轮复盘：\(reviewText)"
                    ))
                }

                if review.operations.isEmpty {
                    // 模型认为目标已达成，停止迭代
                    return
                }

                let hasPendingSensitive = await executePlan(review, in: session, fromReview: true)
                if hasPendingSensitive {
                    // 等用户确认后再继续
                    saveToDisk()
                    return
                }
            } catch {
                session.messages.append(ChatMessage(
                    role: .assistant,
                    content: "⚠️ 复盘阶段失败：\(error.localizedDescription)"
                ))
                saveToDisk()
                return
            }
        }
        session.messages.append(ChatMessage(
            role: .assistant,
            content: "ℹ️ 已达到最大复盘轮次，若结果仍不理想请继续补充要求，我会继续修复。"
        ))
        saveToDisk()
    }

    // MARK: - 会话持久化

    private struct StoredSession: Codable {
        var id: UUID
        var selection: SelectionContext
        var createdAt: Date
        var messages: [ChatMessage]
        var executionResults: [ExecutionResult]
        var pendingSensitive: [Operation]
    }

    private func saveToDisk() {
        let stored = sessions.map { s in
            StoredSession(
                id: s.id,
                selection: s.selection,
                createdAt: s.createdAt,
                messages: s.messages,
                executionResults: s.executionResults,
                pendingSensitive: s.pendingSensitive
            )
        }
        do {
            let data = try JSONEncoder().encode(stored)
            try data.write(to: persistenceURL, options: .atomic)
        } catch {
            // 忽略持久化失败，避免影响主流程
        }
    }

    private func loadFromDisk() {
        guard let data = try? Data(contentsOf: persistenceURL),
              let stored = try? JSONDecoder().decode([StoredSession].self, from: data)
        else { return }

        let restored = stored.map { item -> Session in
            let s = Session(id: item.id, selection: item.selection, createdAt: item.createdAt)
            s.messages = item.messages
            s.executionResults = item.executionResults
            s.pendingSensitive = item.pendingSensitive
            return s
        }
        sessions = restored
        currentSession = restored.first
    }

    // MARK: - @ 路径引用处理

    private struct PreprocessResult {
        var llmText: String
        var notice: String
    }

    private func preprocessUserInput(_ original: String, in session: Session) -> PreprocessResult {
        var notices: [String] = []

        if containsAtSpacePattern(original) {
            notices.append("⚠️ 检测到 `@ `，@ 后请紧跟路径，例如 `@/Users/me/a.txt`。")
        }

        let refs = extractReferenceTokens(from: original)
        if refs.isEmpty {
            return PreprocessResult(llmText: original, notice: notices.joined(separator: "\n"))
        }

        var loadedBlocks: [String] = []
        var loadedCount = 0
        var failedRefs: [String] = []
        for token in refs {
            let resolved = resolveReferencePath(token, rootPath: session.rootPath)
            guard let content = readReferenceContent(path: resolved) else {
                failedRefs.append(token)
                continue
            }
            loadedCount += 1
            loadedBlocks.append("### \(resolved)\n\(content)")
        }

        if loadedCount > 0 {
            notices.append("📎 已加载 \(loadedCount) 个 @ 引用文件供 AI 规划使用。")
        }
        if !failedRefs.isEmpty {
            notices.append("⚠️ 以下引用读取失败：\(failedRefs.joined(separator: "、"))")
        }

        let llmText: String
        if loadedBlocks.isEmpty {
            llmText = original
        } else {
            llmText = original + "\n\n[引用文件上下文]\n" + loadedBlocks.joined(separator: "\n\n")
        }
        return PreprocessResult(llmText: llmText, notice: notices.joined(separator: "\n"))
    }

    private func containsAtSpacePattern(_ text: String) -> Bool {
        text.hasPrefix("@") && text.hasSuffix(" ")
    }

    private func extractReferenceTokens(from text: String) -> [String] {
        let pattern = "(^|\\s)@([^\\s]+)"
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return [] }
        let ns = text as NSString
        let matches = regex.matches(in: text, range: NSRange(location: 0, length: ns.length))
        return matches.compactMap { m in
            guard m.numberOfRanges >= 3 else { return nil }
            var token = ns.substring(with: m.range(at: 2))
            token = token.trimmingCharacters(in: CharacterSet(charactersIn: ",.;:，。；："))
            return token.isEmpty ? nil : token
        }
    }

    private func resolveReferencePath(_ raw: String, rootPath: String) -> String {
        if raw.hasPrefix("~") {
            return (raw as NSString).expandingTildeInPath
        }
        if raw.hasPrefix("/") {
            return raw
        }
        return URL(fileURLWithPath: rootPath).appendingPathComponent(raw).path
    }

    private func readReferenceContent(path: String) -> String? {
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: path, isDirectory: &isDir) else { return nil }

        if isDir.boolValue {
            guard let items = try? FileManager.default.contentsOfDirectory(atPath: path) else { return nil }
            let preview = items.prefix(200).joined(separator: "\n")
            return "【目录列表】\n\(preview)"
        }

        guard let data = try? Data(contentsOf: URL(fileURLWithPath: path)) else { return nil }
        guard var text = String(data: data, encoding: .utf8) else { return nil }
        if text.count > 6000 {
            text = String(text.prefix(6000)) + "\n...[内容过长，已截断]"
        }
        return "【文件内容】\n\(text)"
    }
}
