import Foundation
import Darwin

public final class RolloutParsedEventCache: @unchecked Sendable {
    private struct FileSignature: Equatable {
        var size: Int
        var modifiedSeconds: Int
        var modifiedNanoseconds: Int
        var device: UInt64
        var inode: UInt64
    }

    private struct Entry {
        var signature: FileSignature
        var processedByteCount: Int
        var events: [RolloutTokenEvent]
    }

    private let lock = NSLock()
    private var entries: [String: Entry] = [:]

    public init() {}

    public func events(for url: URL) -> [RolloutTokenEvent] {
        guard let signature = Self.signature(for: url) else {
            return RolloutLogParser.parseFile(at: url)
        }

        let path = url.standardizedFileURL.path
        lock.lock()
        let cachedEntry = entries[path]
        if let cachedEntry, cachedEntry.signature == signature {
            let cached = cachedEntry.events
            lock.unlock()
            return cached
        }
        lock.unlock()

        let refreshedEntry: Entry
        if let cachedEntry,
           signature.size > cachedEntry.signature.size,
           signature.device == cachedEntry.signature.device,
           signature.inode == cachedEntry.signature.inode,
           cachedEntry.processedByteCount <= signature.size,
           let chunk = RolloutLogParser.parseFileChunk(at: url, fromOffset: cachedEntry.processedByteCount) {
            refreshedEntry = Entry(
                signature: signature,
                processedByteCount: chunk.processedByteCount,
                events: cachedEntry.events + chunk.events
            )
        } else {
            let chunk = RolloutLogParser.parseFileChunk(at: url, fromOffset: 0)
            refreshedEntry = Entry(
                signature: signature,
                processedByteCount: chunk?.processedByteCount ?? 0,
                events: chunk?.events ?? []
            )
        }

        lock.lock()
        entries[path] = refreshedEntry
        lock.unlock()

        return refreshedEntry.events
    }

    public func retainOnly(paths: Set<String>) {
        lock.lock()
        entries = entries.filter { paths.contains($0.key) }
        lock.unlock()
    }

    private static func signature(for url: URL) -> FileSignature? {
        var fileInfo = stat()
        let result: Int32 = url.withUnsafeFileSystemRepresentation { path in
            guard let path else {
                return Int32(-1)
            }
            return lstat(path, &fileInfo)
        }
        guard result == 0 else {
            return nil
        }

        return FileSignature(
            size: Int(fileInfo.st_size),
            modifiedSeconds: Int(fileInfo.st_mtimespec.tv_sec),
            modifiedNanoseconds: Int(fileInfo.st_mtimespec.tv_nsec),
            device: UInt64(fileInfo.st_dev),
            inode: UInt64(fileInfo.st_ino)
        )
    }
}
