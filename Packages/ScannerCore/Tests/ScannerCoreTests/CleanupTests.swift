import Testing
import Foundation
@testable import ScannerCore

/// Runs `body` with a new temp folder, then deletes the folder.
func withTestFolder<T>(_ body: (URL) async throws -> T) async throws -> T {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: folder) }
    return try await body(folder)
}

/// Creates a file, with folders above it, that was last changed `daysAgo`.
@discardableResult
func makeFile(_ root: URL, _ path: String, _ text: String = "x", daysAgo: Double = 0) throws -> URL {
    let url = root.appendingPathComponent(path)
    try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    try Data(text.utf8).write(to: url)
    let date = Date().addingTimeInterval(-daysAgo * 86400)
    try FileManager.default.setAttributes([.modificationDate: date], ofItemAtPath: url.path)
    return url
}

@Suite struct CleanupInspectorTests {
    private func report(_ home: URL, excluded: [String] = [], open: Set<String> = [], simulators: [Simulator] = []) async -> CleanupInspector.Report {
        await CleanupInspector(home: home, excluded: excluded, openApps: open, measure: { _ in 5_000_000 }).inspect(simulators: simulators)
    }
    
    /// F13.3: files of projects in use are never offered.
    @Test func offersOnlyIdleProjects() async throws {
        try await withTestFolder { home in
            try makeFile(home, "Code/old/pubspec.yaml", daysAgo: 100)
            try makeFile(home, "Code/old/build/app.bin")
            try makeFile(home, "Code/current/pubspec.yaml", daysAgo: 100)
            try makeFile(home, "Code/current/lib/main.dart", daysAgo: 1)
            try makeFile(home, "Code/current/build/app.bin")
            try makeFile(home, "Code/site/package.json", daysAgo: 30)
            try makeFile(home, "Code/site/node_modules/a/index.js")
            
            let report = await report(home)
            #expect(Set(report.projects.map(\.name)) == ["old", "current", "site"])
            let builds = try #require(report.targets.first { $0.name == "Build folders" })
            #expect(builds.urls.map { $0.deletingLastPathComponent().lastPathComponent } == ["old"])
            #expect(builds.risk == .safe)
            #expect(!report.targets.contains { $0.group == .idleDependencies })
        }
    }
    
    /// A folder is only a build folder if the project's marker file is next to it.
    @Test func ignoresFoldersThatOnlyLookGenerated() async throws {
        try await withTestFolder { home in
            try makeFile(home, "Documents/build/thesis.txt", daysAgo: 500)
            try makeFile(home, "Documents/node_modules/notes.txt", daysAgo: 500)
            try makeFile(home, "Documents/venv/notes.txt", daysAgo: 500)
            let report = await report(home)
            #expect(report.targets.isEmpty)
            #expect(report.projects.isEmpty)
        }
    }
    
    @Test func neverOffersExcludedFolders() async throws {
        try await withTestFolder { home in
            try makeFile(home, "Code/old/pubspec.yaml", daysAgo: 100)
            try makeFile(home, "Code/old/build/app.bin")
            try makeFile(home, ".gradle/caches/a")
            let report = await report(home, excluded: [home.path + "/Code/old", home.path + "/.gradle"])
            #expect(report.targets.isEmpty)
            #expect(report.projects.isEmpty)
        }
    }
    
    @Test func skipsCachesOfOpenAndAppleApps() async throws {
        try await withTestFolder { home in
            for name in ["com.maker.closed", "com.maker.open", "com.maker.open.helper", "com.apple.Safari", "GeoServices", "Homebrew"] {
                try makeFile(home, "Library/Caches/\(name)/a")
            }
            let report = await report(home, open: ["com.maker.Open"])
            let caches = try #require(report.targets.first { $0.group == .otherCaches })
            #expect(caches.risk == .decision)
            #expect(caches.urls.map(\.lastPathComponent) == ["com.maker.closed"])
            #expect(report.targets.contains { $0.toolkit == "Homebrew" })
        }
    }
    
