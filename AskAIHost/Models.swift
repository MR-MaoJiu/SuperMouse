//
//  Models.swift
//  AskAIHost
//
//  所有核心数据类型定义

import Foundation
import Combine

// MARK: - 聊天消息

struct ChatMessage: Identifiable, Codable, Equatable {
    var id = UUID()
    var role: MessageRole
    var content: String
    var timestamp = Date()
    /// 标记为“思考流”消息，UI 会用可折叠样式展示
    var isThinking = false

    enum MessageRole: String, Codable {
        case user, assistant, system
    }

    private enum CodingKeys: String, CodingKey {
        case id, role, content, timestamp, isThinking
    }

    init(id: UUID = UUID(),
         role: MessageRole,
         content: String,
         timestamp: Date = Date(),
         isThinking: Bool = false) {
        self.id = id
        self.role = role
        self.content = content
        self.timestamp = timestamp
        self.isThinking = isThinking
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = (try? c.decode(UUID.self, forKey: .id)) ?? UUID()
        role = try c.decode(MessageRole.self, forKey: .role)
        content = try c.decode(String.self, forKey: .content)
        timestamp = (try? c.decode(Date.self, forKey: .timestamp)) ?? Date()
        isThinking = (try? c.decode(Bool.self, forKey: .isThinking)) ?? false
    }
}

// MARK: - 当前选中上下文

struct SelectionContext: Codable, Equatable {
    /// 类型：file / directory / text / general（无特定上下文）
    var type: String = "directory"
    var paths: [String] = []
    var textSnippet: String?

    init(type: String = "directory", paths: [String] = [], textSnippet: String? = nil) {
        self.type = type
        self.paths = paths
        self.textSnippet = textSnippet
    }
}

// MARK: - 操作类型

enum OperationType: String, Codable, CaseIterable {
    case rename, create_file, write_file, delete, move, shell, schedule_job

    var displayName: String {
        switch self {
        case .rename:       return "重命名"
        case .create_file:  return "创建文件"
        case .write_file:   return "写入文件"
        case .delete:       return "删除"
        case .move:         return "移动"
        case .shell:        return "Shell 命令"
        case .schedule_job: return "定时任务"
        }
    }

    /// 高敏感操作需要用户二次确认
    var isSensitive: Bool { self == .delete || self == .move }
}

// MARK: - 操作附加参数

struct OperationPayload: Codable {
    var newName: String?           // rename 用
    var content: String?           // write_file / create_file 用
    var destinationPath: String?   // move 用
    var command: String?           // shell 用
    var arguments: [String]?       // shell 额外参数
}

// MARK: - 单个操作

struct Operation: Codable, Identifiable {
    var id = UUID()
    var type: OperationType
    var targetPath: String?
    var payload: OperationPayload?

    // id 不参与编解码，由客户端生成
    private enum CodingKeys: String, CodingKey {
        case type, targetPath, payload
    }

    init(type: OperationType, targetPath: String? = nil, payload: OperationPayload? = nil) {
        self.type = type
        self.targetPath = targetPath
        self.payload = payload
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        type        = try  c.decode(OperationType.self,      forKey: .type)
        targetPath  = try? c.decode(String.self,             forKey: .targetPath)
        payload     = try? c.decode(OperationPayload.self,   forKey: .payload)
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(type,        forKey: .type)
        try c.encodeIfPresent(targetPath, forKey: .targetPath)
        try c.encodeIfPresent(payload,    forKey: .payload)
    }
}

// MARK: - 定时任务定义

struct ScheduledJobDefinition: Codable, Identifiable {
    var id: UUID
    var name: String
    var cron: String          // 标准 cron 表达式，例如 "0 10 * * *"
    var rootPath: String?
    var operationsTemplate: [Operation]
    var enabled: Bool

    init(
        id: UUID = UUID(),
        name: String,
        cron: String,
        rootPath: String? = nil,
        operationsTemplate: [Operation] = [],
        enabled: Bool = true
    ) {
        self.id                 = id
        self.name               = name
        self.cron               = cron
        self.rootPath           = rootPath
        self.operationsTemplate = operationsTemplate
        self.enabled            = enabled
    }

    private enum CodingKeys: String, CodingKey {
        case id, name, cron, rootPath, operationsTemplate, enabled
    }

    init(from decoder: Decoder) throws {
        let c           = try decoder.container(keyedBy: CodingKeys.self)
        id              = (try? c.decode(UUID.self,      forKey: .id)) ?? UUID()
        name            = try  c.decode(String.self,     forKey: .name)
        cron            = try  c.decode(String.self,     forKey: .cron)
        rootPath        = try? c.decode(String.self,     forKey: .rootPath)
        operationsTemplate = (try? c.decode([Operation].self, forKey: .operationsTemplate)) ?? []
        enabled         = (try? c.decode(Bool.self,      forKey: .enabled)) ?? true
    }
}

// MARK: - AI 返回的完整计划

struct AIPlanResponse: Codable {
    var analysis: String = ""
    var plan: [String] = []
    var operations: [Operation] = []
    var scheduledJobs: [ScheduledJobDefinition]?
}

// MARK: - 单步执行结果

struct ExecutionResult: Identifiable, Codable {
    var id = UUID()
    var operationType: String
    var targetPath: String?
    var success: Bool
    var message: String
}

// MARK: - 会话（一次右键 → 多轮对话）

@MainActor
class Session: ObservableObject, Identifiable {
    let id: UUID
    let selection: SelectionContext
    let createdAt: Date
    /// 无指向会话的工作目录（缓存目录下），避免在用户主目录/根目录初始化 git 导致卡顿
    var workingRootOverride: String?

    @Published var messages: [ChatMessage] = []
    @Published var executionResults: [ExecutionResult] = []
    @Published var isLoading = false
    /// 等待用户确认的高敏感操作，确认后再执行
    @Published var pendingSensitive: [Operation] = []
    /// 若复盘阶段产出了高敏感操作，确认执行后继续自动复盘
    var shouldContinueReviewAfterSensitive = false

    init(id: UUID = UUID(), selection: SelectionContext, createdAt: Date = Date()) {
        self.id = id
        self.selection = selection
        self.createdAt = createdAt
    }

    var displayName: String {
        switch selection.type {
        case "text":
            let text = (selection.textSnippet ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            if !text.isEmpty { return String(text.prefix(16)) }
        case "general":
            // 通用对话：用第一条用户消息的开头作为标题
            if let firstUserMsg = messages.first(where: { $0.role == .user }) {
                let preview = firstUserMsg.content.trimmingCharacters(in: .whitespacesAndNewlines)
                if !preview.isEmpty { return String(preview.prefix(16)) }
            }
            return "新对话"
        default:
            break
        }
        return selection.paths.first
            .map { URL(fileURLWithPath: $0).lastPathComponent }
            ?? "新会话"
    }

    /// 会话根目录：若选中的是文件则取其父目录
    var rootPath: String {
        if let override = workingRootOverride, !override.isEmpty { return override }
        guard let first = selection.paths.first else { return NSHomeDirectory() }
        var isDir: ObjCBool = false
        FileManager.default.fileExists(atPath: first, isDirectory: &isDir)
        return isDir.boolValue
            ? first
            : URL(fileURLWithPath: first).deletingLastPathComponent().path
    }
}
