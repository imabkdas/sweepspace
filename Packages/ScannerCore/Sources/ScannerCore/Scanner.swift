import Foundation
import Darwin

/// Walks a folder or volume and reports progress and results as an `AsyncStream`.
public final class Scanner: Sendable {
    public init() {}
    
    /// Scans `root`. Emits throttled `.progress` events, then exactly one `.done`,
    /// or one `.error` if `root` itself cannot be read. A cancelled scan emits neither.
    public func scan(root: URL, options: ScanOptions) -> AsyncStream<ScanEvent> {
        AsyncStream { continuation in
            let task = Task {
                await runScan(root: root, options: options, continuation: continuation)
            }
            continuation.onTermination = { @Sendable _ in
                task.cancel()
            }
        }
    }
    
    private func runScan(root: URL, options: ScanOptions, continuation: AsyncStream<ScanEvent>.Continuation) async {
        defer { continuation.finish() }
        
        let rootPath = Array(root.standardizedFileURL.path.utf8CString)
        let rootName = root.lastPathComponent
        let worker = DirectoryWorker(rootPath: rootPath, options: options)
        let maxConcurrent = max(2, ProcessInfo.processInfo.activeProcessorCount)
        
        let store = await withTaskGroup(of: DirectoryListing.self, returning: TreeStore?.self) { group in
            var builder = TreeBuilder(rootName: rootName)
            var pending: [PendingDirectory] = [PendingDirectory(path: rootPath, nodeID: 0)]
            var running = 0
            var lastProgress = Date.distantPast
            
            while true {
                while running < maxConcurrent, let next = pending.popLast() {
                    group.addTask { worker.list(next) }
                    running += 1
                }
                guard running > 0, let listing = await group.next() else { break }
                running -= 1
                
                if Task.isCancelled {
                    group.cancelAll()
                    return nil
                }
                if listing.directory.nodeID == 0, listing.errorCode != 0 {
                    continuation.yield(.error(
                        path: displayPath(rootPath),
                        reason: String(cString: strerror(listing.errorCode))
                    ))
                    return nil
                }
                
                pending.append(contentsOf: builder.attach(listing))
                
                let now = Date()
                if now.timeIntervalSince(lastProgress) >= 0.1 {
                    lastProgress = now
                    continuation.yield(builder.progress(currentPath: displayPath(listing.directory.path)))
                }
            }
            
            continuation.yield(builder.progress(currentPath: displayPath(rootPath)))
            return TreeStore(nodes: builder.nodes)
        }
        
        if let store, !Task.isCancelled {
            continuation.yield(.done(store: store))
        }
    }
}

/// Converts a NUL-terminated file-system path to a `String` for display only.
private func displayPath(_ path: [CChar]) -> String {
    String(decoding: path.dropLast().map { UInt8(bitPattern: $0) }, as: UTF8.self)
}

/// A directory waiting to be read. `path` is a NUL-terminated file-system path.
struct PendingDirectory: Sendable {
    let path: [CChar]
    let nodeID: UInt32
}

/// The direct contents of one directory.
struct DirectoryListing: Sendable {
    struct Entry: Sendable {
        let name: [UInt8]
        let kind: NodeKind
        var flags: NodeFlags = []
        var allocated: UInt64
        var logical: UInt64
        let path: [CChar]
    }
    
    let directory: PendingDirectory
    var entries: [Entry] = []
    /// `errno` if the directory could not be opened, otherwise 0.
    var errorCode: Int32 = 0
}

/// Remembers files with several hard links, so that their blocks are counted once.
private final class HardLinkTracker: @unchecked Sendable {
    private struct FileID: Hashable {
        let device: dev_t
        let inode: ino_t
    }
    
    private let lock = NSLock()
    private var seen: Set<FileID> = []
    
    /// Returns false if another link to the same file was already counted.
    func shouldCount(_ info: stat) -> Bool {
        guard info.st_nlink > 1, info.st_mode & S_IFMT == S_IFREG else { return true }
        return lock.withLock {
            seen.insert(FileID(device: info.st_dev, inode: info.st_ino)).inserted
        }
    }
}