    /// F12.4: only caches that are known to hold nothing else are safe.
    @Test func safeCachesLeaveOutEditorHistory() async throws {
        try await withTestFolder { home in
            for name in ["Google/Chrome", "Google/AndroidStudio2026.1", "JetBrains/IntelliJIdea2026.2", "node-gyp", "Unknown"] {
                try makeFile(home, "Library/Caches/\(name)/a")
            }
            let targets = await report(home).targets
            let safe = targets.filter { $0.risk == .safe }
            #expect(safe.flatMap(\.urls).map(\.lastPathComponent) == ["Chrome"])
            #expect(safe.first?.usedBy == ["com.google.Chrome"])
            let editors = try #require(targets.first { $0.id == "Caches/editors" })
            #expect(editors.risk == .decision)
            #expect(editors.urls.count == 2)
            #expect(!targets.flatMap(\.urls).contains { $0.lastPathComponent == "Unknown" })
        }
    }
    
    /// Work on one part of a repository keeps the other parts in use.
    @Test func judgesARepositoryAsAWhole() async throws {
        try await withTestFolder { home in
            try makeFile(home, "Code/shop/.git/HEAD", daysAgo: 200)
            try makeFile(home, "Code/shop/web/package.json", daysAgo: 200)
            try makeFile(home, "Code/shop/web/node_modules/a/index.js")
            try makeFile(home, "Code/shop/server/main.py", daysAgo: 3)
            let report = await report(home)
            #expect(report.projects.map(\.isActive) == [true])
            #expect(report.targets.isEmpty)
        }
    }
    
    @Test func offersOldInstallersOnly() async throws {
        try await withTestFolder { home in
            try makeFile(home, "Downloads/old.dmg", daysAgo: 200)
            try makeFile(home, "Downloads/new.dmg", daysAgo: 5)
            try makeFile(home, "Downloads/old.pdf", daysAgo: 200)
            let installers = try #require(await report(home).targets.first { $0.group == .installers })
            #expect(installers.urls.map(\.lastPathComponent) == ["old.dmg"])
            #expect(installers.risk == .decision)
        }
    }
    
    @Test func keepsAndroidImagesThatADeviceUses() async throws {
        try await withTestFolder { home in
            let images = "Library/Android/sdk/system-images"
            try makeFile(home, "\(images)/android-35/google/arm64/a")
            try makeFile(home, "\(images)/android-31/google/arm64/a")
            try makeFile(home, ".android/avd/Pixel_8.avd/config.ini", "image.sysdir.1=system-images/android-35/google/arm64/\n")
            try makeFile(home, ".android/avd/Pixel_8.ini")
            try makeFile(home, ".android/avd/Running.avd/hardware-qemu.ini.lock")
            for version in ["android-9", "android-35", "android-31"] { try makeFile(home, "Library/Android/sdk/platforms/\(version)/a") }
            
            let targets = await report(home).targets
            let unused = try #require(targets.first { $0.name == "Unused emulator images" })
            #expect(unused.urls.map { $0.path.contains("android-31") } == [true])
            let device = try #require(targets.first { $0.name == "Emulator Pixel 8" })
            #expect(device.urls.count == 2)
            #expect(!targets.contains { $0.name.contains("Running") })
            let platforms = try #require(targets.first { $0.name == "Older SDK versions" })
            #expect(Set(platforms.urls.map(\.lastPathComponent)) == ["android-9", "android-31"])
        }
    }
    
    @Test func ignoresSymlinks() async throws {
        try await withTestFolder { home in
            try makeFile(home, "Elsewhere/important.txt")
            try FileManager.default.createDirectory(at: home.appendingPathComponent(".gradle"), withIntermediateDirectories: true)
            try FileManager.default.createSymbolicLink(
                at: home.appendingPathComponent(".gradle/caches"), withDestinationURL: home.appendingPathComponent("Elsewhere")
            )
            #expect(await report(home).targets.isEmpty)
        }
    }
    
