//
//  SettingsView.swift
//  AskAIHost
//
//  设置面板：AI 配置 / 系统提示词 / 定时任务 / 关于

import SwiftUI

// MARK: - 设置主视图

struct SettingsView: View {
    @State private var selectedTab: SettingsTab = .ai
    @Environment(\.dismiss) private var dismiss
    var showCloseButton: Bool = false

    enum SettingsTab: String, CaseIterable {
        case ai       = "AI 配置"
        case prompt   = "提示词"
        case env      = "环境"
        case schedule = "定时任务"
        case scripts  = "脚本"
        case about    = "关于"
    }

    var body: some View {
        TabView(selection: $selectedTab) {
            AIConfigTab()
                .tabItem { Label("AI 配置", systemImage: "brain.head.profile") }
                .tag(SettingsTab.ai)

            PromptTab()
                .tabItem { Label("提示词", systemImage: "text.bubble") }
                .tag(SettingsTab.prompt)

            EnvironmentTab()
                .tabItem { Label("环境", systemImage: "wrench.and.screwdriver") }
                .tag(SettingsTab.env)

            ScheduleTab()
                .tabItem { Label("定时任务", systemImage: "clock.badge") }
                .tag(SettingsTab.schedule)

            ScriptsTab()
                .tabItem { Label("脚本", systemImage: "terminal") }
                .tag(SettingsTab.scripts)

            AboutTab()
                .tabItem { Label("关于", systemImage: "info.circle") }
                .tag(SettingsTab.about)
        }
        .frame(minWidth: 560, minHeight: 420)
        .padding(20)
        .overlay(alignment: .topTrailing) {
            if showCloseButton {
                Button("关闭") { dismiss() }
                    .keyboardShortcut(.escape, modifiers: [])
                    .keyboardShortcut("w", modifiers: .command)
                    .padding(.top, 10)
                    .padding(.trailing, 12)
            }
        }
    }
}

// MARK: - AI 配置页

private struct AIConfigTab: View {
    @ObservedObject private var settings: SettingsStore
    @State private var showKey = false
    @State private var testStatus: TestStatus = .idle
    @State private var selectedPresetId: String

    init() {
        _settings = ObservedObject(wrappedValue: SettingsStore.shared)
        _selectedPresetId = State(initialValue: SettingsStore.shared.provider)
    }

    enum TestStatus {
        case idle, testing, success(String), failure(String)
        var color: Color {
            switch self {
            case .success: return .green
            case .failure: return .red
            default: return .secondary
            }
        }
        var text: String? {
            switch self {
            case .success(let t): return "✅ \(t)"
            case .failure(let t): return "❌ \(t)"
            default: return nil
            }
        }
    }

