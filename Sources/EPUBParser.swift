import Foundation
import libxml2

enum EPUBError: Error, LocalizedError, Sendable {
    case missingContainerXML
    case missingRootfile
    case missingOPF(String)
    case emptySpine
    case chapterOutOfRange(Int)

    var errorDescription: String? {
        switch self {
        case .missingContainerXML: return "EPUB is missing META-INF/container.xml"
        case .missingRootfile: return "EPUB container.xml has no rootfile entry"
        case .missingOPF(let path): return "EPUB OPF package not found: \(path)"
        case .emptySpine: return "EPUB contains no readable chapters"
        case .chapterOutOfRange(let idx): return "Chapter index out of range: \(idx)"
        }
    }
}

struct TOCEntry: Equatable, Sendable {
    let title: String
    let chapterIndex: Int
    let anchor: String?
    let level: Int
}

struct EPUBChapterRef: Equatable, Sendable {
    let index: Int
    let href: String
    let title: String?
}

struct EPUBBook: Sendable {
    let title: String
    let author: String?
    let language: String?
    let spine: [EPUBChapterRef]
    let toc: [TOCEntry]
    /// Optional standard EPUB start-of-body chapter (from OPF `<guide type="text">` or EPUB 3 `landmarks` `bodymatter`).
    let startChapterIndex: Int?
    let container: any EPUBContainer
    let opfPath: String

    /// Rebinds this book's lazy container to another identical copy on disk (e.g. ReadPop's managed Library copy)
    /// without re-parsing OPF/TOC metadata or interrupting playback.
    func rebound(to url: URL) throws -> EPUBBook {
        var isDir: ObjCBool = false
        let resolved = url.standardizedFileURL
        guard FileManager.default.fileExists(atPath: resolved.path, isDirectory: &isDir) else {
            throw ZipError.unreadableFile(resolved.path)
        }
        let newContainer: any EPUBContainer = isDir.boolValue
            ? try DirectoryEPUBContainer(directoryURL: resolved)
            : try ZipArchive(fileURL: resolved)
        return EPUBBook(
            title: title,
            author: author,
            language: language,
            spine: spine,
            toc: toc,
            startChapterIndex: startChapterIndex,
            container: newContainer,
            opfPath: opfPath
        )
    }
}

enum EPUBParser {
    static func open(url: URL) throws -> EPUBBook {
        var isDir: ObjCBool = false
        let resolved = url.standardizedFileURL
        guard FileManager.default.fileExists(atPath: resolved.path, isDirectory: &isDir) else {
            throw ZipError.unreadableFile(resolved.path)
        }

        let container: any EPUBContainer = isDir.boolValue
            ? try DirectoryEPUBContainer(directoryURL: resolved)
            : try ZipArchive(fileURL: resolved)

        return try open(container: container, fallbackTitle: resolved.deletingPathExtension().lastPathComponent)
    }

