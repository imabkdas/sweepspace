import Foundation

/// What it costs to get a cleaned item back (F12.1).
public enum CleanupRisk: Int, Sendable, CaseIterable {
    /// Made again on the Mac, without help.
    case safe
    /// Comes back, but only with internet access.
    case download
    /// Cannot be made again, or holds the user's data.
    case decision
}

/// The rows of Smart Cleanup. Each belongs to one risk.
public enum CleanupGroup: Int, Sendable, CaseIterable, Identifiable {
    case buildFiles, appCaches
    case packageCaches, idleDependencies, models
    case virtualDevices, environments, installers, archives, otherCaches
    
    public var id: Int { rawValue }
    
    public var risk: CleanupRisk {
        switch self {
        case .buildFiles, .appCaches: .safe
        case .packageCaches, .idleDependencies, .models: .download
        case .virtualDevices, .environments, .installers, .archives, .otherCaches: .decision
        }
    }
    
    public var title: String {
        switch self {
        case .buildFiles: "Build files"
        case .appCaches: "App caches"
        case .packageCaches: "Package caches and SDKs"
        case .idleDependencies: "node_modules in idle projects"
        case .models: "Local AI models"
        case .virtualDevices: "Emulators and simulators"
        case .environments: "Python environments in idle projects"
        case .installers: "Old installers"
        case .archives: "Archives, logs and local packages"
        case .otherCaches: "Other app caches"
        }
    }
    
    public var detail: String {
        switch self {
        case .buildFiles: "The next build is slower once."
        case .appCaches: "Temporary files of browsers and other known apps. They load a little slower the first time."
        case .packageCaches: "Downloaded again when a project needs them."
        case .idleDependencies: "Install the packages again to bring them back."
        case .models: "Large files that you can download again."
        case .virtualDevices: "Includes the apps and data inside each virtual device."
        case .environments: "Packages that you added by hand may not be listed anywhere else."
        case .installers: "DMG, PKG and XIP files in Downloads, older than 90 days."
        case .archives: "These cannot be made again."
        case .otherCaches: "Some apps keep more than temporary files here."
        }
    }
}

/// Something that can be cleaned, with what the user needs to know to decide.
public struct CleanupTarget: Sendable, Identifiable, Equatable {
    public let id: String
    /// The section of the Developer screen, or nil for items that have nothing to do with development.
    public let toolkit: String?
    public let group: CleanupGroup
    public let name: String
    /// Why it is there, in one short sentence.
    public let detail: String
    /// What happens after it is removed.
    public let after: String
    public let urls: [URL]
    public var bytes: UInt64
    /// Bundle IDs of apps that must be closed first.
    public let usedBy: [String]
    /// Set for iOS simulators, which are removed through Apple's `simctl` and skip the Trash.
    public let simulatorIDs: [String]
    
    public var risk: CleanupRisk { group.risk }
    
    public init(
        id: String, toolkit: String?, group: CleanupGroup, name: String, detail: String, after: String,
        urls: [URL], bytes: UInt64 = 0, usedBy: [String] = [], simulatorIDs: [String] = []
    ) {
        self.id = id
        self.toolkit = toolkit
        self.group = group
        self.name = name
        self.detail = detail
        self.after = after
        self.urls = urls
        self.bytes = bytes
        self.usedBy = usedBy
        self.simulatorIDs = simulatorIDs
    }
}

/// Finds everything that can be cleaned in one home folder. Reads only.
public struct CleanupInspector: Sendable {
    public struct Report: Sendable {
        public var targets: [CleanupTarget]
        public var projects: [DeveloperProject]
        /// Space used by Docker, which is shown but never offered (F13.5).
        public var dockerBytes: UInt64
    }
    
    let home: URL
    let now: Date
    let excluded: [String]
    let openApps: Set<String>
    let measure: @Sendable (URL) -> UInt64
    
