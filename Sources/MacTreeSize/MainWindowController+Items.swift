import AppKit
import Quartz
import TreeSizeCore

/// The shared Quick Look panel; asking for it when it was never shown would create it.
@MainActor
enum QLPreviewPanelAccess {
    static var isVisible: Bool { QLPreviewPanel.sharedPreviewPanelExists() && QLPreviewPanel.shared().isVisible }
    static func reload() { QLPreviewPanel.shared().reloadData() }
}

extension MainWindowController {
    var activeSource: ItemSource { mode == .tree ? tree : list }

    /// The right-clicked items for a context menu, the selection for everything else.
    private func targets(of sender: Any?) -> [FileNode] {
        guard let root = session?.root else { return [] }
        let menu = (sender as? NSMenuItem)?.menu
        let isContext = menu != nil && (menu === treeMenu || menu === listMenu || menu === treemapMenu)
        // Items a rescan has dropped meanwhile no longer have a meaningful path.
        return (isContext ? contextNodes : activeSource.selectedNodes).filter(root.contains)
    }

    // MARK: - Harmless commands

    @objc func revealInFinder(_ sender: Any?) {
        NSWorkspace.shared.activateFileViewerSelecting(targets(of: sender).map { URL(fileURLWithPath: $0.path) })
    }

    @objc func copyPath(_ sender: Any?) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(targets(of: sender).map(\.path).joined(separator: "\n"), forType: .string)
    }

    @objc func rescanFolder(_ sender: Any?) {
        if let folder = targets(of: sender).first { session?.rescan(folder) }
    }

    @objc func focusOnFolder(_ sender: Any?) {
        guard let folder = targets(of: sender).first else { return }
        setMode(.tree)
        focus(on: folder)
    }

    @objc func showSelectionInTree(_ sender: Any?) {
        if let node = targets(of: sender).first { showInTree(node) }
    }

    @objc func excludeFolder(_ sender: Any?) {
        guard let folder = targets(of: sender).first else { return }
        Settings.exclusions.append(folder.path)
        NotificationCenter.default.post(name: Settings.exclusionsChanged, object: nil)
    }

    @objc func toggleQuickLook(_ sender: Any?) {
        guard let panel = QLPreviewPanel.shared() else { return }
        if QLPreviewPanelAccess.isVisible {
            panel.orderOut(nil)
        } else {
            // From a context menu the clicked item may not be the selected one.
            if let node = targets(of: sender).first, !activeSource.selectedNodes.contains(where: { $0 === node }) {
                showInTree(node)
            }
            panel.makeKeyAndOrderFront(nil)
        }
    }

    // MARK: - Removing files

    private var canChangeFiles: Bool {
        guard let session else { return false }
        return !session.isBusy && !isChangingFiles && window?.attachedSheet == nil
    }

    /// Unlike a rescan, removing items does not have to wait for a scan or an automatic refresh.
    private var canRemoveItems: Bool { session != nil && window?.attachedSheet == nil }

    /// The scanned folder itself, and folders that were never looked into, are off limits. So are
    /// folders still being read, because what is precious in them is not known yet.
    private func isRemovable(_ node: FileNode) -> Bool {
        guard let session, node !== session.root, !node.isNotEntered, node.state != .pending else { return false }
        return !session.isBusy || node.totals.pending == 0
    }

    private func isBeingRemoved(_ node: FileNode) -> Bool {
        itemsBeingRemoved.contains { $0.contains(node) }
    }

    /// Drops items whose parent folder is in the list as well.
    private func topmost(_ nodes: [FileNode]) -> [FileNode] {
        nodes.filter { node in !nodes.contains { node.isDescendant(of: $0) } }
    }

    @objc func moveToTrash(_ sender: Any?) { remove(targets(of: sender), permanently: false) }

    @objc func deleteImmediately(_ sender: Any?) { remove(targets(of: sender), permanently: true) }

    /// Checks the items for anything precious, asks if needed, then removes them.
    private func remove(_ nodes: [FileNode], permanently: Bool) {
        guard let session, canRemoveItems else { return NSSound.beep() }
        let nodes = topmost(nodes.filter { session.root.contains($0) && isRemovable($0) && !isBeingRemoved($0) })
        guard !nodes.isEmpty else { return NSSound.beep() }
        // Decide on the paths now, so that nothing can shift while the dialog is open.
        let items = nodes.map { (node: $0, identity: ItemIdentity($0)) }
        // Done here rather than in the background, where a refresh would get in the way.
        let findings = Protection.inspect(nodes)
        fileOperations += 1
        itemsBeingRemoved += nodes
        updateStatus()
        DispatchQueue.global(qos: .userInitiated).async {
            let warnings = Protection.warnings(for: findings)
            DispatchQueue.main.async {
                let texts = warnings.map(Self.text)
                guard permanently || !texts.isEmpty else { return self.perform(items, permanently: false) }
                self.confirm(nodes, paths: items.map(\.identity.path), permanently: permanently,
                             warnings: texts) { confirmed in
                    if confirmed {
                        self.perform(items, permanently: permanently)
                    } else {
                        self.endRemoval(of: nodes)
                    }
                }
            }
        }
    }

    private func endRemoval(of nodes: [FileNode]) {
        fileOperations -= 1
        itemsBeingRemoved.removeAll { item in nodes.contains { $0 === item } }
        updateStatus()
    }

    private static func text(for warning: Protection.Warning) -> String {
        switch warning {
        case .system(let path): L("%@ belongs to macOS or is shared by all apps.", path)
        case .personalFolder(let path): L("%@ is one of your main folders.", path)
        case .appLibrary(let path): L("%@ holds an app’s data or library.", path)
        case .cloudFolder(let path): L("%@ is synced; it will also disappear from your other devices.", path)
        case .gitUncommitted(let path): L("%@ is a Git repository with uncommitted changes.", path)
        case .gitUnpushed(let path): L("%@ is a Git repository with commits that were not pushed.", path)
        case .gitUnknown(let path): L("%@ is a Git repository whose state could not be checked.", path)
        }
    }

    private func confirm(_ nodes: [FileNode], paths: [String], permanently: Bool, warnings: [String],
                         completion: @escaping (Bool) -> Void) {
        guard let window, session != nil else { return completion(false) }
        let size = Format.size(nodes.reduce(0) { $0 + $1.size(tree.metric) })
        let alert = NSAlert()
        alert.alertStyle = .critical
        if permanently {
            alert.messageText = nodes.count == 1
                ? L("Delete “%@” immediately?", nodes[0].name)
                : L("Delete %@ items immediately?", nodes.count.formatted())
        } else {
            alert.messageText = nodes.count == 1
                ? L("Move “%@” to the Trash?", nodes[0].name)
                : L("Move %@ items to the Trash?", nodes.count.formatted())
        }
        var paragraphs = [paths.prefix(5).joined(separator: "\n") + (nodes.count > 5 ? "\n…" : "")]
        if !warnings.isEmpty {
            let shown = warnings.prefix(6).map { "⚠️ " + $0 }.joined(separator: "\n")
            paragraphs.append(shown + (warnings.count > 6 ? "\n" + L("More warnings: %@", (warnings.count - 6).formatted()) : ""))
        }
        if permanently {
            paragraphs.append(L("This frees up to %@. The Trash is bypassed, so you can’t undo this.", size))
        }
        alert.informativeText = paragraphs.joined(separator: "\n\n")
        let confirm = alert.addButton(withTitle: permanently ? L("Delete") : L("Move to Trash"))
        confirm.hasDestructiveAction = true
        confirm.keyEquivalent = ""  // Return must not delete by accident.
        alert.addButton(withTitle: L("Cancel")).keyEquivalent = "\u{1b}"
        // Waits its turn if another sheet is open.
        alert.beginSheetModal(for: window) { completion($0 == .alertFirstButtonReturn) }
    }

    private struct Trashed: Sendable {
        let original: URL
        let inTrash: URL
    }

    private func perform(_ items: [(node: FileNode, identity: ItemIdentity)], permanently: Bool) {
        let nodes = items.map(\.node)
        guard let session else { return endRemoval(of: nodes) }
        let identities = items.map(\.identity)
        let trashItem = trashItem
        DispatchQueue.global(qos: .userInitiated).async {
            let results = identities.map { item in
                Result { () -> Trashed? in
                    do {
                        try item.verify()
                    } catch let error as POSIXError where error.code == .ENOENT {
                        return nil  // Gone already, so only the row is left to remove.
                    }
                    let url = URL(fileURLWithPath: item.path)
                    if permanently {
                        try FileManager.default.removeItem(at: url)
                        return nil
                    }
                    return try trashItem(url).map { Trashed(original: url, inTrash: $0) }
                }
            }
            DispatchQueue.main.async {
                var removed: [FileNode] = [], trashed: [Trashed] = [], errors: [String] = []
                for (item, result) in zip(items, results) {
                    switch result {
                    case .success(let entry):
                        removed.append(item.node)
                        if let entry { trashed.append(entry) }
                    case .failure(let error):
                        errors.append("\(item.node.name): " + (error is ItemIdentity.Changed
                            ? L("It was replaced since the scan. Refresh and try again.")
                            : error.localizedDescription))
                    }
                }
                self.registerUndo(trashed)
                // A refresh may have put new nodes in the place of these.
                let replaced = removed.filter { !session.root.contains($0) }
                session.remove(removed) {
                    self.endRemoval(of: nodes)
                    self.tree.reload()  // During a scan, rows are otherwise updated only now and then.
                    self.treeChanged()
                }
                if !replaced.isEmpty {
                    let gone = Set(replaced.map(ObjectIdentifier.init))
                    session.refresh(folders: items.filter { gone.contains(ObjectIdentifier($0.node)) }
                        .map { ($0.identity.path as NSString).deletingLastPathComponent })
                }
                if !errors.isEmpty {
                    self.showError(permanently ? L("Some items could not be deleted.")
                                       : L("Some items could not be moved to the Trash."),
                                   errors.prefix(5).joined(separator: "\n"))
                    // A failed delete may have removed part of a folder.
                    session.refresh(folders: identities.map { ($0.path as NSString).deletingLastPathComponent })
                }
            }
        }
    }

    private func registerUndo(_ trashed: [Trashed]) {
        guard !trashed.isEmpty, let undoManager = window?.undoManager else { return }
        undoManager.registerUndo(withTarget: self) { $0.restore(trashed) }
        undoManager.setActionName(L("Move to Trash"))
    }

    private func restore(_ trashed: [Trashed]) {
        fileOperations += 1
        updateStatus()
        DispatchQueue.global(qos: .userInitiated).async {
            var errors: [String] = []
            for item in trashed {
                do {
                    // Fails rather than overwrites if something new has taken the old place.
                    try FileManager.default.moveItem(at: item.inTrash, to: item.original)
                } catch {
                    errors.append("\(item.original.lastPathComponent): \(error.localizedDescription)")
                }
            }
            let messages = errors
            DispatchQueue.main.async {
                self.fileOperations -= 1
                self.updateStatus()
                self.session?.refresh(folders: trashed.map { $0.original.deletingLastPathComponent().path })
                if !messages.isEmpty {
                    self.showError(L("Some items could not be put back. They are still in the Trash."),
                                   messages.prefix(5).joined(separator: "\n"))
                }
            }
        }
    }

    func showError(_ message: String, _ detail: String) {
        guard let window else { return NSSound.beep() }
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = message
        alert.informativeText = detail
        // Waits its turn if another sheet is open.
        alert.beginSheetModal(for: window)
    }

    // MARK: - Validation

    private func isEnabled(_ action: Selector?, sender: Any?) -> Bool {
        if window?.attachedSheet != nil { return false }
        let hasScan = session != nil
        let isReady = canChangeFiles
        switch action {
        case #selector(openFolder(_:)):
            return !isChangingFiles
        case #selector(stopScan(_:)):
            return session.map { $0.isBusy || $0.isCheckingHistory } ?? false
        case #selector(rescanAll(_:)), #selector(refreshChanges(_:)), #selector(exportCSV(_:)),
             #selector(exportJSON(_:)):
            return isReady
        case #selector(clearFilter(_:)), #selector(focusSearch(_:)), #selector(selectMode(_:)),
             #selector(toggleTreemap(_:)), #selector(toggleInspector(_:)):
            return hasScan
        case #selector(focusOnParent(_:)):
            return tree.root?.parent != nil
        case #selector(toggleQuickLook(_:)):
            return QLPreviewPanelAccess.isVisible || !targets(of: sender).isEmpty
        case #selector(revealInFinder(_:)), #selector(copyPath(_:)):
            return !targets(of: sender).isEmpty
        case #selector(showSelectionInTree(_:)):
            return targets(of: sender).count == 1
        case #selector(focusOnFolder(_:)):
            let nodes = targets(of: sender)
            return nodes.count == 1 && nodes[0].isDirectory && !nodes[0].isNotEntered
        case #selector(rescanFolder(_:)):
            let nodes = targets(of: sender)
            return isReady && nodes.count == 1 && nodes[0].isDirectory && !nodes[0].isNotEntered
        case #selector(excludeFolder(_:)):
            let nodes = targets(of: sender)
            return isReady && nodes.count == 1 && nodes[0].isDirectory && !nodes[0].isNotEntered
                && nodes[0] !== session?.root
        case #selector(moveToTrash(_:)), #selector(deleteImmediately(_:)):
            let nodes = targets(of: sender)
            return canRemoveItems && !nodes.isEmpty && nodes.allSatisfy { isRemovable($0) && !isBeingRemoved($0) }
        default:
            return true
        }
    }
}

