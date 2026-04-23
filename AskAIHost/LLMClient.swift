//
//  LLMClient.swift
//  AskAIHost
//
//  直连厂商 OpenAI 兼容接口
//  系统提示词来自 SystemPromptStore
//  支持纯文本响应（AI 直接回答）和结构化 JSON（操作规划）两种模式

import Foundation

// MARK: - 错误类型

enum LLMError: Error, LocalizedError {
    case notConfigured
    case httpError(Int, String)
    case noContent
    case parseError(String)
    case requestFailed(String)

    var errorDescription: String? {
        switch self {
        case .notConfigured:
            return "AI 服务未配置，请在设置中填写接口地址和 API Key。"
        case .httpError(let code, let body):
            return "请求失败，HTTP \(code)：\(body.prefix(200))"
        case .noContent:
            return "AI 返回内容为空，请检查模型配置。"
        case .parseError(let msg):
            return "AI 返回格式错误：\(msg)"
        case .requestFailed(let msg):
            return "请求失败：\(msg)"
        }
    }
}

// MARK: - LLM 客户端

final class LLMClient {
    static let shared = LLMClient()
    private init() {}

    // MARK: - 构建系统提示词

    private func buildSystemPrompt(for selection: SelectionContext) -> String {
        let ctxLines: [String] = {
            var lines: [String] = []
            if !selection.paths.isEmpty {
                lines.append("选中路径：" + selection.paths.joined(separator: "、"))
            }
            if let text = selection.textSnippet, !text.isEmpty {
                lines.append("选中文字：\(text.prefix(500))")
            }
            if selection.type == "general" || (selection.paths.isEmpty && selection.textSnippet == nil) {
                lines.append("用户通过通用对话模式发起请求，无特定文件/文字上下文。")
            }
            return lines
        }()
        let sessionContext = ctxLines.joined(separator: "\n")
        // 注入运行环境状态，让 AI 知道 git / python / pip 包的可用情况
        let envStatus = EnvironmentChecker.shared.llmContextSummary
        return SystemPromptStore.shared.rendered(sessionContext: sessionContext, envStatus: envStatus)
    }

    // MARK: - 尝试将字符串解析为 AIPlanResponse（容错）

    private func parseResponse(_ raw: String) -> AIPlanResponse {
        let cleaned = raw
            .trimmingCharacters(in: .whitespacesAndNewlines)
            // 兼容模型把 JSON 包在代码块里（开头/结尾可能不在首行/末行）
            .replacingOccurrences(of: "```json", with: "")
            .replacingOccurrences(of: "```", with: "")

        // 优先：整段就是 JSON
        if let parsed = decodePlan(from: cleaned) {
            return parsed
        }

        // 兜底：从混合文本中提取第一段完整 JSON 对象
        if let json = extractFirstJSONObject(from: cleaned),
           let parsed = decodePlan(from: json) {
            return parsed
        }

        // JSON 解析失败 → 当作纯文本回答，包装成 analysis-only 响应
        return AIPlanResponse(analysis: raw.trimmingCharacters(in: .whitespacesAndNewlines),
                              plan: [], operations: [], scheduledJobs: nil)
    }

    private func decodePlan(from s: String) -> AIPlanResponse? {
        let t = s.trimmingCharacters(in: .whitespacesAndNewlines)
        guard t.hasPrefix("{"), let data = t.data(using: .utf8) else { return nil }
        return try? JSONDecoder().decode(AIPlanResponse.self, from: data)
    }

    /// 从任意文本中提取第一段 JSON 对象（从第一个 `{` 到与之匹配的 `}`）
    /// 兼容字符串、转义、以及嵌套对象/数组
    private func extractFirstJSONObject(from text: String) -> String? {
        guard let start = text.firstIndex(of: "{") else { return nil }
        var i = start
        var depth = 0
        var inString = false
        var escape = false

        while i < text.endIndex {
            let ch = text[i]
            if inString {
                if escape {
                    escape = false
                } else if ch == "\\" {
                    escape = true
                } else if ch == "\"" {
                    inString = false
                }
            } else {
                if ch == "\"" {
                    inString = true
                } else if ch == "{" {
                    depth += 1
                } else if ch == "}" {
                    depth -= 1
                    if depth == 0 {
                        let end = text.index(after: i)
                        return String(text[start..<end])
                    }
                }
            }
            i = text.index(after: i)
        }
        return nil
    }

    // MARK: - 非流式调用（测试连接 / 复盘等）

    func chat(messages: [ChatMessage], selection: SelectionContext) async throws -> AIPlanResponse {
        let settings = SettingsStore.shared
        guard settings.isConfigured, let url = URL(string: settings.endpoint) else {
            throw LLMError.notConfigured
        }

        var payload: [[String: Any]] = [
            ["role": "system", "content": buildSystemPrompt(for: selection)]
        ]
        for msg in messages where !msg.isThinking {
            payload.append(["role": msg.role.rawValue, "content": msg.content])
        }

        let body: [String: Any] = ["model": settings.model, "messages": payload]
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.timeoutInterval = 120
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue("Bearer \(settings.apiKey)", forHTTPHeaderField: "Authorization")
        req.httpBody = try JSONSerialization.data(withJSONObject: body)

        let (data, resp) = try await performRequestWithRetry(req)
        if let http = resp as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
            let bodyStr = String(data: data, encoding: .utf8) ?? ""
            throw LLMError.httpError(http.statusCode, bodyStr)
        }

