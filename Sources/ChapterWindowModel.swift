import Foundation

/// A single segment mapped to its exact UTF-16 range inside the combined continuous-scroll text storage.
struct WindowSegmentRef: Equatable, Sendable {
    let chapterIndex: Int
    let segmentIndex: Int
    let combinedRange: NSRange
}

/// One chapter currently mounted inside the sliding continuous-scroll window.
struct LoadedWindowChapter: Equatable, Sendable {
    let chapterIndex: Int
    let title: String
    let document: SegmentedDocument
    /// UTF-16 character offset where `document.displayText` begins inside the combined text storage.
    var baseUTF16Offset: Int

    var textUTF16Length: Int {
        (document.displayText as NSString).length
    }

    var endUTF16Offset: Int {
        baseUTF16Offset + textUTF16Length
    }
}

/// Pure, UI-independent sliding chapter window model (`[prev | current | next]`, capped at `maxChapters`).
/// Computes exact UTF-16 offsets, combined segment tables for O(log N) hit-testing, and exact trim ranges
/// so `NSTextView` can append/prepend chapters with zero visual scroll jump.
struct ChapterWindowModel: Equatable, Sendable {
    static let separator = "\n\n"
    static let separatorUTF16Length = 2
    static let maxWindowChapters = 5

    private(set) var chapters: [LoadedWindowChapter] = []
    private(set) var segments: [WindowSegmentRef] = []

    var isEmpty: Bool { chapters.isEmpty }
    var firstChapterIndex: Int? { chapters.first?.chapterIndex }
    var lastChapterIndex: Int? { chapters.last?.chapterIndex }

    var totalUTF16Length: Int {
        chapters.last?.endUTF16Offset ?? 0
    }

    func contains(chapterIndex: Int) -> Bool {
        chapters.contains(where: { $0.chapterIndex == chapterIndex })
    }

    func chapter(for chapterIndex: Int) -> LoadedWindowChapter? {
        chapters.first(where: { $0.chapterIndex == chapterIndex })
    }

    func combinedRange(chapterIndex: Int, segmentIndex: Int) -> NSRange? {
        guard let ch = chapter(for: chapterIndex),
              segmentIndex >= 0,
              segmentIndex < ch.document.segments.count else {
            return nil
        }
        let local = ch.document.segments[segmentIndex].displayRange
        return NSRange(location: ch.baseUTF16Offset + local.location, length: local.length)
    }

    /// Replaces the entire window with an ordered list of chapters.
    mutating func reset(with initial: [(chapterIndex: Int, title: String, document: SegmentedDocument)]) {
        chapters.removeAll(keepingCapacity: true)
        var offset = 0
        for (i, item) in initial.enumerated() {
            if i > 0 {
                offset += Self.separatorUTF16Length
            }
            let entry = LoadedWindowChapter(
                chapterIndex: item.chapterIndex,
                title: item.title,
                document: item.document,
                baseUTF16Offset: offset
            )
            chapters.append(entry)
            offset = entry.endUTF16Offset
        }
        rebuildSegments()
    }

    /// Appends a chapter strictly after the last loaded chapter.
    /// Returns the UTF-16 insertion offset where `separator + displayText` should be inserted.
    @discardableResult
    mutating func append(chapterIndex: Int, title: String, document: SegmentedDocument) -> (insertAt: Int, needsLeadingSeparator: Bool)? {
        guard !contains(chapterIndex: chapterIndex) else { return nil }
        let insertAt = totalUTF16Length
        let needsSep = !chapters.isEmpty
        let baseOffset = insertAt + (needsSep ? Self.separatorUTF16Length : 0)
        chapters.append(LoadedWindowChapter(
            chapterIndex: chapterIndex,
            title: title,
            document: document,
            baseUTF16Offset: baseOffset
        ))
        rebuildSegments()
        return (insertAt, needsSep)
    }

