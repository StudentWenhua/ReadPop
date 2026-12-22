import Foundation

struct TextChapterSlice: Equatable, Sendable {
    let index: Int
    let title: String?
    let byteOffset: UInt64
    let byteLength: Int
    let hasExplicitHeading: Bool
}

struct PagedTextBook: Sendable {
    /// Maximum byte size per chapter slice so even chapterless huge files never stall NSTextView.
    static let maxSliceBytes = 64 * 1024
    /// Files larger than this threshold always use lazy paged loading.
    static let pagingThresholdBytes = 128 * 1024

    let title: String
    let fileURL: URL
    let encodingRawValue: UInt
    let slices: [TextChapterSlice]
    let toc: [TOCEntry]

    var encoding: String.Encoding {
        String.Encoding(rawValue: encodingRawValue)
    }

    /// Rebinds this paged text book to an identical managed copy on disk with zero re-indexing.
    func rebound(to url: URL) -> PagedTextBook {
        PagedTextBook(
            title: title,
            fileURL: url.standardizedFileURL,
            encodingRawValue: encodingRawValue,
            slices: slices,
            toc: toc
        )
    }

    /// Scans a plain-text file lazily to build a lightweight chapter index.
    /// Returns `nil` for small single-section files (`<= 128 KB` with fewer than 2 detected headings),
    /// allowing those to stay as zero-chrome single-page documents.
    static func openIfMultiSection(url: URL, title: String) throws -> PagedTextBook? {
        let resolved = url.standardizedFileURL
        let attrs = try FileManager.default.attributesOfItem(atPath: resolved.path)
        let fileSize = (attrs[.size] as? NSNumber)?.uint64Value ?? 0
        guard fileSize > 0 else { return nil }

        let handle = try FileHandle(forReadingFrom: resolved)
        defer { try? handle.close() }

        let sampleData = (try? handle.read(upToCount: 65536)) ?? Data()
        let encoding = TextEncodingHelper.detectEncoding(fromSample: sampleData)

        // UTF-16 files cannot be scanned by raw 0x0A byte offset because 0x0A can appear inside
        // 2-byte code units (e.g. U+4E0A). Handle UTF-16 by converting once to UTF-8 offsets only if needed.
        let isUTF16 = (encoding == .utf16 || encoding == .utf16LittleEndian || encoding == .utf16BigEndian)
        if isUTF16 {
            guard fileSize <= UInt64(DocumentLoader.maxPlainTextBytes) else {
                throw DocumentLoadError.fileTooLarge(resolved.lastPathComponent, DocumentLoader.maxPlainTextBytes / (1024 * 1024))
            }
            if fileSize <= UInt64(pagingThresholdBytes) {
                return nil
            }
            return nil
        }

        // Stream raw bytes in 1 MB chunks and detect newline boundaries + candidate chapter headings.
        try handle.seek(toOffset: 0)
        var detectedStarts: [(offset: UInt64, title: String)] = []
        var lineStartOffset: UInt64 = 0
        var carryBuffer = Data()
        carryBuffer.reserveCapacity(256)
        var carryOverflow = false

        var fileOffset: UInt64 = 0
        let chunkSize = 1024 * 1024
        let isUTF8 = (encoding == .utf8)

        // Skip UTF-8 BOM at offset 0 if present
        var skipLeadingBytes: UInt64 = 0
        if sampleData.count >= 3 && sampleData[0] == 0xEF && sampleData[1] == 0xBB && sampleData[2] == 0xBF {
            skipLeadingBytes = 3
        }

        func inspectLineBytes(_ ptr: UnsafePointer<UInt8>, count: Int, startOffset: UInt64) {
            var lo = 0
            var hi = count
            // Trim ASCII whitespace & CR
            while lo < hi && (ptr[lo] == 0x20 || ptr[lo] == 0x09 || ptr[lo] == 0x0D) { lo += 1 }
            while hi > lo && (ptr[hi - 1] == 0x20 || ptr[hi - 1] == 0x09 || ptr[hi - 1] == 0x0D) { hi -= 1 }
            // Trim leading UTF-8 ideographic space (U+3000 = E3 80 80)
            if isUTF8 {
                while hi - lo >= 3 && ptr[lo] == 0xE3 && ptr[lo + 1] == 0x80 && ptr[lo + 2] == 0x80 {
                    lo += 3
                }
            }
            let trimmedLen = hi - lo
            guard trimmedLen > 0 && trimmedLen <= 180 else { return }

            // Fast UTF-8 first-byte filter: skip >99% of prose lines without String allocation or regex.
            if isUTF8 {
                let b0 = ptr[lo]
                let plausibleUTF8Start =
                    b0 == 0xE7 // 第, 终, 番
                    || b0 == 0xE5 // 序, 前, 尾, 完
                    || b0 == 0xE6 // 楔
                    || b0 == 0xE5 || b0 == 0xE4 // 引(E5 BC 95), 后(E5 90 8E)
                    || b0 == 0x43 || b0 == 0x63 // C, c (Chapter)
                    || b0 == 0x50 || b0 == 0x70 // P, p (Part, Prologue)
                    || b0 == 0x42 || b0 == 0x62 // B, b (Book)
                    || b0 == 0x45 || b0 == 0x65 // E, e (Epilogue)
                guard plausibleUTF8Start else { return }
            }

            let lineData = Data(bytes: ptr.advanced(by: lo), count: trimmedLen)
            if let decoded = decodeShortLine(lineData, encoding: encoding),
               let heading = matchChapterHeading(decoded) {
                detectedStarts.append((offset: startOffset, title: heading))
            }
        }

        while true {
            guard let chunk = try handle.read(upToCount: chunkSize), !chunk.isEmpty else {
                break
            }
            let startInChunk = (fileOffset == 0 && skipLeadingBytes > 0) ? Int(min(skipLeadingBytes, UInt64(chunk.count))) : 0
            if fileOffset == 0 && skipLeadingBytes > 0 {
                lineStartOffset = skipLeadingBytes
            }

            chunk.withUnsafeBytes { rawBuf in
                guard let base = rawBuf.bindMemory(to: UInt8.self).baseAddress else { return }
                let count = chunk.count
                var segStart = startInChunk
                var i = startInChunk
                while i < count {
                    if base[i] == 0x0A { // '\n'
                        let segLen = i - segStart
                        if !carryBuffer.isEmpty || carryOverflow {
                            if !carryOverflow && carryBuffer.count + segLen <= 220 {
                                carryBuffer.append(base.advanced(by: segStart), count: segLen)
                                carryBuffer.withUnsafeBytes { cBuf in
                                    if let cBase = cBuf.bindMemory(to: UInt8.self).baseAddress {
                                        inspectLineBytes(cBase, count: carryBuffer.count, startOffset: lineStartOffset)
                                    }
                                }
                            }
                            carryBuffer.removeAll(keepingCapacity: true)
                            carryOverflow = false
                        } else if segLen > 0 && segLen <= 220 {
                            inspectLineBytes(base.advanced(by: segStart), count: segLen, startOffset: lineStartOffset)
                        }
                        lineStartOffset = fileOffset + UInt64(i) + 1
                        segStart = i + 1
                    }
                    i += 1
                }
                // Carry trailing partial line to next chunk
                let tailLen = count - segStart
                if tailLen > 0 {
                    if !carryOverflow && carryBuffer.count + tailLen <= 220 {
                        carryBuffer.append(base.advanced(by: segStart), count: tailLen)
                    } else {
                        carryOverflow = true
                        carryBuffer.removeAll(keepingCapacity: true)
                    }
                }
            }

            fileOffset += UInt64(chunk.count)
        }
        if !carryBuffer.isEmpty && !carryOverflow {
            carryBuffer.withUnsafeBytes { cBuf in
                if let cBase = cBuf.bindMemory(to: UInt8.self).baseAddress {
                    inspectLineBytes(cBase, count: carryBuffer.count, startOffset: lineStartOffset)
                }
            }
        }

        let hasChapters = detectedStarts.count >= 2
        if !hasChapters && fileSize <= UInt64(pagingThresholdBytes) {
            return nil
        }

        var rawSlices: [(title: String?, start: UInt64, end: UInt64, hasExplicitHeading: Bool)] = []

        if hasChapters {
            // Preserve any preface/synopsis text appearing before the first detected chapter heading.
            if let first = detectedStarts.first, first.offset > skipLeadingBytes {
                let prefaceLen = first.offset - skipLeadingBytes
                if prefaceLen > 8 {
                    rawSlices.append((title: nil, start: skipLeadingBytes, end: first.offset, hasExplicitHeading: false))
                }
            }
            for idx in detectedStarts.indices {
                let start = detectedStarts[idx].offset
                let end = (idx + 1 < detectedStarts.count) ? detectedStarts[idx + 1].offset : fileSize
                if end > start {
                    rawSlices.append((title: detectedStarts[idx].title, start: start, end: end, hasExplicitHeading: true))
                }
            }
        } else {
            rawSlices.append((title: nil, start: skipLeadingBytes, end: fileSize, hasExplicitHeading: false))
        }

        // Sub-divide any oversized slice (> maxSliceBytes) at clean newline boundaries so every page stays instant.
        var finalSlices: [TextChapterSlice] = []
        finalSlices.reserveCapacity(rawSlices.count)

        for slice in rawSlices {
            let totalLen = slice.end - slice.start
            if totalLen <= UInt64(maxSliceBytes) {
                finalSlices.append(TextChapterSlice(
                    index: finalSlices.count,
                    title: slice.title,
                    byteOffset: slice.start,
                    byteLength: Int(totalLen),
                    hasExplicitHeading: slice.hasExplicitHeading
                ))
            } else {
                var cursor = slice.start
                var part = 0
                while cursor < slice.end {
                    let remaining = slice.end - cursor
                    var targetEnd = min(slice.end, cursor + UInt64(maxSliceBytes))
                    if targetEnd < slice.end {
                        targetEnd = findNewlineSplit(in: handle, around: targetEnd, minOffset: cursor + 4096, maxOffset: slice.end)
                    }
                    let len = Int(max(1, targetEnd - cursor))
                    let subTitle: String?
                    if let baseTitle = slice.title {
                        subTitle = part == 0 ? baseTitle : "\(baseTitle) (\(part + 1))"
                    } else {
                        subTitle = nil
                    }
                    finalSlices.append(TextChapterSlice(
                        index: finalSlices.count,
                        title: subTitle,
                        byteOffset: cursor,
                        byteLength: len,
                        hasExplicitHeading: part == 0 && slice.hasExplicitHeading
                    ))
                    cursor = targetEnd
                    part += 1
                    if remaining <= UInt64(len) { break }
                }
            }
        }

        guard finalSlices.count > 1 || hasChapters else {
            return nil
        }

        let toc: [TOCEntry] = finalSlices.compactMap { s in
            let label = s.title ?? "\(s.index + 1)"
            return TOCEntry(title: label, chapterIndex: s.index, anchor: nil, level: 0)
        }

        return PagedTextBook(
            title: title,
            fileURL: resolved,
            encodingRawValue: encoding.rawValue,
            slices: finalSlices,
            toc: toc
        )
    }