    var body: some View {
        Form {
            Section("厂商预设") {
                Picker("快速选择", selection: $selectedPresetId) {
                    Text("请选择…").tag("")
                    ForEach(SettingsStore.presets, id: \.id) { p in
                        Text(p.label).tag(p.id)
                    }
                }
                .onChange(of: selectedPresetId) { _, id in
                    if let preset = SettingsStore.presets.first(where: { $0.id == id }) {
                        settings.provider = preset.id
                        if !preset.endpoint.isEmpty { settings.endpoint = preset.endpoint }
                        if !preset.model.isEmpty    { settings.model    = preset.model    }
                    }
                }
            }

            Section("接口配置") {
                LabeledContent("接口地址") {
                    TextField("https://…/v1/chat/completions", text: $settings.endpoint)
                        .textFieldStyle(.roundedBorder)
                        .frame(minWidth: 300)
                }
                LabeledContent("模型名称") {
                    TextField("qwen-max / gpt-4o …", text: $settings.model)
                        .textFieldStyle(.roundedBorder)
                        .frame(minWidth: 200)
                }
                LabeledContent("API Key") {
                    HStack {
                        if showKey {
                            TextField("sk-…", text: $settings.apiKey)
                                .textFieldStyle(.roundedBorder)
                        } else {
                            SecureField("sk-…", text: $settings.apiKey)
                                .textFieldStyle(.roundedBorder)
                        }
                        Button {
                            showKey.toggle()
                        } label: {
                            Image(systemName: showKey ? "eye.slash" : "eye")
                                .foregroundStyle(.secondary)
                        }
                        .buttonStyle(.plain)
                    }
                    .frame(minWidth: 300)
                }
            }

            Section {
                HStack {
                    Button("测试连接") { testConnection() }
                        .disabled(testStatus == .testing || !settings.isConfigured)
                    if testStatus == .testing {
                        ProgressView().scaleEffect(0.7)
                    } else if let txt = testStatus.text {
                        Text(txt).font(.caption).foregroundStyle(testStatus.color)
                    }
                    Spacer()
                    if settings.isConfigured {
                        Label("已配置", systemImage: "checkmark.seal.fill")
                            .font(.caption).foregroundStyle(.green)
                    } else {
                        Label("未配置", systemImage: "exclamationmark.triangle")
                            .font(.caption).foregroundStyle(.orange)
                    }
                }
            }
        }
        .formStyle(.grouped)
    }

    private func testConnection() {
        testStatus = .testing
        Task {
            do {
                let ctx = SelectionContext(type: "text", paths: [], textSnippet: "测试连接")
                let testMsg = [ChatMessage(role: .user, content: "只回复 OK 两个字母")]
                _ = try await LLMClient.shared.chat(messages: testMsg, selection: ctx)
                testStatus = .success("连接成功")
            } catch {
                testStatus = .failure(error.localizedDescription)
            }
        }
    }
}

extension AIConfigTab.TestStatus: Equatable {
    fileprivate static func == (lhs: AIConfigTab.TestStatus, rhs: AIConfigTab.TestStatus) -> Bool {
        switch (lhs, rhs) {
        case (.idle, .idle), (.testing, .testing),
             (.success, .success), (.failure, .failure): return true
        default: return false
        }
    }
}

// MARK: - 系统提示词配置页

private struct PromptTab: View {
    @ObservedObject private var promptStore = SystemPromptStore.shared
    @State private var showResetAlert = false

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                VStack(alignment: .leading, spacing: 4) {
                    Text("系统提示词").font(.headline)
                    Text("AI 的行为基础。支持 {{SESSION_CONTEXT}} 占位符，系统运行时自动替换为当前选中上下文。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Button("重置为默认") { showResetAlert = true }
                    .buttonStyle(.bordered)
            }

            TextEditor(text: $promptStore.systemPrompt)
                .font(.system(.body, design: .monospaced))
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .scrollContentBackground(.hidden)
                .background(Color(NSColor.textBackgroundColor))
                .clipShape(RoundedRectangle(cornerRadius: 8))
                .overlay(
                    RoundedRectangle(cornerRadius: 8)
                        .stroke(Color(NSColor.separatorColor), lineWidth: 1)
                )
        }
        .padding(4)
        .alert("重置提示词", isPresented: $showResetAlert) {
            Button("取消", role: .cancel) {}
            Button("重置", role: .destructive) { promptStore.resetToDefault() }
        } message: {
            Text("将恢复为内置默认提示词，自定义内容会丢失。")
        }
    }
}

// MARK: - 定时任务管理页

