import AppKit
import Quartz
import TreeSizeCore

/// One window: a scanned folder with its tree, lists, map and sidebar.
/// Scanning is in `MainWindowController+Scanning`, commands on files in `…+Items`.
@MainActor
final class MainWindowController: NSWindowController, NSWindowDelegate {
    enum Mode: Int, CaseIterable {
        case tree, largest

        var title: String {
            switch self {
            case .tree: L("Tree")
            case .largest: L("Largest Files")
            }
        }
    }

    // Views
    let tree = TreeViewController()
    let list = ListViewController()
    let treemap = TreemapView()
    let inspector = InspectorViewController()
    let start = StartViewController()
    let browser = NSView()
    let pathControl = NSPathControl()
    let statusLabel = makeLabel(small: true, secondary: true)
    let spinner = NSProgressIndicator()
    let outerSplit = NSSplitView()
    let innerSplit = NSSplitView()
    let modeControl = NSSegmentedControl(labels: Mode.allCases.map(\.title), trackingMode: .selectOne,
                                         target: nil, action: nil)
    let metricControl = NSSegmentedControl(labels: [L("On Disk"), L("File Size")], trackingMode: .selectOne,
                                           target: nil, action: nil)
    let typePopup = NSPopUpButton()
    let sizePopup = NSPopUpButton()
    let agePopup = NSPopUpButton()
    /// Stays pressed while automatic updates are on.
    let liveButton = NSButton()
    let searchItem = NSSearchToolbarItem(itemIdentifier: .init("search"))
    let treeMenu = NSMenu(), listMenu = NSMenu(), treemapMenu = NSMenu()

    // Scan
    var session: ScanSession?
    var mode = Mode.tree
    var opening = 0
    var isOpening = false
    var lastReload = Date.distantPast
    var lastSave = Date.distantPast
    var lastFinish = Date.distantPast
    var isLiveRefreshScheduled = false
    /// The next automatic refresh also finishes a scan that was stopped.
    var finishesStoppedScan = false
    /// Paths of folders that were open before a rescan and have not been found again yet.
    var foldersToExpand: [String] = []
    /// Path of the folder shown as the top of the tree.
    var focusPath = ""

    // Derived from the scan
    var criteria = FilterCriteria()
    var appliedCriteria = FilterCriteria()
    var overview = Overview()

    // Items
    var contextNodes: [FileNode] = []
    /// File operations under way; several can overlap.
    var fileOperations = 0
    var isChangingFiles: Bool { fileOperations > 0 }
    /// Items that are on their way out, so that they are not removed twice.
    var itemsBeingRemoved: [FileNode] = []
    /// Moves a file to the Trash and returns where it went. Tests replace this.
    var trashItem: @Sendable (URL) throws -> URL? = { url in
        var inTrash: NSURL?
        try FileManager.default.trashItem(at: url, resultingItemURL: &inTrash)
        return inTrash as URL?
    }

    var onClose: (() -> Void)?

