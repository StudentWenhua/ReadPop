import Compression
import Foundation

enum ZipError: Error, LocalizedError, Sendable {
    case unreadableFile(String)
    case invalidArchive(String)
    case unsupportedCompression(UInt16)
    case entryNotFound(String)
    case entryTooLarge(String, Int)
    case decompressionFailed(String)
    case pathTraversal(String)

    var errorDescription: String? {
        switch self {
        case .unreadableFile(let msg): return "Unreadable archive: \(msg)"
        case .invalidArchive(let msg): return "Invalid ZIP archive: \(msg)"
        case .unsupportedCompression(let method): return "Unsupported ZIP compression method: \(method)"
        case .entryNotFound(let path): return "Archive entry not found: \(path)"
        case .entryTooLarge(let path, let limit): return "Archive entry '\(path)' exceeds \(limit) bytes"
        case .decompressionFailed(let path): return "Failed to decompress '\(path)'"
        case .pathTraversal(let path): return "Unsafe archive path: \(path)"
        }
    }
}

/// Abstract read-only EPUB container supporting both standard ZIP `.epub` files
/// and Apple Books unpacked `.epub/` directories.
protocol EPUBContainer: Sendable {
    var entryPaths: [String] { get }
    func containsEntry(at relativePath: String) -> Bool
    func readEntry(at relativePath: String, maxBytes: Int) throws -> Data
}

extension EPUBContainer {
    func readEntry(at relativePath: String) throws -> Data {
        try readEntry(at: relativePath, maxBytes: 16 * 1024 * 1024)
    }
}

// MARK: - Unpacked Directory EPUB Container (Apple Books `.epub/`)

struct DirectoryEPUBContainer: EPUBContainer {
    private let rootURL: URL
    private let canonicalRootPath: String
    let entryPaths: [String]
    private let lowercasedMap: [String: String]

    init(directoryURL: URL) throws {
        let resolved = directoryURL.standardizedFileURL.resolvingSymlinksInPath()
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: resolved.path, isDirectory: &isDir), isDir.boolValue else {
            throw ZipError.unreadableFile(directoryURL.path)
        }
        self.rootURL = resolved
        self.canonicalRootPath = resolved.path.hasSuffix("/") ? resolved.path : resolved.path + "/"

        var paths: [String] = []
        var lowerMap: [String: String] = [:]
        if let enumerator = FileManager.default.enumerator(
            at: resolved,
            includingPropertiesForKeys: [.isRegularFileKey],
            options: [.skipsHiddenFiles]
        ) {
            for case let fileURL as URL in enumerator {
                let values = try? fileURL.resourceValues(forKeys: [.isRegularFileKey])
                guard values?.isRegularFile == true else { continue }
                let fullPath = fileURL.standardizedFileURL.resolvingSymlinksInPath().path
                guard fullPath.hasPrefix(canonicalRootPath) else { continue }
                let rel = String(fullPath.dropFirst(canonicalRootPath.count))
                paths.append(rel)
                lowerMap[rel.lowercased()] = rel
            }
        }
        self.entryPaths = paths
        self.lowercasedMap = lowerMap
    }

    func containsEntry(at relativePath: String) -> Bool {
        resolveRelativePath(relativePath) != nil
    }

    func readEntry(at relativePath: String, maxBytes: Int) throws -> Data {
        guard let rel = resolveRelativePath(relativePath) else {
            throw ZipError.entryNotFound(relativePath)
        }
        let target = rootURL.appendingPathComponent(rel).standardizedFileURL.resolvingSymlinksInPath()
        guard target.path.hasPrefix(canonicalRootPath) else {
            throw ZipError.pathTraversal(relativePath)
        }
        let attrs = try FileManager.default.attributesOfItem(atPath: target.path)
        if let size = (attrs[.size] as? NSNumber)?.intValue, size > maxBytes {
            throw ZipError.entryTooLarge(relativePath, maxBytes)
        }
        return try Data(contentsOf: target)
    }

    private func resolveRelativePath(_ raw: String) -> String? {
        let normalized = ZipPathNormalizer.normalize(raw)
        if lowercasedMap.values.contains(normalized) {
            return normalized
        }
        if let exact = lowercasedMap[normalized.lowercased()] {
            return exact
        }
        if let decoded = normalized.removingPercentEncoding,
           let matched = lowercasedMap[decoded.lowercased()] {
            return matched
        }
        return nil
    }
}

