import AppKit
import TreeSizeCore

final class ListRow {
    let node: FileNode
    let size: String
    let path: String

    init(node: FileNode, size: String) {
        self.node = node
        self.size = size
        path = node.path
    }
}

/// The flat list of the largest files.
@MainActor
final class ListViewController: NSViewController, NSOutlineViewDataSource, NSOutlineViewDelegate, ItemSource {
    let outline = ItemOutlineView()
    private let emptyLabel = makeLabel(secondary: true)
    private var rows: [ListRow] = []

    var onSelectionChange: (() -> Void)?
    private var isReloading = false

    private static let columns: [(id: String, title: String, width: CGFloat)] = [
        ("name", "Name", 260), ("size", "Size", 85), ("type", "Type", 150), ("modified", "Modified", 180),
        ("path", "Location", 300),
    ]

    override func loadView() {
        for column in Self.columns {
            let tableColumn = NSTableColumn(identifier: .init(column.id))
            tableColumn.title = L(column.title)
            tableColumn.width = column.width
            tableColumn.minWidth = column.id == "path" ? 150 : 50
            tableColumn.resizingMask = column.id == "path" ? .autoresizingMask : .userResizingMask
            if column.id == "size" { tableColumn.headerCell.alignment = .right }
            outline.addTableColumn(tableColumn)
            if column.id == "name" { outline.outlineTableColumn = tableColumn }
        }
        outline.columnAutoresizingStyle = .lastColumnOnlyAutoresizingStyle
        outline.intercellSpacing.width = 8
        outline.usesAlternatingRowBackgroundColors = true
        outline.allowsMultipleSelection = true
        outline.autoresizesOutlineColumn = false
        outline.rowHeight = 22
        outline.style = .fullWidth
        outline.dataSource = self
        outline.delegate = self

        let hint = makeLabel(L("The largest files in this folder, wherever they are. The filters above apply."),
                             secondary: true)
        hint.lineBreakMode = .byTruncatingTail
        let scroll = makeScrollView(for: outline)
        let content = NSView()
        for view in [hint, scroll, emptyLabel] {
            view.translatesAutoresizingMaskIntoConstraints = false
            content.addSubview(view)
        }
        NSLayoutConstraint.activate([
            hint.topAnchor.constraint(equalTo: content.topAnchor, constant: 6),
            hint.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 12),
            hint.trailingAnchor.constraint(lessThanOrEqualTo: content.trailingAnchor, constant: -12),
            scroll.topAnchor.constraint(equalTo: hint.bottomAnchor, constant: 6),
            scroll.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            scroll.bottomAnchor.constraint(equalTo: content.bottomAnchor),
            emptyLabel.centerXAnchor.constraint(equalTo: scroll.centerXAnchor),
            emptyLabel.centerYAnchor.constraint(equalTo: scroll.centerYAnchor),
        ])
        emptyLabel.stringValue = L("No files match.")
        view = content
    }

    override func viewDidLayout() {
        super.viewDidLayout()
        outline.sizeLastColumnToFit()
    }

    /// The location takes whatever width the other columns leave.
    func outlineViewColumnDidResize(_ notification: Notification) {
        guard let column = notification.userInfo?["NSTableColumn"] as? NSTableColumn,
              column !== outline.tableColumns.last else { return }
        outline.sizeLastColumnToFit()
    }

    func show(_ newRows: [ListRow], isScanning: Bool) {
        _ = view  // Loads it on first use.
        let selected = Set(outline.selectedRowIndexes.compactMap { (outline.item(atRow: $0) as? ListRow)?.path })
        // The outline view does not own its items, so keep the old ones alive until it is done.
        let previous = rows
        rows = newRows
        isReloading = true
        withExtendedLifetime(previous) { outline.reloadData() }
        outline.selectRowIndexes(IndexSet(rows.indices.filter { selected.contains(rows[$0].path) }),
                                 byExtendingSelection: false)
        isReloading = false
        emptyLabel.isHidden = !rows.isEmpty || isScanning
    }

    func nodes(at rows: IndexSet) -> [FileNode] {
        rows.compactMap { (outline.item(atRow: $0) as? ListRow)?.node }
    }

    // MARK: - Data source

    func outlineView(_ outlineView: NSOutlineView, numberOfChildrenOfItem item: Any?) -> Int {
        item == nil ? rows.count : 0
    }

    func outlineView(_ outlineView: NSOutlineView, child index: Int, ofItem item: Any?) -> Any { rows[index] }

    func outlineView(_ outlineView: NSOutlineView, isItemExpandable item: Any) -> Bool { false }

    func outlineView(_ outlineView: NSOutlineView, pasteboardWriterForItem item: Any) -> NSPasteboardWriting? {
        (item as? ListRow).map { URL(fileURLWithPath: $0.path) as NSURL }
    }

    func outlineViewSelectionDidChange(_ notification: Notification) {
        if !isReloading { onSelectionChange?() }
    }

    // MARK: - Cells

    func outlineView(_ outlineView: NSOutlineView, viewFor tableColumn: NSTableColumn?, item: Any) -> NSView? {
        guard let id = tableColumn?.identifier, let row = item as? ListRow else { return nil }
        let isName = id.rawValue == "name", isSize = id.rawValue == "size"
        let cell = outlineView.makeView(withIdentifier: id, owner: nil) as? TextCell
            ?? TextCell(identifier: id, showsIcon: isName, alignment: isSize ? .right : .left)
        cell.textField?.stringValue = switch id.rawValue {
        case "name": row.node.name
        case "size": row.size
        case "type": FileCategory(fileName: row.node.name).title
        case "modified": Format.date(row.node.modified)
        default: (row.path as NSString).deletingLastPathComponent
        }
        cell.textField?.textColor = isName || isSize ? .labelColor : .secondaryLabelColor
        // Both ends of a path tell more than its beginning alone.
        if id.rawValue == "path" { cell.textField?.lineBreakMode = .byTruncatingMiddle }
        if isName { cell.imageView?.image = Icons.icon(for: row.node) }
        cell.toolTip = row.path
        return cell
    }
}
