//
//  OfficePreviewView.swift
//  AskAIHost
//
//  Office 文件可视化预览：
//  - Excel (.xlsx)  → 电子表格网格（冻结表头、列宽自适应）
//  - Word  (.docx)  → 格式化文本阅读视图
//  - PPT   (.pptx)  → 幻灯片卡片网格

import SwiftUI

// MARK: - 入口视图

struct OfficePreviewView: View {
    let path: String
    @Environment(\.dismiss) private var dismiss

    private var fileType: OfficeFileType? { OfficeFileType.detect(at: path) }
    private var fileName: String { URL(fileURLWithPath: path).lastPathComponent }

    var body: some View {
        VStack(spacing: 0) {
            // 顶部导航栏
            headerBar

            Divider()

            // 内容区：根据类型切换
            Group {
                if let type = fileType {
                    switch type {
                    case .xlsx:
                        SpreadsheetPreview(path: path)
                    case .docx:
                        DocumentPreview(path: path)
                    case .pptx:
                        PresentationPreview(path: path)
                    default:
                        unsupportedView(type: type)
                    }
                } else {
                    Text("无法识别文件类型").frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
        }
        .frame(minWidth: 720, minHeight: 520)
    }

    private var headerBar: some View {
        HStack(spacing: 12) {
            // 文件类型图标
            Image(systemName: iconName(for: fileType))
                .font(.title2)
                .foregroundStyle(tintColor(for: fileType))

            VStack(alignment: .leading, spacing: 2) {
                Text(fileName).font(.headline)
                Text(path)
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundStyle(.secondary)
                    .lineLimit(1).truncationMode(.middle)
            }
            Spacer()
            Button("完成") { dismiss() }.keyboardShortcut(.escape)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .background(.bar)
    }

    private func unsupportedView(type: OfficeFileType) -> some View {
        ContentUnavailableView(
            "暂不支持预览 .\(type.rawValue) 格式",
            systemImage: "doc.questionmark",
            description: Text("请先用 LibreOffice 转换为 .xlsx / .docx / .pptx 格式")
        )
    }

    private func iconName(for type: OfficeFileType?) -> String {
        switch type {
        case .xlsx, .xls: return "tablecells"
        case .docx, .doc: return "doc.text"
        case .pptx, .ppt: return "rectangle.on.rectangle"
        default:          return "doc"
        }
    }

    private func tintColor(for type: OfficeFileType?) -> Color {
        switch type {
        case .xlsx, .xls: return .green
        case .docx, .doc: return .blue
        case .pptx, .ppt: return .orange
        default:          return .secondary
        }
    }
}

// MARK: - Excel 电子表格预览

private struct SpreadsheetPreview: View {
    let path: String

    @State private var data: SpreadsheetData?
    @State private var selectedSheetIndex = 0
    @State private var isLoading = true

    var body: some View {
        VStack(spacing: 0) {
            if isLoading {
                ProgressView("读取表格数据…").frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if let data, !data.sheets.isEmpty {
                // 工作表选项卡
                if data.sheets.count > 1 {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 0) {
                            ForEach(Array(data.sheets.enumerated()), id: \.offset) { i, sheet in
                                Button {
                                    selectedSheetIndex = i
                                } label: {
                                    Text(sheet.name)
                                        .font(.callout)
                                        .padding(.horizontal, 16)
                                        .padding(.vertical, 8)
                                        .background(i == selectedSheetIndex
                                            ? Color.accentColor.opacity(0.15)
                                            : Color.clear)
                                }
                                .buttonStyle(.plain)
                                .foregroundStyle(i == selectedSheetIndex ? Color.accentColor : Color.secondary)
                            }
                        }
                    }
                    .background(Color(NSColor.windowBackgroundColor))
                    Divider()
                }

                // 表格主体
                if selectedSheetIndex < data.sheets.count {
                    SheetGridView(sheet: data.sheets[selectedSheetIndex])
                }
            } else {
                ContentUnavailableView("表格为空或无法解析", systemImage: "tablecells.badge.ellipsis")
            }
        }
        .task {
            let p = path
            let reader = OfficeFileReader.shared
            data = await withCheckedContinuation { cont in
                DispatchQueue.global(qos: .userInitiated).async {
                    cont.resume(returning: reader.readSpreadsheet(from: p))
                }
            }
            isLoading = false
        }
    }
}

// MARK: - 工作表网格视图（完整表格可双向滚动，内容尺寸明确）

private struct SheetGridView: View {
    let sheet: SpreadsheetData.Sheet

    private static let rowHeight: CGFloat = 28
    private static let headerHeight: CGFloat = 32
    private static let rowNumberWidth: CGFloat = 44

    // 每列宽度（基于最长内容，限制 80–220 pt，保证完整显示）
    private var columnWidths: [CGFloat] {
        let maxCols = sheet.rows.map(\.count).max() ?? 0
        return (0..<maxCols).map { col in
            let maxLen = sheet.rows.compactMap { row -> Int? in
                col < row.count ? row[col].count : nil
            }.max() ?? 4
            return max(80, min(220, CGFloat(maxLen) * 7.5 + 16))
        }
    }

    private var totalContentWidth: CGFloat {
        SheetGridView.rowNumberWidth + columnWidths.reduce(0, +)
    }

    private var totalContentHeight: CGFloat {
        let dataRows = max(0, sheet.rows.count - 1)
        return SheetGridView.headerHeight + CGFloat(dataRows) * SheetGridView.rowHeight
    }

    var body: some View {
        ScrollView([.horizontal, .vertical]) {
            LazyVStack(alignment: .leading, spacing: 0, pinnedViews: [.sectionHeaders]) {
                Section {
                    // 数据行（完整渲染，便于滚动到任意位置）
                    ForEach(Array(sheet.rows.dropFirst().enumerated()), id: \.offset) { rowIdx, row in
                        HStack(alignment: .top, spacing: 0) {
                            Text("\(rowIdx + 2)")
                                .font(.system(size: 10, design: .monospaced))
                                .foregroundStyle(.tertiary)
                                .frame(width: SheetGridView.rowNumberWidth - 8, alignment: .trailing)
                                .padding(.trailing, 8)
                                .frame(height: SheetGridView.rowHeight)

                            ForEach(Array(columnWidths.enumerated()), id: \.offset) { colIdx, width in
                                let value = colIdx < row.count ? row[colIdx] : ""
                                DataCell(value: value, width: width,
                                         isEvenRow: rowIdx % 2 == 0)
                            }
                        }
                        .frame(height: SheetGridView.rowHeight)
                        Divider().opacity(0.4)
                    }
                } header: {
                    if let headerRow = sheet.rows.first {
                        HStack(spacing: 0) {
                            Text("#")
                                .font(.system(size: 10, design: .monospaced))
                                .foregroundStyle(.tertiary)
                                .frame(width: SheetGridView.rowNumberWidth - 8, alignment: .trailing)
                                .padding(.trailing, 8)
                                .frame(height: SheetGridView.headerHeight)

                            ForEach(Array(columnWidths.enumerated()), id: \.offset) { colIdx, width in
                                let value = colIdx < headerRow.count ? headerRow[colIdx] : ""
                                HeaderCell(value: value, width: width)
                            }
                        }
                        .frame(height: SheetGridView.headerHeight)
                        .background(Color(NSColor.controlBackgroundColor))
                        Divider()
                    }
                }
            }
            .frame(minWidth: totalContentWidth, minHeight: totalContentHeight)
        }
        .background(Color(NSColor.textBackgroundColor))
    }
}

private struct HeaderCell: View {
    let value: String
    let width: CGFloat

    var body: some View {
        Text(value.isEmpty ? " " : value)
            .font(.callout.bold())
            .lineLimit(1)
            .frame(width: width, alignment: .leading)
            .padding(.horizontal, 8)
            .padding(.vertical, 7)
            .background(Color.accentColor.opacity(0.08))
            .overlay(alignment: .trailing) {
                Rectangle().fill(Color(NSColor.separatorColor)).frame(width: 1)
            }
    }
}

private struct DataCell: View {
    let value: String
    let width: CGFloat
    let isEvenRow: Bool

    var body: some View {
        Text(value.isEmpty ? " " : value)
            .font(.callout)
            .lineLimit(1)
            .frame(width: width, alignment: .leading)
            .padding(.horizontal, 8)
            .padding(.vertical, 6)
            .background(isEvenRow ? Color.clear : Color(NSColor.controlBackgroundColor).opacity(0.4))
            .overlay(alignment: .trailing) {
                Rectangle().fill(Color(NSColor.separatorColor).opacity(0.5)).frame(width: 1)
            }
    }
}

// MARK: - Word 文档预览

private struct DocumentPreview: View {
    let path: String
    @State private var content: String = ""
    @State private var isLoading = true

    var body: some View {
        Group {
            if isLoading {
                ProgressView("读取文档…").frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if content.isEmpty {
                ContentUnavailableView("文档为空", systemImage: "doc.text")
            } else {
                ScrollView {
                    Text(content)
                        .font(.body)
                        .lineSpacing(5)
                        .textSelection(.enabled)
                        .frame(maxWidth: 700, alignment: .leading)
                        .padding(24)
                }
                .frame(maxWidth: .infinity)
            }
        }
        .task {
            let p = path
            let reader = OfficeFileReader.shared
            content = await withCheckedContinuation { cont in
                DispatchQueue.global(qos: .userInitiated).async {
                    cont.resume(returning: reader.readContent(from: p)?.text ?? "")
                }
            }
            isLoading = false
        }
    }
}

// MARK: - PPT 幻灯片预览

private struct PresentationPreview: View {
    let path: String
    @State private var data: PresentationData?
    @State private var isLoading = true
    @State private var selectedSlide: PresentationData.Slide?

    private let columns = [GridItem(.adaptive(minimum: 200, maximum: 260), spacing: 12)]

    var body: some View {
        HSplitView {
            // 幻灯片网格
            ScrollView {
                LazyVGrid(columns: columns, spacing: 12) {
                    if let data {
                        ForEach(data.slides) { slide in
                            SlideCard(slide: slide,
                                      isSelected: selectedSlide?.id == slide.id)
                                .onTapGesture { selectedSlide = slide }
                        }
                    }
                }
                .padding(16)
            }
            .frame(minWidth: 280)
            .overlay {
                if isLoading {
                    ProgressView("读取幻灯片…").background(.ultraThinMaterial).clipShape(RoundedRectangle(cornerRadius: 8))
                }
            }

            // 右侧详情面板
            VStack(alignment: .leading, spacing: 0) {
                if let slide = selectedSlide {
                    HStack {
                        Text("幻灯片 \(slide.index)")
                            .font(.headline)
                        Spacer()
                        Button {
                            NSPasteboard.general.clearContents()
                            NSPasteboard.general.setString(slide.text, forType: .string)
                        } label: {
                            Label("复制文本", systemImage: "doc.on.doc")
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                    }
                    .padding()
                    Divider()
                    ScrollView {
                        Text(slide.text)
                            .font(.body).lineSpacing(5).textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding()
                    }
                } else {
                    ContentUnavailableView(
                        "点击左侧幻灯片查看详情",
                        systemImage: "rectangle.on.rectangle"
                    )
                }
            }
            .frame(minWidth: 240)
            .background(Color(NSColor.controlBackgroundColor))
        }
        .task {
            let p = path
            let reader = OfficeFileReader.shared
            data = await withCheckedContinuation { cont in
                DispatchQueue.global(qos: .userInitiated).async {
                    cont.resume(returning: reader.readPresentation(from: p))
                }
            }
            isLoading = false
            selectedSlide = data?.slides.first
        }
    }
}

// MARK: - 幻灯片卡片

private struct SlideCard: View {
    let slide: PresentationData.Slide
    let isSelected: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            // 幻灯片编号角标
            HStack {
                Text("\(slide.index)")
                    .font(.system(size: 10, weight: .bold, design: .rounded))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(Color.orange)
                    .clipShape(Capsule())
                Spacer()
            }

            // 内容预览（最多3行）
            Text(slide.text)
                .font(.system(size: 11))
                .lineLimit(6)
                .foregroundStyle(slide.text == "（无文字）" ? .tertiary : .primary)
                .frame(maxWidth: .infinity, alignment: .leading)

            Spacer(minLength: 0)
        }
        .padding(12)
        .frame(height: 140)
        .background(isSelected
            ? Color.accentColor.opacity(0.12)
            : Color(NSColor.controlBackgroundColor))
        .clipShape(RoundedRectangle(cornerRadius: 10))
        .overlay(
            RoundedRectangle(cornerRadius: 10)
                .stroke(isSelected ? Color.accentColor : Color(NSColor.separatorColor), lineWidth: isSelected ? 2 : 0.5)
        )
    }
}
