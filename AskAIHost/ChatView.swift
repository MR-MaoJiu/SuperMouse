//
//  ChatView.swift
//  AskAIHost
//
//  主聊天界面：消息气泡 + 执行结果面板 + 输入栏

import SwiftUI
import Combine

// MARK: - 主聊天视图

struct ChatView: View {
    @ObservedObject var session: Session
    @State private var inputText = ""
    @State private var showResults = false
    @State private var mentionSuggestions: [String] = []
    @State private var showMentionSuggestions = false
    @FocusState private var inputFocused: Bool
    @Environment(\.colorScheme) private var colorScheme

    private let store = SessionStore.shared

    var body: some View {
        VStack(spacing: 0) {
            // 顶部路径栏
            pathBar

            Divider()

            // 消息列表
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 12) {
                        ForEach(session.messages) { msg in
                            Group {
                                if msg.isThinking {
                                    ThinkingStreamBubble(message: msg)
                                } else {
                                    MessageBubble(message: msg)
                                }
                            }
                            .id(msg.id)
                        }
                    }
                    .padding(.horizontal, 16)
                    .padding(.vertical, 12)
                }
                .onChange(of: session.messages.count) { _, _ in
                    withAnimation {
                        if session.isLoading {
                            proxy.scrollTo("loading")
                        } else if let lastId = session.messages.last?.id {
                            proxy.scrollTo(lastId)
                        }
                    }
                }
                .onChange(of: session.isLoading) { _, _ in
                    withAnimation {
                        if let lastId = session.messages.last?.id {
                            proxy.scrollTo(lastId)
                        }
                    }
                }
            }

            // 高敏感操作确认横幅
            if !session.pendingSensitive.isEmpty {
                sensitiveConfirmBanner
            }

            Divider()

            // 执行结果折叠面板
            if !session.executionResults.isEmpty {
                resultsToggle
                if showResults { resultsList }
                Divider()
            }

            // 输入栏
            inputBar
        }
        .background(Color(NSColor.windowBackgroundColor))
        .onAppear { inputFocused = true }
    }

    // MARK: - 子视图

    private var pathBar: some View {
        HStack(spacing: 8) {
            Image(systemName: session.selection.type == "text" ? "text.cursor" : "folder.fill")
                .foregroundStyle(.secondary)
                .font(.system(size: 13))
            Text(selectionHeadline)
                .font(.system(size: 12, design: .monospaced))
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .truncationMode(.middle)
            Spacer()
            Text(session.createdAt, style: .time)
                .font(.caption2)
                .foregroundStyle(.tertiary)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
        .background(Color(NSColor.controlBackgroundColor))
    }

    private var sensitiveConfirmBanner: some View {
        HStack(spacing: 12) {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(.orange)
            VStack(alignment: .leading, spacing: 2) {
                Text("包含高敏感操作（删除/移动），需要确认后执行")
                    .font(.caption).bold()
                Text(session.pendingSensitive
                    .compactMap { "\($0.type.displayName): \($0.targetPath ?? "")" }
                    .joined(separator: "  "))
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
            }
            Spacer()
            Button("拒绝") {
                session.pendingSensitive = []
            }
            .buttonStyle(.plain)
            .foregroundStyle(.secondary)
            .font(.caption)

            Button("确认执行") {
                Task { await store.confirmSensitiveOperations(in: session) }
            }
            .buttonStyle(.borderedProminent)
            .tint(.orange)
            .font(.caption)
        }
        .padding(12)
        .background(Color.orange.opacity(0.1))
    }

    private var resultsToggle: some View {
        Button {
            withAnimation(.easeInOut(duration: 0.2)) { showResults.toggle() }
        } label: {
            HStack(spacing: 6) {
                let success = session.executionResults.filter(\.success).count
                let fail    = session.executionResults.filter { !$0.success }.count
                Image(systemName: showResults ? "chevron.down" : "chevron.right")
                    .font(.caption)
                Text("执行结果 \(success) 成功\(fail > 0 ? " / \(fail) 失败" : "")")
                    .font(.caption).bold()
                Spacer()
            }
            .foregroundStyle(.secondary)
            .padding(.horizontal, 16)
            .padding(.vertical, 6)
        }
        .buttonStyle(.plain)
        .background(Color(NSColor.controlBackgroundColor))
    }

    private var resultsList: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 4) {
                ForEach(session.executionResults) { r in
                    HStack(alignment: .top, spacing: 8) {
                        Image(systemName: r.success ? "checkmark.circle.fill" : "xmark.circle.fill")
                            .foregroundStyle(r.success ? .green : .red)
                            .font(.system(size: 12))
                        Text(r.message)
                            .font(.system(size: 11, design: .monospaced))
                            .foregroundStyle(.primary)
                    }
                    .padding(.horizontal, 16)
                    .padding(.vertical, 2)
                }
            }
            .padding(.vertical, 6)
        }
        .frame(maxHeight: 120)
        .background(Color(NSColor.textBackgroundColor).opacity(0.5))
    }

    private var inputBar: some View {
        VStack(alignment: .leading, spacing: 6) {
            if showMentionSuggestions && !mentionSuggestions.isEmpty {
                ScrollView {
                    VStack(alignment: .leading, spacing: 0) {
                        ForEach(mentionSuggestions, id: \.self) { item in
                            Button {
                                applyMentionSuggestion(item)
                            } label: {
                                HStack {
                                    Image(systemName: "doc.text")
                                    Text(item)
                                        .lineLimit(1)
                                        .truncationMode(.middle)
                                    Spacer()
                                }
                                .padding(.horizontal, 10)
                                .padding(.vertical, 6)
                            }
                            .buttonStyle(.plain)
                            Divider()
                        }
                    }
                }
                .frame(maxHeight: 180)
                .background(Color(NSColor.controlBackgroundColor))
                .clipShape(RoundedRectangle(cornerRadius: 8))
                .overlay(RoundedRectangle(cornerRadius: 8).stroke(Color.accentColor.opacity(0.2)))
                .padding(.leading, 4)
            }

            HStack(alignment: .bottom, spacing: 8) {
                TextField("输入你的需求，AI 会自动规划并执行…", text: $inputText, axis: .vertical)
                    .textFieldStyle(.plain)
                    .font(.system(size: 14))
                    .lineLimit(1...6)
                    .focused($inputFocused)
                    .onSubmit { sendIfReady() }
                    .onChange(of: inputText) { _, _ in updateMentionSuggestions() }
                    .padding(10)
                    .background(Color(NSColor.controlBackgroundColor))
                    .clipShape(RoundedRectangle(cornerRadius: 10))
                    .overlay(RoundedRectangle(cornerRadius: 10).stroke(Color.accentColor.opacity(0.3)))

                Button(action: sendIfReady) {
                    Image(systemName: "arrow.up.circle.fill")
                        .font(.system(size: 30))
                        .foregroundStyle(inputText.trimmingCharacters(in: .whitespaces).isEmpty || session.isLoading
                                         ? Color.secondary : Color.accentColor)
                }
                .buttonStyle(.plain)
                .disabled(inputText.trimmingCharacters(in: .whitespaces).isEmpty || session.isLoading)
                .keyboardShortcut(.return, modifiers: .command)
            }

            if inputText.contains("@") {
                Text(mentionHintText)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .padding(.leading, 4)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
    }

    private func sendIfReady() {
        let text = inputText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, !session.isLoading else { return }
        showMentionSuggestions = false
        inputText = ""
        Task { await store.sendMessage(text, in: session) }
    }

    private var selectionHeadline: String {
        if session.selection.type == "text" {
            let snippet = (session.selection.textSnippet ?? "")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if snippet.isEmpty { return "无选中文本" }
            return "选中文本：\(snippet)"
        }
        return session.selection.paths.first ?? "无选中路径"
    }

    private var mentionHintText: String {
        if inputText.hasPrefix("@") && inputText.hasSuffix(" ") {
            return "提示：@ 后面不要直接空格，请写成 @/路径/文件.txt 或 @相对路径"
        }
        return "已开启 @ 引用：例如 @/Users/me/a.txt  @docs/readme.md"
    }

    private func updateMentionSuggestions() {
        guard let token = currentMentionToken(), token.hasPrefix("@") else {
            showMentionSuggestions = false
            mentionSuggestions = []
            return
        }
        let raw = String(token.dropFirst())
        if raw.isEmpty || raw == " " {
            mentionSuggestions = listDirectory(root: session.rootPath, prefix: "")
            showMentionSuggestions = !mentionSuggestions.isEmpty
            return
        }
        if raw.hasPrefix(" ") {
            showMentionSuggestions = false
            mentionSuggestions = []
            return
        }

        let resolved = resolveMentionQuery(raw)
        mentionSuggestions = resolved
        showMentionSuggestions = !resolved.isEmpty
    }

    private func currentMentionToken() -> String? {
        let parts = inputText.split(whereSeparator: { $0.isWhitespace || $0.isNewline })
        return parts.last.map(String.init)
    }

    private func resolveMentionQuery(_ raw: String) -> [String] {
        let expanded: String
        if raw.hasPrefix("~") {
            expanded = (raw as NSString).expandingTildeInPath
        } else if raw.hasPrefix("/") {
            expanded = raw
        } else {
            expanded = URL(fileURLWithPath: session.rootPath).appendingPathComponent(raw).path
        }

        let ns = expanded as NSString
        let baseDir = ns.deletingLastPathComponent
        let prefix = ns.lastPathComponent
        let listed = listDirectory(root: baseDir.isEmpty ? "/" : baseDir, prefix: prefix)
        return listed.map { full in
            if full.hasPrefix(session.rootPath + "/") {
                return String(full.dropFirst(session.rootPath.count + 1))
            }
            return full
        }
    }

    private func listDirectory(root: String, prefix: String) -> [String] {
        guard let items = try? FileManager.default.contentsOfDirectory(atPath: root) else { return [] }
        return items
            .filter { prefix.isEmpty || $0.lowercased().hasPrefix(prefix.lowercased()) }
            .sorted()
            .prefix(12)
            .map { URL(fileURLWithPath: root).appendingPathComponent($0).path }
    }

    private func applyMentionSuggestion(_ suggestion: String) {
        guard let token = currentMentionToken(), token.hasPrefix("@") else { return }
        if let range = inputText.range(of: token, options: [.backwards]) {
            inputText.replaceSubrange(range, with: "@\(suggestion)")
            if !inputText.hasSuffix(" ") { inputText += " " }
        }
        showMentionSuggestions = false
    }
}

private struct ThinkingStreamBubble: View {
    let message: ChatMessage
    @State private var expanded = true

    var body: some View {
        HStack(alignment: .top, spacing: 0) {
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 6) {
                    Circle()
                        .fill(LinearGradient(colors: [.purple, .indigo], startPoint: .topLeading, endPoint: .bottomTrailing))
                        .frame(width: 24, height: 24)
                        .overlay(
                            Image(systemName: "brain.head.profile")
                                .font(.system(size: 11, weight: .bold))
                                .foregroundStyle(.white)
                        )
                    Text("AI 思考")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
                DisclosureGroup(isExpanded: $expanded) {
                    Text(message.content)
                        .font(.system(size: 12, design: .monospaced))
                        .textSelection(.enabled)
                        .foregroundStyle(.secondary)
                        .padding(.top, 6)
                } label: {
                    Text("查看思考过程（流式）")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .padding(10)
                .background(Color(NSColor.controlBackgroundColor))
                .clipShape(RoundedRectangle(cornerRadius: 12))
            }
            Spacer(minLength: 60)
        }
    }
}

// MARK: - 消息气泡

private struct MessageBubble: View {
    let message: ChatMessage
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        HStack(alignment: .top, spacing: 0) {
            if message.role == .user { Spacer(minLength: 60) }

            VStack(alignment: message.role == .user ? .trailing : .leading, spacing: 3) {
                HStack(spacing: 6) {
                    if message.role != .user {
                        Circle()
                            .fill(LinearGradient(colors: [.purple, .indigo], startPoint: .topLeading, endPoint: .bottomTrailing))
                            .frame(width: 24, height: 24)
                            .overlay(
                                Image(systemName: "sparkles")
                                    .font(.system(size: 11, weight: .bold))
                                    .foregroundStyle(.white)
                            )
                    }
                    Text(message.role == .user ? "你" : "AI 助手")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                    if message.role == .user {
                        Circle()
                            .fill(Color.accentColor.gradient)
                            .frame(width: 24, height: 24)
                            .overlay(
                                Image(systemName: "person.fill")
                                    .font(.system(size: 11, weight: .bold))
                                    .foregroundStyle(.white)
                            )
                    }
                }

                Text(message.content)
                    .font(.system(size: 14))
                    .textSelection(.enabled)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
                    .background(bubbleBg)
                    .clipShape(BubbleShape(isUser: message.role == .user))
                    .foregroundStyle(message.role == .user ? .white : .primary)
            }

            if message.role != .user { Spacer(minLength: 60) }
        }
    }

    private var bubbleBg: some View {
        Group {
            if message.role == .user {
                LinearGradient(colors: [.accentColor, .accentColor.opacity(0.85)],
                               startPoint: .topLeading, endPoint: .bottomTrailing)
            } else {
                LinearGradient(colors: [Color(NSColor.controlBackgroundColor),
                                        Color(NSColor.controlBackgroundColor)],
                               startPoint: .top, endPoint: .bottom)
            }
        }
    }
}

