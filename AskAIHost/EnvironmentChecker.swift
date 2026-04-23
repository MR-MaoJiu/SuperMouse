//
//  EnvironmentChecker.swift
//  AskAIHost
//
//  检测 git / python3 / pip 包是否已安装，提供一键引导安装
//  检测结果会注入到 LLM 系统提示，让 AI 知道当前可用的工具

import Foundation
import Combine
import AppKit

// MARK: - 工具状态

struct EnvTool: Identifiable {
    var id: String { name }
    var name: String
    var displayName: String
    var description: String
    var isInstalled: Bool
    var installCommand: String      // 在终端中执行的安装命令
    var installHint: String         // 安装说明
    var kind: EnvToolKind
    var isInstalling: Bool
    var lastMessage: String
}

enum EnvToolKind {
    case systemBinary
    case pythonPackage
}

// MARK: - 环境检查器

@MainActor
final class EnvironmentChecker: ObservableObject {
    static let shared = EnvironmentChecker()

    @Published var git      = EnvTool(id_: "git",      display: "git",          desc: "版本控制，AI 操作前自动快照",           cmd: "xcode-select --install",                                                                hint: "安装 Xcode Command Line Tools 即可获得 git", kind: .systemBinary)
    @Published var python3  = EnvTool(id_: "python3",  display: "Python 3",     desc: "强大的通用脚本工具（Office/批处理/分析等）", cmd: "brew install python3",                                                                  hint: "若无 Homebrew：/bin/bash -c \"$(curl -fsSL https://raw.githubusercontent.com/Homebrew/install/HEAD/install.sh)\"", kind: .systemBinary)
    @Published var openpyxl = EnvTool(id_: "openpyxl", display: "openpyxl",     desc: "Python Excel 读写库（.xlsx）",           cmd: "", hint: "Python Excel 操作必备库", kind: .pythonPackage)
    @Published var docx     = EnvTool(id_: "docx",     display: "python-docx",  desc: "Python Word 读写库（.docx）",            cmd: "", hint: "Python Word 操作必备库", kind: .pythonPackage)
    @Published var pptx     = EnvTool(id_: "pptx",     display: "python-pptx",  desc: "Python PPT 读写库（.pptx）",             cmd: "", hint: "Python PPT 操作必备库", kind: .pythonPackage)
    @Published var pandas   = EnvTool(id_: "pandas",   display: "pandas",       desc: "数据分析（可选，可能触发原生扩展拦截）",  cmd: "", hint: "可选：若需大型表格分析再安装", kind: .pythonPackage)

    @Published var isChecking = false
    @Published var pythonVersion: String = ""

    private init() {}

    // 纯 Python 依赖隔离目录（必须落在当前 App 的缓存目录下）
    private lazy var pyLibDir: String = {
        let base = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        let dir = base.appendingPathComponent("SuperMouse", isDirectory: true)
            .appendingPathComponent("pylib", isDirectory: true)
        return dir.path
    }()

    private var preferredPythonExecutables: [String] {
        // 优先使用 Homebrew Python（通常自带 pip 且更可控），最后才退回系统自带 /usr/bin/python3
        ["/opt/homebrew/bin/python3", "/usr/local/bin/python3", "/usr/bin/python3"]
    }

    private func resolvePythonExecutable() -> String? {
        preferredPythonExecutables.first { FileManager.default.fileExists(atPath: $0) }
    }

    private func pipInstallCommand(packages: [String]) -> String {
        let py = resolvePythonExecutable() ?? "python3"
        // 仅安装到缓存目录，避免版本冲突；不升级已有包
        // 先确保 pip 可用（系统自带 python3 可能没有 pip）
        let dirQuoted = "\"\(pyLibDir)\""
        return """
        mkdir -p \(dirQuoted) \
        && \(py) -m pip --version >/dev/null 2>&1 || \(py) -m ensurepip --upgrade >/dev/null 2>&1 \
        && \(py) -m pip install --quiet --no-cache-dir --disable-pip-version-check -t \(dirQuoted) \(packages.joined(separator: " "))
        """.replacingOccurrences(of: "\n", with: " ")
    }

