import AppKit
import TreeSizeCore

/// Shows the scanned tree in an outline view, largest items first.
@MainActor
final class TreeViewController: NSViewController, NSOutlineViewDataSource, NSOutlineViewDelegate, ItemSource {
    private enum Column: String, CaseIterable {
        case name, size, percent, files, modified

        var title: String {
            switch self {
            case .name: L("Name")
            case .size: L("Size")
            case .percent: L("% of Parent")
            case .files: L("Files")
            case .modified: L("Modified")
            }
        }

        var width: CGFloat {
            switch self {
            case .name: 320
            case .size: 85
            case .percent: 240
            case .files: 75
            case .modified: 180
            }
        }
    }

    let outline = ItemOutlineView()
    var onSelectionChange: (() -> Void)?

    /// The top row: the scanned folder, or the one the user focused on.
    private(set) var root: FileNode?
    private(set) var metric = SizeMetric.allocated
    private(set) var filter: FilterResult?

    /// Row order as of the last reload. The outline view asks for children lazily, and during
    /// a scan the live order may already be different by then.
    private var shownChildren: [ObjectIdentifier: [FileNode]] = [:]
    private var isReloading = false

    /// Width of the percentage column where there is room: the default, or what the user chose.
    private var percentWidth = Column.percent.width
    private var isFittingColumns = false

    override func loadView() {
        for column in Column.allCases {
            let tableColumn = NSTableColumn(identifier: .init(column.rawValue))
            tableColumn.title = column.title
            tableColumn.width = column.width
            tableColumn.minWidth = column == .name ? 100 : 50
            tableColumn.resizingMask = column == .name ? [.autoresizingMask, .userResizingMask] : .userResizingMask
            if column == .size || column == .files { tableColumn.headerCell.alignment = .right }
            outline.addTableColumn(tableColumn)
            if column == .name { outline.outlineTableColumn = tableColumn }
        }
        outline.columnAutoresizingStyle = .firstColumnOnlyAutoresizingStyle
        outline.usesAlternatingRowBackgroundColors = true
        outline.allowsMultipleSelection = true
        outline.autoresizesOutlineColumn = false
        outline.rowHeight = 22
        outline.intercellSpacing.width = 8
        outline.style = .fullWidth
        outline.dataSource = self
        outline.delegate = self
        outline.target = self
        outline.doubleAction = #selector(toggleClickedRow)
        view = makeScrollView(for: outline)
    }

    override func viewDidLayout() {
        super.viewDidLayout()
        fitColumns()
    }

    /// Keeps all columns in view: in a narrow window the percentage bars give way first, then
    /// the names.
    private func fitColumns() {
        guard let scroll = outline.enclosingScrollView,
              let percent = outline.tableColumn(withIdentifier: .init(Column.percent.rawValue)) else { return }
        isFittingColumns = true
        defer { isFittingColumns = false }
        let fixed = outline.tableColumns
            .filter { $0 !== percent && $0 !== outline.outlineTableColumn }
            .reduce(CGFloat(outline.numberOfColumns) * outline.intercellSpacing.width) { $0 + $1.width }
        let room = scroll.contentView.bounds.width - fixed - 200  // Names should keep this much.
        percent.width = min(percentWidth, max(100, room))
        outline.sizeToFit()
    }

    func outlineViewColumnDidResize(_ notification: Notification) {
        guard !isFittingColumns, let column = notification.userInfo?["NSTableColumn"] as? NSTableColumn,
              column.identifier.rawValue == Column.percent.rawValue else { return }
        percentWidth = column.width
    }

    @objc private func toggleClickedRow() {
        guard let node = outline.item(atRow: outline.clickedRow) as? FileNode, node.isDirectory else { return }
        if outline.isItemExpanded(node) {
            outline.animator().collapseItem(node)
        } else {
            outline.animator().expandItem(node)
        }
    }

    func show(_ newRoot: FileNode?) {
        root = newRoot
        reload()
        if let newRoot { outline.expandItem(newRoot) }
    }

    func setMetric(_ newMetric: SizeMetric) {
        metric = newMetric
        reload()
    }

    func setFilter(_ newFilter: FilterResult?, isNewFilter: Bool) {
        if filter == nil && newFilter == nil { return }
        filter = newFilter
        reload()
        if isNewFilter, let root, filter != nil {
            outline.expandItem(root)
            openMatches(in: root)
            outline.scrollRowToVisible(0)
        }
    }

    /// Opens folders, largest first, until there is plenty to see. Folders that were found by
    /// their own name stay closed: they are the result, not what is inside them.
    private func openMatches(in folder: FileNode) {
        for child in children(of: folder) where child.isDirectory && filter?.isFoundByName(child) == false {
            guard outline.numberOfRows < 500 else { return }
            outline.expandItem(child)
            openMatches(in: child)
        }
    }

    /// Reloads rows; expanded folders and the selection follow their nodes to new positions.
    func reload() {
        let selected = selectedNodes
        // The outline view does not own its items, so keep the old ones alive until it is done.
        let previous = shownChildren
        shownChildren = [:]
        isReloading = true
        withExtendedLifetime(previous) {
            outline.reloadData()
            select(selected)
        }
        isReloading = false
    }

