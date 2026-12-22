import AppKit
import CryptoKit
import Foundation
import UniformTypeIdentifiers

enum DocumentKind: String, Codable, Equatable, Sendable {
    case epub
    case markdown
    case plainText
    case snippet
}

enum DocumentLoadError: Error, LocalizedError, Sendable {
    case fileNotFound(String)
    case unsupportedFileType(String)
    case fileTooLarge(String, Int)
    case binaryFileNotSupported(String)
    case emptyDocument(String)

    var errorDescription: String? {
        switch self {
        case .fileNotFound(let path): return "File not found: \(path)"
        case .unsupportedFileType(let name): return "Unsupported file type: \(name)"
        case .fileTooLarge(let name, let mb): return "File '\(name)' exceeds the \(mb) MB plain-text limit"
        case .binaryFileNotSupported(let name): return "'\(name)' appears to be a binary file"
        case .emptyDocument(let name): return "No readable text found in '\(name)'"
        }
    }
}

enum LoadedDocument: Sendable {
    case epub(book: EPUBBook, fileURL: URL, contentHash: String)
    case pagedText(book: PagedTextBook, fileURL: URL, contentHash: String)
    case single(
        kind: DocumentKind,
        title: String,
        author: String?,
        fileURL: URL?,
        contentHash: String,
        document: SegmentedDocument,
        toc: [TOCEntry]
    )

    var kind: DocumentKind {
        switch self {
        case .epub: return .epub
        case .pagedText: return .plainText
        case .single(let kind, _, _, _, _, _, _): return kind
        }
    }

    var title: String {
        switch self {
        case .epub(let book, _, _): return book.title
        case .pagedText(let book, _, _): return book.title
        case .single(_, let title, _, _, _, _, _): return title
        }
    }

    var author: String? {
        switch self {
        case .epub(let book, _, _): return book.author
        case .pagedText: return nil
        case .single(_, _, let author, _, _, _, _): return author
        }
    }

    var fileURL: URL? {
        switch self {
        case .epub(_, let url, _): return url
        case .pagedText(_, let url, _): return url
        case .single(_, _, _, let url, _, _, _): return url
        }
    }

    var contentHash: String {
        switch self {
        case .epub(_, _, let hash): return hash
        case .pagedText(_, _, let hash): return hash
        case .single(_, _, _, _, let hash, _, _): return hash
        }
    }
}

enum TextEncodingHelper {
    /// Detects the best text encoding from a leading file sample (handling UTF-8 truncated at chunk boundary).
    static func detectEncoding(fromSample sample: Data) -> String.Encoding {
        guard !sample.isEmpty else { return .utf8 }
        if sample.count >= 3 && sample[0] == 0xEF && sample[1] == 0xBB && sample[2] == 0xBF {
            return .utf8
        }
        if sample.count >= 2 && sample[0] == 0xFF && sample[1] == 0xFE {
            return .utf16LittleEndian
        }
        if sample.count >= 2 && sample[0] == 0xFE && sample[1] == 0xFF {
            return .utf16BigEndian
        }
        // Trim up to 3 trailing bytes in case the sample cut a multi-byte UTF-8 sequence mid-character.
        for trim in 0...min(3, sample.count - 1) {
            let slice = sample.prefix(sample.count - trim)
            if String(data: slice, encoding: .utf8) != nil {
                return .utf8
            }
        }
        let gb18030 = CFStringConvertEncodingToNSStringEncoding(
            CFStringEncoding(CFStringEncodings.GB_18030_2000.rawValue)
        )
        let big5 = CFStringConvertEncodingToNSStringEncoding(
            CFStringEncoding(CFStringEncodings.big5.rawValue)
        )
        let options: [StringEncodingDetectionOptionsKey: Any] = [
            .suggestedEncodingsKey: [
                gb18030,
                big5,
                String.Encoding.shiftJIS.rawValue,
                String.Encoding.utf16.rawValue,
                String.Encoding.isoLatin1.rawValue,
            ]
        ]
        var converted: NSString?
        let rawEnc = NSString.stringEncoding(
            for: sample,
            encodingOptions: options,
            convertedString: &converted,
            usedLossyConversion: nil
        )
        if rawEnc != 0 {
            return String.Encoding(rawValue: rawEnc)
        }
        return String.Encoding(rawValue: gb18030)
    }