    static func open(container: any EPUBContainer, fallbackTitle: String) throws -> EPUBBook {
        guard container.containsEntry(at: "META-INF/container.xml") else {
            throw EPUBError.missingContainerXML
        }
        let containerData = try container.readEntry(at: "META-INF/container.xml")
        guard let opfRawPath = ContainerXMLDelegate.parseRootfilePath(data: containerData) else {
            throw EPUBError.missingRootfile
        }
        let opfPath = ZipPathNormalizer.normalize(opfRawPath)
        guard container.containsEntry(at: opfPath) else {
            throw EPUBError.missingOPF(opfPath)
        }
        let opfData = try container.readEntry(at: opfPath)
        let opf = OPFXMLDelegate.parse(data: opfData)

        let title = opf.title?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty ?? fallbackTitle
        let author = opf.author?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty
        let language = opf.language?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty

        // Build Spine: prefer linear items; fall back to all spine items if none are marked linear.
        let linearRefs = opf.spineItemRefs.filter { $0.isLinear }
        let effectiveRefs = linearRefs.isEmpty ? opf.spineItemRefs : linearRefs

        var spineHrefs: [String] = []
        var hrefToSpineIndex: [String: Int] = [:]
        for ref in effectiveRefs {
            guard let item = opf.manifest[ref.idref] else { continue }
            let resolvedHref = ZipPathNormalizer.resolve(href: item.href, relativeTo: opfPath)
            guard container.containsEntry(at: resolvedHref) else { continue }
            let idx = spineHrefs.count
            spineHrefs.append(resolvedHref)
            hrefToSpineIndex[resolvedHref.lowercased()] = idx
            if let decoded = resolvedHref.removingPercentEncoding?.lowercased() {
                hrefToSpineIndex[decoded] = idx
            }
        }
        guard !spineHrefs.isEmpty else {
            throw EPUBError.emptySpine
        }

        // Parse TOC & EPUB 3 landmarks (bodymatter): EPUB 3 Nav first, then EPUB 2 NCX.
        var toc: [TOCEntry] = []
        var startChapterIndex: Int?
        if let navItem = opf.manifest.values.first(where: { $0.properties.contains("nav") }) {
            let navPath = ZipPathNormalizer.resolve(href: navItem.href, relativeTo: opfPath)
            if let navData = try? container.readEntry(at: navPath) {
                toc = parseEPUB3Nav(data: navData, navPath: navPath, hrefToSpineIndex: hrefToSpineIndex)
                startChapterIndex = parseEPUB3Bodymatter(data: navData, navPath: navPath, hrefToSpineIndex: hrefToSpineIndex)
            }
        }
        if startChapterIndex == nil, let guideHref = opf.guideTextHref,
           let target = resolveHrefTarget(href: guideHref, basePath: opfPath, map: hrefToSpineIndex) {
            startChapterIndex = target.chapterIndex
        }
        if toc.isEmpty {
            let ncxItem = opf.spineTocID.flatMap { opf.manifest[$0] }
                ?? opf.manifest.values.first(where: { $0.mediaType == "application/x-dtbncx+xml" || $0.href.lowercased().hasSuffix(".ncx") })
            if let ncxItem {
                let ncxPath = ZipPathNormalizer.resolve(href: ncxItem.href, relativeTo: opfPath)
                if let ncxData = try? container.readEntry(at: ncxPath) {
                    toc = NCXXMLDelegate.parse(data: ncxData, ncxPath: ncxPath, hrefToSpineIndex: hrefToSpineIndex)
                }
            }
        }

        // Map first TOC title per spine chapter for display convenience.
        var spineTitles: [Int: String] = [:]
        for entry in toc where spineTitles[entry.chapterIndex] == nil {
            spineTitles[entry.chapterIndex] = entry.title
        }

        let spine: [EPUBChapterRef] = spineHrefs.enumerated().map { idx, href in
            EPUBChapterRef(index: idx, href: href, title: spineTitles[idx])
        }

        if toc.isEmpty {
            toc = spine.map { ref in
                TOCEntry(
                    title: ref.title ?? "\(ref.index + 1)",
                    chapterIndex: ref.index,
                    anchor: nil,
                    level: 0
                )
            }
        }

        return EPUBBook(
            title: title,
            author: author,
            language: language,
            spine: spine,
            toc: toc,
            startChapterIndex: startChapterIndex,
            container: container,
            opfPath: opfPath
        )
    }

    static func parseChapter(book: EPUBBook, at chapterIndex: Int) throws -> SegmentedDocument {
        guard chapterIndex >= 0, chapterIndex < book.spine.count else {
            throw EPUBError.chapterOutOfRange(chapterIndex)
        }
        let href = book.spine[chapterIndex].href
        let rawData = try book.container.readEntry(at: href)
        let blocks = parseHTMLToBlocks(data: rawData)
        return TextSegmenter.segment(blocks: blocks)
    }

    /// Parse raw HTML/XHTML bytes into structured `StyledBlock`s using system `libxml2`.
    static func parseHTMLToBlocks(data: Data) -> [StyledBlock] {
        let utf8String = TextEncodingHelper.decodeToUTF8(data)
        let utf8Data = Data(utf8String.utf8)
        guard !utf8Data.isEmpty else { return [] }

        let options = Int32(
            HTML_PARSE_RECOVER.rawValue
            | HTML_PARSE_NOERROR.rawValue
            | HTML_PARSE_NOWARNING.rawValue
            | HTML_PARSE_NONET.rawValue
        )
        let doc: htmlDocPtr? = utf8Data.withUnsafeBytes { buf in
            guard let base = buf.bindMemory(to: CChar.self).baseAddress else { return nil }
            return htmlReadMemory(base, Int32(utf8Data.count), nil, "UTF-8", options)
        }
        guard let doc else { return [] }
        defer { xmlFreeDoc(doc) }

        guard let root = xmlDocGetRootElement(doc) else { return [] }
        let body = findFirstElement(named: "body", in: root) ?? root

        var extractor = HTMLBlockExtractor()
        extractor.walkChildren(of: body)
        extractor.flushCurrentBlock()
        return extractor.blocks
    }

    // MARK: - EPUB 3 Nav Parser (libxml2)

    private static func parseEPUB3Nav(
        data: Data,
        navPath: String,
        hrefToSpineIndex: [String: Int]
    ) -> [TOCEntry] {
        let utf8String = TextEncodingHelper.decodeToUTF8(data)
        let utf8Data = Data(utf8String.utf8)
        guard !utf8Data.isEmpty else { return [] }

        let options = Int32(
            HTML_PARSE_RECOVER.rawValue
            | HTML_PARSE_NOERROR.rawValue
            | HTML_PARSE_NOWARNING.rawValue
            | HTML_PARSE_NONET.rawValue
        )
        let doc: htmlDocPtr? = utf8Data.withUnsafeBytes { buf in
            guard let base = buf.bindMemory(to: CChar.self).baseAddress else { return nil }
            return htmlReadMemory(base, Int32(utf8Data.count), nil, "UTF-8", options)
        }
        guard let doc, let root = xmlDocGetRootElement(doc) else { return [] }
        defer { xmlFreeDoc(doc) }

        let tocNav = findTocNavElement(in: root) ?? findFirstElement(named: "nav", in: root)
        guard let tocNav else { return [] }

        var entries: [TOCEntry] = []
        collectNavListItems(
            node: tocNav.pointee.children,
            level: 0,
            navPath: navPath,
            hrefToSpineIndex: hrefToSpineIndex,
            into: &entries
        )
        return entries
    }

