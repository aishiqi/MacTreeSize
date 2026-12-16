import AppKit

@MainActor
enum MainMenu {
    private typealias Window = MainWindowController

    static func make(recentFolders: NSMenuDelegate) -> NSMenu {
        let main = NSMenu()
        @discardableResult
        func add(_ title: String, _ items: [NSMenuItem]) -> NSMenu {
            let menu = NSMenu(title: title)
            items.forEach(menu.addItem)
            let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
            item.submenu = menu
            main.addItem(item)
            return menu
        }

        let recent = NSMenuItem(title: L("Open Recent"), action: nil, keyEquivalent: "")
        recent.submenu = NSMenu(title: L("Open Recent"))
        recent.submenu?.delegate = recentFolders  // Fills the menu each time it opens.
        let services = NSMenuItem(title: L("Services"), action: nil, keyEquivalent: "")
        services.submenu = NSMenu(title: L("Services"))
        NSApp.servicesMenu = services.submenu
        add("MacTreeSize", [
            item("About MacTreeSize", #selector(NSApplication.orderFrontStandardAboutPanel(_:))),
            .separator(),
            item("Settings…", #selector(AppDelegate.showSettings(_:)), ","),
            item("Full Disk Access Settings…", #selector(AppDelegate.openFullDiskAccessSettings(_:))),
            .separator(),
            services,
            .separator(),
            item("Hide MacTreeSize", #selector(NSApplication.hide(_:)), "h"),
            item("Hide Others", #selector(NSApplication.hideOtherApplications(_:)), "h", [.command, .option]),
            item("Show All", #selector(NSApplication.unhideAllApplications(_:))),
            .separator(),
            item("Quit MacTreeSize", #selector(NSApplication.terminate(_:)), "q"),
        ])
        add(L("File"), [
            item("New Window", #selector(AppDelegate.newWindow(_:)), "n"),
            item("New Tab", #selector(AppDelegate.newTab(_:) as (AppDelegate) -> (Any?) -> Void), "t"),
            item("Open Folder…", #selector(Window.openFolder(_:)), "o"),
            recent,
            item("Close", #selector(NSWindow.performClose(_:)), "w"),
            .separator(),
            item("Export as CSV…", #selector(Window.exportCSV(_:))),
            item("Export as JSON…", #selector(Window.exportJSON(_:))),
        ])
        add(L("Edit"), [
            item("Undo", Selector(("undo:")), "z"),
            .separator(),
            item("Cut", #selector(NSText.cut(_:)), "x"),
            item("Copy", #selector(NSText.copy(_:)), "c"),
            item("Paste", #selector(NSText.paste(_:)), "v"),
            item("Select All", #selector(NSResponder.selectAll(_:)), "a"),
            .separator(),
            item("Find", #selector(Window.focusSearch(_:)), "f"),
            item("Clear Filter", #selector(Window.clearFilter(_:)), "f", [.command, .option]),
        ])
        add(L("Item"), itemCommands())
        add(L("Scan"), [
            item("Refresh Changes", #selector(Window.refreshChanges(_:)), "r"),
            item("Rescan Everything", #selector(Window.rescanAll(_:)), "r", [.command, .shift]),
            item("Stop", #selector(Window.stopScan(_:)), "."),
            .separator(),
            item("Update Automatically", #selector(Window.toggleLiveUpdates(_:))),
        ])
        let modes = Window.Mode.allCases.map { mode in
            let menuItem = NSMenuItem(title: mode.title, action: #selector(Window.selectMode(_:)),
                                      keyEquivalent: "\(mode.rawValue + 1)")
            menuItem.tag = mode.rawValue
            return menuItem
        }
        add(L("View"), modes + [
            .separator(),
            item("Size on Disk", #selector(Window.showAllocatedSize(_:))),
            item("File Size", #selector(Window.showLogicalSize(_:))),
            .separator(),
            item("Enclosing Folder", #selector(Window.focusOnParent(_:)), "\u{F700}"),
            .separator(),
            item("Show Map", #selector(Window.toggleTreemap(_:)), "m", [.command, .option]),
            item("Show Sidebar", #selector(Window.toggleInspector(_:)), "s", [.command, .option]),
        ])
        NSApp.windowsMenu = add(L("Window"), [
            item("Minimize", #selector(NSWindow.performMiniaturize(_:)), "m"),
            item("Zoom", #selector(NSWindow.performZoom(_:))),
        ])
        return main
    }

    /// The contents of File > Open Recent.
    static func recentItems(_ paths: [String]) -> [NSMenuItem] {
        let folders = paths.map { path in
            let menuItem = NSMenuItem(title: (path as NSString).abbreviatingWithTildeInPath,
                                      action: #selector(AppDelegate.openRecentFolder(_:)), keyEquivalent: "")
            menuItem.image = NSImage(systemSymbolName: "folder", accessibilityDescription: nil)
            menuItem.representedObject = path
            return menuItem
        }
        // Without an action the item is dimmed.
        let clear = paths.isEmpty ? nil : #selector(AppDelegate.clearRecentFolders(_:))
        let clearItem = NSMenuItem(title: L("Clear Menu"), action: clear, keyEquivalent: "")
        return folders + (paths.isEmpty ? [] : [.separator()]) + [clearItem]
    }

    /// Commands for the selected or right-clicked items, shared with the context menus.
    static func itemCommands() -> [NSMenuItem] {
        let backspace = "\u{8}"
        let trash = item("Move to Trash", #selector(Window.moveToTrash(_:)), backspace)
        // AppKit shows this in place of the item above while Option is held.
        let delete = item("Delete Immediately…", #selector(Window.deleteImmediately(_:)),
                          backspace, [.command, .option])
        delete.isAlternate = true
        return [
            item("Quick Look", #selector(Window.toggleQuickLook(_:)), "y"),
            item("Reveal in Finder", #selector(Window.revealInFinder(_:)), "r", [.command, .option]),
            item("Copy Path", #selector(Window.copyPath(_:)), "c", [.command, .option]),
            .separator(),
            item("Show in Tree", #selector(Window.showSelectionInTree(_:)), "l"),
            item("Focus on This Folder", #selector(Window.focusOnFolder(_:)), "\u{F701}"),
            item("Rescan This Folder", #selector(Window.rescanFolder(_:)), "r", [.command, .control]),
            item("Exclude This Folder", #selector(Window.excludeFolder(_:))),
            .separator(),
            trash,
            delete,
        ]
    }

    private static func item(_ title: String, _ action: Selector, _ key: String = "",
                             _ modifiers: NSEvent.ModifierFlags = .command) -> NSMenuItem {
        let item = NSMenuItem(title: L(title), action: action, keyEquivalent: key)
        item.keyEquivalentModifierMask = modifiers
        return item
    }
}