    /// - Parameters:
    ///   - openApps: Bundle IDs of running apps. Their caches are left out.
    ///   - excluded: Paths that must not be offered.
    public init(
        home: URL = FileManager.default.homeDirectoryForCurrentUser, now: Date = Date(),
        excluded: [String] = [], openApps: Set<String> = [],
        measure: @escaping @Sendable (URL) -> UInt64 = { DiskUsage.allocatedSize(of: $0) }
    ) {
        self.home = home
        self.now = now
        self.excluded = excluded
        self.openApps = Set(openApps.map { $0.lowercased() })
        self.measure = measure
    }
    
    /// Finds and measures all targets. Stops early, with a partial result, if the task is cancelled.
    public func inspect(simulators: [Simulator] = []) async -> Report {
        var projects = ProjectFinder(now: now).projects(in: home)
        projects.removeAll { ExclusionList.touches($0.artifact.path, excluded) }
        
        var candidates = fixedTargets() + projectTargets(projects) + simulatorTargets(simulators)
        candidates = candidates.compactMap(withoutExcluded)
        
        let measure = self.measure
        let measured = await withTaskGroup(of: (Int, UInt64).self) { group in
            var sizes = [UInt64](repeating: 0, count: candidates.count + projects.count)
            var jobs = candidates.enumerated().map { ($0.offset, $0.element.urls) }
            jobs += projects.enumerated().map { (candidates.count + $0.offset, [$0.element.artifact]) }
            var next = jobs.makeIterator()
            // A few at a time: more would only make the disk slower.
            for _ in 0..<4 {
                guard let job = next.next() else { break }
                group.addTask { (job.0, job.1.reduce(0) { $0 + measure($1) }) }
            }
            for await (index, bytes) in group {
                sizes[index] = bytes
                if !Task.isCancelled, let job = next.next() {
                    group.addTask { (job.0, job.1.reduce(0) { $0 + measure($1) }) }
                }
            }
            return sizes
        }
        for index in candidates.indices { candidates[index].bytes = measured[index] }
        for index in projects.indices { projects[index].bytes = measured[candidates.count + index] }
        
        let docker = path("Library/Containers/com.docker.docker/Data/vms")
        return Report(
            targets: candidates.filter { $0.bytes >= 1_000_000 }.sorted { $0.bytes > $1.bytes },
            projects: projects.filter { $0.bytes >= 1_000_000 }.sorted { $0.bytes > $1.bytes },
            dockerBytes: Self.isRealItem(docker) ? measure(docker) : 0
        )
    }
    
    // MARK: Fixed places
    
    private func path(_ relative: String) -> URL { home.appendingPathComponent(relative) }
    
    /// Whether `url` exists and is not a symlink. Symlinks could lead to files that belong elsewhere.
    static func isRealItem(_ url: URL) -> Bool {
        let type = (try? FileManager.default.attributesOfItem(atPath: url.path))?[.type] as? FileAttributeType
        return type != nil && type != .typeSymbolicLink
    }
    
    /// Everything directly in a folder, without symlinks.
    static func contents(of folder: URL) -> [URL] {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
        return names.sorted().map { folder.appendingPathComponent($0) }.filter(isRealItem)
    }
    
    static func modified(_ url: URL) -> Date {
        ((try? FileManager.default.attributesOfItem(atPath: url.path))?[.modificationDate] as? Date) ?? .distantFuture
    }
    
    private func withoutExcluded(_ target: CleanupTarget) -> CleanupTarget? {
        let urls = target.urls.filter { !ExclusionList.touches($0.path, excluded) }
        guard !urls.isEmpty else { return nil }
        // A simulator is one unit, so it goes completely or not at all.
        if !target.simulatorIDs.isEmpty, urls.count != target.urls.count { return nil }
        return CleanupTarget(
            id: target.id, toolkit: target.toolkit, group: target.group, name: target.name, detail: target.detail,
            after: target.after, urls: urls, usedBy: target.usedBy, simulatorIDs: target.simulatorIDs
        )
    }
    