    private static func parseEPUB3Bodymatter(
        data: Data,
        navPath: String,
        hrefToSpineIndex: [String: Int]
    ) -> Int? {
        let utf8String = TextEncodingHelper.decodeToUTF8(data)
        let utf8Data = Data(utf8String.utf8)
        guard !utf8Data.isEmpty else { return nil }
        let options = Int32(
            HTML_PARSE_RECOVER.rawValue
            | HTML_PARSE_NOERROR.rawValue
            | HTML_PARSE_NOWARNING.rawValue
            | HTML_PARSE_NONET.rawValue
        )
        let doc: htmlDocPtr? = utf8Data.withUnsafeBytes { buf in
            guard let base = buf.bindMemory(to: CChar.self).baseAddress else { return nil }
            return htmlReadMemory(base, Int32(utf8Data.count), nil, "UTF-8", options)
        }
        guard let doc, let root = xmlDocGetRootElement(doc) else { return nil }
        defer { xmlFreeDoc(doc) }

        guard let landmarks = findNavWithType("landmarks", in: root),
              let bodyHref = findAnchorHref(withEpubType: "bodymatter", in: landmarks.pointee.children),
              let resolved = resolveHrefTarget(href: bodyHref, basePath: navPath, map: hrefToSpineIndex) else {
            return nil
        }
        return resolved.chapterIndex
    }

    private static func findNavWithType(_ expected: String, in node: xmlNodePtr?) -> xmlNodePtr? {
        var cur = node
        while let n = cur {
            if n.pointee.type == XML_ELEMENT_NODE, let namePtr = n.pointee.name,
               String(cString: namePtr).lowercased() == "nav",
               let epubType = xmlAttribute(n, matchingLocalName: "type")?.lowercased(),
               epubType.split(whereSeparator: { $0.isWhitespace }).contains(Substring(expected)) {
                return n
            }
            if let found = findNavWithType(expected, in: n.pointee.children) {
                return found
            }
            cur = n.pointee.next
        }
        return nil
    }

    private static func findAnchorHref(withEpubType expected: String, in node: xmlNodePtr?) -> String? {
        var cur = node
        while let n = cur {
            if n.pointee.type == XML_ELEMENT_NODE, let namePtr = n.pointee.name,
               String(cString: namePtr).lowercased() == "a",
               let epubType = xmlAttribute(n, matchingLocalName: "type")?.lowercased(),
               epubType.split(whereSeparator: { $0.isWhitespace }).contains(Substring(expected)),
               let href = xmlAttribute(n, matchingLocalName: "href") {
                return href
            }
            if let found = findAnchorHref(withEpubType: expected, in: n.pointee.children) {
                return found
            }
            cur = n.pointee.next
        }
        return nil
    }

    private static func findTocNavElement(in node: xmlNodePtr?) -> xmlNodePtr? {
        var cur = node
        while let n = cur {
            if n.pointee.type == XML_ELEMENT_NODE, let namePtr = n.pointee.name {
                let tag = String(cString: namePtr).lowercased()
                if tag == "nav" {
                    if let epubType = xmlAttribute(n, matchingLocalName: "type")?.lowercased(),
                       epubType.split(whereSeparator: { $0.isWhitespace }).contains("toc") {
                        return n
                    }
                    if let role = xmlAttribute(n, matchingLocalName: "role")?.lowercased(),
                       role == "doc-toc" {
                        return n
                    }
                }
            }
            if let found = findTocNavElement(in: n.pointee.children) {
                return found
            }
            cur = n.pointee.next
        }
        return nil
    }

    private static func collectNavListItems(
        node: xmlNodePtr?,
        level: Int,
        navPath: String,
        hrefToSpineIndex: [String: Int],
        into out: inout [TOCEntry]
    ) {
        var cur = node
        while let n = cur {
            if n.pointee.type == XML_ELEMENT_NODE, let namePtr = n.pointee.name {
                let tag = String(cString: namePtr).lowercased()
                if tag == "li" {
                    // Direct child <a> for this list item, plus any nested <ol>/<ul>
                    var child = n.pointee.children
                    var addedHere = false
                    while let c = child {
                        if c.pointee.type == XML_ELEMENT_NODE, let cName = c.pointee.name {
                            let cTag = String(cString: cName).lowercased()
                            if cTag == "a" && !addedHere {
                                if let href = xmlAttribute(c, matchingLocalName: "href") {
                                    let rawLabel = collectPlainText(from: c.pointee.children)
                                    let label = normalizeDecorativeSpaces(rawLabel)
                                    if !label.isEmpty,
                                       let resolved = resolveHrefTarget(href: href, basePath: navPath, map: hrefToSpineIndex) {
                                        out.append(TOCEntry(
                                            title: label,
                                            chapterIndex: resolved.chapterIndex,
                                            anchor: resolved.anchor,
                                            level: level
                                        ))
                                        addedHere = true
                                    }
                                }
                            } else if cTag == "ol" || cTag == "ul" {
                                collectNavListItems(
                                    node: c.pointee.children,
                                    level: level + 1,
                                    navPath: navPath,
                                    hrefToSpineIndex: hrefToSpineIndex,
                                    into: &out
                                )
                            }
                        }
                        child = c.pointee.next
                    }
                } else if tag == "ol" || tag == "ul" {
                    collectNavListItems(
                        node: n.pointee.children,
                        level: level,
                        navPath: navPath,
                        hrefToSpineIndex: hrefToSpineIndex,
                        into: &out
                    )
                }
            }
            cur = n.pointee.next
        }
    }
}