    /// Prepends a chapter strictly before the first loaded chapter.
    /// Returns the UTF-16 delta by which all previously mounted characters shifted forward.
    @discardableResult
    mutating func prepend(chapterIndex: Int, title: String, document: SegmentedDocument) -> (insertedUTF16Length: Int, needsTrailingSeparator: Bool)? {
        guard !contains(chapterIndex: chapterIndex) else { return nil }
        let needsSep = !chapters.isEmpty
        let textLen = (document.displayText as NSString).length
        let delta = textLen + (needsSep ? Self.separatorUTF16Length : 0)
        for i in chapters.indices {
            chapters[i].baseUTF16Offset += delta
        }
        chapters.insert(LoadedWindowChapter(
            chapterIndex: chapterIndex,
            title: title,
            document: document,
            baseUTF16Offset: 0
        ), at: 0)
        rebuildSegments()
        return (delta, needsSep)
    }

    /// Trims the leading chapter (and its trailing separator) when window exceeds `maxWindowChapters`.
    /// Returns the UTF-16 range `[0, removedLength)` to delete from `textStorage`.
    @discardableResult
    mutating func trimFirst(protectedChapterIndex: Int) -> NSRange? {
        guard chapters.count > Self.maxWindowChapters,
              let first = chapters.first,
              first.chapterIndex != protectedChapterIndex,
              chapters.count >= 2 else {
            return nil
        }
        let removeLen = chapters[1].baseUTF16Offset
        chapters.removeFirst()
        for i in chapters.indices {
            chapters[i].baseUTF16Offset -= removeLen
        }
        rebuildSegments()
        return NSRange(location: 0, length: removeLen)
    }

    /// Trims the trailing chapter (and its preceding separator) when window exceeds `maxWindowChapters`.
    /// Returns the UTF-16 range to delete from the end of `textStorage`.
    @discardableResult
    mutating func trimLast(protectedChapterIndex: Int) -> NSRange? {
        guard chapters.count > Self.maxWindowChapters,
              let last = chapters.last,
              last.chapterIndex != protectedChapterIndex,
              chapters.count >= 2 else {
            return nil
        }
        let prevEnd = chapters[chapters.count - 2].endUTF16Offset
        let totalLen = last.endUTF16Offset
        chapters.removeLast()
        rebuildSegments()
        return NSRange(location: prevEnd, length: totalLen - prevEnd)
    }

    /// O(log N) binary search for the exact segment covering `charIndex`.
    func segment(containing charIndex: Int) -> WindowSegmentRef? {
        var lo = 0
        var hi = segments.count - 1
        while lo <= hi {
            let mid = (lo + hi) >> 1
            let r = segments[mid].combinedRange
            if charIndex < r.location {
                hi = mid - 1
            } else if charIndex >= NSMaxRange(r) {
                lo = mid + 1
            } else {
                return segments[mid]
            }
        }
        return nil
    }

    /// O(log N) nearest segment lookup for clicks landing in whitespace/margins.
    func nearestSegment(to charIndex: Int) -> WindowSegmentRef? {
        guard !segments.isEmpty else { return nil }
        if let exact = segment(containing: charIndex) {
            return exact
        }
        var lo = 0
        var hi = segments.count - 1
        while lo < hi {
            let mid = (lo + hi) >> 1
            if segments[mid].combinedRange.location < charIndex {
                lo = mid + 1
            } else {
                hi = mid
            }
        }
        let candidates = [max(0, lo - 1), lo]
        var best = segments[candidates[0]]
        var bestDist = Int.max
        for idx in candidates {
            let seg = segments[idx]
            let r = seg.combinedRange
            let dist = charIndex < r.location ? (r.location - charIndex) : max(0, charIndex - NSMaxRange(r))
            if dist < bestDist {
                bestDist = dist
                best = seg
            }
        }
        return best
    }

    private mutating func rebuildSegments() {
        var all: [WindowSegmentRef] = []
        all.reserveCapacity(chapters.reduce(0) { $0 + $1.document.segments.count })
        for ch in chapters {
            let base = ch.baseUTF16Offset
            for seg in ch.document.segments {
                all.append(WindowSegmentRef(
                    chapterIndex: ch.chapterIndex,
                    segmentIndex: seg.index,
                    combinedRange: NSRange(location: base + seg.displayRange.location, length: seg.displayRange.length)
                ))
            }
        }
        segments = all
    }
}
