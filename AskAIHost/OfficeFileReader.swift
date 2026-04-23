//
//  OfficeFileReader.swift
//  AskAIHost
//
//  解析 .docx / .xlsx / .pptx 文件（Open XML 格式，本质是 ZIP + XML）
//  提取纯文本供 AI 理解文件内容；修改操作由 AI 通过 shell 操作 Python/LibreOffice 完成

import Foundation

// MARK: - Office 文件类型

enum OfficeFileType: String, CaseIterable {
    case docx, xlsx, pptx
    case doc, xls, ppt // 旧格式（不支持直接解析，给出提示）

    var displayName: String {
        switch self {
        case .docx, .doc: return "Word 文档"
        case .xlsx, .xls: return "Excel 表格"
        case .pptx, .ppt: return "PowerPoint 演示"
        }
    }

    var isModernFormat: Bool { [Self.docx, .xlsx, .pptx].contains(self) }

    static func detect(at path: String) -> OfficeFileType? {
        let ext = URL(fileURLWithPath: path).pathExtension.lowercased()
        return OfficeFileType(rawValue: ext)
    }
}

// MARK: - 提取结果

struct OfficeContent {
    let path: String
    let type: OfficeFileType
    let text: String

    /// 注入 LLM 上下文的摘要文本（带文件名标头，最多 5000 字符）
    var contextSummary: String {
        let name = URL(fileURLWithPath: path).lastPathComponent
        let preview = String(text.prefix(5000))
        let tail = text.count > 5000 ? "\n…[内容较长，已截取前 5000 字符]" : ""
        return """
        ===== \(type.displayName)：\(name) =====
        \(preview)\(tail)
        =============================================
        """
    }
}

// MARK: - 结构化数据（用于可视化预览）

/// Excel 电子表格结构化数据
struct SpreadsheetData {
    struct Sheet: Identifiable {
        var id = UUID()
        var name: String
        var rows: [[String]]   // 第一行通常为表头
    }
    var sheets: [Sheet]
}

/// PPT 幻灯片结构化数据
struct PresentationData {
    struct Slide: Identifiable {
        var id = UUID()
        var index: Int
        var text: String
    }
    var slides: [Slide]
}

// MARK: - XML SAX 文本提取器

private final class XMLTextExtractor: NSObject, XMLParserDelegate {
    let targetTags: Set<String>
    private(set) var texts: [String] = []
    private var activeTag: String = ""
    private var buffer: String = ""

    init(tags: Set<String>) { self.targetTags = tags }

    func parser(_ parser: XMLParser, didStartElement elementName: String,
                namespaceURI: String?, qualifiedName _: String?,
                attributes _: [String: String] = [:]) {
        activeTag = elementName
        if targetTags.contains(elementName) { buffer = "" }
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) {
        if targetTags.contains(activeTag) { buffer += string }
    }

    func parser(_ parser: XMLParser, didEndElement elementName: String,
                namespaceURI: String?, qualifiedName _: String?) {
        if targetTags.contains(elementName) {
            let trimmed = buffer.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty { texts.append(trimmed) }
            buffer = ""
        }
    }
}

// MARK: - Office 文件读取器

// @unchecked Sendable: 初始化后所有方法只读，无可变状态，跨线程安全
final class OfficeFileReader: @unchecked Sendable {
    static let shared = OfficeFileReader()
    private init() {}

    /// 检测并读取 Office 文件内容，失败返回 nil
    func readContent(from path: String) -> OfficeContent? {
        guard let type = OfficeFileType.detect(at: path) else { return nil }

        // 旧格式：给出转换建议
        guard type.isModernFormat else {
            let newExt = type == .doc ? "docx" : type == .xls ? "xlsx" : "pptx"
            return OfficeContent(
                path: path, type: type,
                text: "此文件为旧版格式（.\(type.rawValue)），暂不支持直接解析。" +
                      "建议先用 LibreOffice 转换：\n" +
                      "libreoffice --headless --convert-to \(newExt) \"\(path)\""
            )
        }

        // 解压到临时目录
        guard let tmpDir = unzip(path) else { return nil }
        defer { try? FileManager.default.removeItem(at: tmpDir) }

        let text: String
        switch type {
        case .docx: text = parseDocx(in: tmpDir)
        case .xlsx: text = parseXlsx(in: tmpDir)
        case .pptx: text = parsePptx(in: tmpDir)
        default:    text = ""
        }

        return OfficeContent(path: path, type: type, text: text)
    }

    // MARK: - 结构化数据读取（用于可视化预览）

