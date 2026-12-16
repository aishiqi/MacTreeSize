import Foundation

public struct FilterCriteria: Equatable, Sendable {
    public var text = ""
    public var category: FileCategory?
    public var minimumSize: Int64 = 0
    /// Only files last modified before this moment.
    public var modifiedBefore: Date?

    public init() {}

    public var isActive: Bool {
        !text.isEmpty || category != nil || minimumSize > 0 || modifiedBefore != nil
    }
}

/// Looks for a text in names, ignoring case and accents. Foundation's search takes seconds per
/// million names, so plain ASCII names, which are by far the most common, are compared by byte.
struct NameMatcher {
    private let text: String
    private let bytes: [UInt8]
    private let isASCII: Bool

    init(_ text: String) {
        self.text = text
        bytes = Array(text.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil).lowercased().utf8)
        isASCII = bytes.allSatisfy { $0 < 0x80 }
    }

    func matches(_ name: String) -> Bool {
        if text.isEmpty { return true }
        return name.utf8.withContiguousStorageIfAvailable(matchesBytes).flatMap { $0 } ?? matchesSlowly(name)
    }

    private func matchesSlowly(_ name: String) -> Bool {
        name.range(of: text, options: [.caseInsensitive, .diacriticInsensitive]) != nil
    }

    /// Nil if the name is not plain ASCII.
    private func matchesBytes(_ name: UnsafeBufferPointer<UInt8>) -> Bool? {
        var highBits: UInt8 = 0
        for byte in name { highBits |= byte }
        guard highBits < 0x80 else { return nil }
        guard isASCII, let first = bytes.first, name.count >= bytes.count else { return false }
        return bytes.withUnsafeBufferPointer { wanted in
            for start in 0...(name.count - wanted.count) where Self.lowercase(name[start]) == first {
                var length = 1
                while length < wanted.count, Self.lowercase(name[start + length]) == wanted[length] { length += 1 }
                if length == wanted.count { return true }
            }
            return false
        }
    }

    @inline(__always)
    private static func lowercase(_ byte: UInt8) -> UInt8 { byte >= 0x41 && byte <= 0x5A ? byte | 0x20 : byte }
}

/// The part of the tree that passes a filter. Folder totals count matching files only.
public struct FilterResult: @unchecked Sendable {
    var children: [ObjectIdentifier: [FileNode]] = [:]
    var folderTotals: [ObjectIdentifier: Totals] = [:]
    var namedFolders: Set<ObjectIdentifier> = []
    public fileprivate(set) var total = Totals()

    public func children(of node: FileNode) -> [FileNode] { children[ObjectIdentifier(node)] ?? [] }

    /// True for a folder that was found by its own name, and not just for what is inside.
    public func isFoundByName(_ folder: FileNode) -> Bool { namedFolders.contains(ObjectIdentifier(folder)) }

    public func totals(of node: FileNode) -> Totals {
        node.isDirectory ? folderTotals[ObjectIdentifier(node)] ?? Totals() : node.totals
    }
}

/// Everything the window shows besides the plain tree, gathered in a single pass.
public struct Overview: @unchecked Sendable {
    /// Nil if no filter is active.
    public private(set) var filter: FilterResult?
    /// Totals by type. These ignore the type filter, so that other types stay selectable.
    public private(set) var categories: [FileCategory: Totals] = [:]
    /// The largest matching files, largest first.
    public private(set) var largestFiles: [FileNode] = []

    public init() {}

    public static func make(of folder: FileNode, criteria: FilterCriteria, metric: SizeMetric,
                            largestCount: Int = 500, flag: CancelFlag) -> Overview {
        var builder = Builder(criteria: criteria, metric: metric, largestCount: largestCount, flag: flag)
        let total = builder.visit(folder, nameMatched: false)
        builder.trim()
        var overview = Overview()
        if criteria.isActive {
            builder.filter.total = total
            overview.filter = builder.filter
        }
        overview.categories = builder.categories
        overview.largestFiles = builder.largest
        return overview
    }

    private struct Builder {
        let criteria: FilterCriteria
        let metric: SizeMetric
        let largestCount: Int
        let flag: CancelFlag
        let matcher: NameMatcher
        /// Only then do folders without any matching file count as found.
        let isNameSearch: Bool
        var filter = FilterResult()
        var categories: [FileCategory: Totals] = [:]
        var largest: [FileNode] = []
        var threshold: Int64 = 0

        init(criteria: FilterCriteria, metric: SizeMetric, largestCount: Int, flag: CancelFlag) {
            self.criteria = criteria
            self.metric = metric
            self.largestCount = largestCount
            self.flag = flag
            matcher = NameMatcher(criteria.text)
            var others = criteria
            others.text = ""
            isNameSearch = !criteria.text.isEmpty && !others.isActive
        }

        mutating func visit(_ folder: FileNode, nameMatched: Bool) -> Totals {
            var sum = Totals()
            guard !flag.isCancelled else { return sum }
            var visible: [FileNode] = []
            for child in folder.children {
                // A folder whose name matches brings everything inside it along.
                let matched = nameMatched || matcher.matches(child.name)
                if child.isDirectory {
                    let inner = visit(child, nameMatched: matched)
                    let hasVisibleItems = filter.children[ObjectIdentifier(child)] != nil
                    if criteria.isActive && (hasVisibleItems || isNameSearch && matched) {
                        visible.append(child)
                        if matched && !criteria.text.isEmpty { filter.namedFolders.insert(ObjectIdentifier(child)) }
                        sum += inner
                    }
                } else if matched, child.size(metric) >= criteria.minimumSize,
                          criteria.modifiedBefore.map({ child.modified < $0 }) ?? true {
                    let category = FileCategory(fileName: child.name)
                    categories[category, default: Totals()] += child.totals
                    guard criteria.category == nil || criteria.category == category else { continue }
                    if criteria.isActive {
                        visible.append(child)
                        sum += child.totals
                    }
                    if child.size(metric) > threshold {
                        largest.append(child)
                        if largest.count >= largestCount * 4 { trim() }
                    }
                }
            }
            if criteria.isActive && !visible.isEmpty {
                filter.children[ObjectIdentifier(folder)] = visible
                filter.folderTotals[ObjectIdentifier(folder)] = sum
            }
            return sum
        }

        mutating func trim() {
            largest = Array(FileNode.sort(largest) { $0.size(metric) }.prefix(largestCount))
            if largest.count == largestCount { threshold = largest.last!.size(metric) }
        }
    }
}
