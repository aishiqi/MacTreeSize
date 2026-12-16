import AppKit

/// Shown before a folder is open: drives with their free space, and recent folders.
@MainActor
final class StartViewController: NSViewController {
    var onOpen: ((URL) -> Void)?
    var onChooseFolder: (() -> Void)?

    private let drives = NSStackView()
    private let recents = NSStackView()

    override func loadView() {
        let choose = NSButton(title: L("Open Folder…"), target: self, action: #selector(chooseFolder))
        choose.controlSize = .large
        choose.keyEquivalent = "\r"
        let stack = NSStackView(views: [heading(L("Drives")), drives, heading(L("Recent Folders")), recents, choose,
                                        makeLabel(L("You can also drop a folder here."), secondary: true)])
        for part in [stack, drives, recents] {
            part.orientation = .vertical
            part.alignment = .leading
        }
        stack.spacing = 14
        drives.spacing = 12
        recents.spacing = 4
        stack.translatesAutoresizingMaskIntoConstraints = false
        view = NSView()
        view.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            stack.centerYAnchor.constraint(equalTo: view.centerYAnchor),
            stack.widthAnchor.constraint(equalToConstant: 480),
            stack.topAnchor.constraint(greaterThanOrEqualTo: view.topAnchor, constant: 12),
        ])
        NSWorkspace.shared.notificationCenter.addObserver(
            self, selector: #selector(refresh), name: NSWorkspace.didMountNotification, object: nil)
        NSWorkspace.shared.notificationCenter.addObserver(
            self, selector: #selector(refresh), name: NSWorkspace.didUnmountNotification, object: nil)
        NotificationCenter.default.addObserver(
            self, selector: #selector(refresh), name: Settings.recentFoldersChanged, object: nil)
        refresh()
    }

    override func viewWillAppear() {
        super.viewWillAppear()
        refresh()
    }

    private func heading(_ text: String) -> NSTextField {
        let label = makeLabel(text)
        label.font = .boldSystemFont(ofSize: 15)
        return label
    }

    @objc private func refresh() {
        replace(drives, with: driveURLs().compactMap(driveRow))
        let folders = Settings.recentFolders.map { path -> NSView in
            let button = NSButton(title: (path as NSString).abbreviatingWithTildeInPath, target: self,
                                  action: #selector(openItem(_:)))
            button.isBordered = false
            button.image = NSImage(systemSymbolName: "folder", accessibilityDescription: nil)
            button.imagePosition = .imageLeading
            button.lineBreakMode = .byTruncatingMiddle
            button.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            button.identifier = .init(path)
            return button
        }
        replace(recents, with: folders.isEmpty ? [makeLabel(L("None yet"), secondary: true)] : folders)
    }

    private func replace(_ stack: NSStackView, with views: [NSView]) {
        stack.arrangedSubviews.forEach { $0.removeFromSuperview() }
        views.forEach(stack.addArrangedSubview)
    }

    private func driveURLs() -> [URL] {
        FileManager.default.mountedVolumeURLs(includingResourceValuesForKeys: nil,
                                              options: .skipHiddenVolumes) ?? []
    }

    private func driveRow(_ url: URL) -> NSView? {
        let keys: Set<URLResourceKey> = [.volumeLocalizedNameKey, .volumeTotalCapacityKey,
                                         .volumeAvailableCapacityKey, .volumeAvailableCapacityForImportantUsageKey]
        guard let values = try? url.resourceValues(forKeys: keys),
              let total = values.volumeTotalCapacity, total > 0 else { return nil }
        // The first figure includes space macOS can clear by itself, but is zero on some drives.
        let important = values.volumeAvailableCapacityForImportantUsage ?? 0
        let free = important > 0 ? important : Int64(values.volumeAvailableCapacity ?? 0)

        let icon = NSImageView(image: NSWorkspace.shared.icon(forFile: url.path))
        let bar = NSProgressIndicator()
        bar.isIndeterminate = false
        bar.style = .bar
        bar.maxValue = Double(total)
        bar.doubleValue = Double(Int64(total) - free)
        let text = NSStackView(views: [
            makeLabel(values.volumeLocalizedName ?? url.lastPathComponent), bar,
            makeLabel(L("%@ free of %@", Format.size(free), Format.size(Int64(total))), small: true, secondary: true),
        ])
        text.orientation = .vertical
        text.alignment = .leading
        text.spacing = 2
        let scan = NSButton(title: L("Scan"), target: self, action: #selector(openItem(_:)))
        scan.identifier = .init(url.path)
        let row = NSStackView(views: [icon, text, scan])
        row.spacing = 12
        NSLayoutConstraint.activate([
            icon.widthAnchor.constraint(equalToConstant: 40),
            icon.heightAnchor.constraint(equalToConstant: 40),
            bar.widthAnchor.constraint(equalToConstant: 320),
        ])
        return row
    }

    @objc private func chooseFolder() { onChooseFolder?() }

    @objc private func openItem(_ sender: NSButton) {
        if let path = sender.identifier?.rawValue { onOpen?(URL(fileURLWithPath: path, isDirectory: true)) }
    }
}
