//
//  VersionHistoryView.swift
//  AskAIHost
//
//  版本历史可视化：时间轴图形 + 变更文件面板 + 一键回滚

import SwiftUI

// MARK: - 主视图（横向分割：左侧时间轴 + 右侧详情）

struct VersionHistoryView: View {
    let rootPath: String
    let sessionId: UUID?
    @ObservedObject private var git = GitManager.shared
    @Environment(\.dismiss) private var dismiss

    @State private var selectedCommit: GitCommit?
    @State private var diffStats: [FileDiffStat] = []
    @State private var isLoadingDiff = false
    @State private var selectedFile: String?
    @State private var patchText: String = ""
    @State private var beforeText: String = ""
    @State private var afterText: String = ""
    @State private var isLoadingPatch = false
    @State private var showPatchSheet = false
    @State private var rollbackTarget: GitCommit?
    @State private var showConfirm = false
    @State private var restoreChatAfterRollback = true
    @State private var isRollingBack = false
    @State private var bannerMessage: (String, Bool)?  // (文字, 是否错误)

    var body: some View {
        VStack(spacing: 0) {
            topBar
            Divider()

            if !git.isGitInstalled {
                noGitPlaceholder
            } else if git.commits.isEmpty && !git.isBusy {
                emptyPlaceholder
            } else {
                HSplitView {
                    timelinePanel
                    detailPanel
                }
            }

            if let (msg, isErr) = bannerMessage {
                bannerView(msg, isError: isErr)
            }
        }
        .frame(minWidth: 680, minHeight: 480)
        .overlay {
            if git.isBusy || isRollingBack {
                ZStack {
                    Color.black.opacity(0.15)
                    VStack(spacing: 12) {
                        ProgressView()
                        Text(isRollingBack ? "回滚中，请稍候…" : "处理中…")
                            .font(.callout).foregroundStyle(.secondary)
                    }
                    .padding(24)
                    .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12))
                }
                .ignoresSafeArea()
            }
        }
        .confirmationDialog("确认回滚", isPresented: $showConfirm, titleVisibility: .visible) {
            Button("仅回滚文件", role: .destructive) {
                restoreChatAfterRollback = false
                if let t = rollbackTarget { performRollback(to: t) }
            }
            Button("回滚并恢复对话", role: .destructive) {
                restoreChatAfterRollback = true
                if let t = rollbackTarget { performRollback(to: t) }
            }
            Button("取消", role: .cancel) { rollbackTarget = nil }
        } message: {
            if let t = rollbackTarget {
                Text("将回滚到：「\(t.displayMessage)」\n\n当前状态会自动存档，随时可再次回滚。")
            }
        }
        .task { await git.refreshLog(at: rootPath) }
        .sheet(isPresented: $showPatchSheet) {
            PatchDetailView(
                title: selectedFile ?? "Diff",
                subtitle: selectedCommit?.displayMessage ?? "",
                patch: patchText,
                before: beforeText,
                after: afterText,
                isLoading: isLoadingPatch
            )
        }
    }

    // MARK: - 顶部栏

    private var topBar: some View {
        HStack(spacing: 12) {
            Image(systemName: "clock.arrow.circlepath")
                .font(.title2).foregroundStyle(.purple)

            VStack(alignment: .leading, spacing: 2) {
                Text("版本历史").font(.title2.bold())
                Text(rootPath)
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
            }

            Spacer()

            if git.isGitInstalled && !git.hasRepo(at: rootPath) {
                Button("初始化版本追踪") {
                    Task {
                        await git.ensureRepo(at: rootPath)
                        await git.refreshLog(at: rootPath)
                    }
                }
                .buttonStyle(.borderedProminent).tint(.purple)
            } else if git.isGitInstalled {
                Label("git 追踪中", systemImage: "checkmark.seal.fill")
                    .font(.caption).foregroundStyle(.green)
            }

            Button { dismiss() } label: {
                Image(systemName: "xmark.circle.fill")
                    .font(.title3).foregroundStyle(.secondary)
            }
            .buttonStyle(.plain)
            .keyboardShortcut(.escape)
        }
        .padding(.horizontal, 16).padding(.vertical, 12)
        .background(.bar)
    }

    // MARK: - 左侧时间轴面板

    private var timelinePanel: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 0) {
                ForEach(Array(git.commits.enumerated()), id: \.element.id) { index, commit in
                    TimelineRow(
                        commit: commit,
                        isFirst: index == 0,
                        isLast: index == git.commits.count - 1,
                        isSelected: selectedCommit?.id == commit.id
                    )
                    .contentShape(Rectangle())
                    .onTapGesture { selectCommit(commit) }
                }
            }
            .padding(.vertical, 8)
        }
        .frame(minWidth: 320, maxWidth: 420)
        .background(Color(NSColor.windowBackgroundColor))
    }

    // MARK: - 右侧详情面板

    @ViewBuilder
    private var detailPanel: some View {
        if let commit = selectedCommit {
            VStack(alignment: .leading, spacing: 0) {
                // 提交信息头
                commitHeader(commit)
                Divider()
                // 变更文件列表
                if isLoadingDiff {
                    ProgressView("加载变更文件…")
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else if diffStats.isEmpty {
                    ContentUnavailableView("无文件变更", systemImage: "checkmark.circle")
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    diffFileList
                }
            }
        } else {
            ContentUnavailableView(
                "选择一个提交",
                systemImage: "arrow.left",
                description: Text("点击左侧时间轴中的任意提交查看详情")
            )
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private func commitHeader(_ commit: GitCommit) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 6) {
                    Text(commit.displayMessage)
                        .font(.title3.bold())
                        .foregroundStyle(commit.isAutoSnapshot ? .purple : .primary)

                    HStack(spacing: 12) {
                        Label(commit.shortHash, systemImage: "number")
                            .font(.system(size: 11, design: .monospaced))
                            .foregroundStyle(.secondary)
                        Label(commit.date.formatted(date: .abbreviated, time: .shortened),
                              systemImage: "calendar")
                            .font(.caption).foregroundStyle(.secondary)
                        if !commit.isAutoSnapshot {
                            Label(commit.author, systemImage: "person")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
                Spacer()
                Button {
                    rollbackTarget = commit
                    showConfirm = true
                } label: {
                    Label("回滚到此", systemImage: "arrow.counterclockwise")
                }
                .buttonStyle(.borderedProminent)
                .tint(commit.isAutoSnapshot ? .purple : .blue)
                .controlSize(.regular)
            }
        }
        .padding(16)
        .background(commit.isAutoSnapshot
            ? Color.purple.opacity(0.06)
            : Color(NSColor.controlBackgroundColor))
    }

    private var diffFileList: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                HStack {
                    Text("变更文件（\(diffStats.count) 个）")
                        .font(.subheadline.bold())
                        .foregroundStyle(.secondary)
                    Spacer()
                    let totalAdd = diffStats.reduce(0) { $0 + $1.additions }
                    let totalDel = diffStats.reduce(0) { $0 + $1.deletions }
                    if totalAdd > 0 || totalDel > 0 {
                        Text("+\(totalAdd)")
                            .font(.caption.bold()).foregroundStyle(.green)
                        Text("-\(totalDel)")
                            .font(.caption.bold()).foregroundStyle(.red)
                    }
                }
                .padding(.horizontal, 16).padding(.vertical, 10)
                Divider()

                ForEach(diffStats) { stat in
                    DiffFileRow(stat: stat)
                        .contentShape(Rectangle())
                        .onTapGesture { openPatch(for: stat.fileName) }
                    Divider().opacity(0.4)
                }
            }
        }
    }

    // MARK: - 空状态

    private var emptyPlaceholder: some View {
        ContentUnavailableView(
            "暂无版本记录",
            systemImage: "clock.arrow.circlepath",
            description: Text("AI 每次执行操作前后会自动创建快照\n也可以点击工具栏「初始化版本追踪」手动开始记录")
        )
    }

    private var noGitPlaceholder: some View {
        ContentUnavailableView {
            Label("git 未安装", systemImage: "exclamationmark.triangle.fill")
        } description: {
            Text("运行以下命令安装 Xcode Command Line Tools：\nxcode-select --install")
        } actions: {
            Button("复制命令") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString("xcode-select --install", forType: .string)
            }
            .buttonStyle(.bordered)
        }
    }

    // MARK: - 状态横幅

    private func bannerView(_ message: String, isError: Bool) -> some View {
        HStack(spacing: 8) {
            Image(systemName: isError ? "xmark.circle.fill" : "checkmark.circle.fill")
                .foregroundStyle(isError ? .red : .green)
            Text(message).font(.callout)
            Spacer()
            Button { bannerMessage = nil } label: {
                Image(systemName: "xmark").font(.caption2)
            }.buttonStyle(.plain)
        }
        .padding(.horizontal, 16).padding(.vertical, 10)
        .background(isError ? Color.red.opacity(0.08) : Color.green.opacity(0.08))
    }

    // MARK: - 逻辑

    private func selectCommit(_ commit: GitCommit) {
        selectedCommit = commit
        diffStats = []
        selectedFile = nil
        patchText = ""
        beforeText = ""
        afterText = ""
        isLoadingDiff = true
        Task {
            diffStats = await git.commitDiffStat(at: rootPath, hash: commit.hash)
            isLoadingDiff = false
        }
    }

    private func openPatch(for file: String) {
        guard let commit = selectedCommit else { return }
        selectedFile = file
        patchText = ""
        beforeText = ""
        afterText = ""
        isLoadingPatch = true
        showPatchSheet = true
        Task {
            async let patch = git.commitPatch(at: rootPath, hash: commit.hash, file: file)
            async let before = git.fileContentAtParent(at: rootPath, hash: commit.hash, file: file)
            async let after = git.fileContent(at: rootPath, hash: commit.hash, file: file)
            let (p, b, a) = await (patch, before, after)
            patchText = p.isEmpty ? "（无 diff 内容）" : p
            beforeText = b ?? "（父提交无该文件：可能是新增文件或合并提交）"
            afterText = a ?? "（该提交无该文件：可能是删除文件或路径变更）"
            isLoadingPatch = false
        }
    }

    private func performRollback(to commit: GitCommit) {
        isRollingBack = true
        bannerMessage = nil
        Task {
            do {
                try await git.rollback(at: rootPath, to: commit.hash)
                if restoreChatAfterRollback, let sid = sessionId,
                   let s = SessionStore.shared.sessions.first(where: { $0.id == sid }) {
                    // 先尝试精确匹配；若无快照，则从该提交起往更旧的历史中找最近一条快照恢复
                    let idx = git.commits.firstIndex(where: { $0.hash == commit.hash })
                    let fallbackHashes = idx == nil ? [commit.hash] : Array(git.commits[idx!...].map(\.hash))
                    if let restoredHash = SessionSnapshotStore.shared.restoreFirstMatch(session: s, hashes: fallbackHashes) {
                        SessionStore.shared.currentSession = s
                        SessionStore.shared.flushToDisk()
                        bannerMessage = ("已回滚并恢复对话（\(restoredHash.prefix(7))）", false)
                    } else {
                        bannerMessage = ("已回滚文件，但未找到该版本及其更旧历史的对话快照", true)
                    }
                } else {
                    bannerMessage = ("已成功回滚到「\(commit.displayMessage)」（\(commit.shortHash)）", false)
                }
                selectedCommit = nil
                diffStats = []
            } catch {
                bannerMessage = (error.localizedDescription, true)
            }
            isRollingBack = false
            rollbackTarget = nil
        }
    }
}