/// Reads directories. Shared by all of the tasks of one scan.
private struct DirectoryWorker: Sendable {
    private let options: ScanOptions
    private let excludedPaths: Set<[CChar]>
    /// Devices the scan may enter, or nil for all of them.
    private let allowedDevices: Set<dev_t>?
    private let hardLinks = HardLinkTracker()
    
    init(rootPath: [CChar], options: ScanOptions) {
        self.options = options
        
        // /System/Volumes/Data shows the same files as /Users, /Applications and so on (firmlinks).
        excludedPaths = Set(
            ["/System/Volumes/Data", "/Volumes", "/dev", "/net", "/home"].map { Array($0.utf8CString) }
        )
        
        if options.crossVolumes {
            allowedDevices = nil
        } else {
            var paths = [rootPath]
            if rootPath == Array("/".utf8CString) {
                // The startup disk is a group of APFS volumes that share one container.
                paths += ["Data", "Preboot", "VM", "Update"].map { Array("/System/Volumes/\($0)".utf8CString) }
            }
            var devices: Set<dev_t> = []
            for path in paths {
                var info = stat()
                if stat(path, &info) == 0 { devices.insert(info.st_dev) }
            }
            allowedDevices = devices
        }
    }
    
    func list(_ directory: PendingDirectory) -> DirectoryListing {
        var listing = DirectoryListing(directory: directory)
        
        let result = forEachEntry(in: directory.path) { name, path, info in
            if !options.includeHiddenFiles && name.first == UInt8(ascii: ".") { return }
            
            let isDirectory = info.st_mode & S_IFMT == S_IFDIR
            let isPackage = isDirectory && !options.lookInsidePackages && Self.isPackage(path)
            
            var entry = DirectoryListing.Entry(
                name: name,
                kind: isPackage ? .package : (isDirectory ? .dir : .file),
                allocated: Self.allocatedSize(info),
                logical: Self.logicalSize(info),
                path: path
            )
            if !hardLinks.shouldCount(info) {
                entry.flags.insert(.hardLinkDeduped)
                entry.allocated = 0
                entry.logical = 0
            }
            if isPackage {
                addPackageContents(to: &entry)
            }
            listing.entries.append(entry)
        }
        
        listing.errorCode = result
        return listing
    }
    
    /// The space used by `path` and everything in it. 0 for symlinks and missing items.
    func totalSize(of path: [CChar]) -> UInt64 {
        var info = stat()
        guard lstat(path, &info) == 0, info.st_mode & S_IFMT != S_IFLNK else { return 0 }
        var entry = DirectoryListing.Entry(
            name: [], kind: .dir, allocated: Self.allocatedSize(info), logical: 0, path: path
        )
        if info.st_mode & S_IFMT == S_IFDIR { addPackageContents(to: &entry) }
        return entry.allocated
    }
    
    /// Adds up everything in a package without creating nodes for its contents.
    private func addPackageContents(to entry: inout DirectoryListing.Entry) {
        var allocated: UInt64 = 0
        var logical: UInt64 = 0
        var stack = [entry.path]
        while let current = stack.popLast() {
            _ = forEachEntry(in: current) { _, path, info in
                if hardLinks.shouldCount(info) {
                    allocated += Self.allocatedSize(info)
                    logical += Self.logicalSize(info)
                }
                if info.st_mode & S_IFMT == S_IFDIR { stack.append(path) }
            }
        }
        entry.allocated += allocated
        entry.logical += logical
    }
    
