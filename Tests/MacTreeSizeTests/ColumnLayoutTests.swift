import AppKit
import XCTest
@testable import MacTreeSize
@testable import TreeSizeCore

/// Lays views out in memory; no window is shown.
@MainActor
final class ColumnLayoutTests: XCTestCase {
    private func tables(in view: NSView) -> [NSTableView] {
        (view as? NSTableView).map { [$0] } ?? view.subviews.flatMap(tables)
    }

    private func layOut(_ view: NSView, width: CGFloat) {
        view.translatesAutoresizingMaskIntoConstraints = true
        view.frame = NSRect(x: 0, y: 0, width: width, height: 600)
        view.needsLayout = true
        view.layoutSubtreeIfNeeded()
    }

    private func assertColumnsFit(_ table: NSTableView, line: UInt = #line) {
        let available = table.enclosingScrollView!.contentView.bounds.width
        let last = table.rect(ofColumn: table.numberOfColumns - 1)
        XCTAssertGreaterThan(available, 0, line: line)
        XCTAssertLessThanOrEqual(last.maxX, available + 0.5, line: line)
    }

    func testSidebarShowsWholeSizes() {
        let inspector = InspectorViewController()
        var totals = Totals()
        totals.allocated = 235_700_000
        inspector.show(types: [.other: totals], metric: .allocated, selected: nil)
        for width: CGFloat in [220, 250, 400, 250] {
            layOut(inspector.view, width: width)
            let found = tables(in: inspector.view)
            XCTAssertEqual(found.count, 1)
            found.forEach { assertColumnsFit($0) }
            let cell = found[0].view(atColumn: 1, row: 0, makeIfNecessary: true) as! TextCell
            // The label keeps 2 points free on either side.
            XCTAssertLessThanOrEqual(cell.textField!.intrinsicContentSize.width, found[0].tableColumns[1].width - 4)
        }
    }

    func testTreeColumnsFitInSmallWindow() {
        let tree = TreeViewController()
        tree.show(FileNode(name: "/folder", kind: .directory))
        for width: CGFloat in [900, 650, 1200] {
            layOut(tree.view, width: width)
            assertColumnsFit(tree.outline)
        }
    }

    func testDatesFitTheirColumn() throws {
        let tree = TreeViewController()
        layOut(tree.view, width: 990)  // The tree's share of a new window.
        let font = NSFont.monospacedDigitSystemFont(ofSize: NSFont.systemFontSize, weight: .regular)
        let column = try XCTUnwrap(tree.outline.tableColumn(withIdentifier: .init("modified")))
        for date in ["2026年12月28日 23:59", "28 Dec 2026 at 11:59 PM"] {
            XCTAssertLessThan((date as NSString).size(withAttributes: [.font: font]).width, column.width - 8, date)
        }
        XCTAssertGreaterThan(tree.outline.tableColumns[0].width, 300, "names keep plenty of room")
    }

    func testPercentageColumnIsWideWhereThereIsRoom() throws {
        let tree = TreeViewController()
        layOut(tree.view, width: 990)
        let column = try XCTUnwrap(tree.outline.tableColumn(withIdentifier: .init("percent")))
        XCTAssertEqual(column.width, 240)
        layOut(tree.view, width: 650)
        XCTAssertLessThan(column.width, 240, "gives way in a small window")
        layOut(tree.view, width: 990)
        XCTAssertEqual(column.width, 240, "and comes back")

        column.width = 300  // As if dragged by the user.
        layOut(tree.view, width: 1100)
        XCTAssertEqual(column.width, 300)
        assertColumnsFit(tree.outline)
    }

    func testLocationTakesRemainingWidth() {
        let list = ListViewController()
        let outline = list.outline
        func assertFilled(line: UInt = #line) {
            let width = outline.enclosingScrollView!.contentView.bounds.width
            XCTAssertEqual(outline.rect(ofColumn: outline.numberOfColumns - 1).maxX, width, accuracy: 10, line: line)
            assertColumnsFit(outline, line: line)
        }
        for width: CGFloat in [990, 1600, 1000] {
            layOut(list.view, width: width)
            assertFilled()
        }
        XCTAssertEqual(outline.tableColumns.last?.identifier.rawValue, "path")
        outline.tableColumns[0].width = 200  // As if dragged by the user.
        assertFilled()
        outline.tableColumns[0].width = 300
        assertFilled()
    }
}