// MARK: - Diff 详情（Patch）

private struct PatchDetailView: View {
    let title: String
    let subtitle: String
    let patch: String
    let before: String
    let after: String
    let isLoading: Bool
    @Environment(\.dismiss) private var dismiss
    @State private var mode: DiffMode = .unified

    private enum DiffMode: String, CaseIterable, Identifiable {
        case unified = "统一 Diff"
        case sideBySide = "前后对比"
        var id: String { rawValue }
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Image(systemName: "doc.text.magnifyingglass")
                    .foregroundStyle(.purple)
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).font(.headline)
                    if !subtitle.isEmpty {
                        Text(subtitle)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                }
                Spacer()
                Picker("", selection: $mode) {
                    ForEach(DiffMode.allCases) { m in
                        Text(m.rawValue).tag(m)
                    }
                }
                .pickerStyle(.segmented)
                .frame(width: 220)
                Button("复制 Diff") {
                    NSPasteboard.general.clearContents()
                    let text = mode == .unified ? patch : "===== BEFORE =====\n\(before)\n\n===== AFTER =====\n\(after)"
                    NSPasteboard.general.setString(text, forType: .string)
                }
                .buttonStyle(.bordered)
                Button("关闭") { dismiss() }
                    .buttonStyle(.borderedProminent)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
            .background(.bar)

