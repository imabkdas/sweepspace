import Foundation
import Darwin

public enum ProtectedReason: String, Sendable, Equatable {
    case volumeRoot = "Cannot delete a volume root."
    case system = "System folders are protected."
    case userHome = "Cannot delete your home folder."
    case sip = "Protected by System Integrity Protection."
}

public enum ItemResult: Sendable, Equatable {
    case success(URL)
    case failure(URL, String)
}

public struct FileActions {
    /// Whether `path` is `ancestor` itself or lies inside it.
    public static func isPath(_ path: String, inside ancestor: String) -> Bool {
        path == ancestor || path.hasPrefix(ancestor.hasSuffix("/") ? ancestor : ancestor + "/")
    }
    
    /// Resolves symlinks. Unlike `resolvingSymlinksInPath()`, keeps the `/private` prefix.
    static func realPath(_ url: URL) -> String {
        if let resolved = realpath(url.path, nil) {
            defer { free(resolved) }
            return String(cString: resolved)
        }
        return url.standardizedFileURL.path
    }
    
    public static func isProtected(_ url: URL) -> ProtectedReason? {
        let path = realPath(url)
        let lowerPath = path.lowercased()
        
        if lowerPath == "/" || VolumeService.isVolumeRoot(URL(fileURLWithPath: path)) { return .volumeRoot }
        
        // The home folder, and any folder that contains it
        let home = realPath(FileManager.default.homeDirectoryForCurrentUser).lowercased()
        if isPath(home, inside: lowerPath) { return .userHome }
        
        // Protected together with everything in them
        let systemPrefixes = [
            "/system", "/usr", "/bin", "/sbin", "/library", "/private/var/db", "/private/etc"
        ]
        if systemPrefixes.contains(where: { isPath(lowerPath, inside: $0) }) { return .system }
        
        // Protected themselves, though items in them can be deleted
        let systemFolders = [
            "/applications", "/users", "/volumes", "/opt", "/cores",
            "/private", "/private/var", "/private/var/folders", "/private/tmp", home + "/library"
        ]
        if systemFolders.contains(lowerPath) { return .system }
        
        var statBuf = stat()
        if lstat(path, &statBuf) == 0 {
            // Check for system restricted flag (SIP)
            if statBuf.st_flags & UInt32(SF_RESTRICTED) != 0 {
                return .sip
            }
        }
        
        return nil
    }
    
    /// Moves items to the Trash. Refuses protected items and anything that touches `excluded`.
    public static func trash(_ urls: [URL], excluding excluded: [String] = []) -> [ItemResult] {
        trashRecording(urls, excluding: excluded).results
    }
    
    /// Like `trash`, and also says where each item went, so that it can be put back (F11.2).
    public static func trashRecording(_ urls: [URL], excluding excluded: [String] = []) -> (results: [ItemResult], records: [TrashedItem]) {
        var results: [ItemResult] = []
        var records: [TrashedItem] = []
        for url in urls {
            if let reason = refusal(for: url, excluding: excluded) {
                results.append(.failure(url, reason))
                continue
            }
            do {
                var outURL: NSURL?
                try FileManager.default.trashItem(at: url, resultingItemURL: &outURL)
                results.append(.success(url))
                if let trashed = outURL as URL? {
                    records.append(TrashedItem(original: url, trashed: trashed))
                }
            } catch {
                results.append(.failure(url, error.localizedDescription))
            }
        }
        return (results, records)
    }
    
    /// Deletes items without the Trash. Refuses the same items as `trash`.
    public static func deleteNow(_ urls: [URL], excluding excluded: [String] = []) -> [ItemResult] {
        urls.map { url in
            if let reason = refusal(for: url, excluding: excluded) { return .failure(url, reason) }
            do {
                try FileManager.default.removeItem(at: url)
                return .success(url)
            } catch {
                return .failure(url, error.localizedDescription)
            }
        }
    }
    
    private static func refusal(for url: URL, excluding excluded: [String]) -> String? {
        if let reason = isProtected(url) { return reason.rawValue }
        if ExclusionList.touches(realPath(url), excluded) || ExclusionList.touches(url.path, excluded) {
            return "This is on your list of things never to clean."
        }
        return nil
    }
}
