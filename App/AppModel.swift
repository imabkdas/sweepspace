import SwiftUI
import ScannerCore
import AppKit

public enum AppState {
    case start
    case scanning
    case results
}

@MainActor
@Observable
public final class AppModel {
    public var currentState: AppState = .start
    
    // Scan context. rootURL and volumeInfo always describe treeStore, never a scan in progress.
    public var rootURL: URL?
    public var hasFDA: Bool = false
    public var volumeInfo: VolumeInfo?
    public var currentPath: String = ""
    public var scannedBytes: UInt64 = 0
    public var scannedFiles: Int = 0
    private var scanTask: Task<Void, Never>?
    private var purgeableTask: Task<Void, Never>?
    
    // Results
    public var treeStore: TreeStore?
    public var lastError: String?
    public private(set) var isDeleting = false
    public private(set) var isLoadingPurgeable = false
    public var focusID: UInt32 = 0
    public var selectedID: UInt32? = nil
    
    // Derived UI state
    public var currentSegments: [Segment] = []
    public var currentChildren: [Node] = []
    
    // Collector State
    public static let purgeableNodeID: UInt32 = UInt32.max - 2
    public static let purgeableItemBaseID: UInt32 = 0xFE000000
    public var purgeableItemMap: [UInt32: (name: String, url: URL?, bytes: UInt64)] = [:]
    public var collectorNodes: Set<UInt32> = []
    // IDs stay the same while results are shown, because the collector refers to them.
    private var purgeableIDs: [URL: UInt32] = [:]
    
    public var currentTotalBytes: UInt64 {
        if focusID == AppModel.purgeableNodeID {
            return currentChildren.reduce(0) { $0 + $1.allocatedBytes }
        }
        guard let store = treeStore, store.nodes.count > Int(focusID) else { return 0 }
        let scanned = store.nodes[Int(focusID)].allocatedBytes
        if focusID == 0, let vol = volumeInfo {
            return VolumeBreakdown(volume: vol, scannedBytes: scanned).total
        }
        return scanned
    }
    
    public var collectorTotalSize: UInt64 {
        return collectorNodes.reduce(0) { sum, id in
            if let purgeItem = purgeableItemMap[id] {
                return sum + purgeItem.bytes
            }
            if let store = treeStore, store.nodes.count > Int(id) {
                return sum + store.nodes[Int(id)].allocatedBytes
            }
            return sum
        }
    }
    
    public init() {}
    
    public func startScan(url: URL) {
        scanTask?.cancel()
        hasFDA = Permissions.hasFullDiskAccess()
        currentState = .scanning
        currentPath = url.path
        scannedBytes = 0
        scannedFiles = 0
        
        let scanner = Scanner()
        var options = ScanOptions()
        options.lookInsidePackages = UserDefaults.standard.bool(forKey: "lookInsidePackages")
        // AppStorage booleans default to false if absent, but our includeHiddenFiles default should be true.
        // If it's not set in standard, it returns false. So we should register default:
        UserDefaults.standard.register(defaults: ["includeHiddenFiles": true])
        options.includeHiddenFiles = UserDefaults.standard.bool(forKey: "includeHiddenFiles")
        
        let stream = scanner.scan(root: url, options: options)
        
        scanTask = Task {
            for await event in stream {
                if Task.isCancelled { break }
                switch event {
                case .progress(let fileCount, let bytes, let path):
                    self.scannedFiles = fileCount
                    self.scannedBytes = bytes
                    self.currentPath = path
                case .done(let store):
                    self.showResults(store, for: url)
                case .error(let path, let reason):
                    self.lastError = "Could not scan \(path):\n\(reason)"
                    self.stopScan()
                }
            }
        }
    }
    
    private func showResults(_ store: TreeStore, for url: URL) {
        // Node IDs only have a meaning within one scan. Keeping queued IDs from the
        // previous scan would make the collector delete other files.
        collectorNodes = []
        purgeableItemMap = [:]
        purgeableIDs = [:]
        
        rootURL = url
        volumeInfo = Self.volumeInfo(forScanOf: url)
        treeStore = store
        focusID = 0
        selectedID = nil
        updateFocus()
        currentState = .results
    }
    