            Divider()

            Group {
                if isLoading {
                    ProgressView("加载 diff…")
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    switch mode {
                    case .unified:
                        UnifiedDiffView(patch: patch)
                    case .sideBySide:
                        SideBySideDiffView(before: before, after: after)
                    }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .frame(minWidth: 820, minHeight: 520)
    }
}

private struct UnifiedDiffView: View {
    let patch: String

    var body: some View {
        let lines = patch.components(separatedBy: .newlines)
        return ScrollView([.vertical, .horizontal]) {
            LazyVStack(alignment: .leading, spacing: 0) {
                ForEach(Array(lines.enumerated()), id: \.offset) { _, line in
                    DiffLineView(line: line)
                }
            }
            .padding(12)
        }
        .background(Color(NSColor.textBackgroundColor))
    }
}

private struct DiffLineView: View {
    let line: String

    private var style: (Color, Color) {
        if line.hasPrefix("+++") || line.hasPrefix("---") || line.hasPrefix("diff ") || line.hasPrefix("index ") {
            return (Color.secondary.opacity(0.15), Color.secondary)
        }
        if line.hasPrefix("@@") {
            return (Color.purple.opacity(0.12), Color.purple)
        }
        if line.hasPrefix("+") {
            return (Color.green.opacity(0.14), Color.green)
        }
        if line.hasPrefix("-") {
            return (Color.red.opacity(0.12), Color.red)
        }
        return (Color.clear, Color.primary)
    }

