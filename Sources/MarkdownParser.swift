import Foundation

struct ParsedMarkdown: Sendable {
    let title: String?
    let blocks: [StyledBlock]
    let toc: [TOCEntry]
}

enum MarkdownParser {
    private static let tableSeparatorPattern =
        #"^[ \t]*\|?(?:[ \t]*:?-{2,}:?[ \t]*\|)+[ \t]*:?-{2,}:?[ \t]*\|?[ \t]*$"#

    static func parse(_ rawInput: String) -> ParsedMarkdown {
        var text = rawInput
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")

        // Strip YAML frontmatter
        if text.hasPrefix("---\n"),
           let endRange = text.range(of: "\n---", range: text.index(text.startIndex, offsetBy: 4)..<text.endIndex) {
            let afterDash = endRange.upperBound
            if afterDash == text.endIndex || text[afterDash] == "\n" {
                text = String(text[afterDash...]).trimmingCharacters(in: .newlines)
            }
        }

        let lines = text.components(separatedBy: "\n")
        let sepRegex = try? NSRegularExpression(pattern: tableSeparatorPattern, options: [])

        var blocks: [StyledBlock] = []
        var toc: [TOCEntry] = []
        var detectedTitle: String?
        var headingCounter = 0

        var inCodeFence = false
        var fenceChar: Character = "`"
        var codeLines: [String] = []
        var paragraphBuffer: [String] = []

        func flushParagraph() {
            guard !paragraphBuffer.isEmpty else { return }
            let joined = paragraphBuffer
                .map { $0.trimmingCharacters(in: .whitespaces) }
                .filter { !$0.isEmpty }
                .joined(separator: " ")
            paragraphBuffer.removeAll()
            guard !joined.isEmpty else { return }
            let inline = parseInline(joined)
            if !inline.text.isEmpty {
                blocks.append(StyledBlock(kind: .paragraph, text: inline.text, inlineSpans: inline.spans))
            }
        }

        var i = 0
        while i < lines.count {
            let line = lines[i]
            let trimmed = line.trimmingCharacters(in: .whitespaces)

            // Fenced code blocks (``` or ~~~)
            if inCodeFence {
                if trimmed.hasPrefix(String(repeating: fenceChar, count: 3)) {
                    let codeText = codeLines.joined(separator: "\n").trimmingCharacters(in: .newlines)
                    if !codeText.isEmpty {
                        blocks.append(StyledBlock(kind: .codeBlock, text: codeText))
                    }
                    codeLines.removeAll()
                    inCodeFence = false
                } else {
                    codeLines.append(line)
                }
                i += 1
                continue
            }

            if trimmed.hasPrefix("```") || trimmed.hasPrefix("~~~") {
                flushParagraph()
                inCodeFence = true
                fenceChar = trimmed.first ?? "`"
                codeLines.removeAll()
                i += 1
                continue
            }

            // Skip multi-line HTML comments outside code fences (CommonMark 4.6)
            if trimmed.hasPrefix("<!--") {
                flushParagraph()
                while i < lines.count && !lines[i].contains("-->") {
                    i += 1
                }
                i += 1
                continue
            }

            // Blank line ends paragraph
            if trimmed.isEmpty {
                flushParagraph()
                i += 1
                continue
            }

            // Horizontal rule (---, ***, ___)
            if isHorizontalRule(trimmed) {
                flushParagraph()
                i += 1
                continue
            }

            // ATX Headings (# to ######)
            if let heading = parseATXHeading(trimmed) {
                flushParagraph()
                let inline = parseInline(heading.text)
                if !inline.text.isEmpty {
                    headingCounter += 1
                    let anchor = "md-h-\(headingCounter)"
                    if detectedTitle == nil && heading.level == 1 {
                        detectedTitle = inline.text
                    }
                    if heading.level <= 3 {
                        toc.append(TOCEntry(
                            title: inline.text,
                            chapterIndex: 0,
                            anchor: anchor,
                            level: max(0, heading.level - 1)
                        ))
                    }
                    blocks.append(StyledBlock(
                        kind: .heading(level: heading.level),
                        text: inline.text,
                        inlineSpans: inline.spans,
                        anchors: [anchor]
                    ))
                }
                i += 1
                continue
            }

            // Blockquote
            if trimmed.hasPrefix(">") {
                flushParagraph()
                var quoteLines: [String] = []
                while i < lines.count {
                    let qt = lines[i].trimmingCharacters(in: .whitespaces)
                    guard qt.hasPrefix(">") else { break }
                    let stripped = qt.drop(while: { $0 == ">" }).trimmingCharacters(in: .whitespaces)
                    if !stripped.isEmpty {
                        quoteLines.append(stripped)
                    }
                    i += 1
                }
                if !quoteLines.isEmpty {
                    let inline = parseInline(quoteLines.joined(separator: " "))
                    if !inline.text.isEmpty {
                        blocks.append(StyledBlock(kind: .blockquote, text: inline.text, inlineSpans: inline.spans))
                    }
                }
                continue
            }

            // Markdown table separator row (skip) or pipe table row
            if let sepRegex,
               sepRegex.firstMatch(in: line, options: [], range: NSRange(location: 0, length: line.utf16.count)) != nil {
                flushParagraph()
                i += 1
                continue
            }
            if trimmed.hasPrefix("|") && trimmed.hasSuffix("|") && trimmed.count >= 2 {
                flushParagraph()
                let cells = trimmed
                    .split(separator: "|", omittingEmptySubsequences: false)
                    .map { $0.trimmingCharacters(in: .whitespaces) }
                    .filter { !$0.isEmpty }
                if !cells.isEmpty {
                    let inline = parseInline(cells.joined(separator: ", "))
                    if !inline.text.isEmpty {
                        blocks.append(StyledBlock(kind: .paragraph, text: inline.text, inlineSpans: inline.spans))
                    }
                }
                i += 1
                continue
            }

            // Unordered list item (-, *, +)
            if let ulText = parseUnorderedListItem(trimmed) {
                flushParagraph()
                let inline = parseInline(ulText)
                if !inline.text.isEmpty {
                    blocks.append(StyledBlock(kind: .listItem(prefix: "• "), text: inline.text, inlineSpans: inline.spans))
                }
                i += 1
                continue
            }

            // Ordered list item (1. ...)
            if let ol = parseOrderedListItem(trimmed) {
                flushParagraph()
                let inline = parseInline(ol.text)
                if !inline.text.isEmpty {
                    blocks.append(StyledBlock(kind: .listItem(prefix: ol.prefix), text: inline.text, inlineSpans: inline.spans))
                }
                i += 1
                continue
            }

            // Regular prose line (accumulate paragraph; break on line if CJK prose or explicit single-line doc)
            paragraphBuffer.append(trimmed)
            i += 1
        }

        if inCodeFence && !codeLines.isEmpty {
            let codeText = codeLines.joined(separator: "\n").trimmingCharacters(in: .newlines)
            if !codeText.isEmpty {
                blocks.append(StyledBlock(kind: .codeBlock, text: codeText))
            }
        }
        flushParagraph()

        return ParsedMarkdown(title: detectedTitle, blocks: blocks, toc: toc)
    }

