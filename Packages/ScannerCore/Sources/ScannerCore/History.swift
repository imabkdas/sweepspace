import Foundation

/// Free space at one moment.
public struct SpaceSample: Codable, Sendable, Equatable {
    public let date: Date
    public let free: UInt64
    
    public init(date: Date, free: UInt64) {
        self.date = date
        self.free = free
    }
}

/// The sizes of the larger folders after one full scan.
public struct FolderSnapshot: Codable, Sendable, Equatable {
    public let date: Date
    /// Path to allocated bytes.
    public let folders: [String: UInt64]
    
    public init(date: Date, folders: [String: UInt64]) {
        self.date = date
        self.folders = folders
    }
}

/// A folder that grew or shrank.
public struct FolderChange: Sendable, Equatable, Identifiable {
    public let path: String
    public let bytes: Int64
    public var id: String { path }
}

/// What SpaceSweep remembers about storage (F14). Folder names and sizes only, kept on this Mac.
public struct StorageHistory: Codable, Sendable, Equatable {
    public private(set) var samples: [SpaceSample] = []
    public private(set) var snapshots: [FolderSnapshot] = []
    
    public init() {}
    
    static let daysKept = 90.0
    
    public mutating func add(_ sample: SpaceSample, calendar: Calendar = .current) {
        samples.append(sample)
        samples = Self.thinned(samples, now: sample.date, fullDays: 2, calendar: calendar, date: \.date)
    }
    
    public mutating func add(_ snapshot: FolderSnapshot, calendar: Calendar = .current) {
        snapshots.append(snapshot)
        snapshots = Self.thinned(snapshots, now: snapshot.date, fullDays: 0, calendar: calendar, date: \.date)
    }
    
    /// Keeps everything of the last `fullDays`, the last entry of each earlier day, and nothing older than 90 days.
    private static func thinned<T>(
        _ entries: [T], now: Date, fullDays: Double, calendar: Calendar, date: KeyPath<T, Date>
    ) -> [T] {
        let sorted = entries.sorted { $0[keyPath: date] < $1[keyPath: date] }
        return sorted.enumerated().filter { index, entry in
            let age = now.timeIntervalSince(entry[keyPath: date])
            if age > daysKept * 86400 { return false }
            if age < fullDays * 86400 { return true }
            guard index + 1 < sorted.count else { return true }
            return !calendar.isDate(entry[keyPath: date], inSameDayAs: sorted[index + 1][keyPath: date])
        }.map(\.element)
    }
    
    /// The samples of the last `days`, oldest first.
    public func samples(lastDays days: Double, now: Date = Date()) -> [SpaceSample] {
        samples.filter { now.timeIntervalSince($0.date) <= days * 86400 }
    }
    
    /// Compares the newest scan with the oldest one in the period. Nil until there are two scans in it.
    public func comparison(lastDays days: Double, now: Date = Date()) -> (from: Date, to: Date, changes: [FolderChange])? {
        let period = snapshots.filter { now.timeIntervalSince($0.date) <= days * 86400 }
        guard let first = period.first, let last = period.last, first.date < last.date else { return nil }
        return (first.date, last.date, Self.changes(from: first.folders, to: last.folders))
    }
    
    /// Days until the disk is full if it keeps filling as it did in `samples`. Nil if that is far off or uncertain.
    public static func daysUntilFull(_ samples: [SpaceSample]) -> Int? {
        guard samples.count >= 3, let first = samples.first, let last = samples.last else { return nil }
        let days = last.date.timeIntervalSince(first.date) / 86400
        guard days >= 2, first.free > last.free else { return nil }
        let left = Double(last.free) / (Double(first.free - last.free) / days)
        return left <= 60 ? Int(left.rounded()) : nil
    }
    
    /// The folders that explain the difference, largest first. No folder is inside another one of the result.
    static func changes(from old: [String: UInt64], to new: [String: UInt64], minimum: Int64 = 100_000_000) -> [FolderChange] {
        let paths = Set(old.keys).union(new.keys)
        func delta(_ path: String) -> Int64 { Int64(new[path] ?? 0) - Int64(old[path] ?? 0) }
        
        var children: [String: [String]] = [:]
        var roots: [String] = []
        for path in paths {
            var parent = path
            var found = false
            while parent != "/" {
                parent = (parent as NSString).deletingLastPathComponent
                if parent.isEmpty { break }
                if paths.contains(parent) {
                    found = true
                    break
                }
            }
            if found { children[parent, default: []].append(path) } else { roots.append(path) }
        }
        
        var result: [FolderChange] = []
        var pending = roots
        while let path = pending.popLast() {
            let own = delta(path)
            let changed = KnownFolder.name(for: path) == nil ? (children[path] ?? []).filter { abs(delta($0)) >= minimum } : []
            let explained = changed.reduce(0) { $0 + delta($1) }
            if !changed.isEmpty, abs(own - explained) <= max(minimum, abs(own) / 3) {
                pending += changed
            } else if abs(own) >= minimum {
                result.append(FolderChange(path: path, bytes: own))
            }
        }
        return result.sorted { abs($0.bytes) == abs($1.bytes) ? $0.path < $1.path : abs($0.bytes) > abs($1.bytes) }
    }
}

/// Plain names for folders whose own name says little.
public enum KnownFolder {
    private static let names: [(suffix: String, name: String)] = [
        ("/Library/Developer/Xcode/DerivedData", "Xcode DerivedData"),
        ("/Library/Developer/Xcode/Archives", "Xcode archives"),
        ("/Library/Developer/Xcode/iOS DeviceSupport", "iOS device support"),
        ("/Library/Developer/CoreSimulator", "Simulators"),
        ("/Library/Android/sdk", "Android SDK"),
        ("/.android/avd", "Android emulators"),
        ("/.gradle", "Gradle"),
        ("/.pub-cache", "Pub cache"),
        ("/.npm", "npm cache"),
        ("/.ollama", "Ollama models"),
        ("/Library/Caches", "App caches"),
        ("/Downloads", "Downloads"),
        ("/.Trash", "Trash"),
        ("/private/var/vm", "Swap files")
    ]
    
    public static func name(for path: String) -> String? {
        names.first { path.hasSuffix($0.suffix) }?.name
    }
    
    /// Whether the Developer screen offers this folder.
    public static func isDeveloper(_ path: String) -> Bool {
        ["/Library/Developer/", "/Library/Android/", "/.android/", "/.gradle", "/.pub-cache", "/.npm", "/.ollama"]
            .contains { path.contains($0) }
    }
}

extension TreeStore {
    /// The sizes of folders that use at least `minimumBytes`, for the history.
    public func folderSizes(root: String, minimumBytes: UInt64 = 50_000_000, maxDepth: Int = 7) -> [String: UInt64] {
        guard let first = nodes.first else { return [:] }
        var result: [String: UInt64] = [root: first.allocatedBytes]
        var pending: [(id: UInt32, path: String, depth: Int)] = [(0, root, 0)]
        while let (id, path, depth) = pending.popLast() {
            guard depth < maxDepth else { continue }
            for child in children(of: id) where child.kind != NodeKind.file.rawValue && child.allocatedBytes >= minimumBytes {
                let name = String(decoding: child.nameBytes, as: UTF8.self)
                let childPath = path.hasSuffix("/") ? path + name : path + "/" + name
                result[childPath] = child.allocatedBytes
                pending.append((child.id, childPath, depth + 1))
            }
        }
        return result
    }
}