extension MainWindowController: NSMenuItemValidation, NSToolbarItemValidation {
    func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        let isOn: Bool? = switch menuItem.action {
        case #selector(showAllocatedSize(_:)): tree.metric == .allocated
        case #selector(showLogicalSize(_:)): tree.metric == .logical
        case #selector(selectMode(_:)): mode.rawValue == menuItem.tag
        case #selector(toggleTreemap(_:)): !treemap.isHidden
        case #selector(toggleInspector(_:)): !inspector.view.isHidden
        case #selector(toggleLiveUpdates(_:)): Settings.liveUpdates
        default: nil
        }
        if let isOn { menuItem.state = isOn ? .on : .off }
        return isEnabled(menuItem.action, sender: menuItem)
    }

    func validateToolbarItem(_ item: NSToolbarItem) -> Bool {
        isEnabled(item.action, sender: item)
    }
}

extension MainWindowController: NSMenuDelegate {
    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        if menu === treeMenu { contextNodes = tree.clickedNodes }
        if menu === listMenu { contextNodes = list.clickedNodes }
        guard !contextNodes.isEmpty else { return }
        for item in MainMenu.itemCommands() {
            if item.action != nil { item.target = self }
            menu.addItem(item)
        }
    }
}

extension MainWindowController: @preconcurrency QLPreviewPanelDataSource, @preconcurrency QLPreviewPanelDelegate {
    func numberOfPreviewItems(in panel: QLPreviewPanel!) -> Int { activeSource.selectedNodes.count }

    func previewPanel(_ panel: QLPreviewPanel!, previewItemAt index: Int) -> QLPreviewItem! {
        let nodes = activeSource.selectedNodes
        return nodes.indices.contains(index) ? URL(fileURLWithPath: nodes[index].path) as NSURL : nil
    }

    /// Lets the arrow keys move through the list while the panel is open.
    func previewPanel(_ panel: QLPreviewPanel!, handle event: NSEvent!) -> Bool {
        guard event.type == .keyDown, event.keyCode == 125 || event.keyCode == 126 else { return false }
        activeSource.outline.keyDown(with: event)
        return true
    }
}
