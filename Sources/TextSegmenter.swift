import CryptoKit
import Foundation

enum BlockKind: Equatable, Sendable {
    case heading(level: Int)
    case paragraph
    case blockquote
    case listItem(prefix: String)
    case codeBlock
}

struct InlineStyleSpan: Equatable, Sendable {
    enum Style: Equatable, Sendable {
        case bold
        case italic
        case boldItalic
        case code
    }

    /// UTF-16 NSRange within the block's text (or document's `displayText` once mapped into `DocumentBlock`).
    let range: NSRange
    let style: Style
}

struct StyledBlock: Equatable, Sendable {
    let kind: BlockKind
    let text: String
    let inlineSpans: [InlineStyleSpan]
    let anchors: [String]

    init(
        kind: BlockKind = .paragraph,
        text: String,
        inlineSpans: [InlineStyleSpan] = [],
        anchors: [String] = []
    ) {
        self.kind = kind
        self.text = text
        self.inlineSpans = inlineSpans
        self.anchors = anchors
    }
}

struct DocumentBlock: Equatable, Sendable {
    let kind: BlockKind
    /// UTF-16 NSRange within `SegmentedDocument.displayText`.
    let displayRange: NSRange
    /// UTF-16 NSRanges mapped to `SegmentedDocument.displayText` coordinates.
    let inlineSpans: [InlineStyleSpan]
}

struct TextSegment: Equatable, Sendable {
    let index: Int
    let paragraphIndex: Int
    let text: String
    /// UTF-16 NSRange within `SegmentedDocument.displayText` for NSTextView highlighting.
    let displayRange: NSRange
}

struct SegmentedDocument: Equatable, Sendable {
    let rawHash: Int
    let contentHash: String
    let displayText: String
    let segments: [TextSegment]
    let blocks: [DocumentBlock]
    let anchorToSegment: [String: Int]
    let wordCount: Int
    let characterCount: Int

    init(
        rawHash: Int? = nil,
        contentHash: String? = nil,
        displayText: String,
        segments: [TextSegment],
        blocks: [DocumentBlock] = [],
        anchorToSegment: [String: Int] = [:],
        wordCount: Int? = nil,
        characterCount: Int? = nil
    ) {
        let resolvedHash = contentHash ?? TextSegmenter.sha256Hex(displayText)
        self.contentHash = resolvedHash
        self.rawHash = rawHash ?? TextSegmenter.stableIntHash(fromHex: resolvedHash)
        self.displayText = displayText
        self.segments = segments
        self.blocks = blocks
        self.anchorToSegment = anchorToSegment
        self.wordCount = wordCount ?? TextSegmenter.wordCount(displayText)
        self.characterCount = characterCount ?? TextSegmenter.nonWhitespaceCharacterCount(displayText)
    }
}

enum TextSegmenter {
    private static let tableSeparatorPattern =
        #"^[ \t]*\|?(?:[ \t]*:?-{2,}:?[ \t]*\|)+[ \t]*:?-{2,}:?[ \t]*\|?[ \t]*$"#

