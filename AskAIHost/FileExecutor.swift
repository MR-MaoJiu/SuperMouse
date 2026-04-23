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

    // App 缓存目录下的 Python 依赖隔离目录（必须与 EnvironmentChecker 保持一致）
    private lazy var pyLibDir: String = {
        let base = fm.urls(for: .cachesDirectory, in: .userDomainMask).first ?? fm.temporaryDirectory
        return base
            .appendingPathComponent("SuperMouse", isDirectory: true)
            .appendingPathComponent("pylib", isDirectory: true)
            .path
    }()

    // App 缓存目录下的脚本目录（与 ScriptCacheStore 一致）
    private lazy var scriptsDir: String = {
        let base = fm.urls(for: .cachesDirectory, in: .userDomainMask).first ?? fm.temporaryDirectory
        return base
            .appendingPathComponent("SuperMouse", isDirectory: true)
            .appendingPathComponent("scripts", isDirectory: true)
            .path
    }()

    /// 批量执行操作列表，返回每步结果
    func execute(operations: [Operation], rootPath: String, taskId: String? = nil) async -> [ExecutionResult] {
        var results: [ExecutionResult] = []
        for op in operations {
            let r: ExecutionResult
            do {
                let msg = try await run(op, root: rootPath, taskId: taskId)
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
        guard let raw0 = raw, !raw0.isEmpty else { throw ExecutorError.missingTargetPath }
        // 允许在 targetPath 中使用我们注入的缓存目录变量，并兼容历史 /tmp 路径
        let raw = expandAppCachePathVariables(raw0)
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

    private func expandAppCachePathVariables(_ raw: String) -> String {
        var s = raw

        // env 风格变量：$SUPERMOUSE_SCRIPTS / $SUPERMOUSE_PYLIB
        s = s.replacingOccurrences(of: "$SUPERMOUSE_SCRIPTS", with: scriptsDir)
        s = s.replacingOccurrences(of: "${SUPERMOUSE_SCRIPTS}", with: scriptsDir)
        s = s.replacingOccurrences(of: "$SUPERMOUSE_PYLIB", with: pyLibDir)
        s = s.replacingOccurrences(of: "${SUPERMOUSE_PYLIB}", with: pyLibDir)

        // 历史路径兼容：/tmp/sm_scripts / /tmp/sm_pylib
        s = s.replacingOccurrences(of: "/tmp/sm_scripts", with: scriptsDir)
        s = s.replacingOccurrences(of: "/tmp/sm_pylib", with: pyLibDir)

        return s
    }

    // MARK: - 单步执行

    private func run(_ op: Operation, root: String, taskId: String?) async throws -> String {
        switch op.type {
        case .rename:       return try handleRename(op, root: root)
        case .create_file,
             .write_file:   return try handleWrite(op, root: root)
        case .delete:       return try handleDelete(op, root: root)
        case .move:         return try handleMove(op, root: root)
        case .shell:        return try await handleShell(op, root: root, taskId: taskId)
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

    private func handleShell(_ op: Operation, root: String, taskId: String?) async throws -> String {
        guard let cmd = op.payload?.command, !cmd.isEmpty else {
            throw ExecutorError.missingField("command")
        }
        let extraArgs = op.payload?.arguments ?? []
        let rawFullCmd = ([cmd] + extraArgs).joined(separator: " ")
        let normalizedFullCmd = sanitizeShellCommand(rawFullCmd)
        let fullCmdForSandbox = normalizePythonDependencyTargets(normalizedFullCmd)

        // 兜底：当 shell 里内联 python -c 时，自动落盘成缓存脚本再运行，避免引号/换行导致脚本不完整
        let wrapped = ScriptCacheStore.shared.wrapPythonOneLinerIfNeeded(
            fullCommand: fullCmdForSandbox,
            workingDirectory: root,
            taskId: taskId ?? "adhoc"
        )
        let fullCmd = wrapped.command

        return try await withCheckedThrowingContinuation { cont in
            // 在后台队列执行 Process，避免阻塞主线程导致 UI 卡顿
            DispatchQueue.global(qos: .userInitiated).async {
                let proc = Process()
                proc.executableURL = URL(fileURLWithPath: "/bin/zsh")
                proc.arguments = ["-c", fullCmd]
                proc.currentDirectoryURL = URL(fileURLWithPath: root)

                // 沙盒下子进程 PATH 为空，需显式注入，否则 git/python3 等均找不到
                var env = ProcessInfo.processInfo.environment
                let stdPath = "/usr/local/bin:/opt/homebrew/bin:/usr/bin:/bin:/usr/sbin:/sbin"
                env["PATH"] = (env["PATH"].map { $0 + ":" } ?? "") + stdPath
                env["HOME"] = NSHomeDirectory()
                env["LANG"] = env["LANG"] ?? "en_US.UTF-8"
                env["SHELL"] = "/bin/zsh"
                // 统一的“当前 App 缓存目录”依赖位置，供脚本与 pip 安装使用
                env["SUPERMOUSE_PYLIB"] = self.pyLibDir
                env["SUPERMOUSE_SCRIPTS"] = self.scriptsDir
                // 运行脚本时默认注入 PYTHONPATH，保证 import 找到缓存依赖
                env["PYTHONPATH"] = [self.pyLibDir, env["PYTHONPATH"]].compactMap { $0 }.joined(separator: ":")
                proc.environment = env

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
                        if let rec = wrapped.record {
                            let snippet = (err.isEmpty ? out : err)
                            ScriptCacheStore.shared.markRunResult(
                                id: rec.id,
                                exitCode: Int(proc.terminationStatus),
                                errorSnippet: String(snippet.prefix(800))
                            )
                        }
                        cont.resume(throwing: ExecutorError.shellFailed(
                            Int(proc.terminationStatus), err.isEmpty ? out : err))
                    } else {
                        let scriptHint = wrapped.record == nil ? "" : "（已自动保存脚本，可在设置-脚本中复跑）"
                        if let rec = wrapped.record {
                            ScriptCacheStore.shared.markRunResult(id: rec.id, exitCode: 0, errorSnippet: nil)
                        }
                        cont.resume(returning: "✅ Shell 执行成功\(scriptHint)\(out.isEmpty ? "" : "：\(out)")")
                    }
                } catch {
                    cont.resume(throwing: error)
                }
            }
        }
    }
}

// MARK: - Shell 命令安全改写（沙盒兼容）

private extension FileExecutor {
    func normalizePythonDependencyTargets(_ command: String) -> String {
        // 目标：脚本依赖必须落在当前 App 的缓存目录（SUPERMOUSE_PYLIB），且运行时能 import 到
        // 仅对最常见的 pip install 形态做改写，避免误伤复杂命令
        var cmd = command

        // pip3 install xxx  -> python3 -m pip install ... -t "$SUPERMOUSE_PYLIB"
        if cmd.hasPrefix("pip3 install ") {
            cmd = cmd.replacingOccurrences(of: "pip3 install ", with: "python3 -m pip install ")
        }

        // 若是 pip install 且未指定 -t，则追加 -t "$SUPERMOUSE_PYLIB"
        if cmd.contains(" -m pip install ") || cmd.contains("pip install ") {
            if !cmd.contains(" -t ") && !cmd.contains(" --target ") {
                cmd += " -t \"$SUPERMOUSE_PYLIB\""
            }
            // 避免污染全局环境
            if !cmd.contains("--no-cache-dir") { cmd += " --no-cache-dir" }
            if !cmd.contains("--disable-pip-version-check") { cmd += " --disable-pip-version-check" }
        }

        return cmd
    }

    func sanitizeShellCommand(_ command: String) -> String {
        var cmd = command.trimmingCharacters(in: .whitespacesAndNewlines)

        // 1) App Sandbox 内 xcrun 会被系统硬拦截：直接改写为等价形式
        // - xcrun --find tool  -> command -v tool
        // - xcrun [flags...] tool ... -> tool ...（移除常见 xcrun 前置 flags）
        if cmd.hasPrefix("xcrun ") {
            cmd = rewriteXcrun(cmd)
        } else if cmd.contains(" xcrun ") || cmd.contains(";xcrun ") || cmd.contains("&& xcrun ") {
            // 简单兜底：链式命令中的 xcrun，尽量逐段改写
            cmd = cmd
                .replacingOccurrences(of: "&& xcrun ", with: "&& ")
                .replacingOccurrences(of: "; xcrun ", with: "; ")
                .replacingOccurrences(of: ";xcrun ", with: "; ")
        }

        // 2) rm 删除目录常见错误：rm <dir> 会失败，优先改为 rm -rf
        // 只对“rm <path>”这种无任何 flag 的最常见形态做改写，避免误伤
        if cmd.hasPrefix("rm ") {
            let parts = cmd.split(separator: " ", omittingEmptySubsequences: true)
            if parts.count == 2, !parts[1].hasPrefix("-") {
                cmd = "rm -rf \(parts[1])"
            }
        }

        return cmd
    }

    func rewriteXcrun(_ cmd: String) -> String {
        // xcrun --find <tool>
        if let m = cmd.range(of: #"^xcrun\s+--find\s+(\S+)\s*$"#, options: .regularExpression) {
            let tool = cmd[m].replacingOccurrences(of: "xcrun", with: "")
                .replacingOccurrences(of: "--find", with: "")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            return #"command -v \#(tool)"#
        }

        // 去掉 xcrun 前缀与常见 flag（--sdk xxx / -sdk xxx / --toolchain xxx）
        var tokens = cmd.split(separator: " ", omittingEmptySubsequences: true).map(String.init)
        guard !tokens.isEmpty, tokens[0] == "xcrun" else { return cmd }
        tokens.removeFirst()

        // 移除形如：--sdk macosx / -sdk macosx / --toolchain X
        func dropFlag(_ name: String) {
            while let i = tokens.firstIndex(of: name), i + 1 < tokens.count {
                tokens.remove(at: i)     // flag
                tokens.remove(at: i)     // value（原 i+1）
            }
        }
        dropFlag("--sdk")
        dropFlag("-sdk")
        dropFlag("--toolchain")

        // 若剩余为空，直接返回原命令
        guard let first = tokens.first else { return cmd }

        // 常见：xcrun python3 -> /usr/bin/python3（更稳，不依赖 PATH）
        if first == "python3" { tokens[0] = "/usr/bin/python3" }
        if first == "python"  { tokens[0] = "/usr/bin/python3" }
        if first == "swift"   { tokens[0] = "/usr/bin/swift" }
        if first == "xcodebuild" { tokens[0] = "/usr/bin/xcodebuild" }

        return tokens.joined(separator: " ")
    }
}