private struct ScheduleTab: View {
    @ObservedObject private var scheduler = SchedulerManager.shared
    @State private var isEditing = false

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                VStack(alignment: .leading, spacing: 4) {
                    Text("定时任务").font(.headline)
                    Text("支持 cron（分 时 * * *）。可在此查看运行状态、删除任务。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Button(isEditing ? "完成" : "编辑") { withAnimation(.easeInOut(duration: 0.15)) { isEditing.toggle() } }
                .buttonStyle(.bordered)
            }

            if scheduler.jobs.isEmpty {
                ContentUnavailableView(
                    "暂无定时任务",
                    systemImage: "clock",
                    description: Text("在聊天中告诉 AI \"每天 X 点帮我…\"，AI 会自动创建定时任务")
                )
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                List {
                    ForEach(scheduler.jobs) { job in
                        JobRow(job: job, isEditing: isEditing)
                            .contextMenu {
                                Button("删除任务", role: .destructive) {
                                    scheduler.removeJob(id: job.id)
                                }
                            }
                    }
                }
                .listStyle(.inset)
            }
        }
        .padding(4)
    }
}

// MARK: - 缓存脚本管理页

private struct ScriptsTab: View {
    @ObservedObject private var store = ScriptCacheStore.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                VStack(alignment: .leading, spacing: 4) {
                    Text("缓存脚本").font(.headline)
                    Text("用于记录自动落盘的 Python 脚本，可直接复跑。脚本存放在应用缓存目录。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Button("刷新") { store.reload() }
                    .buttonStyle(.bordered)
                Button("清空全部", role: .destructive) { store.clearAll() }
                    .buttonStyle(.bordered)
            }

            if store.records.isEmpty {
                ContentUnavailableView(
                    "暂无脚本记录",
                    systemImage: "terminal",
                    description: Text("当 AI 在 Shell 中使用 python -c 时，系统会自动写入脚本到缓存并记录在这里。")
                )
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                List {
                    ForEach(store.records) { rec in
                        ScriptRow(rec: rec)
                    }
                    .onDelete { idx in
                        idx.forEach { store.delete(id: store.records[$0].id) }
                    }
                }
                .listStyle(.inset)
            }
        }
        .padding(4)
    }
}

private struct ScriptRow: View {
    let rec: CachedScriptRecord
    @State private var running = false

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline) {
                Text(rec.name).font(.callout.bold())
                Spacer()
                Text(rec.createdAt, style: .date)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }

            Text(rec.filePath)
                .font(.system(size: 11, design: .monospaced))
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .truncationMode(.middle)

            if !rec.snippet.isEmpty {
                Text(rec.snippet)
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundStyle(.secondary)
                    .lineLimit(6)
                    .padding(8)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Color(NSColor.controlBackgroundColor))
                    .clipShape(RoundedRectangle(cornerRadius: 8))
            }

            HStack(spacing: 10) {
                Button {
                    run()
                } label: {
                    Label(running ? "运行中…" : "运行", systemImage: "play.fill")
                }
                .buttonStyle(.borderedProminent)
                .disabled(running)

                Button {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(rec.wrappedCommand, forType: .string)
                } label: {
                    Label("复制命令", systemImage: "doc.on.doc")
                }
                .buttonStyle(.bordered)

                Button {
                    NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: rec.filePath)])
                } label: {
                    Label("在 Finder 中显示", systemImage: "folder")
                }
                .buttonStyle(.bordered)

                Spacer()

                if let last = rec.lastRunAt {
                    Text("上次运行：\(last.formatted(date: .omitted, time: .shortened))")
                        .font(.caption2)
                        .foregroundStyle(.tertiary)
                }
            }
        }
        .padding(.vertical, 6)
    }

    private func run() {
        running = true
        let cmd = rec.wrappedCommand
        let cwd = rec.workingDirectory ?? NSHomeDirectory()

        DispatchQueue.global(qos: .userInitiated).async {
            let proc = Process()
            proc.executableURL = URL(fileURLWithPath: "/bin/zsh")
            proc.arguments = ["-c", cmd]
            proc.currentDirectoryURL = URL(fileURLWithPath: cwd)

            let outPipe = Pipe(), errPipe = Pipe()
            proc.standardOutput = outPipe
            proc.standardError  = errPipe

            do {
                try proc.run()
                proc.waitUntilExit()
            } catch {
                // 忽略：这里只负责触发执行
            }

            DispatchQueue.main.async {
                ScriptCacheStore.shared.markRan(id: rec.id)
                running = false
            }
        }
    }
}