    @Test func offersSimulatorsThatAreShutDown() async throws {
        let json = """
        {"devices":{"com.apple.CoreSimulator.SimRuntime.iOS-26-1":[
        {"udid":"11111111-1111-1111-1111-111111111111","name":"iPhone","state":"Shutdown","isAvailable":true},
        {"udid":"22222222-2222-2222-2222-222222222222","name":"iPad","state":"Booted","isAvailable":true},
        {"udid":"../../escape","name":"Bad","state":"Shutdown"}]}}
        """
        let simulators = SimulatorService.parse(Data(json.utf8))
        #expect(simulators.map(\.runtime) == ["iOS 26.1", "iOS 26.1"])
        try await withTestFolder { home in
            let targets = await report(home, simulators: simulators).targets
            #expect(targets.map(\.name) == ["Simulator iPhone"])
            #expect(targets.first?.simulatorIDs == ["11111111-1111-1111-1111-111111111111"])
        }
    }
}

@Suite struct TrashTests {
    /// Moves a file to a folder that looks like a Trash, without using the real one.
    private func trashed(_ root: URL, _ name: String) throws -> TrashedItem {
        let original = root.appendingPathComponent("home/\(name)")
        return TrashedItem(original: original, trashed: try makeFile(root, ".Trash/\(name)"))
    }
    
    @Test func putsItemsBack() async throws {
        try await withTestFolder { root in
            let item = try trashed(root, "a.txt")
            #expect(TrashActions.putBack([item]) == [.success(item.original)])
            #expect(TrashActions.exists(item.original))
            #expect(TrashActions.isGone(item.trashed))
            #expect(!TrashActions.isGone(item.original))
        }
    }
    
    @Test func neverReplacesANewerFile() async throws {
        try await withTestFolder { root in
            let item = try trashed(root, "a.txt")
            try makeFile(root, "home/a.txt", "newer")
            guard case .failure = TrashActions.putBack([item])[0] else {
                Issue.record("Expected a failure")
                return
            }
            #expect(try String(contentsOf: item.original, encoding: .utf8) == "newer")
            #expect(TrashActions.exists(item.trashed))
        }
    }
    
    @Test func deletesOnlyWhatIsInATrash() async throws {
        try await withTestFolder { root in
            let item = try trashed(root, "a.txt")
            let outside = TrashedItem(original: item.original, trashed: try makeFile(root, "home/keep.txt"))
            let results = TrashActions.deleteForGood([item, outside])
            #expect(results[0] == .success(item.original))
            #expect(!TrashActions.exists(item.trashed))
            #expect(TrashActions.exists(outside.trashed))
        }
    }
    
    /// F11.7: progress, and a stop that leaves the rest in the Trash and is never put back.
    @Test func deletionReportsProgressAndCanStop() async throws {
        try await withTestFolder { root in
            for name in ["a", "b", "c"] { try makeFile(root, ".Trash/folder/\(name)", "text") }
            var item = TrashedItem(original: root.appendingPathComponent("home/folder"), trashed: root.appendingPathComponent(".Trash/folder"))
            var steps = 0
            let stopped = TrashActions.deleteForGood(item, isStopped: { steps >= 1 }, freed: { _ in steps += 1 })
            #expect(stopped == DeletionResult(isDeleted: false, isPartial: true, failure: nil))
            #expect(try FileManager.default.contentsOfDirectory(atPath: item.trashed.path).count == 2)
            item.isPartial = true
            guard case .failure = TrashActions.putBack([item])[0] else {
                Issue.record("Expected a failure")
                return
            }
            var reports = 0
            let finished = TrashActions.deleteForGood(item, freed: { _ in reports += 1 })
            #expect(finished.isDeleted)
            #expect(reports == 3)
            #expect(TrashActions.isGone(item.trashed))
        }
    }
    
