//
//  ChatMarkdownRichBlocks.swift
//  AskAIHost
//
//  聊天区富 Markdown：GFM 表格、Mermaid 流程图、Graphviz 等

import SwiftUI
import WebKit

// MARK: - 文本块（表格与普通 Markdown 交错）

enum RichMarkdownChunk {
    case prose(String)
    case table(header: [String], rows: [[String]])
}

/// 从一段纯文本中拆出 GFM 表格，其余保留为 prose 连续片段
func splitRichMarkdownChunks(from text: String) -> [RichMarkdownChunk] {
    let lines = text.components(separatedBy: .newlines)
    var i = 0
    var chunks: [RichMarkdownChunk] = []
    var proseBuffer: [String] = []

    func flushProse() {
        let s = proseBuffer.joined(separator: "\n")
        if !s.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            chunks.append(.prose(s))
        }
        proseBuffer = []
    }

    while i < lines.count {
        if let tableEnd = scanGFMTableEnd(lines: lines, startIndex: i) {
            let headerLine = lines[i]
            let sepLine = lines[i + 1]
            guard isGFMSeparatorRow(sepLine) else {
                proseBuffer.append(lines[i])
                i += 1
                continue
            }
            let header = parseTableRow(headerLine)
            guard header.count >= 2 else {
                proseBuffer.append(lines[i])
                i += 1
                continue
            }
            flushProse()
            var rows: [[String]] = []
            var j = i + 2
            while j <= tableEnd {
                let row = parseTableRow(lines[j])
                if row.count == header.count {
                    rows.append(row)
                } else if row.allSatisfy({ $0.trimmingCharacters(in: .whitespaces).isEmpty }) {
                    break
                }
                j += 1
            }
            chunks.append(.table(header: header, rows: rows))
            i = tableEnd + 1
        } else {
            proseBuffer.append(lines[i])
            i += 1
        }
    }
    flushProse()
    return chunks.isEmpty ? [.prose(text)] : chunks
}

/// 从 start 起是否构成表格：首行像表头、次行为分隔行
private func scanGFMTableEnd(lines: [String], startIndex i: Int) -> Int? {
    guard i + 1 < lines.count else { return nil }
    let a = lines[i]
    let b = lines[i + 1]
    guard a.contains("|"), b.contains("|"), isGFMSeparatorRow(b) else { return nil }
    let cols = parseTableRow(a).count
    guard cols >= 2 else { return nil }
    var end = i + 1
    var k = i + 2
    while k < lines.count {
        let line = lines[k]
        if line.trimmingCharacters(in: .whitespaces).isEmpty { break }
        let row = parseTableRow(line)
        if row.count != cols { break }
        end = k
        k += 1
    }
    return end >= i + 1 ? end : nil
}