// MARK: - HTML Block Extractor (libxml2, zero xmlFree for Swift 6 safety)

private struct HTMLBlockExtractor {
    private static let skipTags: Set<String> = [
        "head", "title", "script", "style", "noscript", "rt", "rp", "svg", "math", "template"
    ]
    private static let blockContainerTags: Set<String> = [
        "p", "div", "section", "article", "main", "aside", "header", "footer", "figure", "figcaption",
        "h1", "h2", "h3", "h4", "h5", "h6", "blockquote", "li", "pre", "tr", "dt", "dd"
    ]

    var blocks: [StyledBlock] = []

    private var currentKind: BlockKind = .paragraph
    private var currentText = ""
    private var currentSpans: [InlineStyleSpan] = []
    private var pendingAnchors: [String] = []
    private var currentAnchors: [String] = []

    private var boldDepth = 0
    private var italicDepth = 0
    private var codeDepth = 0
    private var inPre = false
    private var inBlockquoteDepth = 0
    private var orderedListStack: [Int?] = [] // nil for <ul>, counter for <ol>

    mutating func walkChildren(of node: xmlNodePtr) {
        var cur = node.pointee.children
        while let n = cur {
            walkNode(n)
            cur = n.pointee.next
        }
    }

    private mutating func walkNode(_ node: xmlNodePtr) {
        let type = node.pointee.type
        if type == XML_TEXT_NODE || type == XML_CDATA_SECTION_NODE {
            if let content = node.pointee.content {
                appendText(String(cString: content))
            }
            return
        }
        guard type == XML_ELEMENT_NODE, let namePtr = node.pointee.name else { return }
        let tag = String(cString: namePtr).lowercased()

        if Self.skipTags.contains(tag) {
            return
        }
        // Standard W3C EPUB 3.3 / DPUB-ARIA / HTML5 compliance:
        // skip hidden elements, inline display:none/visibility:hidden, print pagebreaks,
        // running page headers/footers, and EPUB 3 popup footnote asides.
        if xmlAttribute(node, matchingLocalName: "hidden") != nil
            || xmlAttribute(node, matchingLocalName: "aria-hidden")?.lowercased() == "true" {
            return
        }
        if let style = xmlAttribute(node, matchingLocalName: "style"),
           isInlineHiddenStyle(style) {
            return
        }
        let epubTypes: Set<String> = Set(
            (xmlAttribute(node, matchingLocalName: "type") ?? "")
                .lowercased()
                .split(whereSeparator: { $0.isWhitespace })
                .map(String.init)
        )
        if !epubTypes.isDisjoint(with: ["pagebreak", "pageheader", "pagefooter"]) {
            return
        }
        if tag == "aside", !epubTypes.isDisjoint(with: ["footnote", "rearnote", "endnote"]) {
            return
        }
        if let role = xmlAttribute(node, matchingLocalName: "role")?.lowercased(),
           ["doc-pagebreak", "doc-pageheader", "doc-pagefooter"].contains(role) {
            return
        }

        if let id = xmlAttribute(node, matchingLocalName: "id")?.trimmingCharacters(in: .whitespacesAndNewlines),
           !id.isEmpty {
            recordAnchor(id)
        } else if tag == "a",
                  let name = xmlAttribute(node, matchingLocalName: "name")?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !name.isEmpty {
            recordAnchor(name)
        }

        switch tag {
        case "br":
            if inPre {
                appendText("\n")
            } else if case .heading = currentKind {
                // Keep multi-line chapter headings (e.g. "第一章<br/>绯红") as a single clean heading.
                if !currentText.isEmpty && !currentText.hasSuffix(" ") {
                    appendText(" ")
                }
            } else {
                // Split Calibre-style prose paragraphs on <br/>, but keep tiny decorative fragments
                // like "小<br/>丑" joined cleanly on one line instead of stacking single characters.
                let trimmedSoFar = currentText.trimmingCharacters(in: .whitespacesAndNewlines)
                let endsWithSentencePunct = trimmedSoFar.last.map { "。！？!?…；.:：”」』".contains($0) } ?? false
                if trimmedSoFar.count <= 4 && !endsWithSentencePunct {
                    if let last = trimmedSoFar.last, !isCJKChar(last) {
                        appendText(" ")
                    }
                } else {
                    flushCurrentBlock(preserveKind: true)
                }
            }
            return

        case "hr":
            flushCurrentBlock()
            return

        case "h1", "h2", "h3", "h4", "h5", "h6":
            flushCurrentBlock()
            let level = Int(tag.dropFirst()) ?? 1
            currentKind = .heading(level: max(1, min(6, level)))
            walkChildren(of: node)
            flushCurrentBlock()

        case "blockquote":
            flushCurrentBlock()
            inBlockquoteDepth += 1
            currentKind = .blockquote
            walkChildren(of: node)
            flushCurrentBlock()
            inBlockquoteDepth = max(0, inBlockquoteDepth - 1)

        case "pre":
            flushCurrentBlock()
            inPre = true
            currentKind = .codeBlock
            walkChildren(of: node)
            flushCurrentBlock()
            inPre = false

        case "ul":
            flushCurrentBlock()
            orderedListStack.append(nil)
            walkChildren(of: node)
            flushCurrentBlock()
            _ = orderedListStack.popLast()

        case "ol":
            flushCurrentBlock()
            orderedListStack.append(0)
            walkChildren(of: node)
            flushCurrentBlock()
            _ = orderedListStack.popLast()

        case "li":
            flushCurrentBlock()
            let prefix: String
            if let lastIdx = orderedListStack.indices.last, let counter = orderedListStack[lastIdx] {
                let nextVal = counter + 1
                orderedListStack[lastIdx] = nextVal
                prefix = "\(nextVal). "
            } else {
                prefix = "• "
            }
            currentKind = .listItem(prefix: prefix)
            walkChildren(of: node)
            flushCurrentBlock()

        case "p", "div", "section", "article", "main", "aside", "header", "footer",
             "figure", "figcaption", "tr", "dt", "dd":
            let hasNestedBlocks = containsDirectOrChildBlockElement(node)
            if !hasNestedBlocks {
                flushCurrentBlock()
                currentKind = inBlockquoteDepth > 0 ? .blockquote : .paragraph
                walkChildren(of: node)
                flushCurrentBlock()
            } else {
                flushCurrentBlock()
                walkChildren(of: node)
                flushCurrentBlock()
            }

        case "td", "th":
            if !currentText.isEmpty && !currentText.hasSuffix(" ") {
                appendText(", ")
            }
            walkChildren(of: node)

        case "strong", "b":
            boldDepth += 1
            walkChildren(of: node)
            boldDepth = max(0, boldDepth - 1)

        case "em", "i", "cite", "dfn":
            italicDepth += 1
            walkChildren(of: node)
            italicDepth = max(0, italicDepth - 1)

        case "code", "tt", "kbd", "samp":
            codeDepth += 1
            walkChildren(of: node)
            codeDepth = max(0, codeDepth - 1)

        default:
            walkChildren(of: node)
        }
    }

