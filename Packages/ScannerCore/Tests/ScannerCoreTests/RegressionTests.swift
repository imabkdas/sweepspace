import Testing
import Foundation
@testable import ScannerCore

/// Runs `body` with a new temp folder, then deletes the folder.
private func withTempFolder<T>(_ body: (URL) async throws -> T) async throws -> T {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: folder) }
    return try await body(folder)
}

private func write(_ kilobytes: Int, to url: URL) throws {
    try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    try Data(repeating: 1, count: kilobytes * 1024).write(to: url)
}

private func scan(_ root: URL, options: ScanOptions = ScanOptions()) async -> [ScanEvent] {
    var events: [ScanEvent] = []
    for await event in Scanner().scan(root: root, options: options) { events.append(event) }
    return events
}

private func scanStore(_ root: URL, options: ScanOptions = ScanOptions()) async throws -> TreeStore {
    guard case .done(let store) = try #require(await scan(root, options: options).last) else {
        throw CocoaError(.fileReadUnknown)
    }
    return store
}

@Suite struct ScannerRegressionTests {
    @Test func reportsProgressBeforeDone() async throws {
        try await withTempFolder { root in
            try write(64, to: root.appendingPathComponent("a/b.bin"))
            let progress = await scan(root).compactMap { event -> (Int, UInt64)? in
                if case .progress(let count, let bytes, _) = event { return (count, bytes) }
                return nil
            }
            let last = try #require(progress.last)
            #expect(last.0 == 3)
            #expect(last.1 >= 64 * 1024)
        }
    }
    
    @Test func unreadableRootIsAnError() async throws {
        let events = await scan(URL(fileURLWithPath: "/nonexistent-\(UUID().uuidString)"))
        #expect(events.count == 1)
        guard case .error = events.first else {
            Issue.record("Expected an error")
            return
        }
    }
    
    @Test(arguments: [false, true]) func countsHardLinksOnce(insidePackage: Bool) async throws {
        try await withTempFolder { root in
            let folder = insidePackage ? root.appendingPathComponent("Test.app") : root
            let file = folder.appendingPathComponent("file.bin")
            try write(1024, to: file)
            try FileManager.default.linkItem(at: file, to: folder.appendingPathComponent("link.bin"))
            
            let store = try await scanStore(root)
            #expect(store.nodes[0].allocatedBytes >= 1024 * 1024)
            #expect(store.nodes[0].allocatedBytes < 2 * 1024 * 1024)
        }
    }
    
    @Test func hidesPackageContentsUnlessAsked() async throws {
        try await withTempFolder { root in
            try write(64, to: root.appendingPathComponent("Test.app/Contents/data.bin"))
            
            let closed = try await scanStore(root)
            #expect(closed.nodes.count == 2)
            #expect(closed.nodes[1].kind == NodeKind.package.rawValue)
            
            var options = ScanOptions()
            options.lookInsidePackages = true
            let opened = try await scanStore(root, options: options)
            #expect(opened.nodes.count == 4)
            #expect(opened.nodes[0].allocatedBytes == closed.nodes[0].allocatedBytes)
        }
    }
    
    @Test func skipsHiddenFilesWhenAsked() async throws {
        try await withTempFolder { root in
            try write(4, to: root.appendingPathComponent(".hidden"))
            try write(4, to: root.appendingPathComponent("shown"))
            var options = ScanOptions()
            options.includeHiddenFiles = false
            let store = try await scanStore(root, options: options)
            #expect(store.children(of: 0).map { String(decoding: $0.nameBytes, as: UTF8.self) } == ["shown"])
        }
    }
}

@Suite struct TreeRemovalTests {
    @Test func removingUpdatesSizesAndHidesContents() async throws {
        try await withTempFolder { root in
            try write(64, to: root.appendingPathComponent("a/b/big.bin"))
            try write(64, to: root.appendingPathComponent("a/keep.bin"))
            let store = try await scanStore(root)
            let a = try #require(store.nodeID(atPath: ["a"]))
            let b = try #require(store.nodeID(atPath: ["a", "b"]))
            let big = try #require(store.nodeID(atPath: ["a", "b", "big.bin"]))
            
            // An item and its own folder together must be subtracted once.
            let updated = store.removing([b, big])
            
            #expect(updated.nodes[0].allocatedBytes == store.nodes[0].allocatedBytes - store.nodes[Int(b)].allocatedBytes)
            #expect(updated.nodes[0].itemCount == store.nodes[0].itemCount - 2)
            #expect(updated.children(of: a).count == 1)
            #expect(updated.nodes[Int(big)].isRemoved)
            #expect(updated.nodeID(atPath: ["a", "b"]) == nil)
            #expect(!updated.segments(for: 0).contains { $0.nodeID == b || $0.nodeID == big })
        }
    }
    
