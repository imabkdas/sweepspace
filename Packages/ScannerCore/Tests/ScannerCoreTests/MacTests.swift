import Testing
import Foundation
@testable import ScannerCore

@Suite struct DuplicateTests {
    private func groups(in root: URL) async -> [DuplicateGroup] {
        for await event in DuplicateFinder(minimumBytes: 1000).find(in: [root]) {
            if case .done(let groups) = event { return groups }
        }
        return []
    }
    
    /// Writes real blocks, because a copy made with FileManager would be a clone.
    private func write(_ byte: UInt8, _ url: URL, count: Int = 100_000) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(repeating: byte, count: count).write(to: url)
    }
    
    @Test func findsEqualContentsUnderOtherNames() async throws {
        try await withTestFolder { root in
            try write(1, root.appendingPathComponent("Downloads/copy.mov"))
            try write(1, root.appendingPathComponent("Movies/trip.mov"))
            try write(2, root.appendingPathComponent("Movies/other.mov"))
            var late = Data(repeating: 1, count: 100_000)
            late[99_999] = 9
            try late.write(to: root.appendingPathComponent("Movies/almost.mov"))
            
            let found = await groups(in: root)
            #expect(found.count == 1)
            #expect(found.first?.files.map(\.lastPathComponent) == ["trip.mov", "copy.mov"])
        }
    }
    
    /// F16.3: removing a clone or a hard link frees nothing.
    @Test func leavesOutCopiesThatShareSpace() async throws {
        try await withTestFolder { root in
            let file = root.appendingPathComponent("a.bin")
            try write(1, file)
            try FileManager.default.linkItem(at: file, to: root.appendingPathComponent("link.bin"))
            try FileManager.default.copyItem(at: file, to: root.appendingPathComponent("clone.bin"))
            #expect(await groups(in: root).isEmpty)
        }
    }
    
    @Test func checksContentsAgain() async throws {
        try await withTestFolder { root in
            let a = root.appendingPathComponent("a"), b = root.appendingPathComponent("b")
            try write(1, a)
            try write(1, b)
            #expect(DuplicateFinder.areIdentical(a, b))
            #expect(!DuplicateFinder.areIdentical(a, a))
            try write(2, b)
            #expect(!DuplicateFinder.areIdentical(a, b))
        }
    }
}

@Suite struct SystemMonitorTests {
    @Test func readsBatteryHealth() {
        let reading = SystemMonitor.battery(from: ["DesignCapacity": 5000, "NominalChargeCapacity": 4050, "CycleCount": 210])
        #expect(reading == BatteryReading(health: 81, cycles: 210))
        #expect(SystemMonitor.battery(from: ["CycleCount": 210]) == nil)
    }
    
    @Test func readsPlausibleFigures() throws {
        let memory = try #require(SystemMonitor.memory())
        #expect(memory.used > 0)
        #expect(memory.used <= memory.total)
        let ticks = try #require(SystemMonitor.processor())
        #expect(ticks.busy <= ticks.total)
        #expect(ticks.load(since: ticks) == 0)
        let cores = SystemMonitor.cores()
        #expect(cores.count == ProcessInfo.processInfo.processorCount)
        #expect(cores.allSatisfy { $0.busy <= $0.total })
        if let power = SystemMonitor.power() { #expect((0...1).contains(power.charge)) }
        let pid = ProcessInfo.processInfo.processIdentifier
        #expect(try #require(SystemMonitor.memory(ofApps: [pid])[pid]) > 1_000_000)
    }
}

@Suite struct TrashSafetyTests {
    @Test func refusesExcludedItems() async throws {
        try await withTestFolder { root in
            let file = try makeFile(root, "keep/a.txt")
            for result in [FileActions.trash([file], excluding: [root.path + "/keep"]), FileActions.deleteNow([file], excluding: [root.path + "/keep"])] {
                guard case .failure = result[0] else {
                    Issue.record("Expected a failure")
                    return
                }
            }
            #expect(FileManager.default.fileExists(atPath: file.path))
        }
    }
    
    @Test func measuresFoldersButNotSymlinks() async throws {
        try await withTestFolder { root in
            try makeFile(root, "a/b.bin", String(repeating: "x", count: 200_000))
            let link = root.appendingPathComponent("link")
            try FileManager.default.createSymbolicLink(at: link, withDestinationURL: root.appendingPathComponent("a"))
            #expect(DiskUsage.allocatedSize(of: root.appendingPathComponent("a")) >= 200_000)
            #expect(DiskUsage.allocatedSize(of: link) == 0)
        }
    }
    
    @Test func listsLargeFoldersForTheHistory() async throws {
        try await withTestFolder { root in
            try makeFile(root, "big/deep/a.bin", String(repeating: "x", count: 300_000))
            try makeFile(root, "small/a.bin")
            var store: TreeStore?
            for await event in Scanner().scan(root: root, options: ScanOptions()) {
                if case .done(let result) = event { store = result }
            }
            let sizes = try #require(store).folderSizes(root: "/r", minimumBytes: 200_000)
            #expect(Set(sizes.keys) == ["/r", "/r/big", "/r/big/deep"])
        }
    }
}
