import Foundation

/// An item that SpaceSweep moved to the Trash.
public struct TrashedItem: Codable, Sendable, Equatable {
    public let original: URL
    public let trashed: URL
    
    public init(original: URL, trashed: URL) {
        self.original = original
        self.trashed = trashed
    }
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
            guard isInTrash(item.trashed) else {
                return .failure(item.original, "It is no longer in the Trash.")
            }
            do {
                try FileManager.default.removeItem(at: item.trashed)
                return .success(item.original)
            } catch {
                return .failure(item.original, error.localizedDescription)
            }
        }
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
