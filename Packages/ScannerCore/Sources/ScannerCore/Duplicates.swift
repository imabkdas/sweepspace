import CryptoKit
import Darwin
import Foundation

/// Files with exactly the same contents.
public struct DuplicateGroup: Sendable, Identifiable, Equatable {
    /// The copies, the one suggested to keep first.
    public let files: [URL]
    /// The disk space of one copy.
    public let bytes: UInt64
    
    public init(files: [URL], bytes: UInt64) {
        self.files = files
        self.bytes = bytes
    }
    
    public var id: String { files.first?.path ?? "" }
    /// What is saved when only one copy stays.
    public var savedBytes: UInt64 { bytes * UInt64(max(0, files.count - 1)) }
}

/// Finds identical files (F16). Reads only.
public struct DuplicateFinder: Sendable {
    public enum Event: Sendable {
        case progress(checked: Int, total: Int)
        case done([DuplicateGroup])
    }
    
    struct Candidate {
        let url: URL
        let size: UInt64
        let allocated: UInt64
        let modified: Int
    }
    
    let minimumBytes: UInt64
    
    public init(minimumBytes: UInt64 = 1_000_000) { self.minimumBytes = minimumBytes }
    
    /// Searches `roots`. Skips hidden items, packages, `Library` and folders full of generated files.
    public func find(in roots: [URL]) -> AsyncStream<Event> {
        AsyncStream { continuation in
            let task = Task.detached(priority: .utility) {
                let groups = search(roots) { continuation.yield(.progress(checked: $0, total: $1)) }
                if !Task.isCancelled { continuation.yield(.done(groups)) }
                continuation.finish()
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }
    
    private func search(_ roots: [URL], progress: (Int, Int) -> Void) -> [DuplicateGroup] {
        let sameSize = Dictionary(grouping: candidates(in: roots), by: \.size).values.filter { $0.count > 1 }
        let total = sameSize.reduce(0) { $0 + $1.count }
        var checked = 0
        var groups: [DuplicateGroup] = []
        
        for files in sameSize {
            if Task.isCancelled { return [] }
            // The start of a file rules out most of them without reading everything.
            let sameStart = Dictionary(grouping: files) { Self.hash($0.url, limit: 65_536) }
            for (start, matches) in sameStart where start != nil && matches.count > 1 {
                for (full, copies) in Dictionary(grouping: matches, by: { Self.hash($0.url, limit: nil) })
                where full != nil && copies.count > 1 {
                    let separate = Self.withoutSharedStorage(copies)
                    guard separate.count > 1 else { continue }
                    let ordered = separate.sorted(by: Self.isBetterToKeep)
                    groups.append(DuplicateGroup(files: ordered.map(\.url), bytes: ordered.map(\.allocated).min() ?? 0))
                }
            }
            checked += files.count
            progress(checked, total)
        }
        return groups.sorted { $0.savedBytes > $1.savedBytes }
    }
    
    private func candidates(in roots: [URL]) -> [Candidate] {
        let skipped: Set<String> = ["Library", "node_modules", "build", "Pods", "venv"]
        let keys: [URLResourceKey] = [.isDirectoryKey, .isPackageKey]
        var seen: Set<String> = []
        var result: [Candidate] = []
        for root in roots {
            guard let files = FileManager.default.enumerator(
                at: root, includingPropertiesForKeys: keys, options: [.skipsHiddenFiles, .skipsPackageDescendants]
            ) else { continue }
            for case let url as URL in files {
                if Task.isCancelled { return [] }
                var info = stat()
                guard lstat(url.path, &info) == 0 else { continue }
                if info.st_mode & S_IFMT == S_IFDIR {
                    if skipped.contains(url.lastPathComponent) { files.skipDescendants() }
                    continue
                }
                // Files that are only in iCloud use no space here, and reading them would download them.
                guard info.st_mode & S_IFMT == S_IFREG, info.st_size >= Int64(minimumBytes),
                      info.st_flags & UInt32(SF_DATALESS) == 0,
                      seen.insert("\(info.st_dev):\(info.st_ino)").inserted else { continue }
                result.append(Candidate(
                    url: url, size: UInt64(info.st_size), allocated: UInt64(max(0, info.st_blocks)) * 512,
                    modified: info.st_mtimespec.tv_sec
                ))
            }
        }
        return result
    }
    
    /// Prefers copies outside Downloads, then the oldest, then the shortest path.
    static func isBetterToKeep(_ a: Candidate, _ b: Candidate) -> Bool {
        let aInDownloads = a.url.pathComponents.contains("Downloads")
        let bInDownloads = b.url.pathComponents.contains("Downloads")
        if aInDownloads != bInDownloads { return bInDownloads }
        if a.modified != b.modified { return a.modified < b.modified }
        return (a.url.path.count, a.url.path) < (b.url.path.count, b.url.path)
    }
    
    /// Leaves one file of each set of APFS clones, because deleting a clone frees nothing.
    private static func withoutSharedStorage(_ files: [Candidate]) -> [Candidate] {
        var seen: Set<UInt64> = []
        return files.sorted(by: isBetterToKeep).filter { file in
            guard let clone = cloneID(of: file.url) else { return true }
            return seen.insert(clone).inserted
        }
    }
    
    /// The number that APFS gives to a file and all of its clones.
    static func cloneID(of url: URL) -> UInt64? {
        struct Reply {
            var length: UInt32 = 0
            var low: UInt32 = 0
            var high: UInt32 = 0
        }
        var request = attrlist()
        request.bitmapcount = UInt16(ATTR_BIT_MAP_COUNT)
        request.forkattr = 0x0000_0100 // ATTR_CMNEXT_CLONEID
        var reply = Reply()
        let options = UInt32(FSOPT_ATTR_CMN_EXTENDED) | UInt32(FSOPT_NOFOLLOW)
        guard getattrlist(url.path, &request, &reply, MemoryLayout<Reply>.size, options) == 0,
              reply.length >= UInt32(MemoryLayout<Reply>.size) else { return nil }
        let id = UInt64(reply.high) << 32 | UInt64(reply.low)
        return id == 0 ? nil : id
    }
    
    /// SHA-256 of the first `limit` bytes, or of the whole file. Nil if it cannot be read.
    static func hash(_ url: URL, limit: Int?) -> Data? {
        guard let file = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? file.close() }
        var hasher = SHA256()
        var left = limit ?? .max
        while left > 0 {
            if Task.isCancelled { return nil }
            // `read` returns nil at the end of the file, and throws if reading fails.
            guard let next = try? autoreleasepool(invoking: { try file.read(upToCount: min(left, 1 << 20)) ?? Data() }) else {
                return nil
            }
            if next.isEmpty { break }
            hasher.update(data: next)
            left -= next.count
        }
        return Data(hasher.finalize())
    }
    
    /// Whether two files still have the same contents. Checked again right before one is removed.
    public static func areIdentical(_ a: URL, _ b: URL) -> Bool {
        guard a.standardizedFileURL != b.standardizedFileURL, let first = hash(a, limit: nil) else { return false }
        return first == hash(b, limit: nil)
    }
}