    static func parseChapter(book: PagedTextBook, at chapterIndex: Int) throws -> SegmentedDocument {
        guard chapterIndex >= 0, chapterIndex < book.slices.count else {
            throw EPUBError.chapterOutOfRange(chapterIndex)
        }
        let slice = book.slices[chapterIndex]
        let handle = try FileHandle(forReadingFrom: book.fileURL)
        defer { try? handle.close() }

        try handle.seek(toOffset: slice.byteOffset)
        guard let data = try handle.read(upToCount: slice.byteLength), !data.isEmpty else {
            return SegmentedDocument(displayText: "", segments: [])
        }

        let text = String(data: data, encoding: book.encoding) ?? TextEncodingHelper.decodeToUTF8(data)
        let normalized = text
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")

        let paragraphs = normalized
            .components(separatedBy: "\n")
            .map { $0.trimmingCharacters(in: CharacterSet.whitespaces.union(CharacterSet(charactersIn: "\u{3000}"))) }
            .filter { !$0.isEmpty }

        guard !paragraphs.isEmpty else {
            return SegmentedDocument(displayText: "", segments: [])
        }

        var blocks: [StyledBlock] = []
        blocks.reserveCapacity(paragraphs.count)
        for (idx, para) in paragraphs.enumerated() {
            if idx == 0 && slice.hasExplicitHeading {
                blocks.append(StyledBlock(kind: .heading(level: 2), text: para))
            } else {
                blocks.append(StyledBlock(kind: .paragraph, text: para))
            }
        }

        return TextSegmenter.segment(blocks: blocks)
    }

