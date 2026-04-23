//
//  ContentView.swift
//  AskAIHost
//
//  根视图：NavigationSplitView 分左侧会话列表 + 右侧聊天区

import SwiftUI

struct ContentView: View {
    @ObservedObject private var store = SessionStore.shared
    @ObservedObject private var status = AppStatusStore.shared
    @ObservedObject private var git = GitManager.shared
    @State private var showSettings = false
    @State private var showVersionHistory = false

    var body: some View {
        NavigationSplitView(
            sidebar: { sidebar },
            detail:  { detail }
        )
        .navigationSplitViewStyle(.balanced)
        .frame(minWidth: 800, minHeight: 560)
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button { showSettings = true } label: {
                    Image(systemName: "gear")
                }
                .help("设置")
            }

            // 版本历史按钮（有当前会话且 git 已安装时显示）
            ToolbarItem(placement: .primaryAction) {
                if let session = store.currentSession, git.isGitInstalled {
                    Button {
                        Task { await git.refreshLog(at: session.rootPath) }
                        showVersionHistory = true
                    } label: {
                        Image(systemName: "clock.arrow.circlepath")
                    }
                    .help("版本历史 / 回滚")
                }
            }

            ToolbarItem(placement: .primaryAction) {
                Button { store.createSession() } label: {
                    Image(systemName: "plus")
                }
                .help("新建会话")
            }
        }
        .sheet(isPresented: $showSettings) {
            SettingsView(showCloseButton: true)
        }
        .sheet(isPresented: $showVersionHistory) {
            if let session = store.currentSession {
                VersionHistoryView(rootPath: session.rootPath, sessionId: session.id)
            }
        }
    }

    private var statusBar: some View {
        VStack(alignment: .leading, spacing: 0) {
            // 输入监控未授权：置顶醒目警告条（决定全局监听是否能工作）
            if !status.hasInputMonitoringPermission {
                HStack(spacing: 10) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(.white)
                    Text("划词功能需要「输入监控」授权才能全局生效")
                        .font(.callout.weight(.medium))
                        .foregroundStyle(.white)
                    Spacer()
                    Button("立即授权") {
                        status.openInputMonitoringSettings()
                    }
                    .buttonStyle(.plain)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 4)
                    .background(.white.opacity(0.2))
                    .clipShape(RoundedRectangle(cornerRadius: 6))
                    .foregroundStyle(.white)
                    .font(.callout.weight(.semibold))
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 9)
                .background(Color.red.gradient)
            }

            // 辅助功能未授权：醒目警告条（决定 AX 文本读取能否工作）
            else if !status.hasAXPermission {
                HStack(spacing: 10) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(.white)
                    Text("划词功能需要「辅助功能」授权才能使用")
                        .font(.callout.weight(.medium))
                        .foregroundStyle(.white)
                    Spacer()
                    Button("立即授权") {
                        status.requestAXPermissionPrompt()
                        status.openAccessibilitySettings()
                    }
                    .buttonStyle(.plain)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 4)
                    .background(.white.opacity(0.2))
                    .clipShape(RoundedRectangle(cornerRadius: 6))
                    .foregroundStyle(.white)
                    .font(.callout.weight(.semibold))
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 9)
                .background(Color.red.gradient)
            }

            // 普通状态条
            HStack(spacing: 10) {
                statusChip(
                    title: "辅助功能",
                    ok: status.hasAXPermission,
                    okText: "已授权",
                    badText: "未授权"
                )
                statusChip(
                    title: "Finder 扩展",
                    ok: status.finderExtensionOnline,
                    okText: "在线",
                    badText: "离线"
                )
                Spacer()
                if !status.finderExtensionOnline {
                    Button("激活扩展") {
                        status.tryActivateFinderExtension()
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 7)
            .background(Color(NSColor.controlBackgroundColor))

            if !status.extensionActionMessage.isEmpty {
                Text(status.extensionActionMessage)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 12)
                    .padding(.bottom, 4)
                    .background(Color(NSColor.controlBackgroundColor))
            }
        }
    }

    private func statusChip(title: String, ok: Bool, okText: String, badText: String) -> some View {
        HStack(spacing: 6) {
            Circle()
                .fill(ok ? Color.green : Color.orange)
                .frame(width: 8, height: 8)
            Text("\(title)：\(ok ? okText : badText)")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
        .background(Color(NSColor.windowBackgroundColor))
        .clipShape(RoundedRectangle(cornerRadius: 6))
    }

    // MARK: - 左侧边栏

    private var sidebar: some View {
        List(selection: Binding(
            get: { store.currentSession?.id },
            set: { id in store.currentSession = store.sessions.first { $0.id == id } }
        )) {
            if store.sessions.isEmpty {
                Text("暂无会话\n右键文件/目录开始")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: .infinity)
                    .padding(.top, 40)
                    .listRowSeparator(.hidden)
            } else {
                ForEach(store.sessions) { session in
                    SessionRow(session: session)
                        .tag(session.id)
                        .contextMenu {
                            Button("删除会话", role: .destructive) {
                                store.deleteSession(session)
                            }
                        }
                }
            }
        }
        .listStyle(.sidebar)
        .navigationSplitViewColumnWidth(min: 180, ideal: 220, max: 280)
        .navigationTitle("SuperMouse")
    }

    // MARK: - 右侧详情区

    @ViewBuilder
    private var detail: some View {
        VStack(spacing: 0) {
            statusBar
            Divider()
            if let session = store.currentSession {
                ChatView(session: session)
                    .id(session.id)
            } else {
                emptyState
            }
        }
    }

    private var emptyState: some View {
        VStack(spacing: 20) {
            Image(nsImage: NSApplication.shared.applicationIconImage)
                .resizable()
                .interpolation(.high)
                .antialiased(true)
                .frame(width: 96, height: 96)
                .cornerRadius(20)
                .shadow(color: .black.opacity(0.18), radius: 18, x: 0, y: 10)
            Text("SuperMouse")
                .font(.system(size: 28, weight: .bold, design: .rounded))
            Text("在 Finder 中右键选中文件或文件夹，\n选择 \"问 SuperMouse\" 即可开始")
                .font(.callout)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)

            Button("+ 新建对话") { store.createSession() }
                .buttonStyle(.borderedProminent)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

}

// MARK: - 会话行

private struct SessionRow: View {
    @ObservedObject var session: Session

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: iconName)
                .frame(width: 20)
                .foregroundStyle(iconColor)

            VStack(alignment: .leading, spacing: 2) {
                Text(session.displayName)
                    .font(.callout.weight(.medium))
                    .lineLimit(1)
                Text(session.createdAt, style: .relative)
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
            }

            if session.isLoading {
                Spacer()
                ProgressView().scaleEffect(0.6)
            } else if !session.pendingSensitive.isEmpty {
                Spacer()
                Image(systemName: "exclamationmark.triangle.fill")
                    .foregroundStyle(.orange)
                    .font(.caption)
            }
        }
        .padding(.vertical, 2)
    }

    private var iconName: String {
        switch session.selection.type {
        case "text":    return "text.alignleft"
        case "file":    return "doc.fill"
        case "general": return "bubble.left.fill"
        default:        return "folder.fill"
        }
    }

    private var iconColor: Color {
        switch session.selection.type {
        case "text":    return .purple
        case "file":    return .blue
        case "general": return .green
        default:        return .accentColor
        }
    }
}