    /// Calls `body` for each entry that belongs to the scan. Skips symlinks, excluded paths and
    /// other volumes. Returns 0, or `errno` if the directory could not be opened.
    private func forEachEntry(in directory: [CChar], _ body: ([UInt8], [CChar], stat) -> Void) -> Int32 {
        guard !Task.isCancelled else { return 0 }
        guard let stream = opendir(directory) else { return errno }
        defer { closedir(stream) }
        
        let nameOffset = MemoryLayout<dirent>.offset(of: \dirent.d_name) ?? 21
        
        while !Task.isCancelled, let entry = readdir(stream) {
            // Entries are shorter than `dirent`, so read only the bytes that the name uses.
            let name = [UInt8](UnsafeRawBufferPointer(
                start: UnsafeRawPointer(entry) + nameOffset,
                count: Int(entry.pointee.d_namlen)
            ))
            if name == [46] || name == [46, 46] { continue }
            
            var path = Array(directory.dropLast())
            if path.last != 47 { path.append(47) }
            path.append(contentsOf: name.map { CChar(bitPattern: $0) })
            path.append(0)
            if excludedPaths.contains(path) { continue }
            
            var info = stat()
            guard lstat(path, &info) == 0 else { continue }
            if info.st_mode & S_IFMT == S_IFLNK { continue }
            if let allowedDevices, !allowedDevices.contains(info.st_dev) { continue }
            
            body(name, path, info)
        }
        return 0
    }
    
    private static func isPackage(_ path: [CChar]) -> Bool {
        let url = URL(fileURLWithFileSystemRepresentation: path, isDirectory: true, relativeTo: nil)
        return (try? url.resourceValues(forKeys: [.isPackageKey]))?.isPackage == true
    }
    
    private static func allocatedSize(_ info: stat) -> UInt64 {
        UInt64(max(0, info.st_blocks)) * 512
    }
    
    private static func logicalSize(_ info: stat) -> UInt64 {
        UInt64(max(0, info.st_size))
    }
}

/// Measures single items without keeping a tree. Does blocking work, so call it off the main thread.
public enum DiskUsage {
    /// The disk space used by an item and its contents. Never follows symlinks or enters other volumes.
    public static func allocatedSize(of url: URL) -> UInt64 {
        let path = Array(url.standardizedFileURL.path.utf8CString)
        return DirectoryWorker(rootPath: path, options: ScanOptions()).totalSize(of: path)
    }
}

/// Assembles directory listings into one node array. Owned by a single task.
private struct TreeBuilder {
    private(set) var nodes: [Node]
    
    init(rootName: String) {
        nodes = [Node(id: 0, parent: 0, nameBytes: Array(rootName.utf8), kind: NodeKind.dir.rawValue, flags: 0, allocatedBytes: 0, logicalBytes: 0, itemCount: 1, children: 0..<0)]
    }
    
    /// Adds the entries under their directory and returns the subdirectories still to be read.
    mutating func attach(_ listing: DirectoryListing) -> [PendingDirectory] {
        let parentID = listing.directory.nodeID
        guard listing.errorCode == 0 else {
            nodes[Int(parentID)].flags |= NodeFlags.unreadable.rawValue
            return []
        }
        
        let start = UInt32(nodes.count)
        var allocated: UInt64 = 0
        var logical: UInt64 = 0
        var subdirectories: [PendingDirectory] = []
        
        for entry in listing.entries {
            let id = UInt32(nodes.count)
            nodes.append(Node(
                id: id,
                parent: parentID,
                nameBytes: entry.name,
                kind: entry.kind.rawValue,
                flags: entry.flags.rawValue,
                allocatedBytes: entry.allocated,
                logicalBytes: entry.logical,
                itemCount: 1,
                children: 0..<0
            ))
            allocated += entry.allocated
            logical += entry.logical
            if entry.kind == .dir {
                subdirectories.append(PendingDirectory(path: entry.path, nodeID: id))
            }
        }
        nodes[Int(parentID)].children = start..<UInt32(nodes.count)
        
        // Roll the sizes up to the root.
        var current = Int(parentID)
        while true {
            nodes[current].allocatedBytes += allocated
            nodes[current].logicalBytes += logical
            nodes[current].itemCount += UInt32(listing.entries.count)
            if current == 0 { break }
            current = Int(nodes[current].parent)
        }
        return subdirectories
    }
    
    func progress(currentPath: String) -> ScanEvent {
        .progress(fileCount: Int(nodes[0].itemCount), bytes: nodes[0].allocatedBytes, currentPath: currentPath)
    }
}