    /// Capacity figures apply only when a whole volume was scanned, not one of its folders.
    private static func volumeInfo(forScanOf url: URL) -> VolumeInfo? {
        VolumeService.isVolumeRoot(url) ? VolumeService.info(for: url) : nil
    }
    
    public func stopScan() {
        scanTask?.cancel()
        if treeStore != nil {
            currentState = .results
        } else {
            currentState = .start
        }
    }
    
    public func updateFocus() {
        guard let store = treeStore else { return }
        if focusID == AppModel.purgeableNodeID {
            loadPurgeableBreakdown()
            return
        }
        currentSegments = store.segments(for: focusID, maxDepth: 6, minAngleDegrees: 1.0, volumeInfo: focusID == 0 ? volumeInfo : nil)
        
        let node = store.nodes[Int(focusID)]
        var children = store.children(of: focusID)
        // Default sort by size
        children.sort { $0.allocatedBytes > $1.allocatedBytes }
        
        // F6: Virtual Nodes
        if focusID == 0, let vol = volumeInfo {
            let breakdown = VolumeBreakdown(volume: vol, scannedBytes: node.allocatedBytes)
            let hiddenBytes = breakdown.hidden
            let purgeableBytes = breakdown.purgeable
            let strictFree = breakdown.free
            
            if hiddenBytes > 0 {
                let hiddenNode = Node(id: UInt32.max - 1, parent: 0, nameBytes: Array("hidden space...".utf8), kind: 5, flags: 0, allocatedBytes: hiddenBytes, logicalBytes: hiddenBytes, itemCount: 0, children: 0..<0)
                children.append(hiddenNode)
            }
            if purgeableBytes > 0 {
                let purgeableNode = Node(id: UInt32.max - 2, parent: 0, nameBytes: Array("purgeable space".utf8), kind: 6, flags: 0, allocatedBytes: purgeableBytes, logicalBytes: purgeableBytes, itemCount: 0, children: 0..<0)
                children.append(purgeableNode)
            }
            if strictFree > 0 {
                let freeNode = Node(id: UInt32.max, parent: 0, nameBytes: Array("free space".utf8), kind: 4, flags: 0, allocatedBytes: strictFree, logicalBytes: strictFree, itemCount: 0, children: 0..<0)
                children.append(freeNode)
            }
        }
        
        self.currentChildren = children
    }
    
    /// Opens a folder. Files and closed packages have no contents to show, so they are only selected.
    public func open(_ nodeID: UInt32) {
        if nodeID == AppModel.purgeableNodeID {
            drillIn(to: nodeID)
        } else if let store = treeStore, Int(nodeID) < store.nodes.count,
                  store.nodes[Int(nodeID)].kind == NodeKind.dir.rawValue {
            drillIn(to: nodeID)
        } else {
            selectedID = nodeID
        }
    }
    
    public func drillIn(to nodeID: UInt32) {
        focusID = nodeID
        selectedID = nil
        updateFocus()
    }
    
    public func goUp() {
        if focusID == AppModel.purgeableNodeID {
            focusID = 0
            selectedID = nil
            updateFocus()
            return
        }
        guard let store = treeStore, focusID != 0 else {
            currentState = .start
            return 
        }
        focusID = store.nodes[Int(focusID)].parent
        selectedID = nil
        updateFocus()
    }
    
    // System Actions (F6)
    public func buildURL(for nodeID: UInt32) -> URL? {
        if let item = purgeableItemMap[nodeID] {
            return item.url
        }
        if nodeID == AppModel.purgeableNodeID {
            return nil
        }
        guard let store = treeStore, let root = rootURL, Int(nodeID) < store.nodes.count else { return nil }
        var parts: [String] = []
        var current = Int(nodeID)
        
        while current != 0 && current < store.nodes.count {
            let name = String(decoding: store.nodes[current].nameBytes, as: UTF8.self)
            parts.append(name)
            current = Int(store.nodes[current].parent)
        }
        
        var url = root
        for part in parts.reversed() {
            // Without isDirectory, the URL would differ before and after the item is deleted.
            url = url.appendingPathComponent(part, isDirectory: false)
        }
        return url
    }
    
