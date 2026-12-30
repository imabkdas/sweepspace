import Foundation

public struct Node: Sendable {
    public let id: UInt32
    public let parent: UInt32
    public let nameBytes: [UInt8]
    public let kind: UInt8
    public internal(set) var flags: UInt8
    public var allocatedBytes: UInt64
    public var logicalBytes: UInt64
    public var itemCount: UInt32
    public var children: Range<UInt32>
    
    public init(id: UInt32, parent: UInt32, nameBytes: [UInt8], kind: UInt8, flags: UInt8, allocatedBytes: UInt64, logicalBytes: UInt64, itemCount: UInt32, children: Range<UInt32>) {
        self.id = id
        self.parent = parent
        self.nameBytes = nameBytes
        self.kind = kind
        self.flags = flags
        self.allocatedBytes = allocatedBytes
        self.logicalBytes = logicalBytes
        self.itemCount = itemCount
        self.children = children
    }
    
    public var isRemoved: Bool { NodeFlags(rawValue: flags).contains(.removed) }
}

public enum NodeKind: UInt8, Sendable {
    case file = 0, dir, package, symlink, free, hidden, purgeable, smallerObjects
}

public struct NodeFlags: OptionSet, Sendable {
    public let rawValue: UInt8
    public init(rawValue: UInt8) { self.rawValue = rawValue }
    
    public static let unreadable = NodeFlags(rawValue: 1 << 0)
    public static let hardLinkDeduped = NodeFlags(rawValue: 1 << 1)
    public static let package = NodeFlags(rawValue: 1 << 2)
    /// The item was deleted after the scan.
    public static let removed = NodeFlags(rawValue: 1 << 3)
}

public struct ScanOptions: Sendable {
    public var lookInsidePackages: Bool = false
    public var includeHiddenFiles: Bool = true
    public var crossVolumes: Bool = false
    public init() {}
}

public final class TreeStore: Sendable {
    public let nodes: [Node]
    public init(nodes: [Node]) { self.nodes = nodes }
    
    /// The direct children of a node, without items that were deleted after the scan.
    public func children(of id: UInt32) -> [Node] {
        guard Int(id) < nodes.count else { return [] }
        return nodes[Int(id)].children.map { nodes[Int($0)] }.filter { !$0.isRemoved }
    }
    
    /// Finds a node by its path below the scan root, one name per folder level.
    public func nodeID(atPath components: [String]) -> UInt32? {
        guard !nodes.isEmpty else { return nil }
        var current: UInt32 = 0
        for component in components {
            let name = Array(component.utf8)
            guard let match = children(of: current).first(where: { $0.nameBytes == name }) else { return nil }
            current = match.id
        }
        return current
    }
    
    /// Returns a copy without the given items: they and their contents are marked as removed, and
    /// their sizes are taken off every folder above them. The IDs of other nodes don't change.
    public func removing(_ ids: Set<UInt32>) -> TreeStore {
        var updated = nodes
        for id in ids where id != 0 && Int(id) < updated.count && !updated[Int(id)].isRemoved {
            let removed = updated[Int(id)]
            
            var parent = Int(removed.parent)
            while true {
                updated[parent].allocatedBytes -= removed.allocatedBytes
                updated[parent].logicalBytes -= removed.logicalBytes
                updated[parent].itemCount -= removed.itemCount
                if parent == 0 { break }
                parent = Int(updated[parent].parent)
            }
            
            var stack = [id]
            while let current = stack.popLast() {
                if updated[Int(current)].isRemoved { continue }
                updated[Int(current)].flags |= NodeFlags.removed.rawValue
                stack.append(contentsOf: updated[Int(current)].children)
            }
        }
        return TreeStore(nodes: updated)
    }
}

public enum ScanEvent: Sendable {
    case progress(fileCount: Int, bytes: UInt64, currentPath: String)
    case done(store: TreeStore)
    case error(path: String, reason: String)
}
