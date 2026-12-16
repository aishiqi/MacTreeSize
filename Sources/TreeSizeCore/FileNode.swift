import Foundation

public enum SizeMetric: Int, Sendable {
    /// Space actually occupied on disk.
    case allocated
    /// Logical length of the file contents.
    case logical
}

/// Everything a folder adds up from its contents.
public struct Totals: Equatable, Sendable {
    public var allocated: Int64 = 0
    public var logical: Int64 = 0
    public var files: Int32 = 0
    /// Folders that could not be read.
    public var unreadable: Int32 = 0
    /// Folders not read yet.
    public var pending: Int32 = 0
    /// Files that have more than one hard link.
    public var linked: Int32 = 0

    public init() {}

    public func size(_ metric: SizeMetric) -> Int64 { metric == .allocated ? allocated : logical }

    static func += (a: inout Totals, b: Totals) {
        a.allocated += b.allocated
        a.logical += b.logical
        a.files += b.files
        a.unreadable += b.unreadable
        a.pending += b.pending
        a.linked += b.linked
    }

    static func - (a: Totals, b: Totals) -> Totals {
        var result = Totals()
        result.allocated = a.allocated - b.allocated
        result.logical = a.logical - b.logical
        result.files = a.files - b.files
        result.unreadable = a.unreadable - b.unreadable
        result.pending = a.pending - b.pending
        result.linked = a.linked - b.linked
        return result
    }
}

/// Real sizes of a file with several hard links. The tree counts such a file under only one
/// of its names; the others have size zero.
final class LinkInfo: Sendable {
    let device: Int32
    let allocated: Int64
    let logical: Int64

    init(device: Int32, allocated: Int64, logical: Int64) {
        self.device = device
        self.allocated = allocated
        self.logical = logical
    }
}

/// One file or folder. Folder totals always include every scanned descendant.
///
/// Scanner threads create nodes, but once a node is part of a session's tree it is changed
/// only on the main thread, and never while `ScanSession.analyze` is reading the tree.
public final class FileNode: @unchecked Sendable {
    public enum Kind: UInt8, Sendable { case file, directory, symlink, other }

    public enum State: UInt8, Sendable {
        /// A folder whose contents have not been read yet.
        case pending
        case scanned
        /// The folder could not be read, usually for lack of permission.
        case unreadable
        /// Not entered: another volume, or a folder that exists only in iCloud.
        case skipped
        /// Not entered because the user excluded it.
        case excluded
    }

    /// File name; for the root of a scan, its full path.
    public let name: String
    public let kind: Kind
    public let fileID: UInt64
    public internal(set) var state: State
    public internal(set) var modified: Date
    public internal(set) var totals: Totals
    public internal(set) var children: [FileNode] = []
    public internal(set) weak var parent: FileNode?
    var link: LinkInfo?

    init(name: String, kind: Kind, fileID: UInt64 = 0, modified: Date = .distantPast,
         allocatedSize: Int64 = 0, logicalSize: Int64 = 0, state: State? = nil, link: LinkInfo? = nil) {
        self.name = name
        self.kind = kind
        self.fileID = fileID
        self.modified = modified
        self.state = state ?? (kind == .directory ? .pending : .scanned)
        self.link = link
        totals = Totals()
        totals.allocated = allocatedSize
        totals.logical = logicalSize
        totals.files = kind == .directory ? 0 : 1
        totals.linked = link == nil ? 0 : 1
        totals.pending = self.state == .pending ? 1 : 0
    }

    public var isDirectory: Bool { kind == .directory }
    public var allocatedSize: Int64 { totals.allocated }
    public var logicalSize: Int64 { totals.logical }
    public var fileCount: Int { Int(totals.files) }
    public var unreadableCount: Int { Int(totals.unreadable) }
    /// True for folders whose contents, and therefore size, are deliberately unknown.
    public var isNotEntered: Bool { state == .skipped || state == .excluded }
    /// True for a further name of a file that is already counted elsewhere in the tree.
    public var isExtraLink: Bool {
        guard let link else { return false }
        return totals.logical != link.logical || totals.allocated != link.allocated
    }

    public func size(_ metric: SizeMetric) -> Int64 { totals.size(metric) }

    public var path: String {
        var parts: [String] = []
        var node = self
        while let parent = node.parent {
            parts.append(node.name)
            node = parent
        }
        return parts.reversed().reduce(node.name, joinPath)
    }

    public static func sort(_ nodes: [FileNode], by size: (FileNode) -> Int64) -> [FileNode] {
        nodes.map { (node: $0, size: size($0)) }.sorted {
            $0.size != $1.size
                ? $0.size > $1.size
                : $0.node.name.localizedStandardCompare($1.node.name) == .orderedAscending
        }.map(\.node)
    }

