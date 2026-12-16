import AppKit
import TreeSizeCore
import UniformTypeIdentifiers

extension MainWindowController {
    // MARK: - Opening

    /// True for a window that still shows the start page.
    var isEmpty: Bool { session == nil && !isOpening }

    func open(_ url: URL) {
        guard !isChangingFiles, window?.attachedSheet == nil else { return NSSound.beep() }
        closeSession()
        opening += 1
        isOpening = true
        let current = opening
        let path = ScanSession.realPath(of: url)
        Settings.addRecentFolder(path)
        start.view.isHidden = true
        browser.isHidden = false
        window?.title = FileManager.default.displayName(atPath: path)
        window?.representedURL = URL(fileURLWithPath: path)
        updateStatus()
        DispatchQueue.global(qos: .userInitiated).async {
            let saved = ScanStore.standard.load(path)
            DispatchQueue.main.async {
                guard self.opening == current else { return }
                self.isOpening = false
                self.begin(ScanSession(url: url, saved: saved, exclusions: Exclusions(Settings.exclusions)))
            }
        }
    }

    func begin(_ session: ScanSession) {
        self.session = session
        session.onWillClear = { [weak self] folder in
            guard let self else { return }
            // Folders that were open are opened again as soon as they reappear.
            self.foldersToExpand = self.tree.expandedFolders(below: folder).map(\.path)
        }
        session.onUpdate = { [weak self] in self?.sessionUpdated() }
        session.onChangesDetected = { [weak self] in
            self?.updateStatus()
            self?.scheduleLiveRefresh()
        }
        session.onFinish = { [weak self] in self?.sessionFinished($0) }
        focusPath = session.root.name
        tree.show(session.root)
        window?.makeFirstResponder(tree.outline)
        selectionChanged()
        updateTreemap()
        session.start()
        // A saved scan can be used at once, before it is brought up to date.
        treeChanged()
    }

    func closeSession() {
        session?.onFinish = nil
        session?.onWillClear = nil
        foldersToExpand = []
        session?.onUpdate = nil
        session?.onChangesDetected = nil
        session?.stop()
        session = nil
        overview = Overview()
        appliedCriteria = FilterCriteria()
        contextNodes = []
        itemsBeingRemoved = []
        finishesStoppedScan = false
        lastSave = .distantPast
        tree.setFilter(nil, isNewFilter: false)
        tree.show(nil)
        updateTreemap()
        updateList()
    }

    @objc func openFolder(_ sender: Any?) {
        guard let window, window.attachedSheet == nil else { return }
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.prompt = L("Scan")
        panel.beginSheetModal(for: window) { response in
            // Let the sheet go away first; `open` refuses to run underneath one.
            DispatchQueue.main.async {
                if response == .OK, let url = panel.url { self.open(url) }
            }
        }
    }

    // MARK: - Following the session

    private func sessionUpdated() {
        guard let session else { return }
        let isStarting = session.isBusy && session.foldersRead == 0
        if isStarting, case .rescanning = session.activity {
            // Filter results hold on to the old contents; they are worked out anew at the end.
            overview = Overview()
            tree.setFilter(nil, isNewFilter: false)
            updateList()
        }
        // Sorting and redrawing on every batch of results would slow a large scan down.
        if !session.isBusy || isStarting || Date().timeIntervalSince(lastReload) > 0.4 {
            restoreFocus()
            tree.reload()
            expandReappearedFolders()
            updateTreemap()
            lastReload = Date()
        }
        updateStatus()
    }

    private func expandReappearedFolders() {
        guard let root = session?.root else { return }
        foldersToExpand.removeAll { path in
            guard let folder = root.find(path: path), !folder.children.isEmpty else { return false }
            tree.outline.expandItem(folder)
            return true
        }
    }

    private func sessionFinished(_ outcome: ScanSession.Outcome) {
        lastFinish = Date()
        foldersToExpand = []
        treeChanged()
        if case .missing(let path) = outcome { showError(L("The folder no longer exists."), path) }
        if outcome == .finished, session?.isIncomplete == false, Date().timeIntervalSince(lastSave) > 300 {
            lastSave = Date()
            session?.save(to: .standard, cancelled: { [weak self] in
                self?.lastSave = .distantPast  // Try again after the next refresh.
            })
        }
    }