    private func packagesForToolId(_ toolId: String) -> [String] {
        switch toolId {
        case "openpyxl": return ["openpyxl"]
        case "docx":     return ["python-docx"]
        case "pptx":     return ["python-pptx"]
        case "pandas":   return ["pandas"]
        default:         return []
        }
    }

    // MARK: - 检测所有工具

    func checkAll() async {
        // 动态更新安装命令，确保“安装”和“检测”使用同一套 Python 环境
        openpyxl.installCommand = pipInstallCommand(packages: packagesForToolId("openpyxl"))
        docx.installCommand     = pipInstallCommand(packages: packagesForToolId("docx"))
        pptx.installCommand     = pipInstallCommand(packages: packagesForToolId("pptx"))
        pandas.installCommand   = pipInstallCommand(packages: packagesForToolId("pandas"))

        isChecking = true
        await withTaskGroup(of: Void.self) { group in
            group.addTask { await self.check(toolId: "git",      binary: "git",     importName: nil) }
            group.addTask { await self.check(toolId: "python3",  binary: "python3", importName: nil) }
            group.addTask { await self.check(toolId: "openpyxl", binary: nil,       importName: "openpyxl") }
            group.addTask { await self.check(toolId: "docx",     binary: nil,       importName: "docx") }
            group.addTask { await self.check(toolId: "pptx",     binary: nil,       importName: "pptx") }
            group.addTask { await self.check(toolId: "pandas",   binary: nil,       importName: "pandas") }
        }
        // Python 版本信息单独获取（用于提示词约束）
        if python3.isInstalled {
            pythonVersion = await detectPythonVersion()
        } else {
            pythonVersion = ""
        }
        isChecking = false
    }

    /// 检测单个工具（可重复调用）
    func recheck(_ tool: inout EnvTool) async {
        switch tool.id {
        case "git":      await check(toolId: "git",      binary: "git",     importName: nil)
        case "python3":  await check(toolId: "python3",  binary: "python3", importName: nil)
        case "openpyxl": await check(toolId: "openpyxl", binary: nil,       importName: "openpyxl")
        case "docx":     await check(toolId: "docx",     binary: nil,       importName: "docx")
        case "pptx":     await check(toolId: "pptx",     binary: nil,       importName: "pptx")
        case "pandas":   await check(toolId: "pandas",   binary: nil,       importName: "pandas")
        default: break
        }
    }

    // MARK: - 生成 LLM 上下文描述

    /// 返回注入 AI 系统提示的环境状态摘要
    var llmContextSummary: String {
        var lines: [String] = []

        let gitLine   = git.isInstalled      ? "✅ git 已安装"           : "❌ git 未安装（版本回滚不可用）"
        let pyVer = pythonVersion.trimmingCharacters(in: .whitespacesAndNewlines)
        let pyLine    = python3.isInstalled
            ? "✅ Python3 已安装\(pyVer.isEmpty ? "" : "（\(pyVer)）")"
            : "❌ Python3 未安装"
        let xlLine    = openpyxl.isInstalled  ? "✅ openpyxl 已安装"      : "❌ openpyxl 未安装"
        let docxLine  = docx.isInstalled      ? "✅ python-docx 已安装"   : "❌ python-docx 未安装"
        let pptxLine  = pptx.isInstalled      ? "✅ python-pptx 已安装"   : "❌ python-pptx 未安装"
        let pdLine    = pandas.isInstalled    ? "✅ pandas 已安装"         : "⚠️ pandas 未安装（复杂分析受限）"

        lines = [gitLine, pyLine, xlLine, docxLine, pptxLine, pdLine]

        // 若有缺失包，生成自动安装命令
        var missingPkgs: [String] = []
        if !openpyxl.isInstalled { missingPkgs.append("openpyxl") }
        if !docx.isInstalled     { missingPkgs.append("python-docx") }
        if !pptx.isInstalled     { missingPkgs.append("python-pptx") }

        if !missingPkgs.isEmpty && python3.isInstalled {
            let installCmd = pipInstallCommand(packages: missingPkgs)
            lines.append("\n若需处理 Office 文件，在 shell 操作开头先执行：\n\(installCmd)")
        } else if !python3.isInstalled {
            lines.append("\n⚠️ Python3 未安装！无法执行 Office 文件修改操作。请告知用户安装 Python3。")
        }

        return lines.joined(separator: "\n")
    }