    /// Decodes raw bytes to UTF-8 String, automatically handling UTF-8 (with/without BOM),
    /// UTF-16, GB18030 (Simplified Chinese), Big5 (Traditional Chinese), and Shift-JIS.
    static func decodeToUTF8(_ data: Data) -> String {
        guard !data.isEmpty else { return "" }

        // Strip UTF-8 BOM if present
        if data.count >= 3 && data[0] == 0xEF && data[1] == 0xBB && data[2] == 0xBF {
            if let s = String(data: data.dropFirst(3), encoding: .utf8) {
                return s
            }
        }
        // Check UTF-16 BOM explicitly before UTF-8
        if data.count >= 2 && ((data[0] == 0xFF && data[1] == 0xFE) || (data[0] == 0xFE && data[1] == 0xFF)) {
            if let s = String(data: data, encoding: .utf16) {
                return s
            }
        }
        if let utf8 = String(data: data, encoding: .utf8) {
            return utf8
        }

        let gb18030 = CFStringConvertEncodingToNSStringEncoding(
            CFStringEncoding(CFStringEncodings.GB_18030_2000.rawValue)
        )
        let big5 = CFStringConvertEncodingToNSStringEncoding(
            CFStringEncoding(CFStringEncodings.big5.rawValue)
        )
        let options: [StringEncodingDetectionOptionsKey: Any] = [
            .suggestedEncodingsKey: [
                gb18030,
                big5,
                String.Encoding.shiftJIS.rawValue,
                String.Encoding.utf16.rawValue,
                String.Encoding.isoLatin1.rawValue,
            ]
        ]
        var converted: NSString?
        _ = NSString.stringEncoding(
            for: data,
            encodingOptions: options,
            convertedString: &converted,
            usedLossyConversion: nil
        )
        if let str = converted as String?, !str.isEmpty {
            return str
        }
        if let gb = String(data: data, encoding: String.Encoding(rawValue: gb18030)) {
            return gb
        }
        return String(decoding: data, as: UTF8.self)
    }

    /// Sniffs the leading bytes to reject binary files (PNG, PDF, Mach-O, ZIP, etc.) masquerading as plain text.
    static func looksLikeBinary(_ data: Data) -> Bool {
        guard !data.isEmpty else { return false }
        // Allow UTF-16 BOM files (which naturally contain NUL bytes)
        if data.count >= 2 && ((data[0] == 0xFF && data[1] == 0xFE) || (data[0] == 0xFE && data[1] == 0xFF)) {
            return false
        }
        let sampleLen = min(data.count, 8192)
        var controlCount = 0
        for i in 0..<sampleLen {
            let b = data[i]
            if b == 0 {
                return true
            }
            if b < 0x09 || (b > 0x0D && b < 0x20 && b != 0x1B) {
                controlCount += 1
            }
        }
        return Double(controlCount) / Double(sampleLen) > 0.15
    }
}

enum DocumentLoader {
    static let maxPlainTextBytes = 100 * 1024 * 1024 // 100 MB (lazy paged above 128 KB)

    static let epubUTIs: [UTType] = [
        UTType("org.idpf.epub-container"),
        UTType("com.apple.ibooks.epub"),
    ].compactMap { $0 }

    static let markdownUTIs: [UTType] = [
        UTType("net.daringfireball.markdown"),
    ].compactMap { $0 }

    /// Resolves Finder file-reference URLs (`file:///.file/id=...`) and normalizes file paths.
    static func normalizeFileURL(_ url: URL) -> URL? {
        guard url.isFileURL else { return nil }
        return url.standardizedFileURL
    }

    /// Extracts all normalized file URLs from a pasteboard (handles Finder `file:///.file/id=...`).
    static func extractFileURLs(from pasteboard: NSPasteboard) -> [URL] {
        let options: [NSPasteboard.ReadingOptionKey: Any] = [
            .urlReadingFileURLsOnly: true
        ]
        if let urls = pasteboard.readObjects(forClasses: [NSURL.self], options: options) as? [URL], !urls.isEmpty {
            return urls.compactMap { normalizeFileURL($0) }
        }
        return []
    }

