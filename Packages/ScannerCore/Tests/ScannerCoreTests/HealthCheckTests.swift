import Foundation
import Testing
@testable import ScannerCore

/// F18.2
@Suite struct HealthCheckTests {
    private let gb: UInt64 = 1 << 30
    
    private func reading(
        _ hour: Double, free: UInt64 = 100, swap: UInt64 = 0, critical: Bool = false, apps: [String: UInt64] = [:]
    ) -> HealthReading {
        HealthReading(
            date: Date(timeIntervalSince1970: hour * 3600), freeStorage: free * gb, memoryTotal: 8 * gb, memoryUsed: 6 * gb,
            swapUsed: swap * gb, isMemoryCritical: critical, apps: apps
        )
    }
    
    @Test func firstCheckReportsNothing() {
        var history = HealthHistory()
        #expect(history.isDue(every: 3600))
        #expect(history.add(reading(0, free: 1, swap: 9, critical: true, apps: ["A": 7 * gb]), storageDrop: 10 * gb).isEmpty)
        #expect(!history.isDue(every: 3600, now: Date(timeIntervalSince1970: 3599)))
        #expect(history.isDue(every: 3600, now: Date(timeIntervalSince1970: 3600)))
        #expect(history.isDue(every: 3600, now: Date(timeIntervalSince1970: -5)))
    }
    
    @Test func slowStorageDropsAddUpAndAreReportedOnce() {
        var history = HealthHistory()
        #expect(history.add(reading(0, free: 100), storageDrop: 10 * gb).isEmpty)
        #expect(history.add(reading(1, free: 95), storageDrop: 10 * gb).isEmpty)
        #expect(history.add(reading(2, free: 90), storageDrop: 10 * gb)
                == [.storageDropped(bytes: 10 * gb, since: Date(timeIntervalSince1970: 0))])
        #expect(history.add(reading(3, free: 90), storageDrop: 10 * gb).isEmpty)
        #expect(history.add(reading(4, free: 120), storageDrop: 10 * gb).isEmpty)
        #expect(history.add(reading(5, free: 109), storageDrop: 10 * gb).count == 1)
    }
    
    @Test func reportsCriticalMemoryAndSwapOnce() {
        var history = HealthHistory()
        #expect(history.add(reading(0, swap: 4), storageDrop: gb).isEmpty)
        #expect(history.add(reading(1, swap: 7), storageDrop: gb).isEmpty)
        #expect(history.add(reading(2, swap: 8, critical: true), storageDrop: gb)
                == [.memoryCritical, .swapGrew(bytes: 4 * gb, since: Date(timeIntervalSince1970: 0))])
        #expect(history.add(reading(3, swap: 8, critical: true), storageDrop: gb).isEmpty)
    }
    
    @Test func reportsAnAppThatUsesMuchMoreThanUsual() {
        var history = HealthHistory()
        for hour in 0..<3 {
            #expect(history.add(reading(Double(hour), apps: ["Editor": gb, "Big": 4 * gb]), storageDrop: gb).isEmpty)
        }
        let grown: [String: UInt64] = ["Editor": 2 * gb, "Big": 5 * gb, "New": 6 * gb]
        #expect(history.add(reading(3, apps: grown), storageDrop: gb) == [.appGrew(name: "Editor", bytes: 2 * gb, usual: gb)])
        #expect(history.add(reading(4, apps: grown), storageDrop: gb).isEmpty)
    }
    
    @Test func keepsALimitedNumberAndSurvivesSaving() throws {
        var history = HealthHistory()
        for hour in 0..<250 { history.add(reading(Double(hour)), storageDrop: gb) }
        #expect(history.entries.count == HealthHistory.entriesKept)
        #expect(history.entries.last?.reading.date == Date(timeIntervalSince1970: 249 * 3600))
        #expect(try JSONDecoder().decode(HealthHistory.self, from: JSONEncoder().encode(history)) == history)
    }
}