    private mutating func recordAnchor(_ anchor: String) {
        if currentText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            if !pendingAnchors.contains(anchor) {
                pendingAnchors.append(anchor)
            }
        } else if !currentAnchors.contains(anchor) {
            currentAnchors.append(anchor)
        }
    }

    private mutating func appendText(_ raw: String) {
        let normalized: String
        if inPre {
            normalized = raw
                .replacingOccurrences(of: "\r\n", with: "\n")
                .replacingOccurrences(of: "\r", with: "\n")
        } else {
            // Collapse HTML runs of ASCII whitespace/newlines into a single space while preserving CJK spacing cleanly.
            var collapsed = ""
            collapsed.reserveCapacity(raw.count)
            var lastWasSpace = currentText.last?.isWhitespace ?? true
            for scalar in raw.unicodeScalars {
                if scalar == "\u{2002}" || scalar == "\u{2003}" || scalar == "\u{3000}" {
                    // Decorative en-space / em-space / ideographic space (common in Chinese EPUB titles
                    // like "绯 红" or "小 丑"): omit between CJK characters, otherwise treat as single space.
                    if !lastWasSpace {
                        if let prevChar = (collapsed.last ?? currentText.last), isCJKChar(prevChar) {
                            // Keep CJK characters seamlessly joined
                        } else {
                            collapsed.append(" ")
                            lastWasSpace = true
                        }
                    }
                } else if scalar == "\u{00A0}" || CharacterSet.whitespacesAndNewlines.contains(scalar) {
                    if !lastWasSpace {
                        collapsed.append(" ")
                        lastWasSpace = true
                    }
                } else {
                    collapsed.unicodeScalars.append(scalar)
                    lastWasSpace = false
                }
            }
            normalized = collapsed
        }

        guard !normalized.isEmpty else { return }

        if currentText.isEmpty && !pendingAnchors.isEmpty {
            currentAnchors.append(contentsOf: pendingAnchors)
            pendingAnchors.removeAll()
        }

        let startUTF16 = currentText.utf16.count
        currentText.append(normalized)
        let lenUTF16 = normalized.utf16.count

        if !inPre, let style = activeInlineStyle(), lenUTF16 > 0 {
            let newRange = NSRange(location: startUTF16, length: lenUTF16)
            if let last = currentSpans.last,
               last.style == style,
               NSMaxRange(last.range) == newRange.location {
                currentSpans[currentSpans.count - 1] = InlineStyleSpan(
                    range: NSRange(location: last.range.location, length: last.range.length + lenUTF16),
                    style: style
                )
            } else {
                currentSpans.append(InlineStyleSpan(range: newRange, style: style))
            }
        }
    }

    private func activeInlineStyle() -> InlineStyleSpan.Style? {
        if codeDepth > 0 { return .code }
        if boldDepth > 0 && italicDepth > 0 { return .boldItalic }
        if boldDepth > 0 { return .bold }
        if italicDepth > 0 { return .italic }
        return nil
    }

    mutating func flushCurrentBlock(preserveKind: Bool = false) {
        let savedKind = currentKind
        let trimmed: String
        let leadTrimUTF16: Int
        if inPre {
            trimmed = currentText.trimmingCharacters(in: .newlines)
            leadTrimUTF16 = leadingTrimCount(original: currentText, trimmed: trimmed)
        } else {
            trimmed = currentText.trimmingCharacters(in: .whitespacesAndNewlines)
            leadTrimUTF16 = leadingTrimCount(original: currentText, trimmed: trimmed)
        }

        if !trimmed.isEmpty {
            let trimmedLen = trimmed.utf16.count
            var adjustedSpans: [InlineStyleSpan] = []
            for span in currentSpans {
                let shiftedStart = max(0, span.range.location - leadTrimUTF16)
                let shiftedEnd = min(trimmedLen, NSMaxRange(span.range) - leadTrimUTF16)
                if shiftedEnd > shiftedStart {
                    adjustedSpans.append(InlineStyleSpan(
                        range: NSRange(location: shiftedStart, length: shiftedEnd - shiftedStart),
                        style: span.style
                    ))
                }
            }
            var anchors = currentAnchors
            if !pendingAnchors.isEmpty {
                for a in pendingAnchors where !anchors.contains(a) {
                    anchors.append(a)
                }
                pendingAnchors.removeAll()
            }
            blocks.append(StyledBlock(
                kind: currentKind,
                text: trimmed,
                inlineSpans: adjustedSpans,
                anchors: anchors
            ))
            currentAnchors.removeAll()
        } else if !currentAnchors.isEmpty {
            // Preserve anchors from an empty wrapper element onto the next real text block.
            for a in currentAnchors where !pendingAnchors.contains(a) {
                pendingAnchors.append(a)
            }
            currentAnchors.removeAll()
        }

        currentText = ""
        currentSpans.removeAll()
        currentKind = preserveKind ? savedKind : (inBlockquoteDepth > 0 ? .blockquote : .paragraph)
    }

    private func leadingTrimCount(original: String, trimmed: String) -> Int {
        guard !trimmed.isEmpty, let range = original.range(of: trimmed) else { return 0 }
        return original.utf16.distance(from: original.startIndex, to: range.lowerBound)
    }

    private func containsDirectOrChildBlockElement(_ node: xmlNodePtr) -> Bool {
        var child = node.pointee.children
        while let c = child {
            if c.pointee.type == XML_ELEMENT_NODE, let namePtr = c.pointee.name {
                let tag = String(cString: namePtr).lowercased()
                if Self.blockContainerTags.contains(tag) || tag == "ul" || tag == "ol" {
                    return true
                }
            }
            child = c.pointee.next
        }
        return false
    }
}