// MARK: - Pure-Swift Lazy ZIP Archive (Apple Compression)

final class ZipArchive: EPUBContainer, Sendable {
    struct Entry: Sendable {
        let path: String
        let compressionMethod: UInt16
        let compressedSize: UInt64
        let uncompressedSize: UInt64
        let localHeaderOffset: UInt64
    }

    private let fileURL: URL
    private let fileSize: UInt64
    private let entriesByPath: [String: Entry]
    private let lowercasedPathMap: [String: String]
    let entryPaths: [String]

    init(fileURL: URL) throws {
        let resolved = fileURL.standardizedFileURL
        guard FileManager.default.isReadableFile(atPath: resolved.path) else {
            throw ZipError.unreadableFile(resolved.path)
        }
        let attrs = try FileManager.default.attributesOfItem(atPath: resolved.path)
        guard let rawSize = (attrs[.size] as? NSNumber)?.uint64Value, rawSize >= 22 else {
            throw ZipError.invalidArchive("File is too small to be a ZIP archive")
        }

        self.fileURL = resolved
        self.fileSize = rawSize

        let handle = try FileHandle(forReadingFrom: resolved)
        defer { try? handle.close() }

        let eocd = try Self.locateCentralDirectory(handle: handle, fileSize: rawSize)
        let parsed = try Self.parseCentralDirectory(
            handle: handle,
            fileSize: rawSize,
            cdOffset: eocd.cdOffset,
            cdSize: eocd.cdSize,
            expectedEntries: eocd.entryCount
        )

        var byPath: [String: Entry] = [:]
        var lowerMap: [String: String] = [:]
        var paths: [String] = []
        byPath.reserveCapacity(parsed.count)
        lowerMap.reserveCapacity(parsed.count)
        paths.reserveCapacity(parsed.count)

        for entry in parsed {
            byPath[entry.path] = entry
            lowerMap[entry.path.lowercased()] = entry.path
            paths.append(entry.path)
        }

        self.entriesByPath = byPath
        self.lowercasedPathMap = lowerMap
        self.entryPaths = paths
    }

    func containsEntry(at relativePath: String) -> Bool {
        resolveEntry(relativePath) != nil
    }

    func readEntry(at relativePath: String, maxBytes: Int) throws -> Data {
        guard let entry = resolveEntry(relativePath) else {
            throw ZipError.entryNotFound(relativePath)
        }
        if entry.uncompressedSize > UInt64(maxBytes) {
            throw ZipError.entryTooLarge(entry.path, maxBytes)
        }
        guard entry.localHeaderOffset + 30 <= fileSize else {
            throw ZipError.invalidArchive("Local file header out of bounds for '\(entry.path)'")
        }

        let handle = try FileHandle(forReadingFrom: fileURL)
        defer { try? handle.close() }

        try handle.seek(toOffset: entry.localHeaderOffset)
        guard let localHeader = try handle.read(upToCount: 30), localHeader.count == 30 else {
            throw ZipError.invalidArchive("Failed to read local file header for '\(entry.path)'")
        }
        guard readUInt32LE(localHeader, at: 0) == 0x04034b50 else {
            throw ZipError.invalidArchive("Invalid local file header signature for '\(entry.path)'")
        }

        // Always read the Local File Header's own name & extra field lengths (may differ from Central Directory).
        let localNameLen = UInt64(readUInt16LE(localHeader, at: 26))
        let localExtraLen = UInt64(readUInt16LE(localHeader, at: 28))
        let dataOffset = entry.localHeaderOffset + 30 + localNameLen + localExtraLen

        guard dataOffset <= fileSize, entry.compressedSize <= fileSize - dataOffset else {
            throw ZipError.invalidArchive("Compressed payload out of bounds for '\(entry.path)'")
        }
        if entry.compressedSize == 0 {
            return Data()
        }

        try handle.seek(toOffset: dataOffset)
        let compressedCount = Int(entry.compressedSize)
        guard let rawPayload = try handle.read(upToCount: compressedCount), rawPayload.count == compressedCount else {
            throw ZipError.invalidArchive("Truncated entry data for '\(entry.path)'")
        }

        switch entry.compressionMethod {
        case 0: // Stored
            if rawPayload.count > maxBytes {
                throw ZipError.entryTooLarge(entry.path, maxBytes)
            }
            return rawPayload
        case 8: // Deflated (raw RFC 1951 stream)
            return try Self.inflateRawDeflate(rawPayload, entryPath: entry.path, maxBytes: maxBytes)
        default:
            throw ZipError.unsupportedCompression(entry.compressionMethod)
        }
    }

