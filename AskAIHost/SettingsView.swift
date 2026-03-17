//
//  SettingsView.swift
//  AskAIHost
//
//  AI 服务配置页面 + 定时任务管理面板

import SwiftUI

// MARK: - 设置主视图

struct SettingsView: View {
    @ObservedObject private var settings = SettingsStore.shared
    @ObservedObject private var scheduler = SchedulerManager.shared
    @State private var selectedTab: SettingsTab = .ai
    @Environment(\.dismiss) private var dismiss
    var showCloseButton: Bool = false

    enum SettingsTab: String, CaseIterable {
        case ai       = "AI 配置"
        case schedule = "定时任务"
        case about    = "关于"
    }

    var body: some View {
        TabView(selection: $selectedTab) {
            AIConfigTab()
                .tabItem { Label("AI 配置", systemImage: "brain.head.profile") }
                .tag(SettingsTab.ai)
            ScheduleTab()
                .tabItem { Label("定时任务", systemImage: "clock.badge") }
                .tag(SettingsTab.schedule)
            AboutTab()
                .tabItem { Label("关于", systemImage: "info.circle") }
                .tag(SettingsTab.about)
        }
        .frame(minWidth: 480, minHeight: 380)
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
                            .font(.caption)
                            .foregroundStyle(.green)
                    } else {
                        Label("未配置", systemImage: "exclamationmark.triangle")
                            .font(.caption)
                            .foregroundStyle(.orange)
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

// MARK: - 定时任务管理页

private struct ScheduleTab: View {
    @ObservedObject private var scheduler = SchedulerManager.shared

    var body: some View {
        if scheduler.jobs.isEmpty {
            ContentUnavailableView(
                "暂无定时任务",
                systemImage: "clock",
                description: Text("在聊天中告诉 AI \"每天 X 点帮我…\"，AI 会自动创建定时任务")
            )
        } else {
            List {
                ForEach(scheduler.jobs) { job in
                    JobRow(job: job)
                }
                .onDelete { idx in
                    idx.forEach { scheduler.removeJob(id: scheduler.jobs[$0].id) }
                }
            }
            .listStyle(.inset)
        }
    }
}

private struct JobRow: View {
    @ObservedObject var job: ScheduledJob
    private let scheduler = SchedulerManager.shared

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
                }
                .font(.caption)
                .foregroundStyle(.secondary)
                if let last = job.lastRunAt {
                    Text("上次执行：\(last.formatted(date: .omitted, time: .shortened))")
                        .font(.caption2).foregroundStyle(.tertiary)
                }
            }
            Spacer()
            if let result = job.lastResult {
                Text(result.prefix(50))
                    .font(.caption2)
                    .foregroundStyle(result.hasPrefix("❌") ? .red : .green)
                    .lineLimit(2)
                    .frame(maxWidth: 160, alignment: .trailing)
            }
        }
        .padding(.vertical, 4)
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
                featureRow("支持多轮对话，记忆上下文", icon: "bubble.left.and.bubble.right.fill")
                featureRow("支持定时自动化任务", icon: "clock.badge.checkmark.fill")
                featureRow("直连百炼 / OpenAI / Ollama 等厂商", icon: "network")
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
