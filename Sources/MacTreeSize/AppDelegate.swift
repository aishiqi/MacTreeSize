import AppKit

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private var windows: [MainWindowController] = []
    private lazy var settings: SettingsWindowController = {
        let settings = SettingsWindowController()
        settings.onRestart = { [weak self] in self?.restart() ?? false }
        return settings
    }()

    func applicationWillFinishLaunching(_ notification: Notification) {
        NSApp.mainMenu = MainMenu.make(recentFolders: self)
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.servicesProvider = self
        if windows.isEmpty { makeWindow().showWindow(nil) }
        NSApp.activate(ignoringOtherApps: true)
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }

    /// Opens a new copy of the app with the same folders, then quits this one.
    private func restart() -> Bool {
        guard !windows.contains(where: { $0.isChangingFiles || $0.window?.attachedSheet != nil }) else { return false }
        let folders = windows.compactMap { $0.window?.representedURL }
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.createsNewApplicationInstance = true
        let finish: @Sendable (NSRunningApplication?, Error?) -> Void = { app, error in
            DispatchQueue.main.async {
                if app != nil {
                    NSApp.terminate(nil)
                } else if let error {
                    NSAlert(error: error).runModal()
                }
            }
        }
        let app = Bundle.main.bundleURL
        if folders.isEmpty {
            NSWorkspace.shared.openApplication(at: app, configuration: configuration, completionHandler: finish)
        } else {
            NSWorkspace.shared.open(folders, withApplicationAt: app, configuration: configuration,
                                    completionHandler: finish)
        }
        return true
    }

    // MARK: - Windows

    private func makeWindow() -> MainWindowController {
        let controller = MainWindowController()
        if let last = windows.last?.window, let window = controller.window {
            window.setFrameOrigin(NSPoint(x: last.frame.minX + 24, y: last.frame.minY - 24))
        }
        windows.append(controller)
        controller.onClose = { [weak self, weak controller] in
            // Let the window finish closing before its controller goes away.
            DispatchQueue.main.async { self?.windows.removeAll { $0 === controller } }
        }
        return controller
    }

    @objc func newWindow(_ sender: Any?) {
        let controller = makeWindow()
        controller.window?.tabbingMode = .disallowed
        controller.showWindow(nil)
        controller.window?.tabbingMode = .automatic
    }

    @objc func newTab(_ sender: Any?) {
        newTab(nextTo: windows.first { $0.window?.isMainWindow ?? false }?.window)
    }

    func newTab(nextTo window: NSWindow?) {
        let controller = makeWindow()
        if let window, let tab = controller.window { window.addTabbedWindow(tab, ordered: .above) }
        controller.showWindow(nil)
    }

    private func openInWindow(_ url: URL) {
        let controller = windows.first { $0.isEmpty } ?? makeWindow()
        controller.showWindow(nil)
        controller.open(url)
    }

    // MARK: - Folders from elsewhere

    /// Folders dropped on the Dock icon or opened with `open -a MacTreeSize <folder>`.
    func application(_ application: NSApplication, open urls: [URL]) {
        urls.filter(\.hasDirectoryPath).forEach(openInWindow)
    }

    /// The "Scan with MacTreeSize" service in Finder's context menu; see NSServices in Info.plist.
    @objc func scanFolder(_ pasteboard: NSPasteboard, userData: String,
                          error: AutoreleasingUnsafeMutablePointer<NSString>) {
        let urls = pasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL]
        let folders = (urls ?? []).filter(\.hasDirectoryPath)
        if folders.isEmpty { error.pointee = L("Select a folder first.") as NSString }
        folders.forEach(openInWindow)
        NSApp.activate(ignoringOtherApps: true)
    }

    // MARK: - Menu commands

    /// Opens in the front window, like Open Folder.
    @objc func openRecentFolder(_ sender: NSMenuItem) {
        guard let path = sender.representedObject as? String else { return }
        let url = URL(fileURLWithPath: path, isDirectory: true)
        if let front = windows.first(where: { $0.window?.isMainWindow ?? false }) {
            front.open(url)
        } else {
            openInWindow(url)
        }
    }

    @objc func clearRecentFolders(_ sender: Any?) { Settings.clearRecentFolders() }

    @objc func showSettings(_ sender: Any?) { settings.showWindow(nil) }

    @objc func openFullDiskAccessSettings(_ sender: Any?) {
        let address = "x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles"
        NSWorkspace.shared.open(URL(string: address)!)
    }
}

extension AppDelegate: NSMenuDelegate {
    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        MainMenu.recentItems(Settings.recentFolders).forEach(menu.addItem)
    }
}