private struct JobRow: View {
    @ObservedObject var job: ScheduledJob
    let isEditing: Bool
    private let scheduler = SchedulerManager.shared
    @State private var showDetail = false

    var body: some View {
        HStack(spacing: 12) {
            Toggle("", isOn: Binding(
                get: { job.enabled },
                set: { _ in Task { @MainActor in scheduler.toggleJob(id: job.id) } }
            ))
            .toggleStyle(.switch)
            .labelsHidden()

            VStack(alignment: .leading, spacing: 3) {
                Text(job.name).font(.headline)
                HStack(spacing: 6) {
                    Label(job.cron, systemImage: "clock")
                    if let root = job.rootPath {
                        Label(root, systemImage: "folder").lineLimit(1).truncationMode(.middle)
                    }
                    Label("\(job.operationsTemplate.count) 步", systemImage: "list.bullet")
                }
                .font(.caption)
                .foregroundStyle(.secondary)
                if let next = CronParser.nextFireDate(cron: job.cron) {
                    Text("下次执行：\(next.formatted(date: .omitted, time: .shortened))")
                        .font(.caption2).foregroundStyle(.tertiary)
                }
                if let last = job.lastRunAt {
                    Text("上次执行：\(last.formatted(date: .omitted, time: .shortened))")
                        .font(.caption2).foregroundStyle(.tertiary)
                }
            }
            Spacer()
            Button {
                showDetail = true
            } label: {
                Label("详情", systemImage: "info.circle")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            .buttonStyle(.bordered)
            .controlSize(.small)

            if let result = job.lastResult {
                Text(result.prefix(50))
                    .font(.caption2)
                    .foregroundStyle(result.hasPrefix("❌") ? .red : .green)
                    .lineLimit(2)
                    .frame(maxWidth: 180, alignment: .trailing)
            }

            if isEditing {
                Button {
                    scheduler.removeJob(id: job.id)
                } label: {
                    Image(systemName: "trash")
                        .foregroundStyle(.red)
                }
                .buttonStyle(.plain)
                .help("删除任务")
            }
        }
        .padding(.vertical, 4)
        .sheet(isPresented: $showDetail) {
            ScheduledJobDetailView(job: job, onClose: { showDetail = false })
        }
    }
}

private struct ScheduledJobDetailView: View {
    @ObservedObject var job: ScheduledJob
    let onClose: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                VStack(alignment: .leading, spacing: 4) {
                    Text(job.name).font(.headline)
                    HStack(spacing: 10) {
                        Label(job.cron, systemImage: "clock")
                        if let root = job.rootPath {
                            Label(root, systemImage: "folder")
                                .lineLimit(1).truncationMode(.middle)
                        }
                        Label(job.enabled ? "启用" : "停用", systemImage: job.enabled ? "checkmark.circle" : "pause.circle")
                    }
                    .font(.caption)
                    .foregroundStyle(.secondary)
                }
                Spacer()
                Button("关闭") { onClose() }
                    .buttonStyle(.bordered)
            }
            .padding()

