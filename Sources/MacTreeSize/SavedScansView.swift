import AppKit
import TreeSizeCore

/// Lists the saved scans, newest first, and deletes the selected ones or all of them.
@MainActor
final class SavedScansView: NSView, NSTableViewDataSource, NSTableViewDelegate {
    let table = NSTableView()
    let deleteButton = NSButton(title: L("Delete Selected"), target: nil, action: nil)
    let deleteAllButton = NSButton(title: L("Delete All…"), target: nil, action: nil)
    private let summary = makeLabel(small: true, secondary: true)
    private let store: ScanStore
    private var entries: [ScanStore.Entry] = []

    init(store: ScanStore) {
        self.store = store
        super.init(frame: .zero)
        for (id, title, width) in [("location", L("Location"), 200.0), ("date", L("Scanned"), 170), ("size", L("Size"), 80)] {
            let column = NSTableColumn(identifier: .init(id))
            column.title = title
            column.width = width
            column.minWidth = 60
            column.resizingMask = id == "location" ? .autoresizingMask : []
            if id == "size" { column.headerCell.alignment = .right }
            table.addTableColumn(column)
        }
        table.columnAutoresizingStyle = .firstColumnOnlyAutoresizingStyle
        table.allowsMultipleSelection = true
        table.usesAlternatingRowBackgroundColors = true
        table.style = .fullWidth
        table.rowHeight = 22
        table.dataSource = self
        table.delegate = self
        deleteButton.target = self
        deleteButton.action = #selector(deleteSelected)
        deleteAllButton.target = self
        deleteAllButton.action = #selector(confirmDeleteAll)

        let scroll = makeScrollView(for: table)
        scroll.borderType = .bezelBorder
        scroll.heightAnchor.constraint(equalToConstant: 240).isActive = true
        let buttons = NSStackView(views: [deleteButton, deleteAllButton, summary])
        let stack = NSStackView(views: [scroll, buttons])
        stack.orientation = .vertical
        stack.alignment = .leading
        addFilling(stack)
        scroll.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
        reload()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override func layout() {
        super.layout()
        table.sizeToFit()
    }

    /// Reads the list again; scans may have been saved meanwhile. The selection is kept.
    func reload() {
        let selected = Set(table.selectedRowIndexes.map { entries[$0].id })
        entries = store.entries()
        table.reloadData()
        table.selectRowIndexes(IndexSet(entries.indices.filter { selected.contains(entries[$0].id) }),
                               byExtendingSelection: false)
        summary.stringValue = entries.isEmpty
            ? L("No saved scans") : L("Total: %@", Format.size(entries.reduce(0) { $0 + $1.fileSize }))
        updateButtons()
    }

    private func updateButtons() {
        deleteButton.isEnabled = !table.selectedRowIndexes.isEmpty
        deleteAllButton.isEnabled = !entries.isEmpty
    }

    @objc func deleteSelected() {
        delete { try store.delete(table.selectedRowIndexes.map { entries[$0] }) }
    }

    @objc private func confirmDeleteAll() {
        guard let window, window.attachedSheet == nil else { return }
        let alert = NSAlert()
        alert.messageText = L("Delete all saved scans?")
        alert.informativeText = L("Your files are not touched. The folders are scanned from scratch the next time you open them.")
        alert.addButton(withTitle: L("Delete All")).hasDestructiveAction = true
        alert.addButton(withTitle: L("Cancel")).keyEquivalent = "\u{1b}"
        alert.beginSheetModal(for: window) { [weak self] response in
            guard response == .alertFirstButtonReturn else { return }
            // An error is shown in a sheet too, so let this one go away first.
            DispatchQueue.main.async { self?.deleteAll() }
        }
    }

    func deleteAll() { delete { try store.deleteAll() } }

    private func delete(_ action: () throws -> Void) {
        let result = Result(catching: action)
        reload()
        if case .failure(let error) = result, let window { NSAlert(error: error).beginSheetModal(for: window) }
    }

    /// The delete key works while the list has the focus.
    override func keyDown(with event: NSEvent) {
        if event.specialKey == .delete || event.specialKey == .deleteForward, deleteButton.isEnabled {
            deleteSelected()
        } else {
            super.keyDown(with: event)
        }
    }

    // MARK: - Table

    func numberOfRows(in tableView: NSTableView) -> Int { entries.count }

    func tableViewSelectionDidChange(_ notification: Notification) { updateButtons() }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        guard let id = tableColumn?.identifier else { return nil }
        let cell = tableView.makeView(withIdentifier: id, owner: nil) as? TextCell
            ?? TextCell(identifier: id, showsIcon: id.rawValue == "location", alignment: id.rawValue == "size" ? .right : .left)
        let entry = entries[row]
        switch id.rawValue {
        case "location":
            cell.textField?.stringValue = entry.path.map { ($0 as NSString).abbreviatingWithTildeInPath }
                ?? L("Damaged or outdated scan")
            cell.imageView?.image = NSImage(systemSymbolName: entry.path == nil ? "questionmark.folder" : "folder",
                                            accessibilityDescription: nil)
            cell.toolTip = entry.path
        case "date":
            cell.textField?.stringValue = Format.date(entry.date)
        default:
            cell.textField?.stringValue = Format.size(entry.fileSize)
        }
        return cell
    }
}
