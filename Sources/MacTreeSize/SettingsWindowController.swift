import AppKit
import TreeSizeCore

@MainActor
final class SettingsWindowController: NSWindowController, NSWindowDelegate {
    let languages = NSPopUpButton()
    /// Starts the app again. Returns false if that has to wait.
    var onRestart: (() -> Bool)?
    let tabs = SettingsTabs()
    private let savedScans = SavedScansView(store: .standard)
    private static let textWidth: CGFloat = 520
    private let exclusions = NSTextView()
    private let liveUpdates = NSButton(checkboxWithTitle: "", target: nil, action: nil)

    convenience init() {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 560, height: 560),
                              styleMask: [.titled, .closable], backing: .buffered, defer: false)
        self.init(window: window)
        window.isReleasedWhenClosed = false
        window.delegate = self

        for language in Language.allCases {
            languages.addItem(withTitle: language.title)
            languages.lastItem?.representedObject = language.rawValue
        }
        languages.target = self
        languages.action = #selector(chooseLanguage)
        let languageRow = NSStackView(views: [makeLabel(L("Language:")), languages])

        liveUpdates.title = L("Update automatically when files change")
        liveUpdates.target = self
        liveUpdates.action = #selector(toggleLiveUpdates)
        NotificationCenter.default.addObserver(self, selector: #selector(showLiveUpdates),
                                               name: Settings.liveUpdatesChanged, object: nil)
        exclusions.isRichText = false
        exclusions.isAutomaticTextReplacementEnabled = false
        exclusions.isAutomaticQuoteSubstitutionEnabled = false
        exclusions.isAutomaticDashSubstitutionEnabled = false
        exclusions.font = .monospacedSystemFont(ofSize: NSFont.systemFontSize, weight: .regular)
        exclusions.autoresizingMask = .width
        exclusions.frame = NSRect(x: 0, y: 0, width: 520, height: 100)
        let scroll = makeScrollView(for: exclusions)
        scroll.borderType = .bezelBorder
        let explanation = NSTextField(wrappingLabelWithString:
            L("One per line. A path such as ~/Movies excludes that folder; a name such as node_modules excludes every folder with that name."))
        explanation.textColor = .secondaryLabelColor
        let apply = NSButton(title: L("Apply and Rescan"), target: self, action: #selector(applyExclusions))
        let title = makeLabel(L("Excluded Folders"))
        title.font = .boldSystemFont(ofSize: NSFont.systemFontSize)
        let scansExplanation = NSTextField(wrappingLabelWithString:
            L("Saved scans let folders open at once. They contain file names and sizes, and stay on this Mac."))
        scansExplanation.textColor = .secondaryLabelColor

        scroll.heightAnchor.constraint(equalToConstant: 160).isActive = true
        tabs.tabStyle = .toolbar
        addTab(L("General"), symbol: "gearshape", [languageRow, liveUpdates, title, explanation, scroll, apply],
               fullWidth: scroll)
        addTab(L("Saved Scans"), symbol: "clock.arrow.circlepath", [scansExplanation, savedScans], fullWidth: savedScans)
        // The window takes its title and size from the tab that is shown.
        window.contentViewController = tabs
        window.toolbarStyle = .preference
        tabs.showTitle()
        window.setContentSize(tabs.tabViewItems[0].viewController!.preferredContentSize)
        window.center()
    }

    private func addTab(_ title: String, symbol: String, _ views: [NSView], fullWidth: NSView) {
        let stack = NSStackView(views: views)
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 10
        stack.edgeInsets = NSEdgeInsets(top: 20, left: 20, bottom: 20, right: 20)
        // Both tabs are equally wide, and long explanations wrap instead of widening the window.
        for view in views { view.widthAnchor.constraint(lessThanOrEqualToConstant: Self.textWidth).isActive = true }
        for case let label as NSTextField in views { label.preferredMaxLayoutWidth = Self.textWidth }
        fullWidth.widthAnchor.constraint(equalToConstant: Self.textWidth).isActive = true
        let page = NSViewController()
        page.title = title
        page.view = NSView()
        page.view.addFilling(stack)
        page.view.widthAnchor.constraint(equalToConstant: Self.textWidth + 40).isActive = true
        page.preferredContentSize = page.view.fittingSize
        let item = NSTabViewItem(viewController: page)
        item.label = title
        item.image = NSImage(systemSymbolName: symbol, accessibilityDescription: title)
        tabs.addTabViewItem(item)
    }

    override func showWindow(_ sender: Any?) {
        showLiveUpdates()
        showLanguage()
        exclusions.string = Settings.exclusions.joined(separator: "\n")
        super.showWindow(sender)
    }

    func showLanguage() {
        languages.selectItem(at: Language.allCases.firstIndex(of: Language.chosen()) ?? 0)
    }

    @objc private func chooseLanguage() {
        guard let window, let value = languages.selectedItem?.representedObject as? String,
              let language = Language(rawValue: value) else { return }
        Language.choose(language)
        guard language.translation() != Language.current else { return }
        let alert = NSAlert()
        alert.messageText = L("Restart MacTreeSize to change the language?")
        alert.informativeText = L("Folders that are open now will be opened again.")
        alert.addButton(withTitle: L("Restart Now"))
        alert.addButton(withTitle: L("Later"))
        alert.beginSheetModal(for: window) { [weak self] response in
            guard response == .alertFirstButtonReturn else { return }
            // Let this sheet go away first; the app does not quit while one is open.
            DispatchQueue.main.async { self?.restart() }
        }
    }

    private func restart() {
        guard let window, let onRestart, !onRestart() else { return }
        let alert = NSAlert()
        alert.messageText = L("MacTreeSize can’t restart right now.")
        alert.informativeText = L("Finish moving or deleting files and close any open dialogs first. The language changes the next time you open the app.")
        alert.beginSheetModal(for: window)
    }

    @objc private func showLiveUpdates() { liveUpdates.state = Settings.liveUpdates ? .on : .off }

    @objc private func toggleLiveUpdates() { Settings.liveUpdates = liveUpdates.state == .on }

    @objc private func applyExclusions() {
        Settings.exclusions = Exclusions(exclusions.string.components(separatedBy: .newlines)).entries
        NotificationCenter.default.post(name: Settings.exclusionsChanged, object: nil)
    }

    /// Scans may have been saved while another window was in front.
    func windowDidBecomeKey(_ notification: Notification) { savedScans.reload() }
}

/// Names the window after the tab that is shown, as settings windows do.
final class SettingsTabs: NSTabViewController {
    override func viewWillAppear() {
        super.viewWillAppear()
        showTitle()
    }

    override func tabView(_ tabView: NSTabView, didSelect tabViewItem: NSTabViewItem?) {
        super.tabView(tabView, didSelect: tabViewItem)
        showTitle()
    }

    func showTitle() {
        guard tabViewItems.indices.contains(selectedTabViewItemIndex) else { return }
        title = tabViewItems[selectedTabViewItemIndex].label
        view.window?.title = title ?? ""
    }
}