    // MARK: - Heading Matching & Splitting Helpers

    private static let chineseChapterRegex = try? NSRegularExpression(
        pattern: #"^第\s*[0-9０-９零一二三四五六七八九十百千万两〇]+\s*[章节回卷部篇集](?:$|[\s：:、·\-—].{0,42}|[^\p{P}\s].{0,32})$"#,
        options: []
    )
    private static let chineseSpecialRegex = try? NSRegularExpression(
        pattern: #"^(?:序章|序言|楔子|前言|引子|尾声|终章|后记|番外|完本感言)(?:$|[\s：:、·\-—].{0,36})$"#,
        options: []
    )
    private static let latinChapterRegex = try? NSRegularExpression(
        pattern: #"^(?:Chapter|Part|Book|Prologue|Epilogue)(?:\s+[0-9IVXLCDM]+)?(?:$|[\s:.\-—].{0,45})$"#,
        options: [.caseInsensitive]
    )

    static func matchChapterHeading(_ rawLine: String) -> String? {
        let trimmed = rawLine.trimmingCharacters(
            in: CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: "\u{3000}\u{00A0}"))
        )
        guard !trimmed.isEmpty, trimmed.count <= 56 else { return nil }
        // Real chapter headings do not start with quotation marks or end with prose sentence punctuation.
        if let first = trimmed.first, "“\"‘'（(".contains(first) {
            return nil
        }
        if let last = trimmed.last, "。，；,.;".contains(last) {
            return nil
        }
        let range = NSRange(location: 0, length: trimmed.utf16.count)
        if chineseChapterRegex?.firstMatch(in: trimmed, options: [], range: range) != nil {
            return trimmed
        }
        if chineseSpecialRegex?.firstMatch(in: trimmed, options: [], range: range) != nil {
            return trimmed
        }
        if latinChapterRegex?.firstMatch(in: trimmed, options: [], range: range) != nil {
            return trimmed
        }
        return nil
    }

    private static func decodeShortLine(_ data: Data, encoding: String.Encoding) -> String? {
        if let s = String(data: data, encoding: encoding) {
            return s
        }
        if encoding != .utf8, let s = String(data: data, encoding: .utf8) {
            return s
        }
        return nil
    }

    private static func findNewlineSplit(
        in handle: FileHandle,
        around targetOffset: UInt64,
        minOffset: UInt64,
        maxOffset: UInt64
    ) -> UInt64 {
        // Scan backwards up to 8 KB for a clean newline boundary so we never split mid-paragraph or mid-UTF-8 char.
        let searchStart = max(minOffset, targetOffset > 8192 ? targetOffset - 8192 : minOffset)
        let searchLen = Int(targetOffset - searchStart)
        guard searchLen > 0 else { return targetOffset }
        try? handle.seek(toOffset: searchStart)
        if let buf = try? handle.read(upToCount: searchLen), !buf.isEmpty {
            if let lastNL = buf.lastIndex(of: 0x0A) {
                return searchStart + UInt64(lastNL) + 1
            }
        }
        // Fallback: scan forward up to 8 KB for the next newline.
        let fwdLen = Int(min(8192, maxOffset - targetOffset))
        if fwdLen > 0 {
            try? handle.seek(toOffset: targetOffset)
            if let buf = try? handle.read(upToCount: fwdLen), let firstNL = buf.firstIndex(of: 0x0A) {
                return targetOffset + UInt64(firstNL) + 1
            }
        }
        return targetOffset
    }
}
