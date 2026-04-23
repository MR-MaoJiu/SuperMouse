//
//  GitManager.swift
//  AskAIHost
//
//  封装系统 git CLI，为 AI 操作提供自动快照和一键回滚能力
//  操作前自动 git add -A + commit，保证任何变更可溯源、可恢复

import Foundation
import Combine

// MARK: - 提交记录

struct GitCommit: Identifiable, Codable {
    var id: String { hash }
    var hash: String
    var shortHash: String
    var message: String
    var date: Date
    var author: String

    /// 是否由 SuperMouse 自动创建
    var isAutoSnapshot: Bool { message.hasPrefix("[SuperMouse]") }

    /// 展示用的消息（去掉 SuperMouse 前缀）
    var displayMessage: String {
        isAutoSnapshot
            ? message.replacingOccurrences(of: "[SuperMouse] ", with: "")
            : message
    }
}

// MARK: - Diff 统计

struct FileDiffStat: Identifiable {
    var id: String { fileName }
    var fileName: String
    var additions: Int
    var deletions: Int
}

// MARK: - 错误类型

enum GitError: Error, LocalizedError {
    case notInstalled
    case commandFailed(String)
    case notARepo

    var errorDescription: String? {
        switch self {
        case .notInstalled:
            return "git 未安装。请在终端运行 xcode-select --install 安装 Command Line Tools 后重试。"
        case .commandFailed(let msg):
            return "git 命令执行失败：\(msg.prefix(200))"
        case .notARepo:
            return "目录尚未初始化 git 仓库。"
        }
    }
}

// MARK: - Git 管理器

@MainActor
final class GitManager: ObservableObject {
    static let shared = GitManager()

    @Published var commits: [GitCommit] = []
    @Published var isGitInstalled: Bool = false
    @Published var isBusy: Bool = false

    private let gitBin = "/usr/bin/git"

    private init() {
        isGitInstalled = FileManager.default.fileExists(atPath: gitBin)
    }

    // MARK: - 仓库初始化

    /// 确保目录存在 git 仓库（不存在则自动初始化）
    func ensureRepo(at path: String) async {
        guard isGitInstalled else { return }
        guard !hasRepo(at: path) else { return }

        _ = await run(["init", "-b", "main"], in: path)
        _ = await run(["config", "user.email", "supermouse@local"], in: path)
        _ = await run(["config", "user.name", "SuperMouse"], in: path)
        // 初始空提交（保证 HEAD 存在）
        _ = await run(["commit", "--allow-empty", "-m", "[SuperMouse] 初始化版本追踪"], in: path)
    }

    /// 判断目录是否已有 git 仓库
    func hasRepo(at path: String) -> Bool {
        FileManager.default.fileExists(atPath: "\(path)/.git")
    }

    // MARK: - 快照操作

    /// 暂存所有变更并创建快照提交（操作前/后调用）
    @discardableResult
    func snapshot(at path: String, message: String) async -> Bool {
        guard isGitInstalled else { return false }
        isBusy = true
        defer { isBusy = false }

        _ = await run(["add", "-A"], in: path)
        // --allow-empty 保证即使无变更也能提交（保持时间线完整）
        let result = await run(
            ["commit", "-m", "[SuperMouse] \(message)", "--allow-empty"],
            in: path
        )
        await refreshLog(at: path)
        return result.exitCode == 0
    }

    // MARK: - 回滚

    /// 回滚到指定提交（先保存当前状态，再 hard reset）
    func rollback(at path: String, to hash: String) async throws {
        guard isGitInstalled else { throw GitError.notInstalled }
        guard hasRepo(at: path)   else { throw GitError.notARepo }

        isBusy = true
        defer { isBusy = false }

        // 先把当前状态存档，防止意外丢失
        _ = await run(["add", "-A"], in: path)
        _ = await run(["commit", "--allow-empty", "-m", "[SuperMouse] 回滚前自动存档"], in: path)

        // 执行 hard reset
        let result = await run(["reset", "--hard", hash], in: path)
        guard result.exitCode == 0 else {
            throw GitError.commandFailed(result.stderr)
        }

        await refreshLog(at: path)
    }

    // MARK: - 历史日志

    /// 刷新 commits 列表（最近 60 条）
    func refreshLog(at path: String) async {
        guard isGitInstalled, hasRepo(at: path) else { return }
        let fmt = "%H|||%h|||%s|||%aI|||%an"
        let result = await run(["log", "--pretty=format:\(fmt)", "-n", "60"], in: path)
        commits = parseLog(result.stdout)
    }

