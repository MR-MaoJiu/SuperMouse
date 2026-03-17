//
//  ContentView.swift
//  AskAIHost
//
//  根视图：NavigationSplitView 分左侧会话列表 + 右侧聊天区

import SwiftUI

struct ContentView: View {
    @ObservedObject private var store = SessionStore.shared
    @ObservedObject private var status = AppStatusStore.shared
    @State private var showSettings = false
    @State private var showNewSession = false
    @State private var newPathText = ""

    var body: some View {
        NavigationSplitView(
            sidebar: { sidebar },
            detail:  { detail }
        )
        .navigationSplitViewStyle(.balanced)
        .frame(minWidth: 800, minHeight: 560)
        .safeAreaInset(edge: .top) {
            statusBar
        }
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button {
                    showSettings = true
                } label: {
                    Image(systemName: "gear")
                }
                .help("设置")
            }
            ToolbarItem(placement: .primaryAction) {
                Button {
                    showNewSession = true
                } label: {
                    Image(systemName: "plus")
                }
                .help("新建会话")
            }
        }
        .sheet(isPresented: $showSettings) {
            SettingsView(showCloseButton: true)
        }
        .sheet(isPresented: $showNewSession) {
            newSessionSheet
        }
    }

    private var statusBar: some View {
        HStack(spacing: 12) {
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
            if !status.hasAXPermission {
                Button("去开启辅助功能") {
                    status.openAccessibilitySettings()
                }
                .buttonStyle(.bordered)
            }
            if !status.finderExtensionOnline {
                Button("去开启 Finder 扩展") {
                    status.openFinderExtensionsSettings()
                }
                .buttonStyle(.bordered)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(Color(NSColor.controlBackgroundColor))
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
        if let session = store.currentSession {
            ChatView(session: session)
                .id(session.id)
        } else {
            emptyState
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

            Button("+ 手动新建会话") { showNewSession = true }
                .buttonStyle(.borderedProminent)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // MARK: - 手动新建会话 Sheet

    private var newSessionSheet: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("新建会话").font(.title2.bold())
            Text("输入文件/目录路径，或粘贴一段文字").foregroundStyle(.secondary)

            TextField("路径或文字内容…", text: $newPathText, axis: .vertical)
                .textFieldStyle(.roundedBorder)
                .lineLimit(4)
                .frame(minWidth: 360)

            HStack {
                Spacer()
                Button("取消") { showNewSession = false }
                    .keyboardShortcut(.escape)
                Button("开始对话") {
                    let text = newPathText.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !text.isEmpty else { return }
                    let isPath = text.hasPrefix("/")
                    var ctx = SelectionContext()
                    if isPath {
                        ctx.type  = "directory"
                        ctx.paths = [text]
                    } else {
                        ctx.type        = "text"
                        ctx.textSnippet = text
                    }
                    store.createSession(with: ctx)
                    showNewSession = false
                    newPathText = ""
                }
                .keyboardShortcut(.return, modifiers: .command)
                .buttonStyle(.borderedProminent)
                .disabled(newPathText.trimmingCharacters(in: .whitespaces).isEmpty)
            }
        }
        .padding(24)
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
        case "text": return "text.alignleft"
        case "file": return "doc.fill"
        default:     return "folder.fill"
        }
    }

    private var iconColor: Color {
        switch session.selection.type {
        case "text": return .purple
        case "file": return .blue
        default:     return .accentColor
        }
    }
}