    var body: some View {
        let (bg, fg) = style
        Text(line.isEmpty ? " " : line)
            .font(.system(size: 11, design: .monospaced))
            .foregroundStyle(fg)
            .textSelection(.enabled)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.vertical, 1)
            .padding(.horizontal, 6)
            .background(bg)
            .clipShape(RoundedRectangle(cornerRadius: 4))
    }
}

private struct SideBySideDiffView: View {
    let before: String
    let after: String

    var body: some View {
        HSplitView {
            ContentPanel(title: "Before", text: before)
            ContentPanel(title: "After", text: after)
        }
        .background(Color(NSColor.textBackgroundColor))
    }

    private struct ContentPanel: View {
        let title: String
        let text: String

        var body: some View {
            VStack(spacing: 0) {
                HStack {
                    Text(title)
                        .font(.system(size: 11, weight: .semibold, design: .monospaced))
                        .foregroundStyle(.secondary)
                    Spacer()
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                .background(Color(NSColor.controlBackgroundColor))
                Divider()
                ScrollView([.vertical, .horizontal]) {
                    Text(text.trimmingCharacters(in: .newlines))
                        .font(.system(size: 11, design: .monospaced))
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(12)
                }
            }
        }
    }
}

// MARK: - 时间轴行

private struct TimelineRow: View {
    let commit: GitCommit
    let isFirst: Bool
    let isLast: Bool
    let isSelected: Bool

    private var dotColor: Color { commit.isAutoSnapshot ? .purple : .gray.opacity(0.6) }