    /// A rescan replaces the focused folder by a new node, or removes it. Until it has been found
    /// again the whole tree is shown.
    private func restoreFocus() {
        guard let session else { return }
        let focused = session.root.find(path: focusPath).flatMap { $0.isDirectory ? $0 : nil }
        if focused == nil && !session.isBusy { focusPath = session.root.name }
        let folder = focused ?? session.root
        if tree.root !== folder { tree.show(folder) }
    }

    /// Brings everything that is derived from the tree up to date.
    func treeChanged() {
        restoreFocus()
        updateOverview()
        updateList()
        selectionChanged()
    }

    func updateOverview() {
        guard let session, let folder = tree.root else { return }
        let criteria = criteria, metric = tree.metric
        session.analyze(.overview, { _, flag in
            Overview.make(of: folder, criteria: criteria, metric: metric, flag: flag)
        }, completion: { [weak self] overview in
            guard let self, self.session === session, self.tree.root === folder else { return }
            self.overview = overview
            self.tree.setFilter(overview.filter, isNewFilter: self.appliedCriteria != criteria)
            self.appliedCriteria = criteria
            self.inspector.show(types: overview.categories, metric: metric, selected: criteria.category)
            self.updateTreemap()
            self.updateList()
            self.updateStatus()
        })
        updateStatus()
    }

    func updateTreemap() {
        guard !treemap.isHidden else { return }
        let tree = tree
        treemap.show(tree.root, size: { [weak tree] in tree?.size(of: $0) ?? 0 },
                     children: { [weak tree] in tree?.filter?.children(of: $0) ?? $0.children })
    }

    func updateStatus() {
        window?.toolbar?.validateVisibleItems()
        var parts: [String] = []
        if isOpening {
            parts = [L("Opening…")]
        } else if isChangingFiles {
            parts = [L("Working on files…")]
        } else if let session {
            let root = session.root
            switch session.activity {
            case .idle:
                parts.append(Format.size(root.size(tree.metric)))
                parts.append(L("Files: %@", root.fileCount.formatted()))
                if criteria != appliedCriteria && session.isAnalyzing {
                    parts.append(L("Searching…"))
                } else if let filter = overview.filter {
                    parts.append(L("Shown: %@ in %@ files", Format.size(filter.total.size(tree.metric)),
                                   filter.total.files.formatted()))
                }
                if session.isCheckingHistory {
                    parts.append(L("Looking up what changed since %@…", Format.date(session.date ?? Date())))
                } else if session.isIncomplete {
                    parts.append(L("Scan incomplete; press ⌘R to continue"))
                }
                if root.unreadableCount > 0 {
                    parts.append(L("Unreadable folders: %@", root.unreadableCount.formatted()))
                }
                if !session.isCheckingHistory, session.changedFolderCount > 0 {
                    parts.append(L("Changed folders: %@", session.changedFolderCount.formatted()))
                }
            case .scanning:
                parts = [L("Scanning… Files: %@", session.filesRead.formatted()), Format.size(root.size(tree.metric))]
            case .rescanning(let folder):
                parts = [L("Rescanning “%@”… Files: %@", (folder.name as NSString).lastPathComponent,
                           session.filesRead.formatted()), Format.size(folder.size(tree.metric))]
            case .refreshing:
                parts = [L("Refreshing… Folders read: %@", session.foldersRead.formatted())]
            }
            if session.isBusy && criteria.isActive && overview.filter == nil {
                parts.append(L("The search starts when this is done"))
            }
        }
        treemap.message = if isOpening {
            L("Opening…")
        } else if session?.isBusy ?? false {
            L("Scanning…")
        } else {
            overview.filter == nil ? L("This folder is empty.") : L("No files match.")
        }
        statusLabel.stringValue = parts.joined(separator: "  ·  ")
        let isWorking = isOpening || isChangingFiles
            || session.map { $0.isBusy || $0.isAnalyzing || $0.isCheckingHistory } ?? false
        if isWorking { spinner.startAnimation(nil) } else { spinner.stopAnimation(nil) }
    }

    // MARK: - Scan commands

    @objc func rescanAll(_ sender: Any?) {
        if let session { session.rescan(session.root) }
    }