    /// Classifies a file URL into a supported `DocumentKind`, or returns `nil` if unsupported.
    static func classifyFileURL(_ url: URL) -> DocumentKind? {
        guard let normalized = normalizeFileURL(url) else { return nil }
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: normalized.path, isDirectory: &isDir) else {
            return nil
        }

        let ext = normalized.pathExtension.lowercased()
        let contentType = (try? normalized.resourceValues(forKeys: [.contentTypeKey]))?.contentType

        if isDir.boolValue {
            // Only unpacked Apple Books `.epub/` directories are supported directories.
            let isEPUBDir = ext == "epub"
                || (contentType.map { ct in epubUTIs.contains(where: { ct.conforms(to: $0) }) } ?? false)
            if isEPUBDir && FileManager.default.fileExists(
                atPath: normalized.appendingPathComponent("META-INF/container.xml").path
            ) {
                return .epub
            }
            return nil
        }

        if ext == "epub" || (contentType.map { ct in epubUTIs.contains(where: { ct.conforms(to: $0) }) } ?? false) {
            return .epub
        }

        if ext == "md" || ext == "markdown" || ext == "mdown" || ext == "mkd"
            || (contentType.map { ct in markdownUTIs.contains(where: { ct.conforms(to: $0) }) } ?? false) {
            return .markdown
        }

        if let contentType,
           (contentType.conforms(to: .plainText)
            || contentType.conforms(to: .json)
            || contentType.conforms(to: .yaml)) {
            return .plainText
        }

        // Extensionless or unrecognized-UTI files: accept if small readable non-binary text
        if ext.isEmpty || ext == "txt" {
            if let fh = try? FileHandle(forReadingFrom: normalized) {
                defer { try? fh.close() }
                if let sample = try? fh.read(upToCount: 4096), !sample.isEmpty, !TextEncodingHelper.looksLikeBinary(sample) {
                    return .plainText
                }
            }
        }

