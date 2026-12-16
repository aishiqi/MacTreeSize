import AppKit
import TreeSizeCore

/// Translates interface text; the English text is the key.
func L(_ key: String, _ arguments: CVarArg...) -> String {
    let format = NSLocalizedString(key, comment: "")
    return arguments.isEmpty ? format : String(format: format, locale: .current, arguments: arguments)
}

enum Format {
    private static let bytes: ByteCountFormatter = {
        let formatter = ByteCountFormatter()
        formatter.countStyle = .file
        return formatter
    }()
    private static let dateTime: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateStyle = .medium
        formatter.timeStyle = .short
        return formatter
    }()

    static func size(_ bytes: Int64) -> String { self.bytes.string(fromByteCount: bytes) }

    static func difference(_ bytes: Int64) -> String { (bytes < 0 ? "−" : "+") + size(abs(bytes)) }

    static func date(_ date: Date) -> String { date == .distantPast ? "" : dateTime.string(from: date) }
}

/// Preferences and the list of recent folders.
enum Settings {
    static let exclusionsChanged = Notification.Name("ExclusionsChanged")
    static let recentFoldersChanged = Notification.Name("RecentFoldersChanged")
    static let liveUpdatesChanged = Notification.Name("LiveUpdatesChanged")
    private static let defaults = UserDefaults.standard

    static var exclusions: [String] {
        get { defaults.stringArray(forKey: "exclusions") ?? [] }
        set { defaults.set(newValue, forKey: "exclusions") }
    }

    static var liveUpdates: Bool {
        get { defaults.bool(forKey: "liveUpdates") }
        set {
            defaults.set(newValue, forKey: "liveUpdates")
            NotificationCenter.default.post(name: liveUpdatesChanged, object: nil)
        }
    }

    static var showsTreemap: Bool {
        get { defaults.object(forKey: "showsTreemap") as? Bool ?? true }
        set { defaults.set(newValue, forKey: "showsTreemap") }
    }

    static var showsInspector: Bool {
        get { defaults.object(forKey: "showsInspector") as? Bool ?? true }
        set { defaults.set(newValue, forKey: "showsInspector") }
    }

    static var recentFolders: [String] { defaults.stringArray(forKey: "recentFolders") ?? [] }

    static func addRecentFolder(_ path: String) {
        defaults.set(Array(([path] + recentFolders.filter { $0 != path }).prefix(8)), forKey: "recentFolders")
        NotificationCenter.default.post(name: recentFoldersChanged, object: nil)
    }

    static func clearRecentFolders() {
        defaults.removeObject(forKey: "recentFolders")
        NotificationCenter.default.post(name: recentFoldersChanged, object: nil)
    }
}

extension FileCategory {
    var title: String {
        switch self {
        case .video: L("Videos")
        case .image: L("Images")
        case .audio: L("Audio")
        case .document: L("Documents")
        case .archive: L("Archives and disk images")
        case .code: L("Source code")
        case .app: L("Programs and libraries")
        case .other: L("Other")
        }
    }

    var color: NSColor {
        switch self {
        case .video: .systemPurple
        case .image: .systemTeal
        case .audio: .systemPink
        case .document: .systemBlue
        case .archive: .systemOrange
        case .code: .systemGreen
        case .app: .systemIndigo
        case .other: .systemGray
        }
    }
}

/// An outline view with Finder's keys: space for Quick Look, and the right arrow to open a
/// folder and then step into it.
final class ItemOutlineView: NSOutlineView {
    var onSpace: (() -> Void)?

    override func keyDown(with event: NSEvent) {
        if event.charactersIgnoringModifiers == " ", let onSpace {
            onSpace()
        } else if event.specialKey == .rightArrow,
                  event.modifierFlags.isDisjoint(with: [.command, .option, .control, .shift]),
                  openOrEnterSelectedRow() {
            return
        } else {
            super.keyDown(with: event)
        }
    }

    /// Expands the selected row or, if it is open already, selects its first child.
    /// Returns false if there is nothing to expand or enter.
    private func openOrEnterSelectedRow() -> Bool {
        guard selectedRowIndexes.count == 1, let item = item(atRow: selectedRow), isExpandable(item) else { return false }
        guard isItemExpanded(item) else {
            expandItem(item)
            return true
        }
        let child = selectedRow + 1
        guard child < numberOfRows, level(forRow: child) > level(forRow: selectedRow) else { return false }
        selectRowIndexes([child], byExtendingSelection: false)
        scrollRowToVisible(child)
        return true
    }
}

/// A view listing files, on whose selection or clicked row commands can act.
@MainActor
protocol ItemSource: AnyObject {
    var outline: ItemOutlineView { get }
    func nodes(at rows: IndexSet) -> [FileNode]
}

extension ItemSource {
    var selectedNodes: [FileNode] { nodes(at: outline.selectedRowIndexes) }

    /// Like Finder: right-clicking inside the selection acts on all of it.
    var clickedNodes: [FileNode] {
        let row = outline.clickedRow
        guard row >= 0 else { return [] }
        let selection = outline.selectedRowIndexes
        return nodes(at: selection.contains(row) ? selection : [row])
    }
}

extension NSView {
    func addFilling(_ view: NSView) {
        view.translatesAutoresizingMaskIntoConstraints = false
        addSubview(view)
        NSLayoutConstraint.activate([
            view.topAnchor.constraint(equalTo: topAnchor),
            view.bottomAnchor.constraint(equalTo: bottomAnchor),
            view.leadingAnchor.constraint(equalTo: leadingAnchor),
            view.trailingAnchor.constraint(equalTo: trailingAnchor),
        ])
    }
}

func makeLabel(_ text: String = "", small: Bool = false, secondary: Bool = false) -> NSTextField {
    let label = NSTextField(labelWithString: text)
    label.lineBreakMode = .byTruncatingMiddle
    label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
    if small { label.font = .monospacedDigitSystemFont(ofSize: NSFont.smallSystemFontSize, weight: .regular) }
    if secondary { label.textColor = .secondaryLabelColor }
    return label
}

func makeScrollView(for document: NSView) -> NSScrollView {
    let scroll = NSScrollView()
    scroll.documentView = document
    scroll.hasVerticalScroller = true
    scroll.hasHorizontalScroller = true
    scroll.autohidesScrollers = true
    return scroll
}
