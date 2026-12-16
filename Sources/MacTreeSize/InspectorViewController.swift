import AppKit
import TreeSizeCore

/// The sidebar: sizes by file type.
@MainActor
final class InspectorViewController: NSViewController, NSTableViewDataSource, NSTableViewDelegate {
    var onSelectCategory: ((FileCategory?) -> Void)?

    private let typeTable = NSTableView()
    private var types: [(category: FileCategory, size: Int64)] = []
    private var selectedCategory: FileCategory?

    override func loadView() {
        for (id, width) in [("type", 150.0), ("size", 80.0)] {
            let column = NSTableColumn(identifier: .init(id))
            column.width = width
            column.minWidth = 40
            column.resizingMask = id == "size" ? [] : .autoresizingMask
            typeTable.addTableColumn(column)
        }
        typeTable.columnAutoresizingStyle = .firstColumnOnlyAutoresizingStyle
        typeTable.headerView = nil
        typeTable.style = .plain
        typeTable.rowHeight = 22
        typeTable.intercellSpacing.width = 6
        typeTable.backgroundColor = .clear
        typeTable.dataSource = self
        typeTable.delegate = self
        typeTable.target = self
        typeTable.action = #selector(typeClicked)
        typeTable.toolTip = L("Click a type to show only those files.")

        let title = makeLabel(L("File Types"))
        title.font = .boldSystemFont(ofSize: NSFont.systemFontSize)
        let scroll = makeScrollView(for: typeTable)
        scroll.drawsBackground = false
        scroll.hasHorizontalScroller = false
        view = NSView()
        for part in [title, scroll] {
            part.translatesAutoresizingMaskIntoConstraints = false
            view.addSubview(part)
        }
        NSLayoutConstraint.activate([
            title.topAnchor.constraint(equalTo: view.topAnchor, constant: 10),
            title.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 12),
            title.trailingAnchor.constraint(lessThanOrEqualTo: view.trailingAnchor, constant: -12),
            scroll.topAnchor.constraint(equalTo: title.bottomAnchor, constant: 4),
            scroll.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 4),
            scroll.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -4),
            scroll.bottomAnchor.constraint(equalTo: view.bottomAnchor, constant: -4),
        ])
    }

    override func viewDidLayout() {
        super.viewDidLayout()
        // Names give way so that the sizes next to them are always readable.
        typeTable.sizeToFit()
    }

    func show(types newTypes: [FileCategory: Totals], metric: SizeMetric, selected: FileCategory?) {
        _ = view  // Loads it on first use.
        types = newTypes.map { (category: $0.key, size: $0.value.size(metric)) }.sorted { $0.size > $1.size }
        selectedCategory = selected
        typeTable.reloadData()
        let row = types.firstIndex { $0.category == selected }
        typeTable.selectRowIndexes(row.map { [$0] } ?? [], byExtendingSelection: false)
    }

    @objc private func typeClicked() {
        guard types.indices.contains(typeTable.clickedRow) else { return }
        let category = types[typeTable.clickedRow].category
        onSelectCategory?(category == selectedCategory ? nil : category)
    }

    func numberOfRows(in tableView: NSTableView) -> Int { types.count }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        guard let id = tableColumn?.identifier else { return nil }
        let isSize = id.rawValue == "size"
        let cell = tableView.makeView(withIdentifier: id, owner: nil) as? TextCell
            ?? TextCell(identifier: id, showsIcon: !isSize, alignment: isSize ? .right : .left)
        let type = types[row]
        cell.textField?.stringValue = isSize ? Format.size(type.size) : type.category.title
        cell.imageView?.image = NSImage(systemSymbolName: "circle.fill", accessibilityDescription: nil)
        cell.imageView?.contentTintColor = type.category.color
        return cell
    }
}
