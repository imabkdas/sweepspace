import Foundation

/// A cache folder.
public struct CacheItem: Sendable, Equatable {
    public let name: String
    public let url: URL
    public let bytes: UInt64
}

/// Finds cache folders. Does blocking work, so call it off the main thread.
public enum CacheInspector {
    public static var userCaches: URL {
        FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Caches", isDirectory: true)
    }
    public static var systemCaches: URL {
        URL(fileURLWithPath: "/Library/Caches", isDirectory: true)
    }
    
    /// The items directly in `folder` that use at least `minimumBytes`.
    public static func items(in folder: URL, minimumBytes: UInt64, namePrefix: String = "") -> [CacheItem] {
        let contents = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
        return contents.compactMap { url in
            let bytes = DiskUsage.allocatedSize(of: url)
            guard bytes >= minimumBytes else { return nil }
            return CacheItem(name: namePrefix + url.lastPathComponent, url: url, bytes: bytes)
        }
    }
}