    public func revealInFinder(nodeID: UInt32) {
        if let url = buildURL(for: nodeID) {
            NSWorkspace.shared.activateFileViewerSelecting([url])
        }
    }
    
    public func name(for nodeID: UInt32) -> String {
        if let item = purgeableItemMap[nodeID] {
            return item.name
        }
        if nodeID == AppModel.purgeableNodeID {
            return "purgeable space"
        }
        guard let store = treeStore, Int(nodeID) < store.nodes.count else { return "" }
        return String(decoding: store.nodes[Int(nodeID)].nameBytes, as: UTF8.self)
    }
    
    /// Whether the user can act on this item. False for free, hidden and purgeable space.
    public func isActionable(_ nodeID: UInt32) -> Bool {
        nodeID != 0 && buildURL(for: nodeID) != nil
    }
    
    public func addToCollector(nodeID: UInt32) {
        guard isActionable(nodeID), let path = buildURL(for: nodeID)?.path else { return }
        
        // F7.2 Deduplication, by path because cache items are not nodes of the tree
        let queued = collectorNodes.compactMap { id in buildURL(for: id).map { (id: id, path: $0.path) } }
        if queued.contains(where: { FileActions.isPath(path, inside: $0.path) }) { return }
        collectorNodes.subtract(queued.filter { FileActions.isPath($0.path, inside: path) }.map(\.id))
        collectorNodes.insert(nodeID)
    }
    
    public func removeFromCollector(nodeID: UInt32) {
        collectorNodes.remove(nodeID)
    }
    
    public func deleteNode(_ nodeID: UInt32, immediately: Bool = false, force: Bool = false) async {
        await delete([nodeID], immediately: immediately, force: force)
    }
    
    public func deleteCollected(immediately: Bool = false, force: Bool = false) async {
        await delete(Array(collectorNodes), immediately: immediately, force: force)
    }
    
    private func delete(_ ids: [UInt32], immediately: Bool, force: Bool) async {
        guard let store = treeStore, !isDeleting else { return }
        let targets = ids.filter(isActionable).compactMap { id in buildURL(for: id).map { (id: id, url: $0) } }
        guard !targets.isEmpty else { return }
        
        // F7.7: Warn if an item is inside a running app's bundle, or contains one
        if !force, let blocked = targets.first(where: { isUsedByRunningApp($0.url) }) {
            lastError = "Cannot delete:\n\(blocked.url.lastPathComponent) is part of a currently running application."
            return
        }
        
        isDeleting = true
        defer { isDeleting = false }
        
        let urls = targets.map(\.url)
        let results = await Task.detached {
            immediately ? FileActions.deleteNow(urls) : FileActions.trash(urls)
        }.value
        
        var deleted: [(id: UInt32, url: URL)] = []
        var errorMessages: [String] = []
        for (target, result) in zip(targets, results) {
            switch result {
            case .success:
                deleted.append(target)
            case .failure(let url, let err):
                errorMessages.append("\(url.lastPathComponent): \(err)")
            }
        }
        if !errorMessages.isEmpty {
            lastError = "Deletion failed:\n" + errorMessages.joined(separator: "\n")
        }
        
        // After a rescan, the IDs belong to a tree that is no longer shown.
        guard treeStore === store else { return }
        collectorNodes.subtract(deleted.map(\.id))
        removeFromTree(deleted.map(\.url))
    }
    
    private func isUsedByRunningApp(_ url: URL) -> Bool {
        let target = url.resolvingSymlinksInPath().path.lowercased()
        return NSWorkspace.shared.runningApplications.contains { app in
            guard let bundle = app.bundleURL?.resolvingSymlinksInPath().path.lowercased() else { return false }
            return FileActions.isPath(target, inside: bundle) || FileActions.isPath(bundle, inside: target)
        }
    }
    