    /// 读取 Excel 结构化数据（每张工作表的行列数组）
    func readSpreadsheet(from path: String) -> SpreadsheetData? {
        guard OfficeFileType.detect(at: path) == .xlsx else { return nil }
        guard let tmpDir = unzip(path) else { return nil }
        defer { try? FileManager.default.removeItem(at: tmpDir) }

        // 按 <si> 逐条解析共享字符串，保证索引与 xlsx 中一致（支持单 <t ...> 与富文本多 <r><t ...>）
        var sharedStrings: [String] = []
        let ssURL = tmpDir.appendingPathComponent("xl/sharedStrings.xml")
        if let data = try? Data(contentsOf: ssURL), let xml = String(data: data, encoding: .utf8) {
            sharedStrings = extractSharedStrings(from: xml)
        }

        let sheetsDir = tmpDir.appendingPathComponent("xl/worksheets")
        guard let items = try? FileManager.default.contentsOfDirectory(
            at: sheetsDir, includingPropertiesForKeys: nil, options: []) else { return nil }

        var sheets: [SpreadsheetData.Sheet] = []
        for sheetURL in items
            .filter({ $0.pathExtension == "xml" })
            .sorted(by: { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending })
        {
            guard let data = try? Data(contentsOf: sheetURL),
                  let xml = String(data: data, encoding: .utf8) else { continue }
            let name = sheetURL.deletingPathExtension().lastPathComponent
            let rows = xlsxSheetToRows(xml: xml, sharedStrings: sharedStrings)
            if !rows.isEmpty {
                sheets.append(SpreadsheetData.Sheet(name: name, rows: rows))
            }
        }
        return sheets.isEmpty ? nil : SpreadsheetData(sheets: sheets)
    }

    /// 读取 PPT 结构化数据（每张幻灯片的文本）
    func readPresentation(from path: String) -> PresentationData? {
        guard OfficeFileType.detect(at: path) == .pptx else { return nil }
        guard let tmpDir = unzip(path) else { return nil }
        defer { try? FileManager.default.removeItem(at: tmpDir) }

        let slidesDir = tmpDir.appendingPathComponent("ppt/slides")
        guard let items = try? FileManager.default.contentsOfDirectory(
            at: slidesDir, includingPropertiesForKeys: nil, options: []) else { return nil }

        var slides: [PresentationData.Slide] = []
        let sorted = items
            .filter { $0.lastPathComponent.hasPrefix("slide") && $0.pathExtension == "xml" }
            .sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }

