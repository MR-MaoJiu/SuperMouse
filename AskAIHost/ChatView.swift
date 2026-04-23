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
    @State private var previewingOfficePath: String?
    @State private var showVersionHistory = false
    @FocusState private var inputFocused: Bool
    @Environment(\.colorScheme) private var colorScheme

    private let store = SessionStore.shared
    private let git = GitManager.shared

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
        // Office 文件预览 sheet
        .sheet(isPresented: Binding(
            get: { previewingOfficePath != nil },
            set: { if !$0 { previewingOfficePath = nil } }
        )) {
            if let p = previewingOfficePath {
                OfficePreviewView(path: p)
            }
        }
        // 版本历史 sheet（放在对话框内，避免用户找不到工具栏按钮）
        .sheet(isPresented: $showVersionHistory) {
            VersionHistoryView(rootPath: session.rootPath, sessionId: session.id)
        }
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

            // 版本历史入口（对话框内常驻）
            if git.isGitInstalled {
                Button {
                    Task { await git.refreshLog(at: session.rootPath) }
                    showVersionHistory = true
                } label: {
                    Label("版本历史", systemImage: "clock.arrow.circlepath")
                        .font(.caption)
                        .padding(.horizontal, 8).padding(.vertical, 4)
                        .background(Color.purple.opacity(0.10))
                        .foregroundStyle(Color.purple)
                        .clipShape(Capsule())
                }
                .buttonStyle(.plain)
            }

            // Office 文件预览按钮（当选中路径中有 Office 文件时显示）
            let officePaths = session.selection.paths.filter { OfficeFileType.detect(at: $0) != nil }
            if !officePaths.isEmpty {
                if officePaths.count == 1, let singlePath = officePaths.first {
                    Button {
                        previewingOfficePath = singlePath
                    } label: {
                        Label("预览", systemImage: "eye")
                            .font(.caption)
                            .padding(.horizontal, 8).padding(.vertical, 4)
                            .background(Color.accentColor.opacity(0.1))
                            .foregroundStyle(Color.accentColor as Color)
                            .clipShape(Capsule())
                    }
                    .buttonStyle(.plain)
                } else {
                    Menu {
                        ForEach(officePaths, id: \.self) { p in
                            Button {
                                previewingOfficePath = p
                            } label: {
                                Label(URL(fileURLWithPath: p).lastPathComponent,
                                      systemImage: officeIcon(for: p))
                            }
                        }
                    } label: {
                        Label("预览文件", systemImage: "eye")
                            .font(.caption)
                            .padding(.horizontal, 8).padding(.vertical, 4)
                            .background(Color.accentColor.opacity(0.1))
                            .foregroundStyle(Color.accentColor as Color)
                            .clipShape(Capsule())
                    }
                    .menuStyle(.borderlessButton)
                    .fixedSize()
                }
            }

            Text(session.createdAt, style: .time)
                .font(.caption2)
                .foregroundStyle(.tertiary)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
        .background(Color(NSColor.controlBackgroundColor))
    }

    private func officeIcon(for path: String) -> String {
        switch OfficeFileType.detect(at: path) {
        case .xlsx, .xls: return "tablecells"
        case .docx, .doc: return "doc.text"
        case .pptx, .ppt: return "rectangle.on.rectangle"
        default:          return "doc"
        }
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

    private var isUser: Bool { message.role == .user }

    var body: some View {
        if isUser {
            // 用户消息：右对齐气泡，纯文本
            HStack(alignment: .top, spacing: 0) {
                Spacer(minLength: 60)
                VStack(alignment: .trailing, spacing: 3) {
                    roleLabel
                    Text(message.content)
                        .font(.system(size: 14))
                        .textSelection(.enabled)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 8)
                        .background(
                            LinearGradient(colors: [.accentColor, .accentColor.opacity(0.85)],
                                           startPoint: .topLeading, endPoint: .bottomTrailing)
                        )
                        .clipShape(BubbleShape(isUser: true))
                        .foregroundStyle(.white)
                }
            }
        } else {
            // AI / 系统消息：左对齐卡片，支持 Markdown 渲染
            HStack(alignment: .top, spacing: 8) {
                Circle()
                    .fill(LinearGradient(colors: [.purple, .indigo],
                                        startPoint: .topLeading, endPoint: .bottomTrailing))
                    .frame(width: 26, height: 26)
                    .overlay(
                        Image(systemName: "sparkles")
                            .font(.system(size: 11, weight: .bold))
                            .foregroundStyle(.white)
                    )

                VStack(alignment: .leading, spacing: 4) {
                    Text(message.role == .user ? "你" : "AI 助手")
                        .font(.caption2)
                        .foregroundStyle(.secondary)

                    MarkdownContentView(raw: message.content)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 10)
                        .background(Color(NSColor.controlBackgroundColor))
                        .clipShape(RoundedRectangle(cornerRadius: 14))
                }

                Spacer(minLength: 40)
            }
        }
    }

    // 用户消息角标
    private var roleLabel: some View {
        HStack(spacing: 6) {
            Text("你")
                .font(.caption2)
                .foregroundStyle(.secondary)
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
}

// MARK: - 气泡形状（仅用户消息保留）

private struct BubbleShape: Shape {
    let isUser: Bool
    let radius: CGFloat = 16

    func path(in rect: CGRect) -> Path {
        let tl: CGFloat = isUser ? radius : 4
        let tr: CGFloat = isUser ? 4      : radius
        let bl: CGFloat = radius
        let br: CGFloat = radius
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

// MARK: - Markdown 渲染器

/// 将原始文本拆分为文字段落和代码块，分别渲染
private struct MarkdownContentView: View {
    let raw: String

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ForEach(Array(segments.enumerated()), id: \.offset) { _, seg in
                switch seg {
                case .text(let t):
                    ForEach(Array(splitRichMarkdownChunks(from: t).enumerated()), id: \.offset) { _, chunk in
                        switch chunk {
                        case .prose(let s):
                            BlockMarkdownTextView(text: s)
                        case .table(let header, let rows):
                            GFMTableBlockView(header: header, rows: rows)
                        }
                    }
                case .code(let lang, let body):
                    CodeBlockView(language: lang, code: body)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var segments: [MDSegment] { splitMarkdown(raw) }
}

/// 代码块：Mermaid/Graphviz 可视化，其余为带语言标签 + 复制
private struct CodeBlockView: View {
    let language: String?
    let code: String
    @State private var copied = false

    private var trimmed: String { code.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var langKey: String { (language ?? "").lowercased().trimmingCharacters(in: .whitespaces) }

    /// 是否按 Mermaid 渲染（显式语言或无语言但内容为流程图关键字）
    private var isMermaidBlock: Bool {
        if ["mermaid", "mmd"].contains(langKey) { return true }
        if !langKey.isEmpty { return false }
        let head = (trimmed.components(separatedBy: .newlines).first ?? "")
            .trimmingCharacters(in: .whitespaces)
            .lowercased()
        return head.hasPrefix("graph ") || head.hasPrefix("flowchart ")
            || head.hasPrefix("sequencediagram") || head.hasPrefix("sequence diagram")
            || head.hasPrefix("classdiagram") || head.hasPrefix("statediagram")
            || head.hasPrefix("erdiagram") || head.hasPrefix("journey")
            || head.hasPrefix("gantt") || head.hasPrefix("pie ")
            || head.hasPrefix("mindmap") || head.hasPrefix("timeline")
    }

    private var isGraphvizBlock: Bool {
        ["dot", "graphviz", "gv"].contains(langKey)
    }

    var body: some View {
        if isMermaidBlock, !trimmed.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                diagramToolbar(title: "Mermaid")
                MermaidEmbedView(source: trimmed)
            }
        } else if isGraphvizBlock, !trimmed.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                diagramToolbar(title: "Graphviz")
                GraphvizEmbedView(dotSource: trimmed)
            }
        } else {
            plainCodeBlock
        }
    }

    private func diagramToolbar(title: String) -> some View {
        HStack {
            Text(title)
                .font(.system(size: 11, weight: .medium, design: .monospaced))
                .foregroundStyle(.secondary)
            Spacer()
            Button {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(trimmed, forType: .string)
                withAnimation { copied = true }
                DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
                    withAnimation { copied = false }
                }
            } label: {
                Label(copied ? "已复制" : "复制源码", systemImage: copied ? "checkmark" : "doc.on.doc")
                    .font(.caption2)
                    .foregroundStyle(copied ? .green : .secondary)
            }
            .buttonStyle(.plain)
        }
    }

    private var plainCodeBlock: some View {
        VStack(alignment: .leading, spacing: 0) {
            // 顶部栏
            HStack(spacing: 6) {
                // 语言标签
                Text(language?.isEmpty == false ? language! : "代码")
                    .font(.system(size: 11, weight: .medium, design: .monospaced))
                    .foregroundStyle(.secondary)
                Spacer()
                // 复制按钮
                Button {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(code, forType: .string)
                    withAnimation { copied = true }
                    DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
                        withAnimation { copied = false }
                    }
                } label: {
                    Label(copied ? "已复制" : "复制", systemImage: copied ? "checkmark" : "doc.on.doc")
                        .font(.caption2)
                        .foregroundStyle(copied ? .green : .secondary)
                }
                .buttonStyle(.plain)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background(Color(NSColor.separatorColor).opacity(0.2))

            Divider()

            // 代码内容（横向可滚动）
            ScrollView(.horizontal, showsIndicators: false) {
                Text(code.trimmingCharacters(in: .newlines))
                    .font(.system(size: 12, design: .monospaced))
                    .foregroundStyle(.primary)
                    .textSelection(.enabled)
                    .padding(10)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .background(Color(NSColor.textBackgroundColor).opacity(0.6))
        .clipShape(RoundedRectangle(cornerRadius: 8))
        .overlay(
            RoundedRectangle(cornerRadius: 8)
                .stroke(Color(NSColor.separatorColor), lineWidth: 1)
        )
    }
}

// MARK: - Markdown 分段解析

private enum MDSegment {
    case text(String)
    case code(lang: String?, body: String)
}

/// 用正则将原始文本切分为普通文字段 和 ``` 代码块
private func splitMarkdown(_ raw: String) -> [MDSegment] {
    // 匹配 ```lang\n...``` 三连反引号代码块
    guard let regex = try? NSRegularExpression(
        pattern: "```([^\\n]*)\\n([\\s\\S]*?)```",
        options: []
    ) else {
        return [.text(raw)]
    }

    var result: [MDSegment] = []
    let ns = raw as NSString
    var cursor = 0

    for match in regex.matches(in: raw, range: NSRange(location: 0, length: ns.length)) {
        // 代码块前的普通文本
        let before = ns.substring(with: NSRange(location: cursor, length: match.range.location - cursor))
        if !before.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            result.append(.text(before))
        }
        // 语言标签
        let lang = match.range(at: 1).length > 0
            ? ns.substring(with: match.range(at: 1)).trimmingCharacters(in: .whitespaces)
            : nil
        // 代码体
        let body = match.range(at: 2).length > 0
            ? ns.substring(with: match.range(at: 2))
            : ""
        result.append(.code(lang: lang?.isEmpty == true ? nil : lang, body: body))
        cursor = match.range.upperBound
    }

    // 剩余文本
    if cursor < ns.length {
        let tail = ns.substring(from: cursor)
        if !tail.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            result.append(.text(tail))
        }
    }

    return result.isEmpty ? [.text(raw)] : result
}

// 旧的点点加载动画已替换为“可折叠流式思考块”