// MARK: - libxml2 Helpers (zero xmlFree)

private func xmlAttribute(_ node: xmlNodePtr, matchingLocalName name: String) -> String? {
    var attr = node.pointee.properties
    while let a = attr {
        if let attrNamePtr = a.pointee.name {
            let attrName = String(cString: attrNamePtr).lowercased()
            if attrName == name || attrName.hasSuffix(":\(name)") {
                var value = ""
                var child = a.pointee.children
                while let c = child {
                    if let content = c.pointee.content {
                        value.append(String(cString: content))
                    }
                    child = c.pointee.next
                }
                return value
            }
        }
        attr = a.pointee.next
    }
    return nil
}

private func findFirstElement(named target: String, in node: xmlNodePtr?) -> xmlNodePtr? {
    var cur = node
    while let n = cur {
        if n.pointee.type == XML_ELEMENT_NODE, let namePtr = n.pointee.name {
            if String(cString: namePtr).lowercased() == target {
                return n
            }
        }
        if let found = findFirstElement(named: target, in: n.pointee.children) {
            return found
        }
        cur = n.pointee.next
    }
    return nil
}

private func collectPlainText(from node: xmlNodePtr?) -> String {
    var out = ""
    var cur = node
    while let n = cur {
        if n.pointee.type == XML_TEXT_NODE || n.pointee.type == XML_CDATA_SECTION_NODE,
           let content = n.pointee.content {
            out.append(String(cString: content))
        } else if n.pointee.type == XML_ELEMENT_NODE {
            out.append(collectPlainText(from: n.pointee.children))
        }
        cur = n.pointee.next
    }
    return out
}

