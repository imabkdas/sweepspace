import Foundation

/// What one scheduled check read (F18).
public struct HealthReading: Codable, Sendable, Equatable {
    public let date: Date
    public let freeStorage: UInt64
    public let memoryTotal: UInt64
    public let memoryUsed: UInt64
    public let swapUsed: UInt64
    public let isMemoryCritical: Bool
    /// App name to bytes of memory.
    public let apps: [String: UInt64]
    
    public init(
        date: Date, freeStorage: UInt64, memoryTotal: UInt64, memoryUsed: UInt64, swapUsed: UInt64,
        isMemoryCritical: Bool, apps: [String: UInt64]
    ) {
        self.date = date
        self.freeStorage = freeStorage
        self.memoryTotal = memoryTotal
        self.memoryUsed = memoryUsed
        self.swapUsed = swapUsed
        self.isMemoryCritical = isMemoryCritical
        self.apps = apps
    }
}

/// A change that is worth a notification.
public enum HealthFinding: Codable, Sendable, Equatable {
    case memoryCritical
    case swapGrew(bytes: UInt64, since: Date)
    case appGrew(name: String, bytes: UInt64, usual: UInt64)
    case storageDropped(bytes: UInt64, since: Date)
}

/// One check and what it found.
public struct HealthEntry: Codable, Sendable, Equatable, Identifiable {
    public let reading: HealthReading
    public let findings: [HealthFinding]
    public var id: Date { reading.date }
}

/// Compares each check with earlier ones, and reports a change once (F18.2).
public struct HealthHistory: Codable, Sendable, Equatable {
    private struct Mark: Codable, Sendable, Equatable {
        var bytes: UInt64
        var date: Date
    }
    
    /// Oldest first.
    public private(set) var entries: [HealthEntry] = []
    /// The most free space, and the least swap, since the last report. Slow changes add up against these.
    private var storageMark: Mark?
    private var swapMark: Mark?
    
    public init() {}
    
    static let entriesKept = 200
    static let appGrowth: UInt64 = 1 << 30
    
    /// Whether the next check is due. A clock that was set back does not hold up the checks.
    public func isDue(every seconds: TimeInterval, now: Date = Date()) -> Bool {
        guard let last = entries.last?.reading.date else { return true }
        let passed = now.timeIntervalSince(last)
        return passed >= seconds || passed < 0
    }
    
    /// Adds a reading and returns the major changes since the earlier ones.
    @discardableResult
    public mutating func add(_ reading: HealthReading, storageDrop: UInt64) -> [HealthFinding] {
        var findings: [HealthFinding] = []
        let previous = entries.last?.reading
        
        if reading.isMemoryCritical, let previous, !previous.isMemoryCritical { findings.append(.memoryCritical) }
        
        if let mark = swapMark, reading.swapUsed > mark.bytes {
            let growth = reading.swapUsed - mark.bytes
            // Swap moves by a few gigabytes in normal use.
            if growth >= max(4 << 30, reading.memoryTotal / 4) {
                findings.append(.swapGrew(bytes: growth, since: mark.date))
                swapMark = Mark(bytes: reading.swapUsed, date: reading.date)
            }
        } else {
            swapMark = Mark(bytes: reading.swapUsed, date: reading.date)
        }
        
        for (name, bytes) in reading.apps.sorted(by: { $0.value > $1.value }) {
            guard let usual = usualMemory(of: name), Self.isUnusual(bytes, usual: usual) else { continue }
            // Reported already, if it was unusual at the last check too.
            if let before = previous?.apps[name], Self.isUnusual(before, usual: usual) { continue }
            findings.append(.appGrew(name: name, bytes: bytes, usual: usual))
        }
        
        if let mark = storageMark, reading.freeStorage < mark.bytes {
            let drop = mark.bytes - reading.freeStorage
            if drop >= max(1, storageDrop) {
                findings.append(.storageDropped(bytes: drop, since: mark.date))
                storageMark = Mark(bytes: reading.freeStorage, date: reading.date)
            }
        } else {
            storageMark = Mark(bytes: reading.freeStorage, date: reading.date)
        }
        
        entries.append(HealthEntry(reading: reading, findings: findings))
        entries.removeFirst(max(0, entries.count - Self.entriesKept))
        return findings
    }
    
    /// The median of up to 20 earlier checks. Nil until there are three.
    private func usualMemory(of name: String) -> UInt64? {
        let values = entries.compactMap { $0.reading.apps[name] }.suffix(20).sorted()
        return values.count >= 3 ? values[values.count / 2] : nil
    }
    
    private static func isUnusual(_ bytes: UInt64, usual: UInt64) -> Bool {
        bytes >= usual + max(appGrowth, usual / 2)
    }
}
