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

    /// 对外暴露：立即持久化会话（用于回滚后恢复对话）
    func flushToDisk() {
        saveToDisk()
    }

    // MARK: - 创建新会话（Finder 扩展、热键浮窗、或菜单直接新建均可）

    /// 无参数版本：创建通用空白对话（工具栏「+」按钮使用）
    @discardableResult
    func createSession() -> Session {
        createSession(with: SelectionContext(type: "general"))
    }

    @discardableResult
    func createSession(with selection: SelectionContext) -> Session {
        let session = Session(selection: selection)
        // 无指向会话（未选中路径）默认使用应用缓存目录作为工作根目录，避免在用户主目录初始化 git
        if selection.paths.isEmpty {
            session.workingRootOverride = makeSessionWorkingDir(sessionId: session.id)
        }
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
                id: thinkingId, role: .assistant,
                content: "思考中...", isThinking: true
            ))

            // 读取 Office 文件内容并注入上下文
            let officeCtx = buildOfficeContext(for: session)

            var llmMessages = session.messages
            if let lastUserIndex = llmMessages.lastIndex(where: { $0.role == .user }) {
                var enriched = preprocess.llmText
                if !officeCtx.isEmpty {
                    enriched = "[已读取的 Office 文件内容]\n\(officeCtx)\n\n[用户消息]\n\(enriched)"
                }
                llmMessages[lastUserIndex].content = enriched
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

            // AI 分析/回答写入会话
            if !response.analysis.isEmpty {
                session.messages.append(ChatMessage(role: .assistant, content: response.analysis))
            }

            // 纯文本回答（无操作、无定时任务）：直接结束，不进入执行流程
            let hasOps  = !response.operations.isEmpty
            let hasJobs = !(response.scheduledJobs?.isEmpty ?? true)

            if !hasOps && !hasJobs {
                saveToDisk()
                return
            }

            let taskId = makeTaskId(session: session)
            session.messages.append(ChatMessage(role: .assistant, content: "⚙️ 已进入执行阶段"))

            // 执行前：git 自动快照（保存当前状态）
            await gitSnapshotBefore(session: session, operationDesc: String(text.prefix(40)))

            let hasPendingSensitive = await executePlan(response, in: session, fromReview: false, taskId: taskId)
            if !hasPendingSensitive {
                // 执行后：git 快照（记录变更结果）
                await gitSnapshotAfter(session: session)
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

    // MARK: - Office 文件上下文注入

    /// 读取会话选中路径中的 Office 文件内容，返回可注入 LLM 的文本
    private func buildOfficeContext(for session: Session) -> String {
        let officePaths = session.selection.paths.filter {
            OfficeFileType.detect(at: $0) != nil
        }
        guard !officePaths.isEmpty else { return "" }

        let contents = officePaths.compactMap { path -> String? in
            OfficeFileReader.shared.readContent(from: path)?.contextSummary
        }
        return contents.joined(separator: "\n\n")
    }

    // MARK: - Git 自动快照

    private func gitSnapshotBefore(session: Session, operationDesc: String) async {
        let git = GitManager.shared
        guard git.isGitInstalled else { return }
        let path = session.rootPath
        // 静默初始化（若尚未有 git 仓库）
        await git.ensureRepo(at: path)
        let ok = await git.snapshot(at: path, message: "执行前快照：\(operationDesc)")
        if ok {
            if let head = await git.headHash(at: path) {
                SessionSnapshotStore.shared.saveSnapshot(
                    session: session,
                    commitHash: head,
                    title: "执行前快照：\(operationDesc)"
                )
            }
            session.messages.append(ChatMessage(
                role: .assistant,
                content: "🧾 已创建版本快照（执行前）。如需回滚可点工具栏「版本历史 / 回滚」。"
            ))
        }
    }

    private func gitSnapshotAfter(session: Session) async {
        let git = GitManager.shared
        guard git.isGitInstalled, git.hasRepo(at: session.rootPath) else { return }
        let ok = await git.snapshot(at: session.rootPath, message: "AI 操作完成")
        if ok {
            if let head = await git.headHash(at: session.rootPath) {
                SessionSnapshotStore.shared.saveSnapshot(
                    session: session,
                    commitHash: head,
                    title: "AI 操作完成"
                )
            }
            session.messages.append(ChatMessage(
                role: .assistant,
                content: "🧾 已创建版本快照（执行后）。如结果不符合预期可在「版本历史 / 回滚」恢复。"
            ))
        }
    }

    // MARK: - 用户确认执行高敏感操作

    func confirmSensitiveOperations(in session: Session) async {
        let ops = session.pendingSensitive
        guard !ops.isEmpty else { return }
        session.pendingSensitive = []

        session.isLoading = true
        defer { session.isLoading = false }

        let results = await FileExecutor.shared.execute(operations: ops, rootPath: session.rootPath, taskId: makeTaskId(session: session))
        session.executionResults.append(contentsOf: results)
        session.messages.append(ChatMessage(
            role: .assistant,
            content: buildExecutionSummary(results, title: "✅ 已执行确认操作")
        ))
        if session.shouldContinueReviewAfterSensitive {
            session.shouldContinueReviewAfterSensitive = false
            await gitSnapshotAfter(session: session)
            await runReviewLoop(in: session)
        } else {
            await gitSnapshotAfter(session: session)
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
    private func executePlan(_ response: AIPlanResponse, in session: Session, fromReview: Bool, taskId: String) async -> Bool {
        let safeOps      = response.operations.filter { !$0.type.isSensitive }
        let sensitiveOps = response.operations.filter {  $0.type.isSensitive }

        if !safeOps.isEmpty {
            let results = await FileExecutor.shared.execute(operations: safeOps, rootPath: session.rootPath, taskId: taskId)
            session.executionResults.append(contentsOf: results)
            session.messages.append(ChatMessage(
                role: .assistant,
                content: buildExecutionSummary(results, title: fromReview ? "🔧 修复执行结果" : "✅ 已执行操作")
            ))

            // 对“无输出但可能成功/失败”的破坏性命令做自动验证，给复盘提供证据（例如 rm -rf 清空目录）
            let verifyResults = await runAutoVerifications(for: safeOps, in: session, taskId: taskId)
            if !verifyResults.isEmpty {
                session.executionResults.append(contentsOf: verifyResults)
                session.messages.append(ChatMessage(
                    role: .assistant,
                    content: buildExecutionSummary(verifyResults, title: "🔎 自动验证结果")
                ))
            }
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

    private func runAutoVerifications(for ops: [Operation], in session: Session, taskId: String) async -> [ExecutionResult] {
        func needsVerify(_ cmd: String) -> Bool {
            let c = cmd.lowercased()
            return c.contains("rm -rf")
                || c.contains("-exec rm")
                || c.contains("trash ")
                || c.contains("mv ")
        }

        var verifyOps: [Operation] = []
        for op in ops {
            guard op.type == .shell else { continue }
            guard let cmd = op.payload?.command, !cmd.isEmpty, needsVerify(cmd) else { continue }
            guard let target = op.targetPath, !target.isEmpty else { continue }

            // 用 ls -A 给出“是否为空”的可见证据；限制输出行数避免刷屏
            let verifyCmd = "cd \"\(target)\" && echo \"[ls -A]\" && (ls -A | head -n 200) && echo \"[count]\" && (ls -A | wc -l | tr -d ' ')"
            var payload = OperationPayload()
            payload.command = verifyCmd
            let v = Operation(type: .shell, targetPath: target, payload: payload)
            verifyOps.append(v)
        }

        guard !verifyOps.isEmpty else { return [] }
        return await FileExecutor.shared.execute(operations: verifyOps, rootPath: session.rootPath, taskId: taskId)
    }

    private func makeTaskId(session: Session) -> String {
        let ts = Int(Date().timeIntervalSince1970)
        let short = session.id.uuidString.prefix(8)
        return "task_\(ts)_\(short)"
    }

    /// 多轮复盘，最多 3 轮：达成目标则停止；未达成则继续修复
    private func runReviewLoop(in session: Session, maxRounds: Int = 3) async {
        func isAchieved(_ text: String) -> Bool {
            text.trimmingCharacters(in: .whitespacesAndNewlines).contains("已达成目标")
        }
        func opSignature(_ op: Operation) -> String {
            let t = op.type.rawValue
            let p = op.targetPath ?? ""
            let cmd = op.payload?.command ?? ""
            let nn = op.payload?.newName ?? ""
            let dst = op.payload?.destinationPath ?? ""
            let contentLen = op.payload?.content.map { "\($0.count)" } ?? ""
            return [t, p, cmd, nn, dst, contentLen].joined(separator: "|")
        }
        var attemptedFixes = Set<String>()

        for round in 1...maxRounds {
            let recentResults = Array(session.executionResults.suffix(20))
            if recentResults.isEmpty { return }

            do {
                var review = try await LLMClient.shared.reviewAfterExecution(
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
                    // 若明确已达成：停止；否则尝试强制再生成一次最小修复操作
                    if isAchieved(reviewText) { return }
                    session.messages.append(ChatMessage(
                        role: .assistant,
                        content: "⚠️ 复盘认为未达成，但未给出可执行修复操作，正在重新生成修复计划"
                    ))
                    review = try await LLMClient.shared.reviewAfterExecution(
                        messages: session.messages,
                        selection: session.selection,
                        executionResults: recentResults,
                        extraInstruction: "你刚才没有给出 operations。若未达成目标：必须给出至少 1 条最小必要且可直接执行的 operations（优先 shell 方式进行修复或自动探测），除非确实只能等待用户补充信息。"
                    )
                    let retryText = review.analysis.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !retryText.isEmpty {
                        session.messages.append(ChatMessage(
                            role: .assistant,
                            content: "🔁 修复计划补全：\(retryText)"
                        ))
                    }
                    if review.operations.isEmpty {
                        // 仍无可执行操作：只能结束并等待用户补充
                        return
                    }
                }

                // 去重：避免同一修复操作在复盘轮次内反复执行
                let filteredOps = review.operations.filter { op in
                    let sig = opSignature(op)
                    if attemptedFixes.contains(sig) { return false }
                    attemptedFixes.insert(sig)
                    return true
                }
                if filteredOps.isEmpty {
                    session.messages.append(ChatMessage(
                        role: .assistant,
                        content: "ℹ️ 检测到复盘给出的修复操作与已尝试内容重复，停止自动迭代以避免死循环。"
                    ))
                    return
                }
                review.operations = filteredOps

                session.messages.append(ChatMessage(
                    role: .assistant,
                    content: "🔁 未达成目标，开始第 \(round) 轮自动修复执行"
                ))
                let hasPendingSensitive = await executePlan(review, in: session, fromReview: true, taskId: makeTaskId(session: session))
                if hasPendingSensitive {
                    // 等用户确认后再继续
                    saveToDisk()
                    return
                }

                // 修复执行完成后也做一次快照，便于回滚与追踪
                await gitSnapshotAfter(session: session)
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
        var workingRootOverride: String?
    }

    private func saveToDisk() {
        let stored = sessions.map { s in
            StoredSession(
                id: s.id,
                selection: s.selection,
                createdAt: s.createdAt,
                messages: s.messages,
                executionResults: s.executionResults,
                pendingSensitive: s.pendingSensitive,
                workingRootOverride: s.workingRootOverride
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
            s.workingRootOverride = item.workingRootOverride
            return s
        }
        sessions = restored
        currentSession = restored.first
    }

    private func makeSessionWorkingDir(sessionId: UUID) -> String {
        let base = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        let dir = base
            .appendingPathComponent("SuperMouse", isDirectory: true)
            .appendingPathComponent("sessions", isDirectory: true)
            .appendingPathComponent(sessionId.uuidString, isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.path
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