private func resolveHrefTarget(
    href: String,
    basePath: String,
    map: [String: Int]
) -> (chapterIndex: Int, anchor: String?)? {
    let parts = href.split(separator: "#", maxSplits: 1, omittingEmptySubsequences: false)
    let rawFile = String(parts[0])
    let anchor = parts.count > 1 ? String(parts[1]).removingPercentEncoding ?? String(parts[1]) : nil
    let resolved = ZipPathNormalizer.resolve(href: rawFile, relativeTo: basePath)
    if let idx = map[resolved.lowercased()] {
        return (idx, anchor?.nilIfEmpty)
    }
    if let decoded = resolved.removingPercentEncoding?.lowercased(), let idx = map[decoded] {
        return (idx, anchor?.nilIfEmpty)
    }
    return nil
}

// MARK: - XMLParser Delegates for container.xml, OPF, and NCX

private final class ContainerXMLDelegate: NSObject, XMLParserDelegate {
    private var rootfilePath: String?

    static func parseRootfilePath(data: Data) -> String? {
        let delegate = ContainerXMLDelegate()
        let parser = XMLParser(data: data)
        parser.delegate = delegate
        parser.parse()
        return delegate.rootfilePath
    }

    func parser(
        _ parser: XMLParser,
        didStartElement elementName: String,
        namespaceURI: String?,
        qualifiedName qName: String?,
        attributes attributeDict: [String: String] = [:]
    ) {
        let local = elementName.split(separator: ":").last.map(String.init)?.lowercased() ?? elementName.lowercased()
        if local == "rootfile", rootfilePath == nil, let path = attributeDict["full-path"], !path.isEmpty {
            rootfilePath = path
        }
    }
}

private final class OPFXMLDelegate: NSObject, XMLParserDelegate {
    struct ManifestItem {
        let id: String
        let href: String
        let mediaType: String
        let properties: Set<String>
    }

    struct SpineItemRef {
        let idref: String
        let isLinear: Bool
    }

    struct ParsedOPF {
        var title: String?
        var author: String?
        var language: String?
        var manifest: [String: ManifestItem] = [:]
        var spineItemRefs: [SpineItemRef] = []
        var spineTocID: String?
        var guideTextHref: String?
    }

    private var result = ParsedOPF()
    private var currentElement = ""
    private var textBuffer = ""

    static func parse(data: Data) -> ParsedOPF {
        let delegate = OPFXMLDelegate()
        let parser = XMLParser(data: data)
        parser.delegate = delegate
        parser.parse()
        return delegate.result
    }

    func parser(
        _ parser: XMLParser,
        didStartElement elementName: String,
        namespaceURI: String?,
        qualifiedName qName: String?,
        attributes attributeDict: [String: String] = [:]
    ) {
        let local = elementName.split(separator: ":").last.map(String.init)?.lowercased() ?? elementName.lowercased()
        currentElement = local
        textBuffer = ""

        switch local {
        case "item":
            if let id = attributeDict["id"], let href = attributeDict["href"] {
                let mediaType = attributeDict["media-type"] ?? ""
                let props = Set((attributeDict["properties"] ?? "").split(whereSeparator: { $0.isWhitespace }).map(String.init))
                result.manifest[id] = ManifestItem(id: id, href: href, mediaType: mediaType, properties: props)
            }
        case "spine":
            if let tocID = attributeDict["toc"], !tocID.isEmpty {
                result.spineTocID = tocID
            }
        case "itemref":
            if let idref = attributeDict["idref"], !idref.isEmpty {
                let isLinear = attributeDict["linear"]?.lowercased() != "no"
                result.spineItemRefs.append(SpineItemRef(idref: idref, isLinear: isLinear))
            }
        case "reference":
            if result.guideTextHref == nil,
               attributeDict["type"]?.lowercased() == "text",
               let href = attributeDict["href"], !href.isEmpty {
                result.guideTextHref = href
            }
        default:
            break
        }
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) {
        if currentElement == "title" || currentElement == "creator" || currentElement == "language" {
            textBuffer.append(string)
        }
    }

    func parser(
        _ parser: XMLParser,
        didEndElement elementName: String,
        namespaceURI: String?,
        qualifiedName qName: String?
    ) {
        let local = elementName.split(separator: ":").last.map(String.init)?.lowercased() ?? elementName.lowercased()
        let cleaned = textBuffer.trimmingCharacters(in: .whitespacesAndNewlines)
        if !cleaned.isEmpty {
            switch local {
            case "title":
                if result.title == nil { result.title = cleaned }
            case "creator":
                if result.author == nil { result.author = cleaned }
            case "language":
                if result.language == nil { result.language = cleaned }
            default:
                break
            }
        }
        currentElement = ""
        textBuffer = ""
    }
}