    /// Lightly clean Markdown syntax while preserving prose, dialogue punctuation, and paragraph breaks.
    static func cleanMarkdown(_ input: String) -> String {
        var text = input.replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")

        // Strip YAML frontmatter at top of Markdown files (single or multiple trailing newlines, or EOF)
        text = replaceRegex(text, pattern: #"^---\n[\s\S]*?\n---(?:\n+|$)"#, with: "")

        // Obsidian wikilinks [[target|display]] -> display, [[target]] -> target
        text = replaceRegex(text, pattern: #"\[\[[^\]|]+\|([^\]]+)\]\]"#, with: "$1")
        text = replaceRegex(text, pattern: #"\[\[([^\]]+)\]\]"#, with: "$1")

        // Markdown images and links
        text = replaceRegex(text, pattern: #"!\[([^\]]*)\]\([^)]+\)"#, with: "$1")
        text = replaceRegex(text, pattern: #"\[([^\]]+)\]\([^)]+\)"#, with: "$1")

        // Fenced code markers (``` or ~~~)
        text = replaceRegex(text, pattern: #"(?m)^[ \t]*(?:```|~~~)[^\n]*$"#, with: "")

        // Markdown tables: strip separator rows and convert pipe-delimited rows cleanly
        text = cleanMarkdownTables(text)

        // Headings, blockquotes, unordered list markers
        text = replaceRegex(text, pattern: #"(?m)^[ \t]*(?:#{1,6}|>+)[ \t]*"#, with: "")
        text = replaceRegex(text, pattern: #"(?m)^[ \t]*[-*+][ \t]+"#, with: "")

        // Inline emphasis/code markers
        text = replaceRegex(text, pattern: #"[*_`~]+"#, with: "")

        // Horizontal rules
        text = replaceRegex(text, pattern: #"(?m)^[ \t]*[-=]{3,}[ \t]*$"#, with: "")

        let lines = text
            .components(separatedBy: "\n")
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
        return lines.joined(separator: "\n")
    }

    static func sha256Hex(_ text: String) -> String {
        let digest = SHA256.hash(data: Data(text.utf8))
        return digest.map { String(format: "%02x", $0) }.joined()
    }

    static func stableIntHash(fromHex hex: String) -> Int {
        let prefix = hex.prefix(16)
        let value = UInt64(prefix, radix: 16) ?? 0
        return Int(bitPattern: UInt(truncatingIfNeeded: value))
    }

    static func segment(_ rawText: String) -> SegmentedDocument {
        let hash = sha256Hex(rawText)
        let cleaned = cleanMarkdown(rawText)
        let paragraphs = cleaned
            .components(separatedBy: "\n")
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
        let blocks = paragraphs.map { StyledBlock(kind: .paragraph, text: $0) }
        return segment(blocks: blocks, contentHash: hash)
    }

    /// Segments raw plain text without running Markdown stripping so `*`, `_`, `` ` ``, `~` stay intact.
    static func segmentPlainText(_ rawText: String, contentHash: String? = nil) -> SegmentedDocument {
        let hash = contentHash ?? sha256Hex(rawText)
        let normalized = rawText
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
        let paragraphs = normalized
            .components(separatedBy: "\n")
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
        let blocks = paragraphs.map { StyledBlock(kind: .paragraph, text: $0) }
        return segment(blocks: blocks, contentHash: hash)
    }

    /// Segments pre-parsed structured blocks (from EPUB or Markdown) while preserving exact
    /// block/inline typography ranges and HTML/heading anchors.
    static func segment(blocks rawBlocks: [StyledBlock], contentHash: String? = nil) -> SegmentedDocument {
        var displayBuilder = ""
        var segments: [TextSegment] = []
        var docBlocks: [DocumentBlock] = []
        var anchorToSegment: [String: Int] = [:]
        var utf16Offset = 0
        var paragraphIdx = 0

        for block in rawBlocks {
            let trimmed: String
            let leadTrimUTF16: Int
            if case .codeBlock = block.kind {
                trimmed = block.text.trimmingCharacters(in: .newlines)
                leadTrimUTF16 = leadingUTF16Offset(of: trimmed, in: block.text)
            } else {
                trimmed = block.text.trimmingCharacters(in: .whitespacesAndNewlines)
                leadTrimUTF16 = leadingUTF16Offset(of: trimmed, in: block.text)
            }
            guard !trimmed.isEmpty else { continue }

            if paragraphIdx > 0 {
                displayBuilder.append("\n")
                utf16Offset += 1
            }

            let blockStartUTF16 = utf16Offset
            let firstSegmentIndexOfBlock = segments.count

            // List items show a visual bullet/number prefix that is excluded from TTS speech & pill highlights.
            var prefixUTF16 = 0
            if case .listItem(let prefix) = block.kind, !prefix.isEmpty {
                displayBuilder.append(prefix)
                prefixUTF16 = prefix.utf16.count
                utf16Offset += prefixUTF16
            }

            let textStartUTF16 = utf16Offset
            let sentences: [String]
            switch block.kind {
            case .codeBlock:
                // Keep code blocks line-segmented so long code never creates giant TTS chunks.
                let codeLines = trimmed.components(separatedBy: "\n")
                var acc: [String] = []
                for (lineIdx, line) in codeLines.enumerated() {
                    let suffix = lineIdx + 1 < codeLines.count ? "\n" : ""
                    let piece = line + suffix
                    if !piece.isEmpty {
                        acc.append(piece)
                    }
                }
                sentences = acc.isEmpty ? [trimmed] : acc
            default:
                let rawSentences = splitParagraphIntoSentences(trimmed)
                sentences = balanceSentences(rawSentences)
            }

            for s in sentences {
                let len = s.utf16.count
                let range = NSRange(location: utf16Offset, length: len)
                segments.append(TextSegment(
                    index: segments.count,
                    paragraphIndex: paragraphIdx,
                    text: s,
                    displayRange: range
                ))
                displayBuilder.append(s)
                utf16Offset += len
            }

            let blockRange = NSRange(location: blockStartUTF16, length: utf16Offset - blockStartUTF16)
            let trimmedLen = trimmed.utf16.count
            var mappedSpans: [InlineStyleSpan] = []
            for span in block.inlineSpans {
                let sStart = max(0, span.range.location - leadTrimUTF16)
                let sEnd = min(trimmedLen, NSMaxRange(span.range) - leadTrimUTF16)
                if sEnd > sStart {
                    mappedSpans.append(InlineStyleSpan(
                        range: NSRange(location: textStartUTF16 + sStart, length: sEnd - sStart),
                        style: span.style
                    ))
                }
            }

            docBlocks.append(DocumentBlock(
                kind: block.kind,
                displayRange: blockRange,
                inlineSpans: mappedSpans
            ))

            if segments.count > firstSegmentIndexOfBlock {
                for anchor in block.anchors where anchorToSegment[anchor] == nil {
                    anchorToSegment[anchor] = firstSegmentIndexOfBlock
                }
            }

            paragraphIdx += 1
        }

        let finalHash = contentHash ?? sha256Hex(displayBuilder)
        return SegmentedDocument(
            rawHash: stableIntHash(fromHex: finalHash),
            contentHash: finalHash,
            displayText: displayBuilder,
            segments: segments,
            blocks: docBlocks,
            anchorToSegment: anchorToSegment
        )
    }

    private static func leadingUTF16Offset(of trimmed: String, in original: String) -> Int {
        guard !trimmed.isEmpty, let range = original.range(of: trimmed) else { return 0 }
        return original.utf16.distance(from: original.startIndex, to: range.lowerBound)
    }

    // MARK: - Markdown Table Helper

    private static func cleanMarkdownTables(_ text: String) -> String {
        let lines = text.components(separatedBy: "\n")
        guard let sepRegex = try? NSRegularExpression(pattern: tableSeparatorPattern, options: []) else {
            return text
        }

        var isSeparator = Array(repeating: false, count: lines.count)
        for (i, line) in lines.enumerated() {
            let range = NSRange(location: 0, length: line.utf16.count)
            if sepRegex.firstMatch(in: line, options: [], range: range) != nil {
                isSeparator[i] = true
            }
        }

        var isTableRow = Array(repeating: false, count: lines.count)
        // Mark contiguous pipe-containing rows adjacent to any separator row
        for i in lines.indices where isSeparator[i] {
            var up = i - 1
            while up >= 0 && lines[up].contains("|") && !isSeparator[up] {
                isTableRow[up] = true
                up -= 1
            }
            var down = i + 1
            while down < lines.count && lines[down].contains("|") && !isSeparator[down] {
                isTableRow[down] = true
                down += 1
            }
        }
        // Also mark standalone outer-pipe rows like "| Cell A | Cell B |"
        for (i, line) in lines.enumerated() where !isSeparator[i] && !isTableRow[i] {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("|") && trimmed.hasSuffix("|") && trimmed.count >= 2 {
                isTableRow[i] = true
            }
        }

        var outLines: [String] = []
        outLines.reserveCapacity(lines.count)
        for (i, line) in lines.enumerated() {
            if isSeparator[i] {
                continue
            }
            if isTableRow[i] {
                let cells = line
                    .split(separator: "|", omittingEmptySubsequences: false)
                    .map { $0.trimmingCharacters(in: .whitespaces) }
                    .filter { !$0.isEmpty }
                if !cells.isEmpty {
                    outLines.append(cells.joined(separator: ", "))
                }
            } else {
                outLines.append(line)
            }
        }
        return outLines.joined(separator: "\n")
    }

    // MARK: - Sentence Splitting Helpers

    private static let sentenceEnders: Set<Character> = [
        "。", "！", "？", "!", "?", "…", "；"
    ]
    private static let closingQuotes: Set<Character> = [
        "”", "’", "」", "』", "）", ")", "》", "»", "\"", "'", "】", "]"
    ]
    private static let softSplitChars: Set<Character> = [
        "；", "，", ",", "：", "—"
    ]

    /// Counts words across CJK and Latin scripts: each CJK ideograph / Kana / Hangul character
    /// counts as 1, and each contiguous alphanumeric Latin/digit token counts as 1.
    static func wordCount(_ text: String) -> Int {
        var count = 0
        var inLatinWord = false

        for scalar in text.unicodeScalars {
            if isCJKWordScalar(scalar) {
                inLatinWord = false
                count += 1
            } else if CharacterSet.alphanumerics.contains(scalar) {
                if !inLatinWord {
                    count += 1
                    inLatinWord = true
                }
            } else if inLatinWord && (scalar.value == 0x27 || scalar.value == 0x2019) {
                // Keep contractions like "don't" as a single word.
                continue
            } else {
                inLatinWord = false
            }
        }
        return count
    }

    static func nonWhitespaceCharacterCount(_ text: String) -> Int {
        text.reduce(into: 0) { acc, ch in
            if !ch.unicodeScalars.allSatisfy({ CharacterSet.whitespacesAndNewlines.contains($0) }) {
                acc += 1
            }
        }
    }

    private static func isCJKWordScalar(_ scalar: UnicodeScalar) -> Bool {
        switch scalar.value {
        case 0x3400...0x4DBF,   // CJK Extension A
             0x4E00...0x9FFF,   // CJK Unified Ideographs
             0xF900...0xFAFF,   // CJK Compatibility Ideographs
             0x20000...0x2EBEF, // CJK Extensions B–F
             0x3040...0x309F,   // Hiragana
             0x30A0...0x30FF,   // Katakana
             0x31F0...0x31FF,   // Katakana Phonetic Extensions
             0x1100...0x11FF,   // Hangul Jamo
             0xAC00...0xD7AF:   // Hangul Syllables
            return true
        default:
            return false
        }
    }

    private static func isCJKCharacter(_ ch: Character) -> Bool {
        for scalar in ch.unicodeScalars {
            switch scalar.value {
            case 0x4E00...0x9FFF, // CJK Unified Ideographs
                 0x3400...0x4DBF, // CJK Extension A
                 0x3000...0x303F, // CJK Punctuation
                 0x3040...0x30FF, // Hiragana & Katakana
                 0xAC00...0xD7AF, // Hangul
                 0xFF00...0xFFEF: // Fullwidth forms
                return true
            default:
                continue
            }
        }
        return false
    }

    private static func isSentenceEndingPeriod(at i: Int, in chars: [Character]) -> Bool {
        let n = chars.count
        guard chars[i] == "." else { return false }
        if i + 1 == n { return true }

        let next = chars[i + 1]
        if next == " " || isCJKCharacter(next) {
            return true
        }
        if closingQuotes.contains(next) {
            var k = i + 1
            while k < n && closingQuotes.contains(chars[k]) {
                k += 1
            }
            if k == n || chars[k] == " " || isCJKCharacter(chars[k]) {
                return true
            }
        }
        return false
    }

    private static func splitParagraphIntoSentences(_ para: String) -> [String] {
        let chars = Array(para)
        let n = chars.count
        guard n > 0 else { return [] }

        var result: [String] = []
        var start = 0
        var i = 0

        while i < n {
            let ch = chars[i]
            let isPeriod = isSentenceEndingPeriod(at: i, in: chars)
            if sentenceEnders.contains(ch) || isPeriod {
                while i + 1 < n && (sentenceEnders.contains(chars[i + 1]) || chars[i + 1] == ".") {
                    i += 1
                }
                while i + 1 < n && closingQuotes.contains(chars[i + 1]) {
                    i += 1
                }
                while i + 1 < n && chars[i + 1] == " " {
                    i += 1
                }
                let piece = String(chars[start...i])
                if !piece.trimmingCharacters(in: .whitespaces).isEmpty {
                    result.append(piece)
                }
                start = i + 1
            }
            i += 1
        }

        if start < n {
            let tail = String(chars[start..<n])
            if !tail.trimmingCharacters(in: .whitespaces).isEmpty {
                result.append(tail)
            }
        }
        return result
    }

    /// Merge short adjacent fragments within the same paragraph so high-speed playback stays gapless,
    /// and soft-split overly long runs so highlighting remains granular.
    private static func balanceSentences(_ sentences: [String]) -> [String] {
        var expanded: [String] = []
        for s in sentences {
            expanded.append(contentsOf: softSplitIfLong(s, maxLen: 95))
        }

        var merged: [String] = []
        for s in expanded {
            if let last = merged.last,
               (last.count < 22 || s.count < 22),
               last.count + s.count <= 82 {
                merged[merged.count - 1] = last + s
            } else {
                merged.append(s)
            }
        }
        return merged
    }

    private static func softSplitIfLong(_ text: String, maxLen: Int) -> [String] {
        guard text.count > maxLen else { return [text] }
        let chars = Array(text)
        let mid = chars.count / 2
        var bestIdx: Int?
        var bestDist = Int.max

        for idx in 15..<(chars.count - 15) {
            if softSplitChars.contains(chars[idx]) {
                let dist = abs(idx - mid)
                if dist < bestDist {
                    bestDist = dist
                    bestIdx = idx
                }
            }
        }
        guard let splitAt = bestIdx else { return [text] }
        let left = String(chars[0...splitAt])
        let right = String(chars[(splitAt + 1)...])
        return softSplitIfLong(left, maxLen: maxLen) + softSplitIfLong(right, maxLen: maxLen)
    }

    private static func replaceRegex(_ text: String, pattern: String, with template: String) -> String {
        guard let regex = try? NSRegularExpression(pattern: pattern, options: []) else {
            return text
        }
        let range = NSRange(location: 0, length: text.utf16.count)
        return regex.stringByReplacingMatches(in: text, options: [], range: range, withTemplate: template)
    }
}