    @objc func refreshChanges(_ sender: Any?) { session?.refreshChanges() }

    @objc func stopScan(_ sender: Any?) {
        finishesStoppedScan = false
        session?.stop()
        updateStatus()
    }

    @objc func toggleLiveUpdates(_ sender: Any?) {
        Settings.liveUpdates.toggle()  // Every window hears of it; see `liveUpdatesChanged`.
    }

    func showLiveUpdatesState() {
        let isOn = Settings.liveUpdates
        liveButton.state = isOn ? .on : .off
        liveButton.contentTintColor = isOn ? .controlAccentColor : nil
        liveButton.toolTip = isOn
            ? L("Changes are shown automatically. Click to turn this off.")
            : L("Click to show changes automatically.")
    }

    @objc func liveUpdatesChanged() {
        showLiveUpdatesState()
        finishesStoppedScan = Settings.liveUpdates && session?.isIncomplete ?? false
        // Catch up right away instead of waiting like between later refreshes.
        if !refreshLive() { scheduleLiveRefresh() }
    }

    private func canRefreshLive(_ session: ScanSession) -> Bool {
        !session.isBusy && !session.isAnalyzing && !session.isCheckingHistory
            && !isChangingFiles && window?.attachedSheet == nil
    }

    private var needsLiveRefresh: Bool {
        guard Settings.liveUpdates, let session else { return false }
        return session.changedFolderCount > 0 || finishesStoppedScan
    }

    /// Returns false if there is nothing to do, or something else is going on.
    private func refreshLive() -> Bool {
        guard needsLiveRefresh, let session, canRefreshLive(session) else { return false }
        // Unless asked to finish it, a scan that the user stopped stays stopped; what it did read
        // is kept current.
        session.refreshChanges(resumingStoppedScan: finishesStoppedScan)
        finishesStoppedScan = false
        return true
    }