private final class NCXXMLDelegate: NSObject, XMLParserDelegate {
    private struct NavFrame {
        let level: Int
        var title: String = ""
        var src: String?
        var emitted: Bool = false
    }

    private let ncxPath: String
    private let hrefToSpineIndex: [String: Int]
    private var stack: [NavFrame] = []
    private var entries: [TOCEntry] = []
    private var inNavLabelText = false
    private var textBuffer = ""

    private init(ncxPath: String, hrefToSpineIndex: [String: Int]) {
        self.ncxPath = ncxPath
        self.hrefToSpineIndex = hrefToSpineIndex
    }

    static func parse(data: Data, ncxPath: String, hrefToSpineIndex: [String: Int]) -> [TOCEntry] {
        let delegate = NCXXMLDelegate(ncxPath: ncxPath, hrefToSpineIndex: hrefToSpineIndex)
        let parser = XMLParser(data: data)
        parser.delegate = delegate
        parser.parse()
        return delegate.entries
    }

    func parser(
        _ parser: XMLParser,
        didStartElement elementName: String,
        namespaceURI: String?,
        qualifiedName qName: String?,
        attributes attributeDict: [String: String] = [:]
    ) {
        let local = elementName.split(separator: ":").last.map(String.init)?.lowercased() ?? elementName.lowercased()
        switch local {
        case "navpoint":
            // Emit parent navPoint before descending into child navPoints so tree order is preserved.
            if let lastIdx = stack.indices.last, !stack[lastIdx].emitted {
                emitFrame(at: lastIdx)
            }
            stack.append(NavFrame(level: stack.count))
        case "text":
            if !stack.isEmpty {
                inNavLabelText = true
                textBuffer = ""
            }
        case "content":
            if let lastIdx = stack.indices.last, let src = attributeDict["src"] {
                stack[lastIdx].src = src
            }
        default:
            break
        }
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) {
        if inNavLabelText {
            textBuffer.append(string)
        }
    }

    func parser(
        _ parser: XMLParser,
        didEndElement elementName: String,
        namespaceURI: String?,
        qualifiedName qName: String?
    ) {
        let local = elementName.split(separator: ":").last.map(String.init)?.lowercased() ?? elementName.lowercased()
        switch local {
        case "text":
            if inNavLabelText, let lastIdx = stack.indices.last {
                let cleaned = normalizeDecorativeSpaces(textBuffer)
                if stack[lastIdx].title.isEmpty {
                    stack[lastIdx].title = cleaned
                }
            }
            inNavLabelText = false
            textBuffer = ""
        case "navpoint":
            if let lastIdx = stack.indices.last {
                if !stack[lastIdx].emitted {
                    emitFrame(at: lastIdx)
                }
                stack.removeLast()
            }
        default:
            break
        }
    }

    private func emitFrame(at index: Int) {
        stack[index].emitted = true
        let frame = stack[index]
        guard !frame.title.isEmpty, let src = frame.src,
              let resolved = resolveHrefTarget(href: src, basePath: ncxPath, map: hrefToSpineIndex) else {
            return
        }
        entries.append(TOCEntry(
            title: frame.title,
            chapterIndex: resolved.chapterIndex,
            anchor: resolved.anchor,
            level: frame.level
        ))
    }
}

private func isInlineHiddenStyle(_ rawStyle: String) -> Bool {
    let normalized = rawStyle
        .lowercased()
        .replacingOccurrences(of: " ", with: "")
        .replacingOccurrences(of: "\t", with: "")
        .replacingOccurrences(of: "\n", with: "")
    return normalized.contains("display:none") || normalized.contains("visibility:hidden")
}

private func isCJKChar(_ ch: Character) -> Bool {
    for scalar in ch.unicodeScalars {
        switch scalar.value {
        case 0x3400...0x4DBF, 0x4E00...0x9FFF, 0xF900...0xFAFF, 0x3040...0x30FF, 0xAC00...0xD7AF:
            return true
        default:
            continue
        }
    }
    return false
}

private func normalizeDecorativeSpaces(_ raw: String) -> String {
    var out = ""
    out.reserveCapacity(raw.count)
    var lastWasSpace = true
    for scalar in raw.unicodeScalars {
        if scalar == "\u{2002}" || scalar == "\u{2003}" || scalar == "\u{3000}" {
            if let prev = out.last, isCJKChar(prev) {
                continue
            }
            if !lastWasSpace {
                out.append(" ")
                lastWasSpace = true
            }
        } else if scalar == "\u{00A0}" || CharacterSet.whitespacesAndNewlines.contains(scalar) {
            if !lastWasSpace {
                out.append(" ")
                lastWasSpace = true
            }
        } else {
            out.unicodeScalars.append(scalar)
            lastWasSpace = false
        }
    }
    return out.trimmingCharacters(in: .whitespacesAndNewlines)
}

private extension String {
    var nilIfEmpty: String? {
        isEmpty ? nil : self
    }
}
