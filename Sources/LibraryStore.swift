import Foundation

struct LibraryItem: Codable, Equatable, Sendable, Identifiable {
    let id: UUID
    let kind: DocumentKind
    var title: String
    var author: String?
    /// Relative filename inside `files/` (for copied EPUB/MD/TXT) or `snippets/` (for text excerpts).
    var storedFileName: String?
    /// Original file path at the time of saving (informational / matching hint only; never required to read).
    var originalFilePath: String?
    var contentHash: String
    var chapterIndex: Int
    var totalChapters: Int
    var chapterTitle: String?
    var segmentIndex: Int
    var totalSegments: Int
    var segmentSnippet: String?
    var progress: Double
    let addedAt: Date
    var lastReadAt: Date
}

private struct LibraryEnvelope: Codable {
    var version: Int
    var items: [LibraryItem]
}

@MainActor
final class LibraryStore {
    static let maxManagedFileBytes = 200 * 1024 * 1024 // 200 MB safety ceiling for managed EPUB copies

    static var defaultDirectory: URL {
        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support", isDirectory: true)
        return appSupport.appendingPathComponent("ReadPop", isDirectory: true)
    }

    let baseDirectory: URL
    private let libraryURL: URL
    private let backupURL: URL
    private let filesDirectory: URL
    private let snippetsDirectory: URL

    private(set) var items: [LibraryItem] = []
    var onChange: (() -> Void)?

    init(baseDirectory: URL? = nil) {
        let dir = baseDirectory ?? Self.defaultDirectory
        self.baseDirectory = dir
        self.libraryURL = dir.appendingPathComponent("library.json")
        self.backupURL = dir.appendingPathComponent("library.json.bak")
        self.filesDirectory = dir.appendingPathComponent("files", isDirectory: true)
        self.snippetsDirectory = dir.appendingPathComponent("snippets", isDirectory: true)
        load()
    }

    // MARK: - Persistence

    func load() {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601

        if let loaded = decodeEnvelope(at: libraryURL, decoder: decoder) {
            items = sortedItems(loaded.items)
            return
        }
        if let backedUp = decodeEnvelope(at: backupURL, decoder: decoder) {
            items = sortedItems(backedUp.items)
            return
        }
        items = []
    }