    private func fixedTargets() -> [CleanupTarget] {
        var targets: [CleanupTarget] = []
        func add(
            _ toolkit: String?, _ group: CleanupGroup, _ name: String, _ detail: String, _ after: String,
            _ urls: [URL], usedBy: [String] = []
        ) {
            let real = urls.filter(Self.isRealItem)
            guard !real.isEmpty else { return }
            targets.append(CleanupTarget(
                id: "\(toolkit ?? "General")/\(name)", toolkit: toolkit, group: group, name: name,
                detail: detail, after: after, urls: real, usedBy: usedBy
            ))
        }
        
        let xcode = ["com.apple.dt.Xcode"]
        let xcodeFolder = "Library/Developer/Xcode"
        // The contents, not the folder, so that a custom location set up by the user stays.
        add("Xcode", .buildFiles, "DerivedData", "Rebuilt on the next build.", "The next build starts from scratch.",
            Self.contents(of: path("\(xcodeFolder)/DerivedData")), usedBy: xcode)
        for system in ["iOS", "watchOS", "tvOS", "visionOS"] {
            let versions = Self.contents(of: path("\(xcodeFolder)/\(system) DeviceSupport"))
                .sorted { Self.modified($0) > Self.modified($1) }
            add("Xcode", .packageCaches, "\(system) device support", "Older versions. The newest one stays.",
                "Copied again when you connect a device with that version.", Array(versions.dropFirst()), usedBy: xcode)
        }
        add("Xcode", .archives, "Archives", "Needed to read crash reports of released apps.",
            "Crash reports of those builds can no longer be read.",
            Self.contents(of: path("\(xcodeFolder)/Archives")), usedBy: xcode)
        add("Xcode", .packageCaches, "CocoaPods cache", "Shared by all projects.", "Downloaded again by the next pod install.",
            [path("Library/Caches/CocoaPods")])
        
        add("Xcode", .packageCaches, "Swift package cache", "Shared by all projects.", "Downloaded again when a project needs it.",
            [path("Library/Caches/org.swift.swiftpm")], usedBy: xcode)
        
        let studio = ["com.google.android.studio"]
        add("Android", .packageCaches, "Gradle caches", "Gradle also removes unused parts after 30 days.",
            "The next build downloads what it needs.",
            [path(".gradle/caches"), path(".gradle/wrapper/dists")], usedBy: studio)
        targets += androidTargets(usedBy: studio)
        
        add("Flutter", .packageCaches, "Pub cache", "Shared by all projects.", "Run flutter pub get in a project to bring it back.",
            [path(".pub-cache/hosted"), path(".pub-cache/hosted-hashes"), path(".pub-cache/git")])
        add("Node.js", .packageCaches, "npm cache", "npm fills it again.", "The next install downloads more.",
            [path(".npm/_cacache"), path(".npm/_npx"), path("Library/Caches/node-gyp")])
        add("Node.js", .packageCaches, "Yarn and pnpm caches", "Filled again by the next install.", "The next install downloads more.",
            [path("Library/Caches/Yarn"), path("Library/Caches/pnpm")])
        add("Node.js", .packageCaches, "Playwright browsers", "Browsers for automated tests.", "Run npx playwright install to bring them back.",
            [path("Library/Caches/ms-playwright")])
        add("Python", .packageCaches, "pip and uv caches", "Installed packages keep working.", "The next install downloads more.",
            [path("Library/Caches/pip"), path(".cache/uv")])
        add("Homebrew", .packageCaches, "Old downloads", "Installed tools keep working.", "Downloaded again if you reinstall something.",
            [path("Library/Caches/Homebrew")])
        add("Java", .archives, "Maven repository", "Can hold packages that you built on this Mac.",
            "Public packages are downloaded again. Your own must be built again.", [path(".m2/repository")])
        add(".NET", .packageCaches, "NuGet packages", "Shared by all projects.", "Downloaded again by the next restore.",
            [path(".nuget/packages")])
        
        add("AI tools", .models, "Local models", "From Ollama, LM Studio and Hugging Face.", "Download a model again to use it.",
            [path(".ollama/models"), path(".lmstudio/models"), path(".cache/huggingface/hub")])
        add("AI tools", .archives, "Old session logs", "Conversations older than 90 days.", "These conversations can no longer be reopened.",
            oldFiles(in: [path(".claude/projects"), path(".codex/sessions")], extensions: ["jsonl"], days: 90))
        
        add(nil, .installers, "Old installers", "Not changed for 90 days.", "Download them again from the maker if needed.",
            Self.contents(of: path("Downloads")).filter {
                ["dmg", "pkg", "xip"].contains($0.pathExtension.lowercased()) && isOlder($0, days: 90)
            })
        return targets + cacheTargets()
    }
    