            Divider()

            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    // 运行状态
                    GroupBox("运行状态") {
                        VStack(alignment: .leading, spacing: 6) {
                            if let next = CronParser.nextFireDate(cron: job.cron) {
                                Text("下次执行：\(next.formatted(date: .abbreviated, time: .shortened))")
                            }
                            if let last = job.lastRunAt {
                                Text("上次执行：\(last.formatted(date: .abbreviated, time: .shortened))")
                            } else {
                                Text("上次执行：暂无")
                            }
                        }
                        .font(.callout)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.vertical, 6)
                    }

                    // 操作模板
                    GroupBox("操作模板（\(job.operationsTemplate.count) 步）") {
                        VStack(alignment: .leading, spacing: 10) {
                            ForEach(Array(job.operationsTemplate.enumerated()), id: \.offset) { idx, op in
                                VStack(alignment: .leading, spacing: 6) {
                                    HStack {
                                        Text("第 \(idx + 1) 步：\(op.type.displayName)")
                                            .font(.callout.bold())
                                        Spacer()
                                        if op.type == .shell, let cmd = op.payload?.command {
                                            Button("复制命令") {
                                                NSPasteboard.general.clearContents()
                                                NSPasteboard.general.setString(cmd, forType: .string)
                                            }
                                            .buttonStyle(.bordered)
                                            .controlSize(.small)
                                        }
                                    }
                                    if let target = op.targetPath, !target.isEmpty {
                                        Text("目标：\(target)")
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                    }
                                    if op.type == .shell, let cmd = op.payload?.command {
                                        Text(cmd)
                                            .font(.system(size: 11, design: .monospaced))
                                            .textSelection(.enabled)
                                            .padding(10)
                                            .frame(maxWidth: .infinity, alignment: .leading)
                                            .background(Color(NSColor.controlBackgroundColor))
                                            .clipShape(RoundedRectangle(cornerRadius: 8))
                                    }
                                }
                                if idx != job.operationsTemplate.count - 1 {
                                    Divider().opacity(0.4)
                                }
                            }
                        }
                        .padding(.vertical, 6)
                    }

                    // 最近结果
                    GroupBox("最近执行结果") {
                        Text(job.lastResult ?? "暂无结果")
                            .font(.system(size: 12, design: .monospaced))
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.vertical, 6)
                    }
                }
                .padding(16)
            }
        }
        .frame(minWidth: 820, minHeight: 560)
    }
}

// MARK: - 关于

private struct AboutTab: View {
    var body: some View {
        VStack(spacing: 20) {
            Image(nsImage: NSApplication.shared.applicationIconImage)
                .resizable()
                .interpolation(.high)
                .antialiased(true)
                .frame(width: 80, height: 80)
                .cornerRadius(18)
                .shadow(color: .black.opacity(0.18), radius: 18, x: 0, y: 10)
            Text("SuperMouse").font(.largeTitle.bold())
            Text("AI 右键增强工具 for macOS")
                .foregroundStyle(.secondary)
            Divider()
            VStack(alignment: .leading, spacing: 6) {
                featureRow("右键选中文件/目录/文字即可问 SuperMouse", icon: "cursorarrow.rays")
                featureRow("AI 自动规划并执行文件操作", icon: "gearshape.2.fill")
                featureRow("系统提示词可自定义，完全掌控 AI 行为", icon: "text.bubble.fill")
                featureRow("支持多轮对话，记忆上下文", icon: "bubble.left.and.bubble.right.fill")
                featureRow("支持定时自动化任务", icon: "clock.badge.checkmark.fill")
                featureRow("直连百炼 / OpenAI / Ollama / 智谱等厂商", icon: "network")
            }
            Spacer()
        }
        .padding()
    }

    private func featureRow(_ text: String, icon: String) -> some View {
        HStack(spacing: 8) {
            Image(systemName: icon)
                .frame(width: 20)
                .foregroundStyle(.purple)
            Text(text).font(.callout)
        }
    }
}

// MARK: - 环境检查选项卡