    private func decodeEnvelope(at url: URL, decoder: JSONDecoder) -> LibraryEnvelope? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        return try? decoder.decode(LibraryEnvelope.self, from: data)
    }

    private func persist() {
        let fm = FileManager.default
        try? fm.createDirectory(at: baseDirectory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try? fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: baseDirectory.path)

        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        encoder.dateEncodingStrategy = .iso8601

        let envelope = LibraryEnvelope(version: 2, items: items)
        guard let data = try? encoder.encode(envelope) else { return }

        if fm.fileExists(atPath: libraryURL.path) {
            let tmpBak = baseDirectory.appendingPathComponent("library.json.bak.tmp")
            try? fm.removeItem(at: tmpBak)
            if (try? fm.copyItem(at: libraryURL, to: tmpBak)) != nil {
                try? fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: tmpBak.path)
                _ = try? fm.replaceItemAt(backupURL, withItemAt: tmpBak)
            }
        }

        let tmpURL = baseDirectory.appendingPathComponent("library.json.tmp.\(UUID().uuidString)")
        do {
            try data.write(to: tmpURL, options: .atomic)
            try? fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: tmpURL.path)
            if fm.fileExists(atPath: libraryURL.path) {
                _ = try fm.replaceItemAt(libraryURL, withItemAt: tmpURL)
            } else {
                try fm.moveItem(at: tmpURL, to: libraryURL)
            }
            try? fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: libraryURL.path)
        } catch {
            try? fm.removeItem(at: tmpURL)
        }
    }

    private func sortedItems(_ raw: [LibraryItem]) -> [LibraryItem] {
        raw.sorted { lhs, rhs in
            if lhs.lastReadAt != rhs.lastReadAt {
                return lhs.lastReadAt > rhs.lastReadAt
            }
            return lhs.addedAt > rhs.addedAt
        }
    }

    // MARK: - Queries

    func item(withID id: UUID) -> LibraryItem? {
        items.first(where: { $0.id == id })
    }

    func findItem(fileURL: URL?, contentHash: String) -> LibraryItem? {
        if let matchByHash = items.first(where: { $0.contentHash == contentHash }) {
            return matchByHash
        }
        if let targetPath = fileURL?.standardizedFileURL.path,
           let byStored = items.first(where: { managedFileURL(for: $0)?.path == targetPath }) {
            return byStored
        }
        return nil
    }

    func filteredItems(query: String) -> [LibraryItem] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return items }
        return items.filter { item in
            if item.title.localizedCaseInsensitiveContains(trimmed) { return true }
            if let author = item.author, author.localizedCaseInsensitiveContains(trimmed) { return true }
            if let chTitle = item.chapterTitle, chTitle.localizedCaseInsensitiveContains(trimmed) { return true }
            return false
        }
    }

    func managedFileURL(for item: LibraryItem) -> URL? {
        guard let name = item.storedFileName, !name.isEmpty else { return nil }
        let dir = item.kind == .snippet ? snippetsDirectory : filesDirectory
        return dir.appendingPathComponent(name).standardizedFileURL
    }

    func resolveReadableFileURL(for item: LibraryItem) -> URL? {
        guard item.kind != .snippet else { return nil }
        if let managed = managedFileURL(for: item), FileManager.default.fileExists(atPath: managed.path) {
            return managed
        }
        return nil
    }

    /// Moves a Library item's internal managed file out into a private session-scoped temporary location
    /// so an open Reader window can keep reading (and even re-bookmark on accidental click) after removal,
    /// without ever depending on external original files.
    func detachManagedFileToTemp(for item: LibraryItem) -> URL? {
        guard item.kind != .snippet,
              let managed = managedFileURL(for: item),
              FileManager.default.fileExists(atPath: managed.path) else {
            return nil
        }
        let fm = FileManager.default
        let tempDir = fm.temporaryDirectory.appendingPathComponent("ReadPopDetached", isDirectory: true)
        try? fm.createDirectory(at: tempDir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let ext = managed.pathExtension
        let name = ext.isEmpty ? UUID().uuidString : "\(UUID().uuidString).\(ext)"
        let dest = tempDir.appendingPathComponent(name)
        try? fm.removeItem(at: dest)
        do {
            try fm.moveItem(at: managed, to: dest)
            return dest.standardizedFileURL
        } catch {
            do {
                try fm.copyItem(at: managed, to: dest)
                return dest.standardizedFileURL
            } catch {
                try? fm.removeItem(at: dest)
                return nil
            }
        }
    }

    func loadSnippetText(for item: LibraryItem) -> String? {
        guard item.kind == .snippet, let url = managedFileURL(for: item) else { return nil }
        return try? String(contentsOf: url, encoding: .utf8)
    }

    // MARK: - Mutations

    /// Saves a self-contained copy of the document or snippet into ReadPop's Library storage.
    /// Deleting or moving the user's original file afterward never affects Library playback.
    @discardableResult
    func addItem(
        kind: DocumentKind,
        title: String,
        author: String?,
        fileURL: URL?,
        snippetText: String?,
        contentHash: String,
        chapterIndex: Int,
        totalChapters: Int,
        chapterTitle: String?,
        segmentIndex: Int,
        totalSegments: Int,
        segmentSnippet: String?,
        progress: Double
    ) -> LibraryItem {
        let now = Date()
        if let existing = findItem(fileURL: fileURL, contentHash: contentHash),
           let idx = items.firstIndex(where: { $0.id == existing.id }) {
            items[idx].title = title
            items[idx].author = author
            items[idx].contentHash = contentHash
            items[idx].chapterIndex = chapterIndex
            items[idx].totalChapters = max(1, totalChapters)
            items[idx].chapterTitle = chapterTitle
            items[idx].segmentIndex = segmentIndex
            items[idx].totalSegments = max(1, totalSegments)
            items[idx].segmentSnippet = segmentSnippet
            items[idx].progress = max(0, min(1, progress))
            items[idx].lastReadAt = now
            // Ensure managed copy exists if missing
            if items[idx].storedFileName == nil {
                if kind == .snippet, let text = snippetText {
                    items[idx].storedFileName = writeSnippetFile(id: existing.id, text: text)
                } else if let src = fileURL?.standardizedFileURL {
                    items[idx].storedFileName = copyManagedFile(id: existing.id, from: src)
                }
            }
            let updated = items[idx]
            items = sortedItems(items)
            persist()
            onChange?()
            return updated
        }

        let id = UUID()
        var storedFileName: String? = nil
        if kind == .snippet, let text = snippetText {
            storedFileName = writeSnippetFile(id: id, text: text)
        } else if let src = fileURL?.standardizedFileURL {
            storedFileName = copyManagedFile(id: id, from: src)
        }

        let item = LibraryItem(
            id: id,
            kind: kind,
            title: title,
            author: author,
            storedFileName: storedFileName,
            originalFilePath: fileURL?.standardizedFileURL.path,
            contentHash: contentHash,
            chapterIndex: chapterIndex,
            totalChapters: max(1, totalChapters),
            chapterTitle: chapterTitle,
            segmentIndex: segmentIndex,
            totalSegments: max(1, totalSegments),
            segmentSnippet: segmentSnippet,
            progress: max(0, min(1, progress)),
            addedAt: now,
            lastReadAt: now
        )
        items.insert(item, at: 0)
        items = sortedItems(items)
        persist()
        onChange?()
        return item
    }

    func updateProgress(
        id: UUID,
        chapterIndex: Int,
        totalChapters: Int,
        chapterTitle: String?,
        segmentIndex: Int,
        totalSegments: Int,
        segmentSnippet: String?,
        progress: Double
    ) {
        guard let idx = items.firstIndex(where: { $0.id == id }) else { return }
        items[idx].chapterIndex = chapterIndex
        items[idx].totalChapters = max(1, totalChapters)
        items[idx].chapterTitle = chapterTitle
        items[idx].segmentIndex = segmentIndex
        items[idx].totalSegments = max(1, totalSegments)
        items[idx].segmentSnippet = segmentSnippet
        items[idx].progress = max(0, min(1, progress))
        items[idx].lastReadAt = Date()
        items = sortedItems(items)
        persist()
        onChange?()
    }

    /// Removes the item from Library and deletes ReadPop's own internal copy.
    /// NEVER deletes any external user file.
    func removeItem(id: UUID) {
        guard let idx = items.firstIndex(where: { $0.id == id }) else { return }
        let removed = items.remove(at: idx)
        if let managedURL = managedFileURL(for: removed) {
            try? FileManager.default.removeItem(at: managedURL)
        }
        persist()
        onChange?()
    }

    // MARK: - Internal Managed Storage Helpers

    private func copyManagedFile(id: UUID, from sourceURL: URL) -> String? {
        let fm = FileManager.default
        guard fm.fileExists(atPath: sourceURL.path) else { return nil }

        // Enforce size ceiling for single files so accidentally bookmarking a huge archive is safe.
        var isDir: ObjCBool = false
        fm.fileExists(atPath: sourceURL.path, isDirectory: &isDir)
        if !isDir.boolValue,
           let attrs = try? fm.attributesOfItem(atPath: sourceURL.path),
           let size = (attrs[.size] as? NSNumber)?.intValue,
           size > Self.maxManagedFileBytes {
            return nil
        }

        try? fm.createDirectory(at: filesDirectory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try? fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: filesDirectory.path)

        let ext = sourceURL.pathExtension
        let fileName = ext.isEmpty ? id.uuidString : "\(id.uuidString).\(ext)"
        let destination = filesDirectory.appendingPathComponent(fileName)

        // If source is already our managed file, keep it.
        if sourceURL.standardizedFileURL.path == destination.standardizedFileURL.path {
            return fileName
        }

        try? fm.removeItem(at: destination)
        do {
            try fm.copyItem(at: sourceURL, to: destination)
            if !isDir.boolValue {
                try? fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: destination.path)
            }
            return fileName
        } catch {
            try? fm.removeItem(at: destination)
            return nil
        }
    }

    private func writeSnippetFile(id: UUID, text: String) -> String? {
        let fm = FileManager.default
        try? fm.createDirectory(at: snippetsDirectory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try? fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: snippetsDirectory.path)

        let fileName = "\(id.uuidString).txt"
        let target = snippetsDirectory.appendingPathComponent(fileName)
        do {
            try Data(text.utf8).write(to: target, options: .atomic)
            try? fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: target.path)
            return fileName
        } catch {
            return nil
        }
    }
}
