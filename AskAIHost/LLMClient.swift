//
//  LLMClient.swift
//  AskAIHost
//
//  直连厂商 OpenAI 兼容接口，用系统提示词约束输出 AIPlanResponse JSON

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

    // 系统提示词：要求模型严格输出 AIPlanResponse JSON
    private let systemPrompt = """
你是一个本地文件系统智能助手，负责根据用户需求生成自动化执行计划。
请严格按照以下 JSON 结构回答，不要输出任何 Markdown、代码块符号或额外解释，仅输出纯 JSON：

{
  "analysis": "对用户需求的中文分析（必填）",
  "plan": ["步骤1描述", "步骤2描述"],
  "operations": [
    {
      "type": "rename | create_file | write_file | delete | move | shell",
      "targetPath": "相对于会话根目录的路径，或绝对路径",
      "payload": {
        "newName": "重命名时的新名称",
        "content": "写入文件时的完整内容",
        "destinationPath": "移动时的目标路径",
        "command": "shell 命令字符串",
        "arguments": ["额外参数1"]
      }
    }
  ],
  "scheduledJobs": [
    {
      "name": "任务名称",
      "cron": "cron 表达式，例如 0 10 * * * 表示每天10点",
      "rootPath": "任务根目录绝对路径",
      "operationsTemplate": [],
      "enabled": true
    }
  ],
  "toolCalls": []
}

规则：
- payload 只需包含本次操作实际用到的字段
- 如果没有定时任务或工具调用，对应字段用空数组
- delete 和 move 是高敏感操作，会在执行前让用户确认
- shell 操作的 command 字段写完整的 shell 命令字符串
- analysis 必须结合当前用户任务给出具体思考，不要使用固定模板句
"""

    func chat(messages: [ChatMessage], selection: SelectionContext) async throws -> AIPlanResponse {
        let settings = SettingsStore.shared
        guard settings.isConfigured, let url = URL(string: settings.endpoint) else {
            throw LLMError.notConfigured
        }

        // 构造上下文说明消息
        let contextContent: String = {
            var lines = ["当前操作上下文：", "- 类型：\(selection.type)"]
            if !selection.paths.isEmpty {
                lines.append("- 选中路径：" + selection.paths.joined(separator: "、"))
            }
            if let text = selection.textSnippet, !text.isEmpty {
                lines.append("- 选中文本内容：\(text.prefix(500))")
            }
            return lines.joined(separator: "\n")
        }()

        // 拼接 messages：system → context → 对话历史
        var payload: [[String: Any]] = [
            ["role": "system",  "content": systemPrompt],
            ["role": "user",    "content": contextContent],
        ]
        for msg in messages {
            payload.append(["role": msg.role.rawValue, "content": msg.content])
        }

        let body: [String: Any] = ["model": settings.model, "messages": payload]

        var req = URLRequest(url: url)
        req.httpMethod  = "POST"
        req.timeoutInterval = 120
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue("Bearer \(settings.apiKey)", forHTTPHeaderField: "Authorization")
        req.httpBody = try JSONSerialization.data(withJSONObject: body)

        let (data, resp) = try await performRequestWithRetry(req)

        if let http = resp as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
            let body = String(data: data, encoding: .utf8) ?? ""
            throw LLMError.httpError(http.statusCode, body)
        }

        // 解析 OpenAI 兼容格式取出 content
        guard
            let json     = try JSONSerialization.jsonObject(with: data) as? [String: Any],
            let choices  = json["choices"] as? [[String: Any]],
            let first    = choices.first,
            let message  = first["message"] as? [String: Any],
            let content  = message["content"] as? String
        else {
            throw LLMError.noContent
        }

        // 清除模型可能误输出的 Markdown 代码块
        let cleaned = content
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "^```json\\s*\\n?", with: "", options: .regularExpression)
            .replacingOccurrences(of: "^```\\s*\\n?",     with: "", options: .regularExpression)
            .replacingOccurrences(of: "\\n?```$",          with: "", options: .regularExpression)

        guard let jsonData = cleaned.data(using: .utf8) else {
            throw LLMError.parseError("无法将返回内容转为 UTF-8 数据")
        }

        do {
            return try JSONDecoder().decode(AIPlanResponse.self, from: jsonData)
        } catch {
            throw LLMError.parseError("\(error.localizedDescription)\n\n原始内容：\(cleaned.prefix(400))")
        }
    }

    /// 流式规划：边输出边回调（用于“思考流”展示）
    func chatStreaming(
        messages: [ChatMessage],
        selection: SelectionContext,
        onStreamText: @escaping @MainActor (String) -> Void
    ) async throws -> AIPlanResponse {
        let settings = SettingsStore.shared
        guard settings.isConfigured, let url = URL(string: settings.endpoint) else {
            throw LLMError.notConfigured
        }

        let contextContent: String = {
            var lines = ["当前操作上下文：", "- 类型：\(selection.type)"]
            if !selection.paths.isEmpty {
                lines.append("- 选中路径：" + selection.paths.joined(separator: "、"))
            }
            if let text = selection.textSnippet, !text.isEmpty {
                lines.append("- 选中文本内容：\(text.prefix(500))")
            }
            return lines.joined(separator: "\n")
        }()

        var payload: [[String: Any]] = [
            ["role": "system",  "content": systemPrompt],
            ["role": "user",    "content": contextContent],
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
                let d = dataPart.data(using: .utf8),
                let json = try? JSONSerialization.jsonObject(with: d) as? [String: Any],
                let choices = json["choices"] as? [[String: Any]],
                let first = choices.first,
                let delta = first["delta"] as? [String: Any],
                let text = delta["content"] as? String
            else { continue }

            accumulated += text
            onStreamText(accumulated)
        }

        if accumulated.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            // 某些模型不返回流式增量，回退到非流式
            return try await chat(messages: messages, selection: selection)
        }

        let cleaned = accumulated
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "^```json\\s*\\n?", with: "", options: .regularExpression)
            .replacingOccurrences(of: "^```\\s*\\n?", with: "", options: .regularExpression)
            .replacingOccurrences(of: "\\n?```$", with: "", options: .regularExpression)

        guard let jsonData = cleaned.data(using: .utf8) else {
            throw LLMError.parseError("无法将流式内容转为 UTF-8 数据")
        }
        do {
            return try JSONDecoder().decode(AIPlanResponse.self, from: jsonData)
        } catch {
            throw LLMError.parseError("\(error.localizedDescription)\n\n流式原始内容：\(cleaned.prefix(400))")
        }
    }

    /// 执行后复盘：判断是否达成目标；若未达成，产出下一轮修复操作
    func reviewAfterExecution(
        messages: [ChatMessage],
        selection: SelectionContext,
        executionResults: [ExecutionResult]
    ) async throws -> AIPlanResponse {
        let resultsText: String = executionResults.isEmpty
            ? "暂无执行结果。"
            : executionResults.map { r in
                let state = r.success ? "成功" : "失败"
                return "- [\(state)] \(r.operationType) \(r.targetPath ?? "") => \(r.message)"
            }.joined(separator: "\n")

        let reviewInstruction = """
你现在需要做执行复盘与修复决策：
1) 根据用户原始需求和下方执行结果，判断是否已经达成目标。
2) 若已达成：analysis 明确写“已达成”，operations 返回空数组。
3) 若未达成：analysis 解释差距，给出最小必要修复操作到 operations。
4) 避免重复已成功操作；优先修复失败项。

执行结果：
\(resultsText)
"""

        let reviewMessage = ChatMessage(role: .system, content: reviewInstruction)
        return try await chat(messages: messages + [reviewMessage], selection: selection)
    }

    /// 先直连（不走系统代理），若超时则回退到系统默认网络配置再试一次
    private func performRequestWithRetry(_ req: URLRequest) async throws -> (Data, URLResponse) {
        // 第一阶段：不继承系统代理，尽量避免被本地代理端口权限限制
        let directConfig = URLSessionConfiguration.ephemeral
        directConfig.connectionProxyDictionary = [:]
        directConfig.timeoutIntervalForRequest = 120
        directConfig.timeoutIntervalForResource = 150
        let directSession = URLSession(configuration: directConfig)

        do {
            return try await directSession.data(for: req)
        } catch {
            // 仅在超时场景下再尝试系统默认配置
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