    // MARK: - 安装引导（打开终端执行命令）

    func openTerminalToInstall(_ tool: EnvTool) {
        if tool.kind == .pythonPackage {
            let pkgs = packagesForToolId(tool.id)
            guard !pkgs.isEmpty else { return }
            openTerminal(command: pipInstallCommand(packages: pkgs))
        } else {
            openTerminal(command: tool.installCommand)
        }
    }

    func openTerminalToInstallAllOfficePackages() {
        var pkgs: [String] = []
        if !openpyxl.isInstalled { pkgs.append("openpyxl") }
        if !docx.isInstalled     { pkgs.append("python-docx") }
        if !pptx.isInstalled     { pkgs.append("python-pptx") }
        if !pandas.isInstalled   { pkgs.append("pandas") }
        guard !pkgs.isEmpty else { return }
        openTerminal(command: pipInstallCommand(packages: pkgs))
    }

    // MARK: - 应用内安装/卸载（仅 Python 包）

    func installInApp(toolId: String) async {
        guard python3.isInstalled else {
            updateMessage(toolId: toolId, msg: "需要先安装 Python3")
            return
        }
        guard let tool = toolById(toolId) else { return }
        guard tool.kind == .pythonPackage else {
            updateMessage(toolId: toolId, msg: "系统工具请在终端安装")
            return
        }
        setInstalling(toolId: toolId, installing: true, msg: "安装中…")
        let pkgs = packagesForToolId(toolId)
        guard !pkgs.isEmpty else {
            setInstalling(toolId: toolId, installing: false, msg: "未知包")
            return
        }
        let cmd = pipInstallCommand(packages: pkgs)
        let result = await runZsh(cmd)
        setInstalling(
            toolId: toolId,
            installing: false,
            msg: result.exitCode == 0 ? "安装完成" : "安装失败：\(result.output.prefix(400))"
        )
        // 安装后重新检测
        await checkAll()
    }

    func uninstallInApp(toolId: String) async {
        guard python3.isInstalled else {
            updateMessage(toolId: toolId, msg: "需要先安装 Python3")
            return
        }
        guard let tool = toolById(toolId) else { return }
        guard tool.kind == .pythonPackage else {
            updateMessage(toolId: toolId, msg: "系统工具暂不支持卸载")
            return
        }
        let pkgName: String = {
            switch toolId {
            case "openpyxl": return "openpyxl"
            case "docx":     return "python-docx"
            case "pptx":     return "python-pptx"
            case "pandas":   return "pandas"
            default:         return tool.displayName
            }
        }()
        setInstalling(toolId: toolId, installing: true, msg: "卸载中…")
        let result = await runZsh("pip3 uninstall -y \(pkgName)")
        setInstalling(toolId: toolId, installing: false, msg: result.exitCode == 0 ? "已卸载" : "卸载失败：\(result.output.prefix(200))")
        await checkAll()
    }

    // MARK: - 私有工具

    /// 后台检测指定工具是否可用，并在主线程更新对应 Published 属性
    private func check(toolId: String, binary: String?, importName: String?) async {
        let result: Bool = await withCheckedContinuation { cont in
            DispatchQueue.global(qos: .utility).async { @Sendable in
                var installed = false
                if let binary {
                    installed = EnvironmentChecker.runQuiet("/usr/bin/which", [binary])
                        || EnvironmentChecker.runQuiet("/usr/local/bin/\(binary)", ["--version"])
                        || EnvironmentChecker.runQuiet("/opt/homebrew/bin/\(binary)", ["--version"])
                } else if let importName {
                    // 用统一的 PYTHONPATH 指向缓存依赖目录，确保“安装完成”与“检测结果”一致
                    let env = ["PYTHONPATH": self.pyLibDir]
                    installed = EnvironmentChecker.runQuiet("/usr/bin/python3", ["-c", "import \(importName)"], env: env)
                        || EnvironmentChecker.runQuiet("/opt/homebrew/bin/python3", ["-c", "import \(importName)"], env: env)
                        || EnvironmentChecker.runQuiet("/usr/local/bin/python3", ["-c", "import \(importName)"], env: env)
                }
                cont.resume(returning: installed)
            }
        }
        // 按 id 更新对应 Published 属性（始终在 MainActor 上执行）
        switch toolId {
        case "git":      git.isInstalled      = result
        case "python3":  python3.isInstalled  = result
        case "openpyxl": openpyxl.isInstalled = result
        case "docx":     docx.isInstalled     = result
        case "pptx":     pptx.isInstalled     = result
        case "pandas":   pandas.isInstalled   = result
        default: break
        }
    }