private func isGFMSeparatorRow(_ line: String) -> Bool {
    let parts = line.split(separator: "|", omittingEmptySubsequences: false)
        .map { $0.trimmingCharacters(in: .whitespaces) }
        .filter { !$0.isEmpty }
    guard parts.count >= 2 else { return false }
    for p in parts {
        if p.range(of: #"^:?-{3,}:?$"#, options: .regularExpression) == nil { return false }
    }
    return true
}

private func parseTableRow(_ line: String) -> [String] {
    var s = line.trimmingCharacters(in: .whitespaces)
    if s.hasPrefix("|") { s = String(s.dropFirst()).trimmingCharacters(in: .whitespaces) }
    if s.hasSuffix("|") { s = String(s.dropLast()).trimmingCharacters(in: .whitespaces) }
    return s.split(separator: "|", omittingEmptySubsequences: false)
        .map { $0.trimmingCharacters(in: .whitespaces) }
}

// MARK: - 块级 Markdown（标题、列表等）

struct BlockMarkdownTextView: View {
    let text: String

    var body: some View {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            EmptyView()
        } else if let attributed = try? AttributedString(
            markdown: text,
            options: AttributedString.MarkdownParsingOptions(interpretedSyntax: .full)
        ) {
            Text(attributed)
                .font(.system(size: 14))
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
        } else {
            Text(text)
                .font(.system(size: 14))
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

// MARK: - GFM 表格视图

struct GFMTableBlockView: View {
    let header: [String]
    let rows: [[String]]

    var body: some View {
        ScrollView(.horizontal, showsIndicators: true) {
            Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 6) {
                GridRow {
                    ForEach(Array(header.enumerated()), id: \.offset) { _, cell in
                        Text(cell)
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(.primary)
                            .padding(8)
                            .frame(minWidth: 72, alignment: .leading)
                            .background(Color(NSColor.separatorColor).opacity(0.15))
                    }
                }
                ForEach(Array(rows.enumerated()), id: \.offset) { ri, row in
                    GridRow {
                        ForEach(Array(row.enumerated()), id: \.offset) { _, cell in
                            Text(cell)
                                .font(.system(size: 13))
                                .foregroundStyle(.primary)
                                .padding(8)
                                .frame(minWidth: 72, alignment: .leading)
                                .background(ri.isMultiple(of: 2)
                                    ? Color(NSColor.textBackgroundColor).opacity(0.35)
                                    : Color.clear)
                        }
                    }
                }
            }
            .overlay(
                RoundedRectangle(cornerRadius: 8)
                    .stroke(Color(NSColor.separatorColor), lineWidth: 1)
            )
            .clipShape(RoundedRectangle(cornerRadius: 8))
        }
    }
}

// MARK: - Mermaid（WKWebView + CDN）

struct MermaidEmbedView: View {
    let source: String
    @State private var webHeight: CGFloat = 320

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Mermaid 图")
                .font(.caption2)
                .foregroundStyle(.secondary)
            MermaidWebRepresentable(source: source, onHeightChange: { webHeight = max(180, min($0, 900)) })
                .frame(height: webHeight)
                .clipShape(RoundedRectangle(cornerRadius: 8))
                .overlay(
                    RoundedRectangle(cornerRadius: 8)
                        .stroke(Color(NSColor.separatorColor), lineWidth: 1)
                )
        }
    }
}

private struct MermaidWebRepresentable: NSViewRepresentable {
    let source: String
    var onHeightChange: (CGFloat) -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(onHeightChange: onHeightChange)
    }

    func makeNSView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        config.userContentController.add(context.coordinator, name: "mermaidSize")
        let wv = WKWebView(frame: .zero, configuration: config)
        wv.setValue(false, forKey: "drawsBackground")
        wv.navigationDelegate = context.coordinator
        context.coordinator.webView = wv
        load(into: wv, source: source)
        return wv
    }

    func updateNSView(_ webView: WKWebView, context: Context) {
        if context.coordinator.lastSource != source {
            context.coordinator.lastSource = source
            load(into: webView, source: source)
        }
    }

    private func load(into webView: WKWebView, source: String) {
        let b64 = Data(source.utf8).base64EncodedString()
        let html = """
        <!DOCTYPE html>
        <html><head>
        <meta charset="utf-8">
        <meta name="viewport" content="width=device-width, initial-scale=1">
        <script src="https://cdn.jsdelivr.net/npm/mermaid@10/dist/mermaid.min.js"></script>
        <style>
          html,body{margin:0;padding:8px;background:transparent;overflow:hidden;}
          .mermaid{display:flex;justify-content:center;align-items:flex-start;}
        </style>
        </head><body>
        <div class="mermaid" id="g"></div>
        <script>
        (function(){
          function b64utf8(b64){
            var bin=atob(b64), u=new Uint8Array(bin.length);
            for(var i=0;i<bin.length;i++) u[i]=bin.charCodeAt(i);
            return new TextDecoder('utf-8').decode(u);
          }
          var raw=b64utf8('\(b64)');
          document.getElementById('g').textContent = raw;
          mermaid.initialize({ startOnLoad: false, theme: 'neutral', securityLevel: 'loose' });
          mermaid.run({ nodes: [document.getElementById('g')] }).then(function(){
            setTimeout(function(){
              const el = document.getElementById('g');
              const h = Math.max(el.scrollHeight, el.offsetHeight, 200);
              window.webkit.messageHandlers.mermaidSize.postMessage(h);
            }, 100);
          }).catch(function(e){
            document.getElementById('g').innerHTML = '<pre style="color:#c00;font:12px monospace;white-space:pre-wrap;">Mermaid 解析失败: ' + (e && e.message ? e.message : String(e)) + '</pre>';
            window.webkit.messageHandlers.mermaidSize.postMessage(120);
          });
        })();
        </script>
        </body></html>
        """
        webView.loadHTMLString(html, baseURL: nil)
    }

    final class Coordinator: NSObject, WKNavigationDelegate, WKScriptMessageHandler {
        var onHeightChange: (CGFloat) -> Void
        weak var webView: WKWebView?
        var lastSource: String = ""

        init(onHeightChange: @escaping (CGFloat) -> Void) {
            self.onHeightChange = onHeightChange
        }

        func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
            if message.name == "mermaidSize", let h = message.body as? CGFloat {
                DispatchQueue.main.async { self.onHeightChange(h) }
            } else if message.name == "mermaidSize", let n = message.body as? NSNumber {
                DispatchQueue.main.async { self.onHeightChange(CGFloat(truncating: n)) }
            }
        }
    }
}