    @Test func deletionRemovesLinksButNotTheirTargets() async throws {
        try await withTestFolder { root in
            let kept = try makeFile(root, "home/keep/a.txt")
            try makeFile(root, ".Trash/folder/b")
            try FileManager.default.createSymbolicLink(
                at: root.appendingPathComponent(".Trash/folder/link"), withDestinationURL: kept.deletingLastPathComponent()
            )
            let item = TrashedItem(original: root.appendingPathComponent("home/folder"), trashed: root.appendingPathComponent(".Trash/folder"))
            #expect(TrashActions.deleteForGood(item).isDeleted)
            #expect(TrashActions.exists(kept))
        }
    }
    
    @Test func readsRecordsSavedWithoutThePartialMark() throws {
        let data = Data(#"{"original":"file:///a","trashed":"file:///b"}"#.utf8)
        #expect(try JSONDecoder().decode(TrashedItem.self, from: data).isPartial == nil)
    }
    
    @Test func exclusionsCoverContentsAndParents() {
        #expect(ExclusionList.touches("/a/b/c", ["/a/b"]))
        #expect(ExclusionList.touches("/a", ["/a/b"]))
        #expect(ExclusionList.touches("/A/B", ["/a/b"]))
        #expect(!ExclusionList.touches("/a/bc", ["/a/b"]))
        #expect(!ExclusionList.touches("/a", []))
    }
}

@Suite struct HistoryTests {
    private let gb: UInt64 = 1_000_000_000
    
    @Test func namesTheFolderThatGrew() {
        let derived = "/Users/a/Library/Developer/Xcode/DerivedData"
        let old = ["/": 50 * gb, "/Users": 40 * gb, "/Users/a": 40 * gb, "/Users/a/Library": 20 * gb, derived: 2 * gb, "/Users/a/Movies": 9 * gb]
        var new = old
        for path in ["/", "/Users", "/Users/a", "/Users/a/Library", derived] { new[path, default: 0] += 6 * gb }
        new[derived + "/App-abc"] = 6 * gb
        #expect(StorageHistory.changes(from: old, to: new) == [FolderChange(path: derived, bytes: 6_000_000_000)])
    }
    
    /// Growth and shrinkage that cancel out must both show.
    @Test func showsOppositeChanges() {
        let old = ["/": 20 * gb, "/a": 10 * gb, "/b": 10 * gb]
        let new = ["/": 20 * gb, "/a": 15 * gb, "/b": 5 * gb]
        #expect(StorageHistory.changes(from: old, to: new).map(\.bytes) == [5_000_000_000, -5_000_000_000])
    }
    
    @Test func needsTwoScansToCompare() {
        var history = StorageHistory()
        let now = Date()
        history.add(FolderSnapshot(date: now.addingTimeInterval(-3 * 86400), folders: ["/": gb]))
        #expect(history.comparison(lastDays: 7, now: now) == nil)
        history.add(FolderSnapshot(date: now, folders: ["/": 3 * gb]))
        #expect(history.comparison(lastDays: 7, now: now)?.changes.first?.bytes == 2_000_000_000)
        #expect(history.comparison(lastDays: 1, now: now) == nil)
    }
    
    @Test func keepsOneSamplePerOlderDay() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try #require(TimeZone(identifier: "UTC"))
        let start = Date(timeIntervalSince1970: 1_800_000_000)
        var history = StorageHistory()
        for hour in 0..<(24 * 100) {
            history.add(SpaceSample(date: start.addingTimeInterval(Double(hour) * 3600), free: UInt64(hour)), calendar: calendar)
        }
        #expect(history.samples.count > 130)
        #expect(history.samples.count < 145)
        #expect(history.samples.last?.free == 2399)
    }
    
