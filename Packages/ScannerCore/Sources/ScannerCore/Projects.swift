import Foundation

/// A folder in a project that a tool can make again.
public struct DeveloperProject: Sendable, Identifiable, Equatable {
    public enum Kind: String, Sendable, CaseIterable {
        case flutter, node, godot, python
        
        public var toolkit: String {
            switch self {
            case .flutter: "Flutter"
            case .node: "Node.js"
            case .godot: "Godot"
            case .python: "Python"
            }
        }
        
        public var artifactName: String {
            switch self {
            case .flutter: "Build folders"
            case .node: "Idle node_modules"
            case .godot: "Import caches"
            case .python: "Virtual environments"
            }
        }
        
        var after: String {
            switch self {
            case .flutter: "The next build starts from scratch."
            case .node: "Run npm install in a project to bring them back."
            case .godot: "Godot imports the files again when you open the project."
            case .python: "Create the environment again and install its packages."
            }
        }
        
        var group: CleanupGroup {
            switch self {
            case .flutter, .godot: .buildFiles
            case .node: .idleDependencies
            case .python: .environments
            }
        }
        
        /// How long a project must be untouched before its files are offered.
        var idleDays: Double {
            switch self {
            case .flutter: 7
            case .godot: 30
            case .node, .python: 60
            }
        }
    }
    
    public let kind: Kind
    public let folder: URL
    public let artifact: URL
    public let lastChange: Date
    public let isActive: Bool
    public var bytes: UInt64 = 0
    
    public var id: String { artifact.path }
    public var name: String { folder.lastPathComponent }
}

/// Finds projects below a folder by their marker files. Reads names and dates, never file contents.
struct ProjectFinder {
    let now: Date
    var maxDepth = 6
    
    private static let skipped: Set<String> = [
        "Library", "Applications", "Pictures", "Movies", "Music", "Public", "node_modules", "build", "Pods", "venv"
    ]
    
    func projects(in root: URL) -> [DeveloperProject] {
        var found: [DeveloperProject] = []
        var changes: [String: Date?] = [:]
        var pending: [(folder: URL, depth: Int, repository: URL?)] = [(root, 0, nil)]
        while let (folder, depth, outer) = pending.popLast(), !Task.isCancelled {
            let names = Set((try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? [])
            // Parts of one repository count as one project: work on any of them keeps all of them in use.
            let repository = names.contains(".git") && depth > 0 ? (outer ?? folder) : outer
            found += artifacts(in: folder, names: names) {
                let project = repository ?? folder
                if let known = changes[project.path] { return known }
                let change = Self.lastChange(in: project)
                changes[project.path] = .some(change)
                return change
            }
            guard depth < maxDepth else { continue }
            for name in names where !name.hasPrefix(".") && !Self.skipped.contains(name) {
                let url = folder.appendingPathComponent(name)
                if Self.isFolder(url) { pending.append((url, depth + 1, repository)) }
            }
        }
        return found
    }
    
    private func artifacts(in folder: URL, names: Set<String>, lastChange findChange: () -> Date?) -> [DeveloperProject] {
        var matches: [(DeveloperProject.Kind, String)] = []
        if names.contains("pubspec.yaml"), names.contains("build") { matches.append((.flutter, "build")) }
        if names.contains("package.json"), names.contains("node_modules") { matches.append((.node, "node_modules")) }
        if names.contains("project.godot"), names.contains(".godot") { matches.append((.godot, ".godot")) }
        for name in [".venv", "venv"] where names.contains(name) {
            if TrashActions.exists(folder.appendingPathComponent(name).appendingPathComponent("pyvenv.cfg")) {
                matches.append((.python, name))
            }
        }
        matches.removeAll { !Self.isFolder(folder.appendingPathComponent($0.1)) }
        guard !matches.isEmpty else { return [] }
        
        let lastChange = findChange() ?? now
        return matches.map { kind, name in
            DeveloperProject(
                kind: kind, folder: folder, artifact: folder.appendingPathComponent(name), lastChange: lastChange,
                isActive: now.timeIntervalSince(lastChange) < kind.idleDays * 86400
            )
        }
    }
    
    /// Whether `url` is a folder. False for symlinks to one.
    private static func isFolder(_ url: URL) -> Bool {
        (try? FileManager.default.attributesOfItem(atPath: url.path))?[.type] as? FileAttributeType == .typeDirectory
    }
    
    /// The newest change to the project's own files, or nil if there are too many to be sure.
    static func lastChange(in folder: URL, limit: Int = 20_000) -> Date? {
        var newest = Date.distantPast
        for name in ["index", "HEAD"] {
            let url = folder.appendingPathComponent(".git").appendingPathComponent(name)
            if CleanupInspector.isRealItem(url) { newest = max(newest, CleanupInspector.modified(url)) }
        }
        var seen = 0
        var pending = [folder]
        while let current = pending.popLast() {
            for url in CleanupInspector.contents(of: current) {
                let name = url.lastPathComponent
                if skipped.contains(name) || name.hasPrefix(".") { continue }
                seen += 1
                if seen > limit { return nil }
                if isFolder(url) {
                    pending.append(url)
                } else {
                    newest = max(newest, CleanupInspector.modified(url))
                }
            }
        }
        return newest == .distantPast ? nil : newest
    }
}