    private func scheduleLiveRefresh() {
        guard needsLiveRefresh, !isLiveRefreshScheduled else { return }
        isLiveRefreshScheduled = true
        // Busy folders change constantly, so leave some time between refreshes.
        let delay = max(2, 5 - Date().timeIntervalSince(lastFinish))
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
            guard let self else { return }
            self.isLiveRefreshScheduled = false
            if !self.refreshLive() { self.scheduleLiveRefresh() }
        }
    }

    @objc func exclusionsChanged() {
        session?.setExclusions(Exclusions(Settings.exclusions))
    }

    // MARK: - Metric, filter and focus

    @objc func metricChanged(_ sender: NSSegmentedControl) {
        setMetric(sender.selectedSegment == 0 ? .allocated : .logical)
    }

    @objc func showAllocatedSize(_ sender: Any?) { setMetric(.allocated) }
    @objc func showLogicalSize(_ sender: Any?) { setMetric(.logical) }

    private func setMetric(_ metric: SizeMetric) {
        metricControl.selectedSegment = metric == .allocated ? 0 : 1
        tree.setMetric(metric)
        updateTreemap()
        treeChanged()
    }

    @objc func filterChanged() {
        criteria.category = (typePopup.selectedItem?.representedObject as? String).flatMap(FileCategory.init)
        criteria.minimumSize = (sizePopup.selectedItem?.representedObject as? NSNumber)?.int64Value ?? 0
        let months = (agePopup.selectedItem?.representedObject as? NSNumber)?.intValue
        criteria.modifiedBefore = months.flatMap { Calendar.current.date(byAdding: .month, value: -$0, to: Date()) }
        criteria.text = searchItem.searchField.stringValue.trimmingCharacters(in: .whitespaces)
        updateOverview()
    }

    func setCategory(_ category: FileCategory?) {
        let index = typePopup.itemArray.firstIndex { $0.representedObject as? String == category?.rawValue }
        typePopup.selectItem(at: index ?? 0)
        filterChanged()
    }

    @objc func clearFilter(_ sender: Any?) {
        [typePopup, sizePopup, agePopup].forEach { $0.selectItem(at: 0) }
        searchItem.searchField.stringValue = ""
        filterChanged()
    }

    @objc func focusSearch(_ sender: Any?) { searchItem.beginSearchInteraction() }

    func focus(on folder: FileNode) {
        guard let session, folder.isDirectory, session.root.contains(folder), folder !== tree.root else { return }
        focusPath = folder.path
        tree.show(folder)
        updateTreemap()
        treeChanged()
    }

    @objc func focusOnParent(_ sender: Any?) {
        if let parent = tree.root?.parent { focus(on: parent) }
    }

    // MARK: - Path bar

    /// The folders from the scanned one down to an item.
    private func pathNodes() -> [FileNode] {
        guard let session, let node = activeSource.selectedNodes.first ?? tree.root,
              session.root.contains(node) else { return [] }
        return Array(sequence(first: node, next: \.parent)).reversed()
    }

    func selectionChanged() {
        let nodes = pathNodes()
        pathControl.pathItems = nodes.map { node in
            let item = NSPathControlItem()
            item.title = node.parent == nil ? FileManager.default.displayName(atPath: node.name) : node.name
            let icon = Icons.icon(for: node).copy() as? NSImage
            icon?.size = NSSize(width: 16, height: 16)
            item.image = icon
            return item
        }
        treemap.selection = activeSource.selectedNodes.first
        if QLPreviewPanelAccess.isVisible { QLPreviewPanelAccess.reload() }
    }

    @objc func pathClicked() {
        guard let clicked = pathControl.clickedPathItem,
              let index = pathControl.pathItems.firstIndex(of: clicked) else { return }
        let nodes = pathNodes()
        if nodes.indices.contains(index) { focus(on: nodes[index]) }
    }

    // MARK: - Lists

    @objc func modeChanged() { setMode(Mode(rawValue: modeControl.selectedSegment) ?? .tree) }

    @objc func selectMode(_ sender: NSMenuItem) { setMode(Mode(rawValue: sender.tag) ?? .tree) }

    func setMode(_ newMode: Mode) {
        mode = newMode
        modeControl.selectedSegment = newMode.rawValue
        tree.view.isHidden = newMode != .tree
        list.view.isHidden = newMode == .tree
        window?.makeFirstResponder(activeSource.outline)
        updateList()
        selectionChanged()
    }

    /// Shows an item in the tree, whatever is on screen now.
    func showInTree(_ node: FileNode) {
        guard let session, session.root.contains(node) else { return }
        if mode != .tree { setMode(.tree) }
        if let root = tree.root, !root.contains(node) { focus(on: session.root) }
        tree.reveal(node)
    }

    func updateList() {
        guard mode == .largest else { return }
        let root = session?.root, metric = tree.metric
        // Files that a rescan has dropped meanwhile stay out.
        let files = overview.largestFiles.filter { root?.contains($0) ?? false }
        list.show(files.map { ListRow(node: $0, size: Format.size($0.size(metric))) }, isScanning: session?.isBusy ?? false)
    }

    // MARK: - Export

    @objc func exportCSV(_ sender: Any?) { export(.csv, type: .commaSeparatedText) }
    @objc func exportJSON(_ sender: Any?) { export(.json, type: .json) }

    private func export(_ format: ExportFormat, type: UTType) {
        guard let window, let session, let folder = tree.root else { return }
        let panel = NSSavePanel()
        panel.allowedContentTypes = [type]
        panel.nameFieldStringValue = (folder.name as NSString).lastPathComponent + "." + format.rawValue
        panel.beginSheetModal(for: window) { response in
            guard response == .OK, let url = panel.url else { return }
            let started = session.analyze(.export, { _, _ in
                Result { try Exporter.export(folder, as: format, to: url) }
            }, completion: { result in
                guard case .failure(let error) = result else { return }
                self.showError(L("The export failed."), error.localizedDescription)
            })
            if !started {
                // The save panel is still closing, so wait before showing the next sheet.
                DispatchQueue.main.async { self.showError(L("The export failed."), L("Try again when the scan is done.")) }
            }
        }
    }
}

extension MainWindowController: NSSearchFieldDelegate {
    func controlTextDidChange(_ notification: Notification) {
        NSObject.cancelPreviousPerformRequests(withTarget: self, selector: #selector(filterChanged), object: nil)
        perform(#selector(filterChanged), with: nil, afterDelay: 0.3)
    }
}
