import Foundation

/// An item that SpaceSweep moved to the Trash.
public struct TrashedItem: Codable, Sendable, Equatable {
    public let original: URL
    public let trashed: URL
    /// True if a deletion may have removed part of it. Such an item is not put back.
    public var isPartial: Bool?
    
    public init(original: URL, trashed: URL, isPartial: Bool? = nil) {
        self.original = original
        self.trashed = trashed
        self.isPartial = isPartial
    }
}

/// What became of one item that was to be deleted for good.
public struct DeletionResult: Sendable, Equatable {
    public let isDeleted: Bool
    /// Some of its files are gone, and the rest is still in the Trash.
    public let isPartial: Bool
    /// Nil if it was deleted, or if the user stopped the deletion.
    public let failure: String?
}

/// One cleanup, kept so that it can be undone after the app restarts.
public struct CleanupRecord: Codable, Sendable, Equatable, Identifiable {
    public let id: UUID
    public let date: Date
    public var bytes: UInt64
    public var items: [TrashedItem]
    
    public init(id: UUID = UUID(), date: Date, bytes: UInt64, items: [TrashedItem]) {
        self.id = id
        self.date = date
        self.bytes = bytes
        self.items = items
    }
}

/// Undoes or finishes cleanups (F11.2, F11.3). Only ever touches items that SpaceSweep trashed.
public enum TrashActions {
    /// Whether anything is at `url`, including a broken symlink.
    static func exists(_ url: URL) -> Bool {
        (try? FileManager.default.attributesOfItem(atPath: url.path)) != nil
    }
    
    /// Whether `url` is certainly missing. False if macOS does not let the app look.
    public static func isGone(_ url: URL) -> Bool {
        do {
            _ = try FileManager.default.attributesOfItem(atPath: url.path)
            return false
        } catch {
            return (error as? CocoaError)?.code == .fileReadNoSuchFile
        }
    }
    
    /// Moves items back to where they were. Never replaces something that is there now.
    public static func putBack(_ items: [TrashedItem]) -> [ItemResult] {
        items.map { item in
            guard item.isPartial != true else {
                return .failure(item.original, "Only part of it is left, so it stays in the Trash.")
            }
            guard !exists(item.original) else {
                return .failure(item.original, "Something with this name is there again, so the old copy stays in the Trash.")
            }
            do {
                try FileManager.default.createDirectory(
                    at: item.original.deletingLastPathComponent(), withIntermediateDirectories: true
                )
                try FileManager.default.moveItem(at: item.trashed, to: item.original)
                return .success(item.original)
            } catch {
                return .failure(item.original, error.localizedDescription)
            }
        }
    }
    
    /// Permanently deletes items that are in a Trash folder, and refuses all others.
    public static func deleteForGood(_ items: [TrashedItem]) -> [ItemResult] {
        items.map { item in
            let result = deleteForGood(item)
            return result.isDeleted ? .success(item.original) : .failure(item.original, result.failure ?? "Stopped.")
        }
    }
    
    /// Deletes one item file by file, so that it can report progress and stop halfway (F11.7).
    /// Never follows a symlink: the link is removed, not what it points to.
    /// - Parameters:
    ///   - isStopped: Asked before each file.
    ///   - freed: Gets the size of each file or folder that was removed.
    public static func deleteForGood(
        _ item: TrashedItem, isStopped: () -> Bool = { Task.isCancelled }, freed: (UInt64) -> Void = { _ in }
    ) -> DeletionResult {
        guard isInTrash(item.trashed) else {
            return DeletionResult(isDeleted: false, isPartial: false, failure: "It is no longer in the Trash.")
        }
        var removedAny = false
        do {
            let finished = try remove(item.trashed.path, isStopped: isStopped) { bytes in
                removedAny = true
                freed(bytes)
            }
            return DeletionResult(isDeleted: finished, isPartial: !finished && removedAny, failure: nil)
        } catch {
            return DeletionResult(isDeleted: false, isPartial: removedAny, failure: error.localizedDescription)
        }
    }
    
    /// Removes a file, or a folder from the inside out. False if it was stopped before the end.
    private static func remove(_ path: String, isStopped: () -> Bool, removed: (UInt64) -> Void) throws -> Bool {
        if isStopped() { return false }
        var info = stat()
        guard lstat(path, &info) == 0 else { throw currentError() }
        let isFolder = info.st_mode & S_IFMT == S_IFDIR
        if isFolder {
            for name in try FileManager.default.contentsOfDirectory(atPath: path) {
                guard try remove(path + "/" + name, isStopped: isStopped, removed: removed) else { return false }
            }
        }
        guard (isFolder ? rmdir(path) : unlink(path)) == 0 else { throw currentError() }
        removed(UInt64(max(0, info.st_blocks)) * 512)
        return true
    }
    
    private static func currentError() -> NSError {
        NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
    }
    
    /// Whether `url` lies inside `~/.Trash` or the `.Trashes` folder of a volume.
    static func isInTrash(_ url: URL) -> Bool {
        let parents = url.standardizedFileURL.pathComponents.dropLast()
        return parents.contains(".Trash") || parents.contains(".Trashes")
    }
}

/// Folders that the user never wants cleaned (F11.4).
public enum ExclusionList {
    /// Whether deleting `path` would remove something in, or all of, an excluded folder.
    public static func touches(_ path: String, _ excluded: [String]) -> Bool {
        let path = path.lowercased()
        return excluded.contains { entry in
            let entry = entry.lowercased()
            return FileActions.isPath(path, inside: entry) || FileActions.isPath(entry, inside: path)
        }
    }
}

/// Reads and writes one small JSON file. Not for data that several processes change.
public struct JSONFile<Value: Codable & Sendable>: Sendable {
    public let url: URL
    
    public init(_ url: URL) { self.url = url }
    
    /// The stored value, or nil if the file is missing or damaged.
    public func load() -> Value? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode(Value.self, from: data)
    }
    
    public func save(_ value: Value) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONEncoder().encode(value).write(to: url, options: .atomic)
    }
}