    var body: some View {
        HStack(alignment: .top, spacing: 0) {
            // 时间轴图形（竖线 + 节点圆点）
            ZStack(alignment: .top) {
                // 上方连线
                if !isFirst {
                    Rectangle()
                        .fill(Color.purple.opacity(0.25))
                        .frame(width: 2)
                        .frame(maxHeight: .infinity, alignment: .top)
                        .padding(.top, 0)
                }
                // 下方连线
                if !isLast {
                    Rectangle()
                        .fill(Color.purple.opacity(0.25))
                        .frame(width: 2)
                        .frame(maxHeight: .infinity, alignment: .bottom)
                        .padding(.bottom, 0)
                }
                // 节点圆点
                Circle()
                    .fill(isSelected ? dotColor : dotColor.opacity(0.7))
                    .frame(width: commit.isAutoSnapshot ? 10 : 7, height: commit.isAutoSnapshot ? 10 : 7)
                    .overlay(
                        Circle().stroke(isSelected ? Color.white : Color.clear, lineWidth: 2)
                    )
                    .shadow(color: isSelected ? dotColor.opacity(0.5) : .clear, radius: 4)
                    .padding(.top, 14)
                    .frame(maxHeight: .infinity, alignment: .top)
            }
            .frame(width: 32)

            // 提交内容
            VStack(alignment: .leading, spacing: 5) {
                // SuperMouse 自动快照标签
                if commit.isAutoSnapshot {
                    Text("SuperMouse")
                        .font(.system(size: 9, weight: .semibold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 5).padding(.vertical, 2)
                        .background(Color.purple).clipShape(Capsule())
                }

                Text(commit.displayMessage)
                    .font(.callout.weight(commit.isAutoSnapshot ? .medium : .regular))
                    .foregroundStyle(.primary)
                    .lineLimit(2)

                HStack(spacing: 8) {
                    Text(commit.shortHash)
                        .font(.system(size: 10, design: .monospaced))
                        .foregroundStyle(.tertiary)
                    Text(commit.date, style: .relative)
                        .font(.caption2).foregroundStyle(.secondary)
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 12)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.leading, 16)
        .background(isSelected
            ? Color.accentColor.opacity(0.08)
            : Color.clear)
        .contentShape(Rectangle())
    }
}

// MARK: - 变更文件行（含增删可视化条）

private struct DiffFileRow: View {
    let stat: FileDiffStat

    private var total: Int { max(stat.additions + stat.deletions, 1) }
    private var addFrac: CGFloat { CGFloat(stat.additions) / CGFloat(total) }

    var body: some View {
        HStack(spacing: 10) {
            // 文件类型图标
            Image(systemName: fileIcon)
                .font(.system(size: 12))
                .foregroundStyle(.secondary)
                .frame(width: 18)

            // 文件名
            Text(stat.fileName)
                .font(.system(size: 12, design: .monospaced))
                .lineLimit(1).truncationMode(.middle)
                .frame(maxWidth: .infinity, alignment: .leading)

            // 增删条可视化（最多 5 格）
            HStack(spacing: 2) {
                let totalBars = 5
                let addBars = max(0, min(totalBars, Int(CGFloat(totalBars) * addFrac + 0.5)))
                let delBars = totalBars - addBars
                ForEach(0..<addBars, id: \.self) { _ in
                    Rectangle().fill(Color.green).frame(width: 8, height: 12).clipShape(RoundedRectangle(cornerRadius: 2))
                }
                ForEach(0..<delBars, id: \.self) { _ in
                    Rectangle().fill(Color.red.opacity(0.75)).frame(width: 8, height: 12).clipShape(RoundedRectangle(cornerRadius: 2))
                }
            }

            // 行数统计
            HStack(spacing: 4) {
                if stat.additions > 0 {
                    Text("+\(stat.additions)")
                        .font(.system(size: 10, weight: .medium))
                        .foregroundStyle(.green)
                }
                if stat.deletions > 0 {
                    Text("-\(stat.deletions)")
                        .font(.system(size: 10, weight: .medium))
                        .foregroundStyle(.red)
                }
            }
            .frame(width: 60, alignment: .trailing)
        }
        .padding(.horizontal, 16).padding(.vertical, 8)
    }

    private var fileIcon: String {
        let ext = URL(fileURLWithPath: stat.fileName).pathExtension.lowercased()
        switch ext {
        case "swift": return "swift"
        case "py":    return "terminal"
        case "js", "ts", "jsx", "tsx": return "globe"
        case "json":  return "curlybraces"
        case "md":    return "doc.text"
        case "png", "jpg", "jpeg", "gif", "svg": return "photo"
        case "xlsx", "xls": return "tablecells"
        case "docx", "doc": return "doc.richtext"
        case "pptx", "ppt": return "rectangle.on.rectangle"
        default:      return "doc"
        }
    }
}