// MARK: - Graphviz dot（WKWebView + @viz-js/viz）

struct GraphvizEmbedView: View {
    let dotSource: String
    @State private var webHeight: CGFloat = 280

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Graphviz")
                .font(.caption2)
                .foregroundStyle(.secondary)
            GraphvizWebRepresentable(source: dotSource, onHeightChange: { webHeight = max(160, min($0, 900)) })
                .frame(height: webHeight)
                .clipShape(RoundedRectangle(cornerRadius: 8))
                .overlay(
                    RoundedRectangle(cornerRadius: 8)
                        .stroke(Color(NSColor.separatorColor), lineWidth: 1)
                )
        }
    }
}

private struct GraphvizWebRepresentable: NSViewRepresentable {
    let source: String
    var onHeightChange: (CGFloat) -> Void

    func makeCoordinator() -> GVC {
        GVC(onHeightChange: onHeightChange)
    }

    func makeNSView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        config.userContentController.add(context.coordinator, name: "gvSize")
        let wv = WKWebView(frame: .zero, configuration: config)
        wv.setValue(false, forKey: "drawsBackground")
        wv.navigationDelegate = context.coordinator
        context.coordinator.webView = wv
        load(into: wv, source: source)
        return wv
    }

    func updateNSView(_ webView: WKWebView, context: Context) {
        if context.coordinator.lastSrc != source {
            context.coordinator.lastSrc = source
            load(into: webView, source: source)
        }
    }

    private func load(into webView: WKWebView, source: String) {
        let b64 = Data(source.utf8).base64EncodedString()
        let html = """
        <!DOCTYPE html>
        <html><head><meta charset="utf-8">
        <script src="https://cdn.jsdelivr.net/npm/@viz-js/viz@3.2.4/lib/viz-standalone.js"></script>
        <style>html,body{margin:0;padding:8px;background:transparent;}#out{display:flex;justify-content:center;}</style>
        </head><body><div id="out"></div>
        <script>
        (function(){
          function b64utf8(b64){
            var bin=atob(b64), u=new Uint8Array(bin.length);
            for(var i=0;i<bin.length;i++) u[i]=bin.charCodeAt(i);
            return new TextDecoder('utf-8').decode(u);
          }
          var dot=b64utf8('\(b64)');
          var viz = new Viz();
          viz.renderSVGElement(dot).then(function(svg){
            document.getElementById('out').appendChild(svg);
            const box = svg.getBBox();
            const h = Math.max(box.height + 24, 160);
            window.webkit.messageHandlers.gvSize.postMessage(h);
          }).catch(function(e){
            document.getElementById('out').innerHTML = '<pre style="color:#c00;font:12px monospace;">Graphviz: '+String(e)+'</pre>';
            window.webkit.messageHandlers.gvSize.postMessage(100);
          });
        })();
        </script></body></html>
        """
        webView.loadHTMLString(html, baseURL: nil)
    }

    final class GVC: NSObject, WKNavigationDelegate, WKScriptMessageHandler {
        var onHeightChange: (CGFloat) -> Void
        weak var webView: WKWebView?
        var lastSrc: String = ""

        init(onHeightChange: @escaping (CGFloat) -> Void) {
            self.onHeightChange = onHeightChange
        }

        func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
            if message.name == "gvSize", let n = message.body as? NSNumber {
                DispatchQueue.main.async { self.onHeightChange(CGFloat(truncating: n)) }
            }
        }
    }
}
