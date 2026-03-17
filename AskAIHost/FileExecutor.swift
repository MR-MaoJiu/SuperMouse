//
//  FileExecutor.swift
//  AskAIHost
//
//  文件系统操作执行器：rename / create / write / delete / move / shell

import Foundation

// MARK: - 执行器错误

enum ExecutorError: Error, LocalizedError {
    case missingTargetPath
    case pathOutOfBounds(String)
    case missingField(String)
    case shellFailed(Int, String)

    var errorDescription: String? {
        switch self {
        case .missingTargetPath:          return "操作缺少目标路径"
        case .pathOutOfBounds(let p):     return "路径越界，禁止操作：\(p)"
        case .missingField(let f):        return "操作缺少必填参数：\(f)"
        case .shellFailed(let c, let m):  return "Shell 命令失败（退出码 \(c)）：\(m)"
        }
    }
}

// MARK: - 执行器

final class FileExecutor {
    static let shared = FileExecutor()
    private let fm = FileManager.default
    private init() {}

    /// 批量执行操作列表，返回每步结果
    func execute(operations: [Operation], rootPath: String) async -> [ExecutionResult] {
        var results: [ExecutionResult] = []
        for op in operations {
            let r: ExecutionResult
            do {
                let msg = try await run(op, root: rootPath)
                r = ExecutionResult(operationType: op.type.rawValue,
                                    targetPath: op.targetPath,
                                    success: true, message: msg)
            } catch {
                r = ExecutionResult(operationType: op.type.rawValue,
                                    targetPath: op.targetPath,
                                    success: false, message: error.localizedDescription)
            }
            results.append(r)
        }
        return results
    }

    // MARK: - 路径解析

    /// 将相对路径解析为绝对路径，并检查是否越界
    private func resolve(_ raw: String?, root: String) throws -> String {
        guard let raw, !raw.isEmpty else { throw ExecutorError.missingTargetPath }
        let abs: String
        if raw.hasPrefix("/") {
            abs = raw
        } else {
            abs = (root + "/" + raw as NSString).standardizingPath
        }
        let normalized = (abs as NSString).standardizingPath
        // 仅当路径是相对路径时才做越界检查
        if !raw.hasPrefix("/") && !normalized.hasPrefix(root) {
            throw ExecutorError.pathOutOfBounds(normalized)
        }
        return normalized
    }

    // MARK: - 单步执行

    private func run(_ op: Operation, root: String) async throws -> String {
        switch op.type {
        case .rename:       return try handleRename(op, root: root)
        case .create_file,
             .write_file:   return try handleWrite(op, root: root)
        case .delete:       return try handleDelete(op, root: root)
        case .move:         return try handleMove(op, root: root)
        case .shell:        return try await handleShell(op, root: root)
        case .schedule_job: return "定时任务已交由调度器处理"
        }
    }

    private func handleRename(_ op: Operation, root: String) throws -> String {
        let src = try resolve(op.targetPath, root: root)
        guard let newName = op.payload?.newName, !newName.isEmpty else {
            throw ExecutorError.missingField("newName")
        }
        let dir = (src as NSString).deletingLastPathComponent
        let dst = (dir as NSString).appendingPathComponent(newName)
        try fm.moveItem(atPath: src, toPath: dst)
        return "✅ 已重命名：\((src as NSString).lastPathComponent) → \(newName)"
    }

    private func handleWrite(_ op: Operation, root: String) throws -> String {
        let target = try resolve(op.targetPath, root: root)
        let content = op.payload?.content ?? ""
        let dir = (target as NSString).deletingLastPathComponent
        try fm.createDirectory(atPath: dir, withIntermediateDirectories: true)
        try content.write(toFile: target, atomically: true, encoding: .utf8)
        return "✅ 已写入文件：\(target)（\(content.count) 字符）"
    }

    private func handleDelete(_ op: Operation, root: String) throws -> String {
        let target = try resolve(op.targetPath, root: root)
        try fm.removeItem(atPath: target)
        return "✅ 已删除：\(target)"
    }

    private func handleMove(_ op: Operation, root: String) throws -> String {
        let src = try resolve(op.targetPath, root: root)
        guard let dstRaw = op.payload?.destinationPath, !dstRaw.isEmpty else {
            throw ExecutorError.missingField("destinationPath")
        }
        let dst = try resolve(dstRaw, root: root)
        let dstDir = (dst as NSString).deletingLastPathComponent
        try fm.createDirectory(atPath: dstDir, withIntermediateDirectories: true)
        try fm.moveItem(atPath: src, toPath: dst)
        return "✅ 已移动：\(src) → \(dst)"
    }

    private func handleShell(_ op: Operation, root: String) async throws -> String {
        guard let cmd = op.payload?.command, !cmd.isEmpty else {
            throw ExecutorError.missingField("command")
        }
        let extraArgs = op.payload?.arguments ?? []
        let fullCmd = ([cmd] + extraArgs).joined(separator: " ")

        return try await withCheckedThrowingContinuation { cont in
            let proc = Process()
            proc.executableURL = URL(fileURLWithPath: "/bin/zsh")
            proc.arguments = ["-c", fullCmd]
            proc.currentDirectoryURL = URL(fileURLWithPath: root)

            let outPipe = Pipe(), errPipe = Pipe()
            proc.standardOutput = outPipe
            proc.standardError  = errPipe

            do {
                try proc.run()
                proc.waitUntilExit()
                let out = String(data: outPipe.fileHandleForReading.readDataToEndOfFile(),
                                 encoding: .utf8)?
                    .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                let err = String(data: errPipe.fileHandleForReading.readDataToEndOfFile(),
                                 encoding: .utf8)?
                    .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                if proc.terminationStatus != 0 {
                    cont.resume(throwing: ExecutorError.shellFailed(
                        Int(proc.terminationStatus), err.isEmpty ? out : err))
                } else {
                    cont.resume(returning: "✅ Shell 执行成功\(out.isEmpty ? "" : "：\(out)")")
                }
            } catch {
                cont.resume(throwing: error)
            }
        }
    }
}
