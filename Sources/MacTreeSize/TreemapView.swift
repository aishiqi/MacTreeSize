import AppKit
import TreeSizeCore

/// Draws a folder as nested rectangles whose area is proportional to size.
@MainActor
final class TreemapView: NSView {
    private struct Tile {
        let node: FileNode
        let rect: NSRect
        let isFolder: Bool
        let showsTitle: Bool
    }

    var onSelect: ((FileNode) -> Void)?
    var onOpen: ((FileNode) -> Void)?
    var menuProvider: ((FileNode) -> NSMenu?)?

    private var root: FileNode?
    private var size: (FileNode) -> Int64 = { $0.allocatedSize }
    private var children: (FileNode) -> [FileNode] = { $0.children }
    private var tiles: [Tile] = []
    /// Tiles are worked out when they are needed for drawing. Only then are the final size and
    /// contents known, whatever order they arrive in while a window is opening.
    private var needsTiles = true
    private let titleHeight: CGFloat = 15
    /// Smaller pieces are not worth drawing.
    private let minimumArea = 12.0

    /// Shown in place of an empty map, so that it does not look broken.
    var message = "" {
        didSet { if message != oldValue { needsDisplay = true } }
    }

    var selection: FileNode? {
        didSet { if selection !== oldValue { needsDisplay = true } }
    }

    override var isFlipped: Bool { true }