    // MARK: - Block Helpers

    private static func isHorizontalRule(_ trimmed: String) -> Bool {
        let stripped = trimmed.replacingOccurrences(of: " ", with: "")
        guard stripped.count >= 3, let first = stripped.first,
              first == "-" || first == "*" || first == "_" || first == "=" else {
            return false
        }
        return stripped.allSatisfy { $0 == first }
    }

    private static func parseATXHeading(_ trimmed: String) -> (level: Int, text: String)? {
        var hashes = 0
        for ch in trimmed {
            if ch == "#" { hashes += 1 } else { break }
        }
        guard hashes >= 1, hashes <= 6 else { return nil }
        let rest = trimmed.dropFirst(hashes)
        guard rest.first == " " || rest.first == "\t" else { return nil }
        var title = rest.trimmingCharacters(in: .whitespaces)
        while title.hasSuffix("#") {
            let without = title.dropLast()
            if without.isEmpty || without.last == " " || without.last == "#" {
                title = String(without).trimmingCharacters(in: .whitespaces)
            } else {
                break
            }
        }
        guard !title.isEmpty else { return nil }
        return (hashes, title)
    }

    private static func parseUnorderedListItem(_ trimmed: String) -> String? {
        guard trimmed.count >= 2,
              let first = trimmed.first,
              first == "-" || first == "*" || first == "+" else {
            return nil
        }
        let second = trimmed[trimmed.index(after: trimmed.startIndex)]
        guard second == " " || second == "\t" else { return nil }
        var body = String(trimmed.dropFirst(2)).trimmingCharacters(in: .whitespaces)
        // Strip task list checkboxes: [ ] / [x]
        if body.hasPrefix("[ ] ") || body.hasPrefix("[x] ") || body.hasPrefix("[X] ") {
            body = String(body.dropFirst(4)).trimmingCharacters(in: .whitespaces)
        }
        return body.isEmpty ? nil : body
    }