    // MARK: - Resolution & Decompression

    private func resolveEntry(_ raw: String) -> Entry? {
        let normalized = ZipPathNormalizer.normalize(raw)
        if let entry = entriesByPath[normalized] {
            return entry
        }
        if let exact = lowercasedPathMap[normalized.lowercased()], let entry = entriesByPath[exact] {
            return entry
        }
        if let decoded = normalized.removingPercentEncoding {
            let normDecoded = ZipPathNormalizer.normalize(decoded)
            if let entry = entriesByPath[normDecoded] {
                return entry
            }
            if let exact = lowercasedPathMap[normDecoded.lowercased()], let entry = entriesByPath[exact] {
                return entry
            }
        }
        return nil
    }

    static func inflateRawDeflate(_ compressed: Data, entryPath: String, maxBytes: Int) throws -> Data {
        let dummy = UnsafeMutablePointer<UInt8>.allocate(capacity: 1)
        defer { dummy.deallocate() }
        var stream = compression_stream(
            dst_ptr: dummy,
            dst_size: 0,
            src_ptr: UnsafePointer(dummy),
            src_size: 0,
            state: nil
        )
        guard compression_stream_init(&stream, COMPRESSION_STREAM_DECODE, COMPRESSION_ZLIB) == COMPRESSION_STATUS_OK else {
            throw ZipError.decompressionFailed(entryPath)
        }
        defer { compression_stream_destroy(&stream) }

        let chunkSize = 65536
        let dstBuf = UnsafeMutablePointer<UInt8>.allocate(capacity: chunkSize)
        defer { dstBuf.deallocate() }

        var output = Data()
        let result: Result<Data, ZipError> = compressed.withUnsafeBytes { rawBuf in
            guard let base = rawBuf.bindMemory(to: UInt8.self).baseAddress else {
                return .success(Data())
            }
            stream.src_ptr = base
            stream.src_size = compressed.count

            while true {
                stream.dst_ptr = dstBuf
                stream.dst_size = chunkSize
                let status = compression_stream_process(&stream, Int32(COMPRESSION_STREAM_FINALIZE.rawValue))
                let produced = chunkSize - stream.dst_size
                if produced > 0 {
                    if output.count + produced > maxBytes {
                        return .failure(.entryTooLarge(entryPath, maxBytes))
                    }
                    output.append(dstBuf, count: produced)
                }
                if status == COMPRESSION_STATUS_END {
                    return .success(output)
                } else if status != COMPRESSION_STATUS_OK {
                    return .failure(.decompressionFailed(entryPath))
                }
            }
        }

        return try result.get()
    }

    // MARK: - Central Directory Parsing

    private struct CentralDirectoryLocation {
        let cdOffset: UInt64
        let cdSize: UInt64
        let entryCount: UInt64
    }

