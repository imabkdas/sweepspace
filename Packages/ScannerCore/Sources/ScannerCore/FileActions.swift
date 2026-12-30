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
    
    public static func trash(_ urls: [URL]) -> [ItemResult] {
        var results: [ItemResult] = []
        for url in urls {
            if let reason = isProtected(url) {
                results.append(.failure(url, reason.rawValue))
                continue
            }
            do {
                var outURL: NSURL?
                try FileManager.default.trashItem(at: url, resultingItemURL: &outURL)
                results.append(.success(url))
            } catch {
                results.append(.failure(url, error.localizedDescription))
            }
        }
        return results
    }
    
    public static func deleteNow(_ urls: [URL]) -> [ItemResult] {
        var results: [ItemResult] = []
        for url in urls {
            if let reason = isProtected(url) {
                results.append(.failure(url, reason.rawValue))
                continue
            }
            do {
                try FileManager.default.removeItem(at: url)
                results.append(.success(url))
            } catch {
                results.append(.failure(url, error.localizedDescription))
            }
        }
        return results
    }
}