private struct EnvironmentTab: View {
    @ObservedObject private var env = EnvironmentChecker.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            // 顶部说明
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 8) {
                    Image(systemName: "wrench.and.screwdriver.fill")
                        .foregroundStyle(.orange)
                    Text("运行环境").font(.headline)
                }
                Text("以下工具用于 AI 处理 Office 文件、版本快照等功能。缺少时点击「安装」会打开终端自动执行安装命令。")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
            .padding()

            Divider()

            // 工具列表
            ScrollView {
                VStack(spacing: 0) {
                    sectionHeader("版本控制")
                    EnvToolRow(tool: $env.git,      onInstall: { env.openTerminalToInstall(env.git) })
                    Divider()

                    sectionHeader("Python 运行时")
                    EnvToolRow(tool: $env.python3,  onInstall: { env.openTerminalToInstall(env.python3) })
                    Divider()

                    sectionHeader("Office 处理库")
                    EnvToolRow(tool: $env.openpyxl, onInstall: { env.openTerminalToInstall(env.openpyxl) })
                    EnvToolRow(tool: $env.docx,     onInstall: { env.openTerminalToInstall(env.docx) })
                    EnvToolRow(tool: $env.pptx,     onInstall: { env.openTerminalToInstall(env.pptx) })
                    Divider()

                    sectionHeader("可选增强")
                    EnvToolRow(tool: $env.pandas,   onInstall: { env.openTerminalToInstall(env.pandas) })
                }
            }

            Divider()

            // 底部操作栏
            HStack(spacing: 12) {
                Button {
                    Task { await env.checkAll() }
                } label: {
                    Label(env.isChecking ? "检测中…" : "重新检测", systemImage: "arrow.clockwise")
                }
                .buttonStyle(.bordered)
                .disabled(env.isChecking)

                Spacer()

                let hasOfficeMissing = !env.openpyxl.isInstalled || !env.docx.isInstalled || !env.pptx.isInstalled
                if hasOfficeMissing && env.python3.isInstalled {
                    Button {
                        env.openTerminalToInstallAllOfficePackages()
                    } label: {
                        Label("一键安装所有 Office 库", systemImage: "arrow.down.circle")
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(.orange)
                }
            }
            .padding()
        }
        .task { await env.checkAll() }
    }

    private func sectionHeader(_ title: String) -> some View {
        HStack {
            Text(title)
                .font(.caption.bold())
                .foregroundStyle(.secondary)
                .padding(.horizontal, 16)
                .padding(.vertical, 6)
            Spacer()
        }
        .background(Color(NSColor.controlBackgroundColor))
    }
}

// MARK: - 工具行

private struct EnvToolRow: View {
    @Binding var tool: EnvTool
    let onInstall: () -> Void

    var body: some View {
        HStack(spacing: 12) {
            // 状态指示
            Image(systemName: tool.isInstalled ? "checkmark.circle.fill" : "xmark.circle.fill")
                .font(.system(size: 16))
                .foregroundStyle(tool.isInstalled ? Color.green : Color.red)
                .frame(width: 24)

            VStack(alignment: .leading, spacing: 2) {
                Text(tool.displayName)
                    .font(.callout.bold())
                Text(tool.description)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Spacer()

            if tool.isInstalled {
                HStack(spacing: 10) {
                    Text("已安装").font(.caption).foregroundStyle(.green)
                    if tool.kind == .pythonPackage {
                        Button("卸载") {
                            Task { await EnvironmentChecker.shared.uninstallInApp(toolId: tool.id) }
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                        .disabled(tool.isInstalling)
                    }
                }
            } else {
                VStack(alignment: .trailing, spacing: 4) {
                    Button(tool.isInstalling ? "安装中…" : "安装") {
                        if tool.kind == .pythonPackage {
                            Task { await EnvironmentChecker.shared.installInApp(toolId: tool.id) }
                        } else {
                            onInstall()
                        }
                    }
                        .buttonStyle(.bordered)
                        .tint(.orange)
                        .controlSize(.small)
                        .disabled(tool.isInstalling)

                    if tool.isInstalling {
                        ProgressView()
                            .scaleEffect(0.6)
                    }

                    let msg = tool.lastMessage.isEmpty ? tool.installHint : tool.lastMessage
                    Text(msg)
                        .font(.system(size: 9))
                        .foregroundStyle(.tertiary)
                        .lineLimit(3)
                        .multilineTextAlignment(.trailing)
                }
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .background(Color(NSColor.textBackgroundColor))
    }
}