    private static func locateCentralDirectory(handle: FileHandle, fileSize: UInt64) throws -> CentralDirectoryLocation {
        let maxSearch = min(fileSize, 65557) // 65535 max comment + 22 bytes EOCD
        let searchStart = fileSize - maxSearch
        try handle.seek(toOffset: searchStart)
        guard let tail = try handle.read(upToCount: Int(maxSearch)), tail.count >= 22 else {
            throw ZipError.invalidArchive("Cannot read EOCD")
        }

        // Scan backwards for EOCD signature 0x06054b50
        var eocdPosInTail: Int?
        var idx = tail.count - 22
        while idx >= 0 {
            if tail[idx] == 0x50 && tail[idx + 1] == 0x4b && tail[idx + 2] == 0x05 && tail[idx + 3] == 0x06 {
                let commentLen = Int(readUInt16LE(tail, at: idx + 20))
                if idx + 22 + commentLen == tail.count {
                    eocdPosInTail = idx
                    break
                }
            }
            idx -= 1
        }
        guard let eocdIdx = eocdPosInTail else {
            throw ZipError.invalidArchive("End of Central Directory signature not found")
        }

        var entryCount = UInt64(readUInt16LE(tail, at: eocdIdx + 10))
        var cdSize = UInt64(readUInt32LE(tail, at: eocdIdx + 12))
        var cdOffset = UInt64(readUInt32LE(tail, at: eocdIdx + 16))

        // Check ZIP64 EOCD Locator (20 bytes immediately preceding EOCD)
        let eocdAbsOffset = searchStart + UInt64(eocdIdx)
        if eocdAbsOffset >= 20,
           (entryCount == 0xFFFF || cdSize == 0xFFFFFFFF || cdOffset == 0xFFFFFFFF) {
            try handle.seek(toOffset: eocdAbsOffset - 20)
            if let loc = try handle.read(upToCount: 20), loc.count == 20,
               readUInt32LE(loc, at: 0) == 0x07064b50 {
                let zip64EOCDOffset = readUInt64LE(loc, at: 8)
                if zip64EOCDOffset + 56 <= fileSize {
                    try handle.seek(toOffset: zip64EOCDOffset)
                    if let z64 = try handle.read(upToCount: 56), z64.count == 56,
                       readUInt32LE(z64, at: 0) == 0x06064b50 {
                        entryCount = readUInt64LE(z64, at: 32)
                        cdSize = readUInt64LE(z64, at: 40)
                        cdOffset = readUInt64LE(z64, at: 48)
                    }
                }
            }
        }

        guard cdOffset <= fileSize, cdSize <= fileSize - cdOffset else {
            throw ZipError.invalidArchive("Central Directory bounds invalid")
        }
        return CentralDirectoryLocation(cdOffset: cdOffset, cdSize: cdSize, entryCount: entryCount)
    }

    private static func parseCentralDirectory(
        handle: FileHandle,
        fileSize: UInt64,
        cdOffset: UInt64,
        cdSize: UInt64,
        expectedEntries: UInt64
    ) throws -> [Entry] {
        guard cdSize <= 64 * 1024 * 1024 else {
            throw ZipError.invalidArchive("Central Directory exceeds 64MB safety limit")
        }
        try handle.seek(toOffset: cdOffset)
        guard let cdData = try handle.read(upToCount: Int(cdSize)), cdData.count == Int(cdSize) else {
            throw ZipError.invalidArchive("Truncated Central Directory")
        }

        var entries: [Entry] = []
        entries.reserveCapacity(Int(min(expectedEntries, 65536)))

        var pos = 0
        while pos + 46 <= cdData.count {
            guard readUInt32LE(cdData, at: pos) == 0x02014b50 else {
                break
            }
            let flags = readUInt16LE(cdData, at: pos + 8)
            let method = readUInt16LE(cdData, at: pos + 10)
            var compSize = UInt64(readUInt32LE(cdData, at: pos + 20))
            var uncompSize = UInt64(readUInt32LE(cdData, at: pos + 24))
            let nameLen = Int(readUInt16LE(cdData, at: pos + 28))
            let extraLen = Int(readUInt16LE(cdData, at: pos + 30))
            let commentLen = Int(readUInt16LE(cdData, at: pos + 32))
            var localOffset = UInt64(readUInt32LE(cdData, at: pos + 42))

            let nameStart = pos + 46
            let extraStart = nameStart + nameLen
            let nextPos = extraStart + extraLen + commentLen
            guard nextPos <= cdData.count else {
                throw ZipError.invalidArchive("Truncated Central Directory entry")
            }

            let nameData = cdData.subdata(in: nameStart..<(nameStart + nameLen))
            let rawName = decodeEntryFileName(nameData, utf8Flag: (flags & 0x0800) != 0)

            // Parse ZIP64 Extended Information Extra Field (0x0001) if needed
            if extraLen > 0 && (uncompSize == 0xFFFFFFFF || compSize == 0xFFFFFFFF || localOffset == 0xFFFFFFFF) {
                var ep = extraStart
                let extraEnd = extraStart + extraLen
                while ep + 4 <= extraEnd {
                    let headerID = readUInt16LE(cdData, at: ep)
                    let fieldSize = Int(readUInt16LE(cdData, at: ep + 2))
                    let fieldStart = ep + 4
                    guard fieldStart + fieldSize <= extraEnd else { break }
                    if headerID == 0x0001 {
                        var cursor = fieldStart
                        if uncompSize == 0xFFFFFFFF, cursor + 8 <= fieldStart + fieldSize {
                            uncompSize = readUInt64LE(cdData, at: cursor)
                            cursor += 8
                        }
                        if compSize == 0xFFFFFFFF, cursor + 8 <= fieldStart + fieldSize {
                            compSize = readUInt64LE(cdData, at: cursor)
                            cursor += 8
                        }
                        if localOffset == 0xFFFFFFFF, cursor + 8 <= fieldStart + fieldSize {
                            localOffset = readUInt64LE(cdData, at: cursor)
                        }
                        break
                    }
                    ep = fieldStart + fieldSize
                }
            }

            if !rawName.hasSuffix("/") {
                let normalized = ZipPathNormalizer.normalize(rawName)
                if !normalized.isEmpty {
                    entries.append(Entry(
                        path: normalized,
                        compressionMethod: method,
                        compressedSize: compSize,
                        uncompressedSize: uncompSize,
                        localHeaderOffset: localOffset
                    ))
                }
            }

            pos = nextPos
        }

        return entries
    }