    convenience init() {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1240, height: 760),
                              styleMask: [.titled, .closable, .miniaturizable, .resizable],
                              backing: .buffered, defer: false)
        self.init(window: window)
        window.title = "MacTreeSize"
        window.isReleasedWhenClosed = false
        window.contentMinSize = NSSize(width: 860, height: 420)
        window.tabbingIdentifier = "Main"
        window.delegate = self
        window.center()
        // Renamed when the columns became wider, so that older, narrower windows are not restored.
        window.setFrameAutosaveName("Main 2")
        buildContent(in: window)
        buildToolbar(in: window)
        connectViews()
        updateStatus()
        NotificationCenter.default.addObserver(self, selector: #selector(exclusionsChanged),
                                               name: Settings.exclusionsChanged, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(liveUpdatesChanged),
                                               name: Settings.liveUpdatesChanged, object: nil)
    }

    func windowWillClose(_ notification: Notification) {
        opening += 1  // Drops a saved scan that is still loading.
        closeSession()
        onClose?()
    }

    @objc override func newWindowForTab(_ sender: Any?) {
        (NSApp.delegate as? AppDelegate)?.newTab(nextTo: window)
    }

    // MARK: - Layout

    private func buildContent(in window: NSWindow) {
        let filterBar = makeFilterBar()
        let treeArea = NSView()
        treeArea.addFilling(tree.view)
        treeArea.addFilling(list.view)
        list.view.isHidden = true

        innerSplit.isVertical = false
        innerSplit.dividerStyle = .thin
        innerSplit.addArrangedSubview(treeArea)
        innerSplit.addArrangedSubview(treemap)
        innerSplit.setHoldingPriority(.defaultLow, forSubviewAt: 0)
        innerSplit.setHoldingPriority(.init(260), forSubviewAt: 1)
        outerSplit.isVertical = true
        outerSplit.dividerStyle = .thin
        outerSplit.addArrangedSubview(innerSplit)
        outerSplit.addArrangedSubview(inspector.view)
        outerSplit.setHoldingPriority(.defaultLow, forSubviewAt: 0)
        outerSplit.setHoldingPriority(.init(260), forSubviewAt: 1)
        treemap.isHidden = !Settings.showsTreemap
        inspector.view.isHidden = !Settings.showsInspector

        pathControl.pathStyle = .standard
        pathControl.target = self
        pathControl.action = #selector(pathClicked)
        pathControl.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        spinner.style = .spinning
        spinner.controlSize = .small
        spinner.isDisplayedWhenStopped = false
        let separator = NSBox()
        separator.boxType = .separator

        for view in [filterBar, outerSplit, separator, pathControl, statusLabel, spinner] as [NSView] {
            view.translatesAutoresizingMaskIntoConstraints = false
            browser.addSubview(view)
        }
        NSLayoutConstraint.activate([
            filterBar.topAnchor.constraint(equalTo: browser.safeAreaLayoutGuide.topAnchor),
            filterBar.leadingAnchor.constraint(equalTo: browser.leadingAnchor),
            filterBar.trailingAnchor.constraint(equalTo: browser.trailingAnchor),
            filterBar.heightAnchor.constraint(equalToConstant: 38),
            outerSplit.topAnchor.constraint(equalTo: filterBar.bottomAnchor),
            outerSplit.leadingAnchor.constraint(equalTo: browser.leadingAnchor),
            outerSplit.trailingAnchor.constraint(equalTo: browser.trailingAnchor),
            separator.topAnchor.constraint(equalTo: outerSplit.bottomAnchor),
            separator.leadingAnchor.constraint(equalTo: browser.leadingAnchor),
            separator.trailingAnchor.constraint(equalTo: browser.trailingAnchor),
            pathControl.topAnchor.constraint(equalTo: separator.bottomAnchor, constant: 3),
            pathControl.leadingAnchor.constraint(equalTo: browser.leadingAnchor, constant: 8),
            pathControl.trailingAnchor.constraint(equalTo: browser.trailingAnchor, constant: -8),
            statusLabel.topAnchor.constraint(equalTo: pathControl.bottomAnchor, constant: 3),
            statusLabel.leadingAnchor.constraint(equalTo: browser.leadingAnchor, constant: 12),
            statusLabel.trailingAnchor.constraint(lessThanOrEqualTo: spinner.leadingAnchor, constant: -8),
            statusLabel.bottomAnchor.constraint(equalTo: browser.bottomAnchor, constant: -7),
            spinner.trailingAnchor.constraint(equalTo: browser.trailingAnchor, constant: -12),
            spinner.centerYAnchor.constraint(equalTo: statusLabel.centerYAnchor),
            treeArea.heightAnchor.constraint(greaterThanOrEqualToConstant: 120),
            treemap.heightAnchor.constraint(greaterThanOrEqualToConstant: 80),
            innerSplit.widthAnchor.constraint(greaterThanOrEqualToConstant: 420),
            inspector.view.widthAnchor.constraint(greaterThanOrEqualToConstant: 220),
        ])

        let content = DropView()
        content.onDrop = { [weak self] in self?.open($0) }
        content.addFilling(browser)
        content.addFilling(start.view)
        browser.isHidden = true
        window.contentView = content
        content.layoutSubtreeIfNeeded()
        outerSplit.setPosition(content.bounds.width - 250, ofDividerAt: 0)
        innerSplit.setPosition(max(200, innerSplit.bounds.height - 220), ofDividerAt: 0)
    }

    private func makeFilterBar() -> NSView {
        modeControl.selectedSegment = 0
        modeControl.target = self
        modeControl.action = #selector(modeChanged)

        typePopup.addItem(withTitle: L("All Types"))
        for category in FileCategory.allCases {
            typePopup.addItem(withTitle: category.title)
            typePopup.lastItem?.representedObject = category.rawValue
        }
        sizePopup.addItem(withTitle: L("Any Size"))
        for size: Int64 in [1_000_000, 10_000_000, 100_000_000, 1_000_000_000] {
            sizePopup.addItem(withTitle: L("Over %@", Format.size(size)))
            sizePopup.lastItem?.representedObject = NSNumber(value: size)
        }
        agePopup.addItem(withTitle: L("Any Age"))
        for (months, title) in [(1, L("Older than 1 month")), (6, L("Older than 6 months")),
                                (12, L("Older than 1 year")), (24, L("Older than 2 years"))] {
            agePopup.addItem(withTitle: title)
            agePopup.lastItem?.representedObject = NSNumber(value: months)
        }
        agePopup.toolTip = L("Judged by when a file was last modified")
        for popup in [typePopup, sizePopup, agePopup] {
            popup.target = self
            popup.action = #selector(filterChanged)
        }
        let bar = NSStackView(views: [modeControl, NSView(), typePopup, sizePopup, agePopup])
        bar.edgeInsets = NSEdgeInsets(top: 5, left: 12, bottom: 5, right: 12)
        return bar
    }

    private func buildToolbar(in window: NSWindow) {
        metricControl.selectedSegment = 0
        metricControl.target = self
        metricControl.action = #selector(metricChanged)
        searchItem.searchField.delegate = self
        searchItem.searchField.placeholderString = L("Filter by name")
        let toolbar = NSToolbar(identifier: "Main")
        toolbar.delegate = self
        toolbar.displayMode = .iconOnly
        window.toolbar = toolbar
        window.toolbarStyle = .unified
    }

    private func connectViews() {
        start.onOpen = { [weak self] in self?.open($0) }
        start.onChooseFolder = { [weak self] in self?.openFolder(nil) }
        tree.onSelectionChange = { [weak self] in self?.selectionChanged() }
        list.onSelectionChange = { [weak self] in self?.selectionChanged() }
        for (source, menu) in [(tree as ItemSource, treeMenu), (list as ItemSource, listMenu)] {
            source.outline.menu = menu
            source.outline.onSpace = { [weak self] in self?.toggleQuickLook(nil) }
            menu.delegate = self
        }
        treemapMenu.delegate = self
        treemap.onSelect = { [weak self] in self?.showInTree($0) }
        treemap.onOpen = { [weak self] in self?.focus(on: $0) }
        treemap.menuProvider = { [weak self] node in
            self?.contextNodes = [node]
            return self?.treemapMenu
        }
        inspector.onSelectCategory = { [weak self] in self?.setCategory($0) }
    }

    @objc func toggleTreemap(_ sender: Any?) {
        // The setting is for new windows; it may have been changed from another one since.
        treemap.isHidden.toggle()
        Settings.showsTreemap = !treemap.isHidden
        updateTreemap()
    }

    @objc func toggleInspector(_ sender: Any?) {
        inspector.view.isHidden.toggle()
        Settings.showsInspector = !inspector.view.isHidden
    }

    // MARK: - Quick Look (called through the responder chain)

    override func acceptsPreviewPanelControl(_ panel: QLPreviewPanel!) -> Bool { true }

    override func beginPreviewPanelControl(_ panel: QLPreviewPanel!) {
        panel.dataSource = self
        panel.delegate = self
    }

    override func endPreviewPanelControl(_ panel: QLPreviewPanel!) {
        panel.dataSource = nil
        panel.delegate = nil
    }
}

