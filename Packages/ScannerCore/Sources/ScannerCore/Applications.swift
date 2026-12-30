import Foundation

/// An installed app and the files that belong to it (F15).
public struct InstalledApp: Sendable, Identifiable, Equatable {
    public let bundleID: String
    public let name: String
    public let url: URL
    public var bytes: UInt64
    public var related: [RelatedFile]
    
    public var id: String { url.path }
    public var relatedBytes: UInt64 { related.reduce(0) { $0 + $1.bytes } }
}

/// A file or folder that an app left in the user's Library.
public struct RelatedFile: Sendable, Identifiable, Equatable {
    public let url: URL
    /// Such as "Caches" or "Settings".
    public let kind: String
    /// Whether it can hold documents or accounts. Such files are not ticked for the user.
    public let holdsUserData: Bool
    public var bytes: UInt64
    /// False if macOS does not let the app look inside, so that `bytes` says nothing.
    public var isReadable = true
    
    public var id: String { url.path }
}

/// Finds apps and their files. Reads only.
public struct ApplicationInspector: Sendable {
    let folders: [URL]
    let library: URL
    let measure: @Sendable (URL) -> UInt64
    
    public init(
        folders: [URL] = [
            URL(fileURLWithPath: "/Applications"),
            FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Applications")
        ],
        library: URL = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library"),
        measure: @escaping @Sendable (URL) -> UInt64 = { DiskUsage.allocatedSize(of: $0) }
    ) {
        self.folders = folders
        self.library = library
        self.measure = measure
    }
    
    private static let places: [(folder: String, suffix: String, kind: String, holdsUserData: Bool)] = [
        ("Caches", "", "Caches", false),
        ("HTTPStorages", "", "Web data", false),
        ("Saved Application State", ".savedState", "Window positions", false),
        ("Logs", "", "Logs", false),
        ("Preferences", ".plist", "Settings", false),
        ("WebKit", "", "Web data", true),
        ("Containers", "", "App data", true),
        ("Application Support", "", "App data", true)
    ]
    
    /// All apps with their sizes, largest first. Stops early if the task is cancelled.
    public func apps() -> [InstalledApp] {
        var apps = bundles()
        let ids = apps.map(\.bundleID)
        let entries = libraryEntries()
        for index in apps.indices {
            if Task.isCancelled { break }
            let app = apps[index]
            apps[index].bytes = measure(app.url)
            apps[index].related = entries.filter { entry in
                if entry.kind == "App data", entry.name == app.name { return true }
                return Self.owner(of: entry.name, among: ids) == app.bundleID
            }.map { relatedFile($0.url, $0.kind, holdsUserData: $0.holdsUserData) }
            apps[index].related += folders(namedAfterMakerOf: apps[index])
        }
        return apps.sorted { $0.bytes + $0.relatedBytes > $1.bytes + $1.relatedBytes }
    }
    
    /// Files in folders such as `Google/Chrome`, which no bundle ID leads to.
    private func folders(namedAfterMakerOf app: InstalledApp) -> [RelatedFile] {
        CleanupInspector.knownCaches.filter { $0.app == app.bundleID }
            .flatMap { known in
                [("Caches", "Caches", false), ("Application Support", "App data", true)].map { place, kind, holdsUserData in
                    (url: library.appendingPathComponent(place).appendingPathComponent(known.folder), kind: kind, holdsUserData: holdsUserData)
                }
            }
            .filter { file in CleanupInspector.isRealItem(file.url) && !app.related.contains { $0.url.path == file.url.path } }
            .map { relatedFile($0.url, $0.kind, holdsUserData: $0.holdsUserData) }
    }
    
    /// Files whose app seems to be gone. Leaves out Apple's, and those of any maker with an app still installed.
    public func leftovers(isInstalled: @Sendable (String) -> Bool) -> [RelatedFile] {
        let makers = Set(bundles().map { Self.maker(of: $0.bundleID) })
        return libraryEntries().filter { entry in
            guard Self.looksLikeBundleID(entry.name) else { return false }
            let maker = Self.maker(of: entry.name)
            return maker != "com.apple" && maker != "org.swift" && !makers.contains(maker) && !isInstalled(entry.name)
        }.map { relatedFile($0.url, $0.kind, holdsUserData: $0.holdsUserData) }
            .filter { $0.bytes >= 1_000_000 }
            .sorted { $0.bytes > $1.bytes }
    }
    
    private func relatedFile(_ url: URL, _ kind: String, holdsUserData: Bool) -> RelatedFile {
        RelatedFile(
            url: url, kind: kind, holdsUserData: holdsUserData, bytes: measure(url),
            isReadable: FileManager.default.isReadableFile(atPath: url.path) && Self.canList(url)
        )
    }
    
    /// Asks for the contents, because macOS can block a folder whose permissions allow reading.
    private static func canList(_ url: URL) -> Bool {
        var isFolder: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isFolder), isFolder.boolValue else { return true }
        return (try? FileManager.default.contentsOfDirectory(atPath: url.path)) != nil
    }
    
    private func bundles() -> [InstalledApp] {
        var apps: [InstalledApp] = []
        for folder in folders {
            // Some makers put their apps one folder deeper.
            for item in CleanupInspector.contents(of: folder) {
                let candidates = item.pathExtension == "app" ? [item] : CleanupInspector.contents(of: item)
                for url in candidates where url.pathExtension == "app" {
                    guard let info = NSDictionary(contentsOf: url.appendingPathComponent("Contents/Info.plist")),
                          let id = info["CFBundleIdentifier"] as? String, !id.lowercased().hasPrefix("com.apple.safari")
                    else { continue }
                    apps.append(InstalledApp(
                        bundleID: id, name: url.deletingPathExtension().lastPathComponent, url: url, bytes: 0, related: []
                    ))
                }
            }
        }
        return apps
    }
    
    private struct Entry {
        let url: URL
        let name: String
        let kind: String
        let holdsUserData: Bool
    }
    
    private func libraryEntries() -> [Entry] {
        Self.places.flatMap { place in
            CleanupInspector.contents(of: library.appendingPathComponent(place.folder)).compactMap { url in
                var name = url.lastPathComponent
                if !place.suffix.isEmpty {
                    guard name.hasSuffix(place.suffix) else { return nil }
                    name.removeLast(place.suffix.count)
                }
                return Entry(url: url, name: name, kind: place.kind, holdsUserData: place.holdsUserData)
            }
        }
    }
    
    /// The installed app that a file name belongs to. The longest match wins, so that the files of
    /// `com.maker.app.beta` never count as files of `com.maker.app`.
    static func owner(of name: String, among ids: [String]) -> String? {
        let name = name.lowercased()
        return ids.filter { name == $0.lowercased() || name.hasPrefix($0.lowercased() + ".") }.max { $0.count < $1.count }
    }
    
    static func maker(of bundleID: String) -> String {
        bundleID.lowercased().split(separator: ".").prefix(2).joined(separator: ".")
    }
    
    static func looksLikeBundleID(_ name: String) -> Bool {
        let parts = name.split(separator: ".", omittingEmptySubsequences: false)
        let first = ["com", "org", "net", "io", "app", "dev", "co", "me", "ai", "de", "uk", "fr", "us"]
        return parts.count >= 3 && first.contains(parts[0].lowercased()) && parts.allSatisfy { !$0.isEmpty }
    }
}