    @Test func forecastsOnlyWithEnoughData() {
        let now = Date()
        func sample(_ day: Double, _ free: UInt64) -> SpaceSample { SpaceSample(date: now.addingTimeInterval(day * 86400), free: free * gb) }
        #expect(StorageHistory.daysUntilFull([sample(0, 40), sample(3, 30), sample(6, 28)]) == 14)
        #expect(StorageHistory.daysUntilFull([sample(0, 40), sample(6, 28)]) == nil)
        #expect(StorageHistory.daysUntilFull([sample(0, 28), sample(3, 30), sample(6, 40)]) == nil)
    }
    
    @Test func savesAndLoads() async throws {
        try await withTestFolder { root in
            let file = JSONFile<StorageHistory>(root.appendingPathComponent("sub/history.json"))
            #expect(file.load() == nil)
            var history = StorageHistory()
            history.add(SpaceSample(date: Date(timeIntervalSince1970: 1_800_000_000), free: 5))
            try file.save(history)
            #expect(file.load() == history)
        }
    }
}

@Suite struct ApplicationTests {
    private func makeApp(_ root: URL, _ name: String, _ id: String) throws {
        let plist = try PropertyListSerialization.data(fromPropertyList: ["CFBundleIdentifier": id], format: .xml, options: 0)
        try makeFile(root, "Applications/\(name).app/Contents/Info.plist", String(decoding: plist, as: UTF8.self))
    }
    
    @Test func separatesAppsWithSimilarIDs() async throws {
        try await withTestFolder { root in
            try makeApp(root, "Editor", "com.maker.editor")
            try makeApp(root, "Editor Beta", "com.maker.editor.beta")
            for path in ["Caches/com.maker.editor/a", "Caches/com.maker.editor.helper/a", "Caches/com.maker.editor.beta/a",
                         "Preferences/com.maker.editor.plist", "Application Support/Editor/a"] {
                try makeFile(root, "Library/" + path)
            }
            let inspector = ApplicationInspector(
                folders: [root.appendingPathComponent("Applications")], library: root.appendingPathComponent("Library"), measure: { _ in 1 }
            )
            let editor = try #require(inspector.apps().first { $0.name == "Editor" })
            #expect(Set(editor.related.map(\.url.lastPathComponent)) == ["com.maker.editor", "com.maker.editor.helper", "com.maker.editor.plist", "Editor"])
            #expect(editor.related.filter(\.holdsUserData).map(\.url.lastPathComponent) == ["Editor"])
        }
    }
    
    /// Chrome keeps its files in a folder named after its maker, which its bundle ID does not lead to.
    @Test func findsFoldersNamedAfterTheMaker() async throws {
        try await withTestFolder { root in
            try makeApp(root, "Google Chrome", "com.google.Chrome")
            for path in ["Caches/Google/Chrome/a", "Caches/Google/AndroidStudio/a", "Application Support/Google/Chrome/a"] {
                try makeFile(root, "Library/" + path)
            }
            let inspector = ApplicationInspector(
                folders: [root.appendingPathComponent("Applications")], library: root.appendingPathComponent("Library"), measure: { _ in 1 }
            )
            let chrome = try #require(inspector.apps().first)
            #expect(chrome.related.map(\.url.lastPathComponent) == ["Chrome", "Chrome"])
            #expect(chrome.related.map(\.holdsUserData) == [false, true])
            #expect(chrome.related.map(\.isReadable) == [true, true])
        }
    }
    
    @Test func findsLeftoversOfRemovedAppsOnly() async throws {
        try await withTestFolder { root in
            try makeApp(root, "Editor", "com.maker.editor")
            for name in ["com.gone.tool", "com.maker.other", "com.apple.thing", "com.elsewhere.app", "org.swift.swiftpm", "Plain Name"] {
                try makeFile(root, "Library/Caches/\(name)/a")
            }
            let inspector = ApplicationInspector(
                folders: [root.appendingPathComponent("Applications")], library: root.appendingPathComponent("Library"), measure: { _ in 2_000_000 }
            )
            let leftovers = inspector.leftovers { $0 == "com.elsewhere.app" }
            #expect(leftovers.map(\.url.lastPathComponent) == ["com.gone.tool"])
        }
    }
}