        return nil
    }

    static func isSupportedFileURL(_ url: URL) -> Bool {
        classifyFileURL(url) != nil
    }

    static func loadSnippet(_ rawText: String, title: String? = nil) throws -> LoadedDocument {
        let trimmed = rawText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            throw DocumentLoadError.emptyDocument("Selection")
        }
        let doc = TextSegmenter.segment(trimmed)
        guard !doc.segments.isEmpty else {
            throw DocumentLoadError.emptyDocument("Selection")
        }
        let derivedTitle = title?.trimmingCharacters(in: .whitespacesAndNewlines)
        let finalTitle = (derivedTitle?.isEmpty == false)
            ? derivedTitle!
            : deriveSnippetTitle(from: doc.displayText)
        return .single(
            kind: .snippet,
            title: finalTitle,
            author: nil,
            fileURL: nil,
            contentHash: doc.contentHash,
            document: doc,
            toc: []
        )
    }

    static func loadFile(at rawURL: URL) throws -> LoadedDocument {
        guard let url = normalizeFileURL(rawURL) else {
            throw DocumentLoadError.fileNotFound(rawURL.path)
        }
        guard FileManager.default.fileExists(atPath: url.path) else {
            throw DocumentLoadError.fileNotFound(url.path)
        }
        guard let kind = classifyFileURL(url) else {
            throw DocumentLoadError.unsupportedFileType(url.lastPathComponent)
        }

        switch kind {
        case .epub:
            let book = try EPUBParser.open(url: url)
            let hash = computeEPUBFingerprint(book: book, fileURL: url)
            return .epub(book: book, fileURL: url, contentHash: hash)

        case .markdown, .plainText:
            let attrs = try FileManager.default.attributesOfItem(atPath: url.path)
            let fileSize = (attrs[.size] as? NSNumber)?.intValue ?? 0
            if fileSize > maxPlainTextBytes {
                throw DocumentLoadError.fileTooLarge(url.lastPathComponent, maxPlainTextBytes / (1024 * 1024))
            }
            // Sniff leading bytes before reading the whole file so huge binary files reject in <1ms.
            if let fh = try? FileHandle(forReadingFrom: url) {
                defer { try? fh.close() }
                if let sample = try? fh.read(upToCount: 8192), TextEncodingHelper.looksLikeBinary(sample) {
                    throw DocumentLoadError.binaryFileNotSupported(url.lastPathComponent)
                }
            }

            let fallbackTitle = url.deletingPathExtension().lastPathComponent

            // Large or multi-chapter plain-text files use lazy paged loading (matching EPUB performance).
            if kind == .plainText, let pagedBook = try PagedTextBook.openIfMultiSection(url: url, title: fallbackTitle) {
                let hash = computeFastFileFingerprint(fileURL: url, fileSize: UInt64(max(0, fileSize)))
                return .pagedText(book: pagedBook, fileURL: url, contentHash: hash)
            }

            let data = try Data(contentsOf: url)
            if TextEncodingHelper.looksLikeBinary(data) {
                throw DocumentLoadError.binaryFileNotSupported(url.lastPathComponent)
            }
            let decoded = TextEncodingHelper.decodeToUTF8(data)
            let contentHash = TextSegmenter.sha256Hex(decoded)

            if kind == .markdown {
                let parsed = MarkdownParser.parse(decoded)
                let doc = TextSegmenter.segment(blocks: parsed.blocks, contentHash: contentHash)
                guard !doc.segments.isEmpty else {
                    throw DocumentLoadError.emptyDocument(url.lastPathComponent)
                }
                return .single(
                    kind: .markdown,
                    title: parsed.title ?? fallbackTitle,
                    author: nil,
                    fileURL: url,
                    contentHash: contentHash,
                    document: doc,
                    toc: parsed.toc
                )
            } else {
                let doc = TextSegmenter.segmentPlainText(decoded, contentHash: contentHash)
                guard !doc.segments.isEmpty else {
                    throw DocumentLoadError.emptyDocument(url.lastPathComponent)
                }
                return .single(
                    kind: .plainText,
                    title: fallbackTitle,
                    author: nil,
                    fileURL: url,
                    contentHash: contentHash,
                    document: doc,
                    toc: []
                )
            }

        case .snippet:
            throw DocumentLoadError.unsupportedFileType(url.lastPathComponent)
        }
    }

    static func deriveSnippetTitle(from displayText: String) -> String {
        let firstLine = displayText
            .components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .first(where: { !$0.isEmpty }) ?? "Snippet"
        if firstLine.count <= 36 {
            return firstLine
        }
        return String(firstLine.prefix(35)) + "…"
    }

    /// Fast, deterministic fingerprint for large text files (hashes head 64KB + tail 64KB + file size).
    private static func computeFastFileFingerprint(fileURL: URL, fileSize: UInt64) -> String {
        var hasher = SHA256()
        if let fh = try? FileHandle(forReadingFrom: fileURL) {
            defer { try? fh.close() }
            if let head = try? fh.read(upToCount: 65536) {
                hasher.update(data: head)
            }
            if fileSize > 65536 {
                try? fh.seek(toOffset: fileSize - 65536)
                if let tail = try? fh.read(upToCount: 65536) {
                    hasher.update(data: tail)
                }
            }
        }
        var le = fileSize.littleEndian
        withUnsafeBytes(of: &le) { hasher.update(bufferPointer: $0) }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }

    /// Fast, deterministic fingerprint for an EPUB (hashes OPF + metadata + file size, avoiding hashing 50MB of images).
    private static func computeEPUBFingerprint(book: EPUBBook, fileURL: URL) -> String {
        var hasher = SHA256()
        if let opfData = try? book.container.readEntry(at: book.opfPath) {
            hasher.update(data: opfData)
        }
        hasher.update(data: Data(book.title.utf8))
        if let attrs = try? FileManager.default.attributesOfItem(atPath: fileURL.path),
           let size = (attrs[.size] as? NSNumber)?.uint64Value {
            var le = size.littleEndian
            withUnsafeBytes(of: &le) { hasher.update(bufferPointer: $0) }
        }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }
}