    @Test func neverRemovesTheRoot() {
        let root = Node(id: 0, parent: 0, nameBytes: [], kind: 1, flags: 0, allocatedBytes: 5, logicalBytes: 5, itemCount: 1, children: 0..<0)
        #expect(TreeStore(nodes: [root]).removing([0]).nodes[0].isRemoved == false)
    }
}

@Suite struct VolumeSpaceTests {
    @Test(arguments: [
        VolumeInfo(capacity: 1000, free: 200, purgeable: 100),
        VolumeInfo(capacity: 1000, free: 100, purgeable: 300),
        VolumeInfo(capacity: 1000, free: 100, purgeable: 5000),
        VolumeInfo(capacity: 300, free: 200, purgeable: 100)
    ])
    func segmentsFillTheCircleExactly(volume: VolumeInfo) throws {
        let root = Node(id: 0, parent: 0, nameBytes: [], kind: 1, flags: 0, allocatedBytes: 400, logicalBytes: 400, itemCount: 2, children: 1..<2)
        let child = Node(id: 1, parent: 0, nameBytes: [65], kind: 0, flags: 0, allocatedBytes: 400, logicalBytes: 400, itemCount: 1, children: 0..<0)
        
        let ring = TreeStore(nodes: [root, child]).segments(for: 0, volumeInfo: volume).filter { $0.ring == 1 }
        #expect(abs(ring.reduce(0) { $0 + $1.endDegrees - $1.startDegrees } - 360) < 0.001)
        #expect(try #require(ring.map(\.endDegrees).max()) < 360.001)
        
        let parts = VolumeBreakdown(volume: volume, scannedBytes: 400)
        #expect(parts.hidden + parts.purgeable + parts.free + 400 == parts.total)
        #expect(parts.free == volume.free)
    }
    
    @Test func foldersAreNotVolumes() async throws {
        #expect(VolumeService.isVolumeRoot(URL(fileURLWithPath: "/")))
        try await withTempFolder { #expect(!VolumeService.isVolumeRoot($0)) }
    }
}

@Suite struct ChartHitTests {
    /// Merged segments carry their parent's ID, so callers must be able to tell them apart.
    @Test func smallerObjectsAreNotTheirParent() {
        let merged = Segment(nodeID: 0, ring: 1, startDegrees: 0, endDegrees: 360, kind: NodeKind.smallerObjects.rawValue, hueKey: 0)
        let tester = HitTester(centerRadius: 40, ringWidth: 30)
        #expect(tester.hit(x: 50, y: 0, centerX: 0, centerY: 0, segments: [merged]) == .segment(merged))
        #expect(tester.hit(x: 10, y: 0, centerX: 0, centerY: 0, segments: [merged]) == .center)
    }
}

@Suite struct ProtectionTests {
    @Test(arguments: [
        "/Users", "/Applications", "/Volumes", "/private", "/private/var", "/private/etc", "/private/etc/hosts",
        "/etc", "/var", "/private/var/db", "/var/db", "/tmp", "/System/Volumes/Data"
    ])
    func protectsSystemFolders(path: String) {
        #expect(FileActions.isProtected(URL(fileURLWithPath: path)) != nil)
    }
    
    @Test func protectsUserLibraryButNotItsContents() {
        let library = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library")
        #expect(FileActions.isProtected(library) != nil)
        #expect(FileActions.isProtected(library.appendingPathComponent("Caches/some.app")) == nil)
    }
    
    @Test func comparesWholePathComponents() {
        #expect(FileActions.isPath("/a/b", inside: "/a"))
        #expect(FileActions.isPath("/a", inside: "/a"))
        #expect(FileActions.isPath("/a", inside: "/"))
        #expect(!FileActions.isPath("/ab", inside: "/a"))
    }
}

@Suite struct CacheInspectorTests {
    @Test func measuresAndClearsCaches() async throws {
        try await withTempFolder { root in
            try write(256, to: root.appendingPathComponent("com.example.closed/data.bin"))
            try write(256, to: root.appendingPathComponent("com.example.Open/data.bin"))
            try write(4, to: root.appendingPathComponent("small/data.bin"))
            
            let items = CacheInspector.items(in: root, minimumBytes: 200 * 1024)
            #expect(Set(items.map(\.name)) == ["com.example.closed", "com.example.Open"])
            
            let result = CacheInspector.clear(root, keepingBundleIDs: ["com.example.open"])
            #expect(result.cleared.count == 2)
            #expect(result.kept.map(\.lastPathComponent) == ["com.example.Open"])
            #expect(FileManager.default.fileExists(atPath: root.appendingPathComponent("com.example.Open/data.bin").path))
        }
    }
}
