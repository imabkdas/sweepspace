import Foundation

/// A cache folder that can be cleared.
public struct CacheItem: Sendable, Equatable {
    public let name: String
    public let url: URL
    public let bytes: UInt64
}

/// Finds and clears cache folders. Does blocking work, so call it off the main thread.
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
            let bytes = allocatedSize(of: url)
            guard bytes >= minimumBytes else { return nil }
            return CacheItem(name: namePrefix + url.lastPathComponent, url: url, bytes: bytes)
        }
    }
    
    /// Deletes everything directly in `folder`, except the caches of the given apps.
    public static func clear(_ folder: URL, keepingBundleIDs bundleIDs: Set<String>) -> (cleared: [URL], kept: [URL]) {
        let kept = bundleIDs.map { $0.lowercased() }
        var result: (cleared: [URL], kept: [URL]) = ([], [])
        for url in (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? [] {
            let name = url.lastPathComponent.lowercased()
            let inUse = kept.contains { name == $0 || name.hasPrefix($0 + ".") }
            if !inUse, (try? FileManager.default.removeItem(at: url)) != nil {
                result.cleared.append(url)
            } else {
                result.kept.append(url)
            }
        }
        return result
    }
    
    static func allocatedSize(of url: URL) -> UInt64 {
        let keys: Set<URLResourceKey> = [.totalFileAllocatedSizeKey, .fileAllocatedSizeKey]
        func size(_ file: URL) -> UInt64 {
            guard let values = try? file.resourceValues(forKeys: keys) else { return 0 }
            return UInt64(max(0, values.totalFileAllocatedSize ?? values.fileAllocatedSize ?? 0))
        }
        
        var total = size(url)
        if let enumerator = FileManager.default.enumerator(at: url, includingPropertiesForKeys: Array(keys)) {
            for case let file as URL in enumerator { total += size(file) }
        }
        return total
    }
}