        guard
            let json    = try JSONSerialization.jsonObject(with: data) as? [String: Any],
            let choices = json["choices"] as? [[String: Any]],
            let first   = choices.first,
            let message = first["message"] as? [String: Any],
            let content = message["content"] as? String
        else { throw LLMError.noContent }

        return parseResponse(content)
    }

    // MARK: - 流式调用（主要对话入口，边输出边回调）

    func chatStreaming(
        messages: [ChatMessage],
        selection: SelectionContext,
        onStreamText: @escaping @MainActor (String) -> Void
    ) async throws -> AIPlanResponse {
        let settings = SettingsStore.shared
        guard settings.isConfigured, let url = URL(string: settings.endpoint) else {
            throw LLMError.notConfigured
        }

        var payload: [[String: Any]] = [
            ["role": "system", "content": buildSystemPrompt(for: selection)]
        ]
        for msg in messages where !msg.isThinking {
            payload.append(["role": msg.role.rawValue, "content": msg.content])
        }

        let body: [String: Any] = [
            "model": settings.model,
            "messages": payload,
            "stream": true
        ]

        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.timeoutInterval = 120
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue("Bearer \(settings.apiKey)", forHTTPHeaderField: "Authorization")
        req.httpBody = try JSONSerialization.data(withJSONObject: body)

        let config = URLSessionConfiguration.ephemeral
        config.connectionProxyDictionary = [:]
        config.timeoutIntervalForRequest = 120
        config.timeoutIntervalForResource = 150
        let session = URLSession(configuration: config)

        let (bytes, response) = try await session.bytes(for: req)
        if let http = response as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
            throw LLMError.httpError(http.statusCode, "流式请求失败")
        }

        var accumulated = ""
        for try await line in bytes.lines {
            guard line.hasPrefix("data: ") else { continue }
            let dataPart = String(line.dropFirst(6)).trimmingCharacters(in: .whitespacesAndNewlines)
            if dataPart == "[DONE]" { break }
            guard
                let d       = dataPart.data(using: .utf8),
                let json    = try? JSONSerialization.jsonObject(with: d) as? [String: Any],
                let choices = json["choices"] as? [[String: Any]],
                let delta   = choices.first?["delta"] as? [String: Any],
                let text    = delta["content"] as? String
            else { continue }

            accumulated += text
            let snapshot = accumulated
            await MainActor.run { onStreamText(snapshot) }
        }

        // 某些模型不支持流式或增量为空，回退非流式
        if accumulated.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return try await chat(messages: messages, selection: selection)
        }

        return parseResponse(accumulated)
    }

    // MARK: - 执行后复盘（判断是否达成目标，产出修复操作）

    func reviewAfterExecution(
        messages: [ChatMessage],
        selection: SelectionContext,
        executionResults: [ExecutionResult],
        extraInstruction: String? = nil
    ) async throws -> AIPlanResponse {
        let resultsText = executionResults.isEmpty
            ? "暂无执行结果。"
            : executionResults.map { r in
                "- [\(r.success ? "成功" : "失败")] \(r.operationType) \(r.targetPath ?? "") => \(r.message)"
            }.joined(separator: "\n")

        let extra = (extraInstruction?.trimmingCharacters(in: .whitespacesAndNewlines)).flatMap { $0.isEmpty ? nil : $0 }
        let extraBlock = extra == nil ? "" : "\n\n补充要求：\n\(extra!)\n"

        let reviewInstruction = """
你现在需要做执行结果复盘：
1) 根据用户原始需求和下方执行结果，判断是否已达成目标。
2) 若已达成：analysis 明确写"已达成目标"，operations 返回空数组。
3) 若未达成：analysis 解释差距，给出最小必要的修复操作到 operations。
4) 已成功的操作不要重复；优先修复失败项。

强制输出格式要求：
- 你必须输出“情形 B”的纯 JSON（从 `{` 开始到 `}` 结束），禁止输出任何纯文本、Markdown 或代码块。
- 若未达成目标但你无法确定下一步如何操作：在 analysis 里提出需要用户补充的最少问题，同时 operations 返回空数组。
\(extraBlock)

执行结果：
\(resultsText)
"""
        let reviewMessage = ChatMessage(role: .system, content: reviewInstruction)
        return try await chat(messages: messages + [reviewMessage], selection: selection)
    }

    // MARK: - 网络请求（直连优先，超时回退系统代理）

    private func performRequestWithRetry(_ req: URLRequest) async throws -> (Data, URLResponse) {
        let directConfig = URLSessionConfiguration.ephemeral
        directConfig.connectionProxyDictionary = [:]
        directConfig.timeoutIntervalForRequest = 120
        directConfig.timeoutIntervalForResource = 150
        let directSession = URLSession(configuration: directConfig)

        do {
            return try await directSession.data(for: req)
        } catch {
            if let urlErr = error as? URLError, urlErr.code == .timedOut {
                do {
                    return try await URLSession.shared.data(for: req)
                } catch {
                    throw LLMError.requestFailed(error.localizedDescription)
                }
            }
            throw LLMError.requestFailed(error.localizedDescription)
        }
    }
}