    /// 获取当前 HEAD 提交 hash（无仓库返回 nil）
    func headHash(at path: String) async -> String? {
        guard isGitInstalled, hasRepo(at: path) else { return nil }
        let result = await run(["rev-parse", "HEAD"], in: path)
        let h = result.stdout.trimmingCharacters(in: .whitespacesAndNewlines)
        return h.isEmpty ? nil : h
    }

    /// 获取两次提交之间变动的文件列表
    func changedFiles(at path: String, from fromHash: String, to toHash: String = "HEAD") async -> [String] {
        let result = await run(["diff", "--name-only", fromHash, toHash], in: path)
        return result.stdout.components(separatedBy: "\n").filter { !$0.isEmpty }
    }

    // MARK: - Diff 查询（用于可视化）

    /// 获取某次提交相对于上一次的变更文件统计（FileName + 增删行数）
    func commitDiffStat(at path: String, hash: String) async -> [FileDiffStat] {
        // git show --stat 输出格式：filename | N +++---
        let result = await run(["show", "--stat", "--format=", hash], in: path)
        return parseStatOutput(result.stdout)
    }

    /// 获取某次提交的 patch（用于详细 diff 展示）
    func commitPatch(at path: String, hash: String, file: String) async -> String {
        let result = await run(["show", "--unified=3", hash, "--", file], in: path)
        return result.stdout
    }

    /// 获取某次提交下某文件的完整内容（用于前后对比）
    func fileContent(at path: String, hash: String, file: String) async -> String? {
        // git show <hash>:<file>
        let spec = "\(hash):\(file)"
        let result = await run(["show", spec], in: path)
        return result.exitCode == 0 ? result.stdout : nil
    }

    /// 获取某次提交的父提交下某文件内容（merge 提交可能无 ^，返回 nil）
    func fileContentAtParent(at path: String, hash: String, file: String) async -> String? {
        let spec = "\(hash)^:\(file)"
        let result = await run(["show", spec], in: path)
        return result.exitCode == 0 ? result.stdout : nil
    }

    private func parseStatOutput(_ raw: String) -> [FileDiffStat] {
        let lines = raw.components(separatedBy: "\n").filter { $0.contains("|") }
        return lines.compactMap { line -> FileDiffStat? in
            let parts = line.components(separatedBy: "|")
            guard parts.count >= 2 else { return nil }
            let fileName = parts[0].trimmingCharacters(in: .whitespaces)
            let statPart = parts[1].trimmingCharacters(in: .whitespaces) // e.g. "3 +++"
            let additions = statPart.filter { $0 == "+" }.count
            let deletions = statPart.filter { $0 == "-" }.count
            return FileDiffStat(fileName: fileName, additions: additions, deletions: deletions)
        }
    }

    // MARK: - 内部工具

    private struct GitResult {
        var stdout: String
        var stderr: String
        var exitCode: Int32
    }

    private func run(_ args: [String], in directory: String) async -> GitResult {
        await withCheckedContinuation { cont in
            DispatchQueue.global(qos: .userInitiated).async { @Sendable in
                let p = Process()
                let out = Pipe(), err = Pipe()
                p.executableURL = URL(fileURLWithPath: "/usr/bin/git")
                p.arguments = args
                p.currentDirectoryURL = URL(fileURLWithPath: directory)
                p.standardOutput = out
                p.standardError = err
                try? p.run()
                p.waitUntilExit()
                let stdout = String(data: out.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
                let stderr = String(data: err.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
                cont.resume(returning: GitResult(stdout: stdout, stderr: stderr, exitCode: p.terminationStatus))
            }
        }
    }

    private func parseLog(_ raw: String) -> [GitCommit] {
        let iso = ISO8601DateFormatter()
        iso.formatOptions = [.withInternetDateTime, .withFractionalSeconds]

        return raw
            .components(separatedBy: "\n")
            .filter { $0.contains("|||") }
            .compactMap { line -> GitCommit? in
                let parts = line.components(separatedBy: "|||")
                guard parts.count >= 5, parts[0].count == 40 else { return nil }
                let dateStr = parts[3].trimmingCharacters(in: .whitespaces)
                let date = iso.date(from: dateStr) ?? Date()
                return GitCommit(
                    hash: parts[0],
                    shortHash: parts[1],
                    message: parts[2],
                    date: date,
                    author: parts[4]
                )
            }
    }
}