extension MainWindowController: NSToolbarDelegate {
    private static let buttons: [(id: String, label: String, symbol: String, action: Selector)] = [
        ("open", "Open Folder", "folder", #selector(openFolder(_:))),
        ("live", "Update Automatically", "arrow.triangle.2.circlepath", #selector(toggleLiveUpdates(_:))),
        ("rescan", "Rescan Everything", "arrow.clockwise", #selector(rescanAll(_:))),
        ("stop", "Stop", "stop.fill", #selector(stopScan(_:))),
        ("treemap", "Show or Hide Map", "square.grid.3x1.below.line.grid.1x2", #selector(toggleTreemap(_:))),
        ("inspector", "Show or Hide Sidebar", "sidebar.right", #selector(toggleInspector(_:))),
    ]
    private static let metricID = NSToolbarItem.Identifier("metric")

    func toolbarDefaultItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        [Self.metricID, .flexibleSpace] + Self.buttons.map { .init($0.id) } + [searchItem.itemIdentifier]
    }

    func toolbarAllowedItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        toolbarDefaultItemIdentifiers(toolbar)
    }

    func toolbar(_ toolbar: NSToolbar, itemForItemIdentifier id: NSToolbarItem.Identifier,
                 willBeInsertedIntoToolbar flag: Bool) -> NSToolbarItem? {
        if id == searchItem.itemIdentifier { return searchItem }
        let item = NSToolbarItem(itemIdentifier: id)
        if id == Self.metricID {
            item.label = L("Size Shown")
            item.toolTip = L("Show the space used on disk, or the length of the files")
            item.view = metricControl
            return item
        }
        guard let button = Self.buttons.first(where: { $0.id == id.rawValue }) else { return nil }
        item.label = L(button.label)
        item.toolTip = L(button.label)
        item.image = NSImage(systemSymbolName: button.symbol, accessibilityDescription: L(button.label))
        if button.id == "live" {
            liveButton.setButtonType(.pushOnPushOff)
            liveButton.bezelStyle = .texturedRounded
            liveButton.image = item.image
            liveButton.imagePosition = .imageOnly
            liveButton.target = self
            liveButton.action = button.action
            liveButton.setAccessibilityLabel(item.label)
            item.view = liveButton
            showLiveUpdatesState()
            return item
        }
        item.isBordered = true
        item.target = self
        item.action = button.action
        return item
    }
}

/// Window content that accepts a dropped folder.
private final class DropView: NSView {
    var onDrop: ((URL) -> Void)?

    override init(frame: NSRect) {
        super.init(frame: frame)
        registerForDraggedTypes([.fileURL])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    private func folder(in info: NSDraggingInfo) -> URL? {
        // Rows dragged out of our own lists are not meant to be opened.
        guard info.draggingSource == nil else { return nil }
        let urls = info.draggingPasteboard.readObjects(
            forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL]
        return urls?.first(where: \.hasDirectoryPath)
    }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        folder(in: sender) == nil ? [] : .generic
    }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        guard let url = folder(in: sender) else { return false }
        onDrop?(url)
        return true
    }
}