    private static func parseOrderedListItem(_ trimmed: String) -> (prefix: String, text: String)? {
        var digitCount = 0
        for ch in trimmed {
            if ch.isNumber { digitCount += 1 } else { break }
        }
        guard digitCount >= 1, digitCount <= 4 else { return nil }
        let dotIdx = trimmed.index(trimmed.startIndex, offsetBy: digitCount)
        guard dotIdx < trimmed.endIndex, trimmed[dotIdx] == "." || trimmed[dotIdx] == ")" else { return nil }
        let afterDot = trimmed.index(after: dotIdx)
        guard afterDot < trimmed.endIndex, trimmed[afterDot] == " " || trimmed[afterDot] == "\t" else { return nil }
        let numStr = String(trimmed[..<dotIdx])
        let body = String(trimmed[afterDot...]).trimmingCharacters(in: .whitespaces)
        guard !body.isEmpty else { return nil }
        return ("\(numStr). ", body)
    }

    // MARK: - Inline Parser

    private static func parseInline(_ input: String) -> (text: String, spans: [InlineStyleSpan]) {
        // Simplify links, images, Obsidian wikilinks, and strip HTML comments/tags outside inline code.
        var preprocessed = stripRawHTMLOutsideCode(input)
        preprocessed = replaceRegex(preprocessed, pattern: #"\[\[[^\]|]+\|([^\]]+)\]\]"#, with: "$1")
        preprocessed = replaceRegex(preprocessed, pattern: #"\[\[([^\]]+)\]\]"#, with: "$1")
        preprocessed = replaceRegex(preprocessed, pattern: #"!\[([^\]]*)\]\([^)]+\)"#, with: "$1")
        preprocessed = replaceRegex(preprocessed, pattern: #"\[([^\]]+)\]\([^)]+\)"#, with: "$1")
        preprocessed = preprocessed
            .replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)

        let chars = Array(preprocessed)
        let n = chars.count
        var out = ""
        out.reserveCapacity(n)
        var spans: [InlineStyleSpan] = []

        var i = 0
        while i < n {
            // Backslash escape
            if chars[i] == "\\", i + 1 < n {
                out.append(chars[i + 1])
                i += 2
                continue
            }

            // Inline code: `...`
            if chars[i] == "`" {
                if let close = findClosingSingle(chars, from: i + 1, delimiter: "`") {
                    let inner = String(chars[(i + 1)..<close])
                    if !inner.isEmpty {
                        let loc = out.utf16.count
                        out.append(inner)
                        spans.append(InlineStyleSpan(range: NSRange(location: loc, length: inner.utf16.count), style: .code))
                    }
                    i = close + 1
                    continue
                }
            }

            // Bold+Italic: ***...***
            if i + 2 < n && chars[i] == "*" && chars[i + 1] == "*" && chars[i + 2] == "*" {
                if let close = findClosingTriple(chars, from: i + 3, delimiter: "*") {
                    let inner = String(chars[(i + 3)..<close])
                    if !inner.isEmpty {
                        let loc = out.utf16.count
                        out.append(inner)
                        spans.append(InlineStyleSpan(range: NSRange(location: loc, length: inner.utf16.count), style: .boldItalic))
                    }
                    i = close + 3
                    continue
                }
            }

            // Bold: **...** or __...__
            if i + 1 < n && ((chars[i] == "*" && chars[i + 1] == "*") || (chars[i] == "_" && chars[i + 1] == "_")) {
                let delim = chars[i]
                if let close = findClosingDouble(chars, from: i + 2, delimiter: delim) {
                    let inner = String(chars[(i + 2)..<close]).replacingOccurrences(of: "`", with: "")
                    if !inner.isEmpty {
                        let loc = out.utf16.count
                        out.append(inner)
                        spans.append(InlineStyleSpan(range: NSRange(location: loc, length: inner.utf16.count), style: .bold))
                    }
                    i = close + 2
                    continue
                }
            }

            // Strikethrough: ~~...~~ (strip markers cleanly)
            if i + 1 < n && chars[i] == "~" && chars[i + 1] == "~" {
                if let close = findClosingDouble(chars, from: i + 2, delimiter: "~") {
                    out.append(contentsOf: chars[(i + 2)..<close])
                    i = close + 2
                    continue
                }
            }

            // Italic: *...* (avoid matching mid-word underscores like snake_case)
            if chars[i] == "*" && (i + 1 < n && chars[i + 1] != " ") {
                if let close = findClosingSingle(chars, from: i + 1, delimiter: "*"),
                   close > i + 1, chars[close - 1] != " " {
                    let inner = String(chars[(i + 1)..<close])
                    let loc = out.utf16.count
                    out.append(inner)
                    spans.append(InlineStyleSpan(range: NSRange(location: loc, length: inner.utf16.count), style: .italic))
                    i = close + 1
                    continue
                }
            }

            out.append(chars[i])
            i += 1
        }

        return (out, spans)
    }

    private static func findClosingSingle(_ chars: [Character], from start: Int, delimiter: Character) -> Int? {
        var j = start
        while j < chars.count {
            if chars[j] == "\\" {
                j += 2
                continue
            }
            if chars[j] == delimiter {
                return j
            }
            j += 1
        }
        return nil
    }

    private static func findClosingDouble(_ chars: [Character], from start: Int, delimiter: Character) -> Int? {
        var j = start
        while j + 1 < chars.count {
            if chars[j] == "\\" {
                j += 2
                continue
            }
            if chars[j] == delimiter && chars[j + 1] == delimiter {
                return j
            }
            j += 1
        }
        return nil
    }

    private static func findClosingTriple(_ chars: [Character], from start: Int, delimiter: Character) -> Int? {
        var j = start
        while j + 2 < chars.count {
            if chars[j] == "\\" {
                j += 2
                continue
            }
            if chars[j] == delimiter && chars[j + 1] == delimiter && chars[j + 2] == delimiter {
                return j
            }
            j += 1
        }
        return nil
    }

    /// Strips CommonMark HTML comments and raw HTML tags outside inline `` `...` `` code spans
    /// while preserving visible inner text (e.g. `<summary><strong>FAQ</strong></summary>` -> `FAQ`).
    private static func stripRawHTMLOutsideCode(_ input: String) -> String {
        let chars = Array(input)
        let n = chars.count
        var result = ""
        result.reserveCapacity(n)

        var segmentStart = 0
        var i = 0
        while i < n {
            if chars[i] == "`", let close = findClosingSingle(chars, from: i + 1, delimiter: "`") {
                if segmentStart < i {
                    result.append(cleanHTMLChunk(String(chars[segmentStart..<i])))
                }
                result.append(contentsOf: chars[i...close])
                i = close + 1
                segmentStart = i
            } else {
                i += 1
            }
        }
        if segmentStart < n {
            result.append(cleanHTMLChunk(String(chars[segmentStart..<n])))
        }
        return result
    }

    private static func cleanHTMLChunk(_ chunk: String) -> String {
        var s = replaceRegex(chunk, pattern: #"<!--[\s\S]*?-->"#, with: " ")
        s = replaceRegex(s, pattern: #"</?[a-zA-Z][a-zA-Z0-9-]*(?:\s+[^<>]*?)?\s*/?>"#, with: " ")
        return s
            .replacingOccurrences(of: "&nbsp;", with: " ")
            .replacingOccurrences(of: "&amp;", with: "&")
            .replacingOccurrences(of: "&lt;", with: "<")
            .replacingOccurrences(of: "&gt;", with: ">")
            .replacingOccurrences(of: "&quot;", with: "\"")
            .replacingOccurrences(of: "&#39;", with: "'")
    }

    private static func replaceRegex(_ text: String, pattern: String, with template: String) -> String {
        guard let regex = try? NSRegularExpression(pattern: pattern, options: []) else {
            return text
        }
        let range = NSRange(location: 0, length: text.utf16.count)
        return regex.stringByReplacingMatches(in: text, options: [], range: range, withTemplate: template)
    }
}