    private func isOlder(_ url: URL, days: Double) -> Bool {
        now.timeIntervalSince(Self.modified(url)) > days * 86400
    }
    
    private func oldFiles(in folders: [URL], extensions: Set<String>, days: Double) -> [URL] {
        folders.filter(Self.isRealItem).flatMap { folder -> [URL] in
            let files = FileManager.default.enumerator(atPath: folder.path)?.compactMap { $0 as? String } ?? []
            return files.map { folder.appendingPathComponent($0) }.filter {
                extensions.contains($0.pathExtension) && Self.isRealItem($0) && isOlder($0, days: days)
            }
        }
    }
    
    /// Caches that are known to hold nothing but copies, with the app that uses them (F12.4).
    private static let knownCaches: [(name: String, folder: String, app: String)] = [
        ("Google Chrome", "Google/Chrome", "com.google.Chrome"),
        ("Brave", "BraveSoftware/Brave-Browser", "com.brave.Browser"),
        ("Microsoft Edge", "Microsoft Edge", "com.microsoft.edgemac"),
        ("Firefox", "Firefox", "org.mozilla.firefox"),
        ("Arc", "Arc", "company.thebrowser.Browser"),
        ("Opera", "com.operasoftware.Opera", "com.operasoftware.Opera"),
        ("Vivaldi", "Vivaldi", "com.vivaldi.Vivaldi"),
        ("Spotify", "com.spotify.client", "com.spotify.client"),
        ("Slack", "com.tinyspeck.slackmacgap", "com.tinyspeck.slackmacgap"),
        ("Discord", "com.hnc.Discord", "com.hnc.Discord"),
        ("Visual Studio Code", "com.microsoft.VSCode", "com.microsoft.VSCode"),
        ("Postman", "com.postmanlabs.mac", "com.postmanlabs.mac")
    ]
    
    private func cacheTargets() -> [CleanupTarget] {
        let caches = path("Library/Caches")
        var targets = Self.knownCaches.compactMap { cache -> CleanupTarget? in
            let url = caches.appendingPathComponent(cache.folder)
            guard Self.isRealItem(url) else { return nil }
            return CleanupTarget(
                id: "Caches/\(cache.folder)", toolkit: nil, group: .appCaches, name: "\(cache.name) cache",
                detail: "Temporary files.", after: "The app loads a little slower the first time.",
                urls: [url], usedBy: [cache.app]
            )
        }
        
        // These folders also hold the editors' record of local edits, which exists nowhere else.
        let editors = Self.contents(of: caches.appendingPathComponent("JetBrains"))
            + Self.contents(of: caches.appendingPathComponent("Google")).filter { $0.lastPathComponent.hasPrefix("AndroidStudio") }
        if !editors.isEmpty {
            targets.append(CleanupTarget(
                id: "Caches/editors", toolkit: nil, group: .otherCaches, name: "JetBrains and Android Studio caches",
                detail: "Includes the local history of your edits.", after: "The local history of these editors is gone.",
                urls: editors, usedBy: ["com.google.android.studio", "com.jetbrains"]
            ))
        }
        
        // Only names that are bundle IDs. Many of Apple's own folders here have plain names.
        let known = Set(Self.knownCaches.map { $0.folder.lowercased() })
        let others = Self.contents(of: caches).filter { url in
            let name = url.lastPathComponent.lowercased()
            guard ApplicationInspector.looksLikeBundleID(name), !known.contains(name), !name.hasPrefix("com.apple."),
                  !name.hasPrefix("com.example.spacesweep"), name != "org.swift.swiftpm" else { return false }
            return !openApps.contains { name == $0 || name.hasPrefix($0 + ".") }
        }
        if !others.isEmpty {
            targets.append(CleanupTarget(
                id: "Caches/others", toolkit: nil, group: .otherCaches, name: "Caches of other closed apps",
                detail: "SpaceSweep does not know what these apps keep here.", after: "Most apps make these files again.",
                urls: others, usedBy: others.map(\.lastPathComponent)
            ))
        }
        return targets
    }
    