        for (i, url) in sorted.enumerated() {
            guard let data = try? Data(contentsOf: url) else { continue }
            let texts = extractXMLTexts(from: data, tags: ["a:t"])
            let joined = texts.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
            slides.append(PresentationData.Slide(index: i + 1, text: joined.isEmpty ? "（无文字）" : joined))
        }
        return slides.isEmpty ? nil : PresentationData(slides: slides)
    }

    /// 将 Excel 工作表 XML 解析为行列数组（按 r 属性列索引对齐，不限制行数，用于完整预览）
    func xlsxSheetToRows(xml: String, sharedStrings: [String]) -> [[String]] {
        guard let rowRe = try? NSRegularExpression(
                  pattern: "<row[^>]*r=\"?(\\d+)\"?[^>]*>(.*?)</row>",
                  options: [.dotMatchesLineSeparators]),
              let cellRe = try? NSRegularExpression(
                  pattern: #"<c([^>]*)\br="([A-Za-z]+)(\d+)"([^>]*)>(.*?)</c>"#,
                  options: [.dotMatchesLineSeparators]),
              let vRe = try? NSRegularExpression(pattern: #"<v>([^<]*)</v>"#, options: []),
              let tRe = try? NSRegularExpression(pattern: #"<t[^>]*>([\s\S]*?)</t>"#, options: [])
        else { return [] }

        let ns = xml as NSString
        typealias RowDict = [Int: String]
        var rowsByIndex: [Int: RowDict] = [:] // 1-based row index -> [0-based col: value]

        for rowMatch in rowRe.matches(in: xml, range: NSRange(location: 0, length: ns.length)) {
            let rowNum = Int(ns.substring(with: rowMatch.range(at: 1))) ?? 0
            let rowBody = ns.substring(with: rowMatch.range(at: 2))
            let rowBodyNs = rowBody as NSString

            for cellMatch in cellRe.matches(in: rowBody, range: NSRange(location: 0, length: rowBodyNs.length)) {
                let attrsLeft = rowBodyNs.substring(with: cellMatch.range(at: 1))
                let colLetter = rowBodyNs.substring(with: cellMatch.range(at: 2))
                _ = rowBodyNs.substring(with: cellMatch.range(at: 3)) // 行号字符串不用
                let attrsRight = rowBodyNs.substring(with: cellMatch.range(at: 4))
                let inner = rowBodyNs.substring(with: cellMatch.range(at: 5))
                let colIdx = columnLetterToZeroBasedIndex(colLetter)
                let attrs = (attrsLeft + attrsRight)
                let innerNs = inner as NSString

                let cellType: String? = {
                    guard let re = try? NSRegularExpression(pattern: #"\bt="([^"]+)""#, options: []) else { return nil }
                    guard let m = re.firstMatch(in: attrs, range: NSRange(location: 0, length: (attrs as NSString).length)) else { return nil }
                    return (attrs as NSString).substring(with: m.range(at: 1))
                }()

                func firstV() -> String? {
                    guard let m = vRe.firstMatch(in: inner, range: NSRange(location: 0, length: innerNs.length)) else { return nil }
                    return innerNs.substring(with: m.range(at: 1))
                }
                func allTJoined() -> String {
                    let parts = tRe.matches(in: inner, range: NSRange(location: 0, length: innerNs.length))
                        .map { innerNs.substring(with: $0.range(at: 1)) }
                    return parts.joined()
                }

                let rawValue: String
                if cellType == "s" {
                    if let v = firstV(), let idx = Int(v), idx >= 0, idx < sharedStrings.count {
                        rawValue = sharedStrings[idx]
                    } else {
                        rawValue = ""
                    }
                } else if cellType == "inlineStr" {
                    rawValue = allTJoined()
                } else {
                    rawValue = firstV() ?? allTJoined()
                }

                let value = xmlUnescape(rawValue).trimmingCharacters(in: .whitespacesAndNewlines)
                if rowsByIndex[rowNum] == nil { rowsByIndex[rowNum] = [:] }
                rowsByIndex[rowNum]?[colIdx] = value
            }
        }

        let sortedRows = rowsByIndex.keys.sorted()
        let maxCol = rowsByIndex.values.flatMap(\.keys).max() ?? -1
        let colCount = maxCol + 1
        var rows: [[String]] = []
        for r in sortedRows {
            var row = (0..<colCount).map { _ in "" }
            for (c, val) in rowsByIndex[r] ?? [:] where c < colCount {
                row[c] = val
            }
            rows.append(row)
        }
        return rows
    }

    /// Excel 列字母转 0 基列索引（A=0, B=1, ..., Z=25, AA=26）
    private func columnLetterToZeroBasedIndex(_ letters: String) -> Int {
        var n = 0
        for ch in letters.uppercased() {
            guard ch.isLetter else { continue }
            n = n * 26 + (Int(ch.asciiValue ?? 0) - Int(Character("A").asciiValue ?? 0) + 1)
        }
        return max(0, n - 1)
    }

    /// 从 sharedStrings.xml 中按 <si> 逐条提取字符串（支持单 <t> 与富文本多 <r><t>）
    private func extractSharedStrings(from xml: String) -> [String] {
        guard let siRe = try? NSRegularExpression(
            pattern: "<si>(.*?)</si>",
            options: [.dotMatchesLineSeparators]
        ) else { return [] }
        let tRe = try? NSRegularExpression(pattern: "<t[^>]*>([\\s\\S]*?)</t>", options: [])
        var result: [String] = []
        let ns = xml as NSString
        for m in siRe.matches(in: xml, range: NSRange(location: 0, length: ns.length)) {
            let inner = ns.substring(with: m.range(at: 1))
            if let tr = tRe {
                let parts = tr.matches(in: inner, range: NSRange(location: 0, length: (inner as NSString).length))
                    .compactMap { (inner as NSString).substring(with: $0.range(at: 1)) }
                result.append(xmlUnescape(parts.joined()))
            } else {
                result.append("")
            }
        }
        return result
    }

    /// 仅做预览所需的最小 XML 实体反转义
    private func xmlUnescape(_ s: String) -> String {
        s.replacingOccurrences(of: "&amp;", with: "&")
            .replacingOccurrences(of: "&lt;", with: "<")
            .replacingOccurrences(of: "&gt;", with: ">")
            .replacingOccurrences(of: "&quot;", with: "\"")
            .replacingOccurrences(of: "&apos;", with: "'")
    }

    // MARK: - ZIP 解压（Office 文件均为 ZIP 格式）

    private func unzip(_ path: String) -> URL? {
        let tmp = FileManager.default.temporaryDirectory
            .appendingPathComponent("sm_office_\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)

        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/unzip")
        p.arguments = ["-q", "-o", path, "-d", tmp.path]
        try? p.run()
        p.waitUntilExit()
        return p.terminationStatus == 0 ? tmp : nil
    }

    // MARK: - DOCX → 解析 word/document.xml 中的 <w:t> 元素

    private func parseDocx(in dir: URL) -> String {
        let url = dir.appendingPathComponent("word/document.xml")
        guard let data = try? Data(contentsOf: url) else { return "无法读取文档内容" }
        let texts = extractXMLTexts(from: data, tags: ["w:t"])
        return texts.joined(separator: " ")
    }

    // MARK: - XLSX → 读取共享字符串 + 所有工作表

    private func parseXlsx(in dir: URL) -> String {
        // 1. 加载共享字符串表
        var sharedStrings: [String] = []
        let ssURL = dir.appendingPathComponent("xl/sharedStrings.xml")
        if let data = try? Data(contentsOf: ssURL), let xml = String(data: data, encoding: .utf8) {
            sharedStrings = extractSharedStrings(from: xml)
        }

        // 2. 枚举工作表文件
        let sheetsDir = dir.appendingPathComponent("xl/worksheets")
        guard let sheets = try? FileManager.default.contentsOfDirectory(
            at: sheetsDir, includingPropertiesForKeys: nil, options: []) else {
            return "无法读取工作表目录"
        }

        var result = ""
        for sheetURL in sheets
            .filter({ $0.pathExtension == "xml" })
            .sorted(by: { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending })
        {
            guard let data = try? Data(contentsOf: sheetURL),
                  let xml = String(data: data, encoding: .utf8) else { continue }
            let name = sheetURL.deletingPathExtension().lastPathComponent
            result += "【\(name)】\n"
            result += xlsxSheetToText(xml: xml, sharedStrings: sharedStrings)
            result += "\n\n"
        }
        return result.isEmpty ? "表格内容为空" : result
    }

    /// 解析单张工作表：将行列数据转换为 TSV 格式文本
    private func xlsxSheetToText(xml: String, sharedStrings: [String]) -> String {
        // 行正则
        guard let rowRe = try? NSRegularExpression(
                  pattern: "<row[^>]*>(.*?)</row>",
                  options: [.dotMatchesLineSeparators]),
              // 共享字符串单元格：<c ... t="s"><v>idx</v>
              let sRe = try? NSRegularExpression(
                  pattern: #"<c\b[^>]*\bt="s"[^>]*>\s*<v>(\d+)</v>"#,
                  options: []),
              // 数值/公式单元格：<c...><v>value</v>
              let nRe = try? NSRegularExpression(
                  pattern: #"<c\b(?![^>]*\bt="s")[^>]*>\s*<v>([^<]+)</v>"#,
                  options: [])
        else { return "" }

        let ns = xml as NSString
        var rows: [String] = []

        for rowMatch in rowRe.matches(in: xml, range: NSRange(location: 0, length: ns.length)).prefix(1000) {
            let rowXml = ns.substring(with: rowMatch.range)
            var cells: [String] = []
            let rns = rowXml as NSString

            // 共享字符串单元格
            for m in sRe.matches(in: rowXml, range: NSRange(location: 0, length: rns.length)) {
                if let idx = Int(rns.substring(with: m.range(at: 1))), idx < sharedStrings.count {
                    cells.append(sharedStrings[idx])
                }
            }

            // 若行中无共享字符串，尝试读数值
            if cells.isEmpty {
                for m in nRe.matches(in: rowXml, range: NSRange(location: 0, length: rns.length)) {
                    let v = rns.substring(with: m.range(at: 1)).trimmingCharacters(in: .whitespaces)
                    if !v.isEmpty { cells.append(v) }
                }
            }

            if !cells.isEmpty { rows.append(cells.joined(separator: "\t")) }
        }
        return rows.joined(separator: "\n")
    }

    // MARK: - PPTX → 解析 ppt/slides/slide*.xml 中的 <a:t> 元素

    private func parsePptx(in dir: URL) -> String {
        let slidesDir = dir.appendingPathComponent("ppt/slides")
        guard let items = try? FileManager.default.contentsOfDirectory(
            at: slidesDir, includingPropertiesForKeys: nil, options: []) else {
            return "无法读取幻灯片目录"
        }

        let slides = items
            .filter { $0.lastPathComponent.hasPrefix("slide") && $0.pathExtension == "xml" }
            .sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }

        var result = ""
        for (i, url) in slides.enumerated() {
            guard let data = try? Data(contentsOf: url) else { continue }
            let texts = extractXMLTexts(from: data, tags: ["a:t"])
            let joined = texts.joined(separator: " ").trimmingCharacters(in: .whitespacesAndNewlines)
            if !joined.isEmpty {
                result += "【幻灯片 \(i + 1)】\n\(joined)\n\n"
            }
        }
        return result.isEmpty ? "幻灯片无文字内容" : result
    }

    // MARK: - XML 工具

    private func extractXMLTexts(from data: Data, tags: [String]) -> [String] {
        let extractor = XMLTextExtractor(tags: Set(tags))
        let parser = XMLParser(data: data)
        parser.delegate = extractor
        parser.parse()
        return extractor.texts
    }
}