    func show(_ root: FileNode?, size: @escaping (FileNode) -> Int64, children: @escaping (FileNode) -> [FileNode]) {
        self.root = root
        self.size = size
        self.children = children
        invalidate()
    }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        invalidate()
    }

    private func invalidate() {
        tiles = []  // Lets go of items that may have been deleted.
        needsTiles = true
        needsDisplay = true
    }

    private func makeTiles() {
        guard needsTiles else { return }
        needsTiles = false
        guard let root, size(root) > 0 else { return }
        place(root, in: bounds.insetBy(dx: 1, dy: 1), depth: 0)
    }

    private func place(_ node: FileNode, in rect: NSRect, depth: Int) {
        let isFolder = node.isDirectory
        let showsTitle = isFolder && rect.width > 60 && rect.height > 40
        tiles.append(Tile(node: node, rect: rect, isFolder: isFolder, showsTitle: showsTitle))
        guard isFolder, depth < 40, rect.width > 6, rect.height > 6 else { return }
        var inner = rect.insetBy(dx: 2, dy: 2)
        if showsTitle {
            inner.origin.y += titleHeight
            inner.size.height -= titleHeight
        }
        let scale = Double(inner.width * inner.height) / Double(max(1, size(node)))
        // Filter before sorting: folders can have a million tiny files.
        let large = children(node).map { (node: $0, area: Double(size($0)) * scale) }
            .filter { $0.area >= minimumArea }.sorted { $0.area > $1.area }
        squarify(large, in: inner, depth: depth)
    }

    /// Fills strips along the shorter side, starting a new one when tiles would get longer.
    private func squarify(_ items: [(node: FileNode, area: Double)], in rect: NSRect, depth: Int) {
        var rect = rect
        var start = 0
        while start < items.count, rect.width > 1, rect.height > 1 {
            let side = Double(min(rect.width, rect.height))
            var sum = 0.0
            var worst = Double.infinity
            var end = start
            while end < items.count {
                let newSum = sum + items[end].area
                let thickness = newSum / side
                let ratios = [items[start].area, items[end].area].map { area -> Double in
                    let length = area / thickness
                    return max(length / thickness, thickness / length)
                }
                let newWorst = max(ratios[0], ratios[1])
                if newWorst > worst { break }
                worst = newWorst
                sum = newSum
                end += 1
            }
            let isWide = rect.width >= rect.height
            let thickness = min(CGFloat(sum / side), isWide ? rect.width : rect.height)
            var position = isWide ? rect.minY : rect.minX
            for item in items[start..<end] {
                let length = CGFloat(item.area / sum * side)
                let tile = isWide
                    ? NSRect(x: rect.minX, y: position, width: thickness, height: length)
                    : NSRect(x: position, y: rect.minY, width: length, height: thickness)
                place(item.node, in: tile, depth: depth + 1)
                position += length
            }
            if isWide {
                rect.origin.x += thickness
                rect.size.width -= thickness
            } else {
                rect.origin.y += thickness
                rect.size.height -= thickness
            }
            start = end
        }
    }

    // MARK: - Drawing

    override func draw(_ dirtyRect: NSRect) {
        NSColor.windowBackgroundColor.setFill()
        dirtyRect.fill()
        makeTiles()
        if tiles.isEmpty { drawMessage() }
        let titleAttributes: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 10, weight: .medium), .foregroundColor: NSColor.labelColor,
        ]
        for tile in tiles where tile.rect.intersects(dirtyRect) {
            if tile.isFolder {
                NSColor.quaternaryLabelColor.setFill()
                tile.rect.insetBy(dx: 0.5, dy: 0.5).fill(using: .sourceOver)
                if tile.showsTitle { draw(tile.node, titleAttributes, in: tile.rect) }
            } else {
                FileCategory(fileName: tile.node.name).color.withAlphaComponent(0.65).setFill()
                tile.rect.insetBy(dx: 0.5, dy: 0.5).fill(using: .sourceOver)
                if tile.rect.width > 60 && tile.rect.height > 18 { draw(tile.node, titleAttributes, in: tile.rect) }
            }
        }
        if let selection, let tile = tiles.first(where: { $0.node === selection }) {
            NSColor.controlAccentColor.setStroke()
            let outline = NSBezierPath(rect: tile.rect.insetBy(dx: 1, dy: 1))
            outline.lineWidth = 2.5
            outline.stroke()
        }
    }

    private func drawMessage() {
        let attributes: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: NSFont.systemFontSize), .foregroundColor: NSColor.secondaryLabelColor,
        ]
        let size = (message as NSString).size(withAttributes: attributes)
        (message as NSString).draw(at: NSPoint(x: bounds.midX - size.width / 2, y: bounds.midY - size.height / 2),
                                   withAttributes: attributes)
    }

    private func draw(_ node: FileNode, _ attributes: [NSAttributedString.Key: Any], in rect: NSRect) {
        let name = node === root ? (node.name as NSString).lastPathComponent : node.name
        let text = "\(name)  \(Format.size(size(node)))" as NSString
        text.draw(with: NSRect(x: rect.minX + 4, y: rect.minY + 2, width: rect.width - 8, height: titleHeight),
                  options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine], attributes: attributes)
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }

    // MARK: - Mouse

    private func node(at event: NSEvent) -> FileNode? {
        makeTiles()
        let point = convert(event.locationInWindow, from: nil)
        return tiles.last { $0.rect.contains(point) }?.node
    }

    override func mouseDown(with event: NSEvent) {
        guard let node = node(at: event) else { return }
        if event.clickCount == 2 {
            // A file has nothing to look into, so open the folder around it.
            if let folder = node.isDirectory ? node : node.parent { onOpen?(folder) }
        } else {
            selection = node
            onSelect?(node)
        }
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        guard let node = node(at: event) else { return nil }
        selection = node
        onSelect?(node)
        return menuProvider?(node)
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseMoved, .activeInKeyWindow, .inVisibleRect],
                                       owner: self))
    }

    override func mouseMoved(with event: NSEvent) {
        let text = node(at: event).map { "\($0.path)\n\(Format.size(size($0)))" }
        if toolTip != text { toolTip = text }
    }

    override func isAccessibilityElement() -> Bool { true }
    override func accessibilityRole() -> NSAccessibility.Role? { .image }
    override func accessibilityLabel() -> String? { L("Map of folder sizes") }
}