    // MARK: Android
    
    private func androidTargets(usedBy: [String]) -> [CleanupTarget] {
        var targets: [CleanupTarget] = []
        let devices = Self.contents(of: path(".android/avd")).filter { $0.pathExtension == "avd" }
        var usedImages: Set<String> = []
        
        for device in devices {
            let config = (try? String(contentsOf: device.appendingPathComponent("config.ini"), encoding: .utf8)) ?? ""
            for line in config.split(whereSeparator: \.isNewline) where line.hasPrefix("image.sysdir") {
                if let value = line.split(separator: "=").last {
                    usedImages.insert(value.trimmingCharacters(in: CharacterSet(charactersIn: "/ ")))
                }
            }
            // The emulator keeps this file while the device runs.
            if TrashActions.exists(device.appendingPathComponent("hardware-qemu.ini.lock")) { continue }
            let name = device.deletingPathExtension().lastPathComponent
            targets.append(CleanupTarget(
                id: "Android/avd/\(name)", toolkit: "Android", group: .virtualDevices,
                name: "Emulator \(name.replacingOccurrences(of: "_", with: " "))",
                detail: "A virtual device with its apps and data.", after: "The device and its data are gone.",
                urls: [device, device.deletingPathExtension().appendingPathExtension("ini")].filter(Self.isRealItem),
                usedBy: usedBy
            ))
        }
        
        let sdk = path("Library/Android/sdk")
        // system-images/<version>/<kind>/<processor>
        let images = Self.contents(of: sdk.appendingPathComponent("system-images"))
            .flatMap(Self.contents).flatMap(Self.contents)
            .filter { image in !usedImages.contains { image.path.hasSuffix("/" + $0) } }
        if !images.isEmpty {
            targets.append(CleanupTarget(
                id: "Android/images", toolkit: "Android", group: .packageCaches, name: "Unused emulator images",
                detail: "No virtual device uses them.", after: "Download them again in Android Studio.",
                urls: images, usedBy: usedBy
            ))
        }
        
        let platforms = Self.contents(of: sdk.appendingPathComponent("platforms"))
            .filter { $0.lastPathComponent.hasPrefix("android-") }
            .sorted { $0.lastPathComponent.compare($1.lastPathComponent, options: .numeric) == .orderedDescending }
        if platforms.count > 1 {
            targets.append(CleanupTarget(
                id: "Android/platforms", toolkit: "Android", group: .packageCaches, name: "Older SDK versions",
                detail: "The newest one stays. A project may still ask for an older one.",
                after: "Android Studio offers to download a version when a project needs it.",
                urls: Array(platforms.dropFirst()), usedBy: usedBy
            ))
        }
        return targets
    }
    
    // MARK: Projects and simulators
    
    private func projectTargets(_ projects: [DeveloperProject]) -> [CleanupTarget] {
        DeveloperProject.Kind.allCases.compactMap { kind in
            let idle = projects.filter { $0.kind == kind && !$0.isActive }
            guard !idle.isEmpty else { return nil }
            let count = idle.count == 1 ? "1 idle project" : "\(idle.count) idle projects"
            return CleanupTarget(
                id: "Projects/\(kind.rawValue)", toolkit: kind.toolkit, group: kind.group, name: kind.artifactName,
                detail: "\(count). Active ones are skipped.", after: kind.after, urls: idle.map(\.artifact)
            )
        }
    }
    
    private func simulatorTargets(_ simulators: [Simulator]) -> [CleanupTarget] {
        simulators.filter { !$0.isBooted }.map { device in
            CleanupTarget(
                id: "Xcode/simulator/\(device.id)", toolkit: "Xcode", group: .virtualDevices,
                name: "Simulator \(device.name)",
                detail: device.isAvailable ? device.runtime : "\(device.runtime), no longer installed",
                after: "The device and its data are gone. This skips the Trash.",
                urls: [path("Library/Developer/CoreSimulator/Devices/\(device.id)")],
                usedBy: ["com.apple.iphonesimulator"], simulatorIDs: [device.id]
            )
        }
    }
}