    private nonisolated static func runQuiet(_ path: String, _ args: [String], env: [String: String] = [:]) -> Bool {
        guard FileManager.default.fileExists(atPath: path) || path.hasPrefix("/usr/bin/which") else { return false }
        let p = Process()
        p.executableURL = URL(fileURLWithPath: path)
        p.arguments = args
        if !env.isEmpty {
            var merged = ProcessInfo.processInfo.environment
            env.forEach { merged[$0.key] = $0.value }
            p.environment = merged
        }
        p.standardOutput = FileHandle.nullDevice
        p.standardError  = FileHandle.nullDevice
        try? p.run()
        p.waitUntilExit()
        return p.terminationStatus == 0
    }

    private func openTerminal(command: String) {
        let escapedCmd = command.replacingOccurrences(of: "\"", with: "\\\"")
        let script = """
        tell application "Terminal"
            activate
            do script "\(escapedCmd)"
        end tell
        """
        if let appleScript = NSAppleScript(source: script) {
            var error: NSDictionary?
            appleScript.executeAndReturnError(&error)
        }
    }

    private func toolById(_ id: String) -> EnvTool? {
        switch id {
        case "git": return git
        case "python3": return python3
        case "openpyxl": return openpyxl
        case "docx": return docx
        case "pptx": return pptx
        case "pandas": return pandas
        default: return nil
        }
    }

    private func setInstalling(toolId: String, installing: Bool, msg: String) {
        switch toolId {
        case "git":
            git.isInstalling = installing; git.lastMessage = msg
        case "python3":
            python3.isInstalling = installing; python3.lastMessage = msg
        case "openpyxl":
            openpyxl.isInstalling = installing; openpyxl.lastMessage = msg
        case "docx":
            docx.isInstalling = installing; docx.lastMessage = msg
        case "pptx":
            pptx.isInstalling = installing; pptx.lastMessage = msg
        case "pandas":
            pandas.isInstalling = installing; pandas.lastMessage = msg
        default: break
        }
    }

    private func updateMessage(toolId: String, msg: String) {
        setInstalling(toolId: toolId, installing: false, msg: msg)
    }

    private struct ZshResult {
        var exitCode: Int32
        var output: String
    }

    private func runZsh(_ cmd: String) async -> ZshResult {
        await withCheckedContinuation { cont in
            DispatchQueue.global(qos: .userInitiated).async { @Sendable in
                let p = Process()
                p.executableURL = URL(fileURLWithPath: "/bin/zsh")
                p.arguments = ["-lc", cmd]
                let out = Pipe()
                p.standardOutput = out
                p.standardError = out
                try? p.run()
                p.waitUntilExit()
                let output = String(data: out.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
                cont.resume(returning: ZshResult(exitCode: p.terminationStatus, output: output))
            }
        }
    }

    private func detectPythonVersion() async -> String {
        let result = await runZsh("python3 --version")
        let out = result.output.trimmingCharacters(in: .whitespacesAndNewlines)
        return out.isEmpty ? "" : out
    }
}

// MARK: - EnvTool 便捷构造

extension EnvTool {
    init(id_: String, display: String, desc: String, cmd: String, hint: String, kind: EnvToolKind) {
        self.name = id_
        self.displayName = display
        self.description = desc
        self.isInstalled = false
        self.installCommand = cmd
        self.installHint = hint
        self.kind = kind
        self.isInstalling = false
        self.lastMessage = ""
    }
}