// MARK: - 气泡形状

private struct BubbleShape: Shape {
    let isUser: Bool
    let radius: CGFloat = 16

    func path(in rect: CGRect) -> Path {
        let tl = isUser ? radius : 4
        let tr = isUser ? 4      : radius
        let bl = radius
        let br = radius
        return Path { p in
            p.move(to: CGPoint(x: rect.minX + tl, y: rect.minY))
            p.addLine(to: CGPoint(x: rect.maxX - tr, y: rect.minY))
            p.addArc(center: CGPoint(x: rect.maxX - tr, y: rect.minY + tr),
                     radius: tr, startAngle: .degrees(-90), endAngle: .degrees(0), clockwise: false)
            p.addLine(to: CGPoint(x: rect.maxX, y: rect.maxY - br))
            p.addArc(center: CGPoint(x: rect.maxX - br, y: rect.maxY - br),
                     radius: br, startAngle: .degrees(0), endAngle: .degrees(90), clockwise: false)
            p.addLine(to: CGPoint(x: rect.minX + bl, y: rect.maxY))
            p.addArc(center: CGPoint(x: rect.minX + bl, y: rect.maxY - bl),
                     radius: bl, startAngle: .degrees(90), endAngle: .degrees(180), clockwise: false)
            p.addLine(to: CGPoint(x: rect.minX, y: rect.minY + tl))
            p.addArc(center: CGPoint(x: rect.minX + tl, y: rect.minY + tl),
                     radius: tl, startAngle: .degrees(180), endAngle: .degrees(270), clockwise: false)
            p.closeSubpath()
        }
    }
}

// 旧的点点加载动画已替换为“可折叠流式思考块”