    private static func decodeEntryFileName(_ data: Data, utf8Flag: Bool) -> String {
        if utf8Flag, let s = String(data: data, encoding: .utf8) {
            return s
        }
        if let s = String(data: data, encoding: .utf8) {
            return s
        }
        let gb18030 = String.Encoding(
            rawValue: CFStringConvertEncodingToNSStringEncoding(
                CFStringEncoding(CFStringEncodings.GB_18030_2000.rawValue)
            )
        )
        if let s = String(data: data, encoding: gb18030) {
            return s
        }
        return String(decoding: data, as: UTF8.self)
    }
}

// MARK: - Helpers

enum ZipPathNormalizer {
    static func normalize(_ raw: String) -> String {
        let unified = raw.replacingOccurrences(of: "\\", with: "/")
        var parts: [String] = []
        for component in unified.split(separator: "/", omittingEmptySubsequences: true) {
            if component == "." { continue }
            if component == ".." {
                if !parts.isEmpty { parts.removeLast() }
                continue
            }
            parts.append(String(component))
        }
        return parts.joined(separator: "/")
    }

    static func resolve(href: String, relativeTo basePath: String) -> String {
        let cleanHref = href.trimmingCharacters(in: .whitespacesAndNewlines)
        if cleanHref.hasPrefix("/") {
            return normalize(cleanHref)
        }
        let baseComponents = normalize(basePath).split(separator: "/").dropLast()
        let baseDir = baseComponents.joined(separator: "/")
        if baseDir.isEmpty {
            return normalize(cleanHref)
        }
        return normalize(baseDir + "/" + cleanHref)
    }
}

private func readUInt16LE(_ data: Data, at offset: Int) -> UInt16 {
    UInt16(data[offset]) | (UInt16(data[offset + 1]) << 8)
}

private func readUInt32LE(_ data: Data, at offset: Int) -> UInt32 {
    UInt32(data[offset])
        | (UInt32(data[offset + 1]) << 8)
        | (UInt32(data[offset + 2]) << 16)
        | (UInt32(data[offset + 3]) << 24)
}

private func readUInt64LE(_ data: Data, at offset: Int) -> UInt64 {
    UInt64(readUInt32LE(data, at: offset)) | (UInt64(readUInt32LE(data, at: offset + 4)) << 32)
}