    func expandedFolders(below folder: FileNode) -> [FileNode] {
        nodes(at: IndexSet(0..<outline.numberOfRows)).filter {
            outline.isItemExpanded($0) && $0.isDescendant(of: folder)
        }
    }

    private func select(_ nodes: [FileNode]) {
        let rows = nodes.map { outline.row(forItem: $0) }.filter { $0 >= 0 }
        outline.selectRowIndexes(IndexSet(rows), byExtendingSelection: false)
    }

    /// Opens the folders above an item and selects it.
    func reveal(_ node: FileNode) {
        guard let root, root.contains(node) else { return }
        var ancestors: [FileNode] = []
        var current = node
        while current !== root, let parent = current.parent {
            ancestors.append(parent)
            current = parent
        }
        for ancestor in ancestors.reversed() { outline.expandItem(ancestor) }
        let row = outline.row(forItem: node)
        guard row >= 0 else { return }
        outline.selectRowIndexes([row], byExtendingSelection: false)
        outline.scrollRowToVisible(row)
    }

    func nodes(at rows: IndexSet) -> [FileNode] {
        rows.compactMap { outline.item(atRow: $0) as? FileNode }
    }

    func size(of node: FileNode) -> Int64 {
        (filter?.totals(of: node) ?? node.totals).size(metric)
    }

    private func children(of node: FileNode) -> [FileNode] {
        if let shown = shownChildren[ObjectIdentifier(node)] { return shown }
        let sorted = FileNode.sort(filter?.children(of: node) ?? node.children, by: size(of:))
        shownChildren[ObjectIdentifier(node)] = sorted
        return sorted
    }

    // MARK: - Data source

    func outlineView(_ outlineView: NSOutlineView, numberOfChildrenOfItem item: Any?) -> Int {
        guard let node = item as? FileNode else { return root == nil ? 0 : 1 }
        return children(of: node).count
    }

    func outlineView(_ outlineView: NSOutlineView, child index: Int, ofItem item: Any?) -> Any {
        guard let node = item as? FileNode else { return root! }
        return children(of: node)[index]
    }

    func outlineView(_ outlineView: NSOutlineView, isItemExpandable item: Any) -> Bool {
        guard let node = item as? FileNode else { return false }
        // Folders count as expandable before they are read, so that they can stay open meanwhile.
        return !node.children.isEmpty || node === root || node.state == .pending
    }

    func outlineView(_ outlineView: NSOutlineView, pasteboardWriterForItem item: Any) -> NSPasteboardWriting? {
        (item as? FileNode).map { URL(fileURLWithPath: $0.path) as NSURL }
    }

    func outlineViewSelectionDidChange(_ notification: Notification) {
        if !isReloading { onSelectionChange?() }
    }

    // MARK: - Cells

    func outlineView(_ outlineView: NSOutlineView, viewFor tableColumn: NSTableColumn?, item: Any) -> NSView? {
        guard let node = item as? FileNode, let tableColumn,
              let column = Column(rawValue: tableColumn.identifier.rawValue) else { return nil }
        let size = size(of: node)

        if column == .percent {
            let cell = outlineView.makeView(withIdentifier: tableColumn.identifier, owner: nil) as? PercentCell
                ?? PercentCell()
            cell.identifier = tableColumn.identifier
            let whole = node === root ? size : node.parent.map(self.size(of:)) ?? size
            cell.color = .forSize(size)
            cell.fraction = whole > 0 ? Double(size) / Double(whole) : 0
            return cell
        }

        let alignment: NSTextAlignment = column == .size || column == .files ? .right : .left
        let cell = outlineView.makeView(withIdentifier: tableColumn.identifier, owner: nil) as? TextCell
            ?? TextCell(identifier: tableColumn.identifier, showsIcon: column == .name, alignment: alignment)
        let unread = node.state == .unreadable || node.isNotEntered
        cell.toolTip = nil
        cell.textField?.textColor = column == .name && !unread ? .labelColor : .secondaryLabelColor
        switch column {
        case .name:
            cell.textField?.stringValue = node.name
            cell.imageView?.image = Icons.icon(for: node)
            cell.toolTip = node.path
        case .size:
            switch node.state {
            case .unreadable:
                cell.textField?.stringValue = L("No access")
                cell.toolTip = L("This folder could not be read. Full Disk Access may be needed.")
            case .skipped:
                cell.textField?.stringValue = L("Skipped")
                cell.toolTip = L("This folder is on another volume or only in iCloud.")
            case .excluded:
                cell.textField?.stringValue = L("Excluded")
                cell.toolTip = L("You excluded this folder in Settings.")
            case .pending, .scanned:
                cell.textField?.stringValue = node.isExtraLink ? L("Hard link") : Format.size(size)
                cell.textField?.textColor = node.isExtraLink ? .secondaryLabelColor : .labelColor
                if node.isExtraLink {
                    cell.toolTip = L("This is another name for a file that is already counted elsewhere.")
                }
            }
        case .files:
            let files = (filter?.totals(of: node) ?? node.totals).files
            cell.textField?.stringValue = node.isDirectory ? files.formatted() : ""
        case .modified:
            cell.textField?.stringValue = Format.date(node.modified)
        case .percent:
            break
        }
        return cell
    }
}
