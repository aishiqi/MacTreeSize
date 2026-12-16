import AppKit
import TreeSizeCore
import UniformTypeIdentifiers

/// Text with an optional icon, used by every column except the percentage.
final class TextCell: NSTableCellView {
    init(identifier: NSUserInterfaceItemIdentifier, showsIcon: Bool, alignment: NSTextAlignment) {
        super.init(frame: .zero)
        self.identifier = identifier
        let label = NSTextField(labelWithString: "")
        label.alignment = alignment
        label.lineBreakMode = showsIcon ? .byTruncatingMiddle : .byTruncatingTail
        label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        if !showsIcon {
            label.font = .monospacedDigitSystemFont(ofSize: NSFont.systemFontSize, weight: .regular)
        }
        label.translatesAutoresizingMaskIntoConstraints = false
        addSubview(label)
        textField = label

        var leading = label.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 2)
        if showsIcon {
            let icon = NSImageView()
            icon.translatesAutoresizingMaskIntoConstraints = false
            addSubview(icon)
            imageView = icon
            NSLayoutConstraint.activate([
                icon.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 2),
                icon.centerYAnchor.constraint(equalTo: centerYAnchor),
                icon.widthAnchor.constraint(equalToConstant: 16),
                icon.heightAnchor.constraint(equalToConstant: 16),
            ])
            leading = label.leadingAnchor.constraint(equalTo: icon.trailingAnchor, constant: 5)
        }
        NSLayoutConstraint.activate([
            leading,
            label.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -2),
            label.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }
}

/// Share of the parent folder, as a bar with the number on it.
final class PercentCell: NSTableCellView {
    /// Color of the bar; large items stand out.
    var color = NSColor.controlAccentColor

    var fraction = 0.0 {
        didSet {
            needsDisplay = true
            setAccessibilityLabel(text)
        }
    }

    private var text: String { fraction.formatted(.percent.precision(.fractionLength(1))) }

    override var backgroundStyle: NSView.BackgroundStyle {
        didSet { needsDisplay = true }
    }

    override func isAccessibilityElement() -> Bool { true }
    override func accessibilityRole() -> NSAccessibility.Role? { .staticText }

    override func draw(_ dirtyRect: NSRect) {
        let selected = backgroundStyle == .emphasized
        let track = bounds.insetBy(dx: 2, dy: 3)
        (selected ? NSColor.white.withAlphaComponent(0.2) : .quaternaryLabelColor).setFill()
        NSBezierPath(roundedRect: track, xRadius: 3, yRadius: 3).fill()

        NSGraphicsContext.saveGraphicsState()
        NSBezierPath(roundedRect: track, xRadius: 3, yRadius: 3).addClip()
        var bar = track
        bar.size.width *= min(1, max(0, fraction))
        (selected ? NSColor.white : color).withAlphaComponent(0.45).setFill()
        bar.fill()
        NSGraphicsContext.restoreGraphicsState()

        let attributes: [NSAttributedString.Key: Any] = [
            .font: NSFont.monospacedDigitSystemFont(ofSize: NSFont.smallSystemFontSize, weight: .regular),
            .foregroundColor: selected ? NSColor.alternateSelectedControlTextColor : .labelColor,
        ]
        let size = text.size(withAttributes: attributes)
        text.draw(at: NSPoint(x: track.maxX - size.width - 5, y: bounds.midY - size.height / 2),
                  withAttributes: attributes)
    }
}

extension NSColor {
    static func forSize(_ bytes: Int64) -> NSColor {
        switch bytes {
        case 10_000_000_000...: .systemRed
        case 1_000_000_000...: .systemOrange
        case 100_000_000...: .systemYellow
        default: .controlAccentColor
        }
    }
}

/// File icons. Most come from the file type alone, so scrolling does not touch the disk.
@MainActor
enum Icons {
    private static var byExtension: [String: NSImage] = [:]
    private static let folder = NSWorkspace.shared.icon(for: .folder)

    static func icon(for node: FileNode) -> NSImage {
        let ext = (node.name as NSString).pathExtension.lowercased()
        if node.isDirectory {
            return ext == "app" ? NSWorkspace.shared.icon(forFile: node.path) : folder
        }
        if let cached = byExtension[ext] { return cached }
        let image = NSWorkspace.shared.icon(for: UTType(filenameExtension: ext) ?? .data)
        byExtension[ext] = image
        return image
    }
}