    /// F7.6: Takes deleted items out of the results without a new scan.
    private func removeFromTree(_ urls: [URL]) {
        guard let store = treeStore, let root = rootURL else { return }
        let rootComponents = root.pathComponents
        let ids = urls.compactMap { url -> UInt32? in
            let components = url.pathComponents
            guard components.starts(with: rootComponents) else { return nil }
            return store.nodeID(atPath: Array(components.dropFirst(rootComponents.count)))
        }
        
        let updated = store.removing(Set(ids))
        treeStore = updated
        volumeInfo = Self.volumeInfo(forScanOf: root)
        collectorNodes = collectorNodes.filter { id in
            Int(id) >= updated.nodes.count || !updated.nodes[Int(id)].isRemoved
        }
        while Int(focusID) < updated.nodes.count, updated.nodes[Int(focusID)].isRemoved {
            focusID = updated.nodes[Int(focusID)].parent
        }
        selectedID = nil
        updateFocus()
    }
    
    /// Measures the cache folders in the background, then shows them.
    private func loadPurgeableBreakdown() {
        purgeableTask?.cancel()
        currentChildren = []
        currentSegments = []
        isLoadingPurgeable = true
        
        purgeableTask = Task {
            var items = await Task.detached {
                CacheInspector.items(in: CacheInspector.userCaches, minimumBytes: 10 * 1024 * 1024)
                    + CacheInspector.items(in: CacheInspector.systemCaches, minimumBytes: 20 * 1024 * 1024, namePrefix: "System: ")
            }.value
            if Task.isCancelled { return }
            isLoadingPurgeable = false
            guard focusID == AppModel.purgeableNodeID else { return }
            items.sort { $0.bytes > $1.bytes }
            showPurgeableItems(items)
        }
    }
    
    private func showPurgeableItems(_ items: [CacheItem]) {
        var nodes: [Node] = []
        func addNode(id: UInt32, name: String, url: URL?, bytes: UInt64) {
            purgeableItemMap[id] = (name: name, url: url, bytes: bytes)
            nodes.append(Node(
                id: id,
                parent: AppModel.purgeableNodeID,
                nameBytes: Array(name.utf8),
                kind: NodeKind.dir.rawValue,
                flags: 0,
                allocatedBytes: bytes,
                logicalBytes: bytes,
                itemCount: 0,
                children: 0..<0
            ))
        }
        
        for item in items {
            let id = purgeableIDs[item.url] ?? AppModel.purgeableItemBaseID + 1 + UInt32(purgeableIDs.count)
            purgeableIDs[item.url] = id
            addNode(id: id, name: item.name, url: item.url, bytes: item.bytes)
        }
        
        let itemBytes = items.reduce(0) { $0 + $1.bytes }
        if let vol = volumeInfo, vol.purgeable > itemBytes {
            addNode(id: AppModel.purgeableItemBaseID, name: "macOS APFS System Pool", url: nil, bytes: vol.purgeable - itemBytes)
        }
        currentChildren = nodes
        
        // Generate sunburst segments for depth 1
        var segs: [Segment] = []
        let total = Double(nodes.reduce(0) { $0 + $1.allocatedBytes })
        var start = 0.0
        for (idx, node) in nodes.enumerated() where total > 0 {
            let sweep = Double(node.allocatedBytes) / total * 360.0
            if sweep >= 0.5 {
                segs.append(Segment(nodeID: node.id, ring: 1, startDegrees: start, endDegrees: start + sweep, kind: node.kind, hueKey: idx))
            }
            start += sweep
        }
        currentSegments = segs
    }
    
    /// Permanently deletes the user's cache folders, except those of running apps.
    public func purgeAllCaches() async {
        guard let store = treeStore, !isDeleting else { return }
        isDeleting = true
        defer { isDeleting = false }
        
        let running = Set(NSWorkspace.shared.runningApplications.compactMap(\.bundleIdentifier))
        let result = await Task.detached {
            CacheInspector.clear(CacheInspector.userCaches, keepingBundleIDs: running)
        }.value
        
        lastError = "Cleared \(result.cleared.count) cache folders."
            + (result.kept.isEmpty ? "" : " Kept \(result.kept.count) that are in use or protected by macOS.")
        
        guard treeStore === store else { return }
        let cleared = Set(result.cleared)
        collectorNodes = collectorNodes.filter { id in
            guard let url = purgeableItemMap[id]?.url else { return true }
            return !cleared.contains(url)
        }
        removeFromTree(result.cleared)
    }
}