    /// Children, largest first. Ties are ordered by name so rows do not jump around.
    public func childrenSortedBySize(_ metric: SizeMetric) -> [FileNode] {
        Self.sort(children) { $0.size(metric) }
    }

    public func isDescendant(of other: FileNode) -> Bool {
        var node = parent
        while let current = node {
            if current === other { return true }
            node = current.parent
        }
        return false
    }

    /// Whether a node is still part of the tree below this one. Nodes that a rescan dropped
    /// are not, and their `path` must no longer be used.
    public func contains(_ node: FileNode) -> Bool {
        node === self || node.isDescendant(of: self)
    }

    // MARK: - Mutation (main thread only)

    /// Runs a change to this node, then carries the difference in totals up to the root.
    private func updatingAncestors(_ change: () -> Void) {
        let old = totals
        change()
        let difference = totals - old
        guard difference != Totals() else { return }
        var ancestor = parent
        while let node = ancestor {
            node.totals += difference
            ancestor = node.parent
        }
    }

    private func install(_ newChildren: [FileNode], state newState: State) {
        // Dropped nodes must not keep claiming to be part of the tree.
        for child in children { child.parent = nil }
        var sum = Totals()
        for child in newChildren {
            child.parent = self
            sum += child.totals
        }
        if newState == .unreadable { sum.unreadable += 1 }
        if newState == .pending { sum.pending += 1 }
        children = newChildren
        state = newState
        totals = sum
    }

    func setChildren(_ newChildren: [FileNode], state: State = .scanned) {
        updatingAncestors { install(newChildren, state: state) }
    }

    func remove(_ child: FileNode) {
        guard child.parent === self else { return }
        setChildren(children.filter { $0 !== child }, state: state)
    }

    /// Marks a freshly listed folder as excluded before it joins a tree.
    func exclude() {
        state = .excluded
        totals = Totals()
    }

    private func copyFile(from fresh: FileNode) {
        modified = fresh.modified
        if !isDirectory {
            totals = fresh.totals
            link = fresh.link
        }
    }

    /// Takes over a fresh one-level listing. Subfolders that are still the same folder keep
    /// what was already scanned below them; new ones stay `.pending`.
    func reconcile(with listing: [FileNode]) {
        let old = Dictionary(children.map { ($0.name, $0) }, uniquingKeysWith: { a, _ in a })
        setChildren(listing.map { fresh in
            guard let existing = old[fresh.name], existing.isSameItem(as: fresh) else { return fresh }
            existing.copyFile(from: fresh)
            return existing
        })
    }

    private func isSameItem(as other: FileNode) -> Bool {
        kind == other.kind && fileID == other.fileID
            && (isNotEntered ? state : .scanned) == (other.isNotEntered ? other.state : .scanned)
    }

    /// Folders at or below this one that were never read, e.g. because a scan was stopped.
    func pendingFolders() -> [FileNode] {
        collect(where: { $0.pending > 0 }) { $0.state == .pending }
    }

    /// Makes every file with several hard links count once. Call on the root after a change.
    func countLinkedFilesOnce() {
        struct Key: Hashable { let device: Int32, fileID: UInt64 }
        let linked = collect(where: { $0.linked > 0 }) { $0.link != nil }
        let groups = Dictionary(grouping: linked) { Key(device: $0.link!.device, fileID: $0.fileID) }
        for nodes in groups.values {
            // Keep the name that is counted already, so sizes do not wander between folders.
            let counted = nodes.filter { !$0.isExtraLink }
            let owner = counted.first ?? nodes[0]
            for node in nodes {
                let isOwner = node === owner
                node.updatingAncestors {
                    node.totals.allocated = isOwner ? node.link!.allocated : 0
                    node.totals.logical = isOwner ? node.link!.logical : 0
                }
            }
        }
    }

    /// Depth-first search that enters only folders whose totals pass `enter`.
    private func collect(where enter: (Totals) -> Bool, _ matches: (FileNode) -> Bool) -> [FileNode] {
        var result: [FileNode] = []
        var stack = [self]
        while let node = stack.popLast() {
            guard enter(node.totals) else { continue }
            if matches(node) { result.append(node) }
            stack.append(contentsOf: node.children)
        }
        return result
    }

    /// Finds the node for an absolute path; call on the root.
    public func find(path: String) -> FileNode? {
        if path == name { return self }
        let prefix = name == "/" ? "/" : name + "/"
        guard path.hasPrefix(prefix) else { return nil }
        var node = self
        for part in path.dropFirst(prefix.count).split(separator: "/") {
            guard let next = node.children.first(where: { $0.name == part }) else { return nil }
            node = next
        }
        return node
    }
}

func joinPath(_ folder: String, _ name: String) -> String {
    folder == "/" ? "/" + name : folder + "/" + name
}

func isInside(_ path: String, _ folder: String) -> Bool {
    folder == "/" || path == folder || path.hasPrefix(folder + "/")
}
