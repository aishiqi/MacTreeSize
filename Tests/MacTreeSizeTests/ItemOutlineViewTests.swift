import AppKit
import XCTest
@testable import MacTreeSize

/// Sends key events straight to an outline view in memory; no window is shown.
@MainActor
final class ItemOutlineViewTests: XCTestCase {
    private final class Item: NSObject {
        let name: String
        let children: [Item]
        init(_ name: String, _ children: [Item] = []) {
            self.name = name
            self.children = children
        }
    }

    private final class Source: NSObject, NSOutlineViewDataSource {
        let root = Item("root", [Item("folder", [Item("first"), Item("second")]), Item("file")])

        func outlineView(_ view: NSOutlineView, numberOfChildrenOfItem item: Any?) -> Int {
            (item as? Item ?? root).children.count
        }
        func outlineView(_ view: NSOutlineView, child index: Int, ofItem item: Any?) -> Any {
            (item as? Item ?? root).children[index]
        }
        func outlineView(_ view: NSOutlineView, isItemExpandable item: Any) -> Bool {
            !(item as! Item).children.isEmpty
        }
    }

    private let source = Source()
    private let outline = ItemOutlineView()

    override func setUp() async throws {
        let column = NSTableColumn(identifier: .init("name"))
        outline.addTableColumn(column)
        outline.outlineTableColumn = column
        outline.allowsMultipleSelection = true
        outline.dataSource = source
        outline.reloadData()
    }

    private func pressRightArrow() {
        let key = String(UnicodeScalar(NSRightArrowFunctionKey)!)
        outline.keyDown(with: NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: [.numericPad, .function], timestamp: 0, windowNumber: 0,
            context: nil, characters: key, charactersIgnoringModifiers: key, isARepeat: false, keyCode: 124)!)
    }

    private var selectedNames: [String] {
        outline.selectedRowIndexes.map { (outline.item(atRow: $0) as! Item).name }
    }

    func testRightArrowExpandsThenSelectsFirstChild() {
        outline.selectRowIndexes([0], byExtendingSelection: false)
        pressRightArrow()
        XCTAssertTrue(outline.isItemExpanded(source.root.children[0]))
        XCTAssertEqual(selectedNames, ["folder"])
        pressRightArrow()
        XCTAssertEqual(selectedNames, ["first"])
    }

    func testRightArrowLeavesFileSelected() {
        outline.selectRowIndexes([1], byExtendingSelection: false)
        pressRightArrow()
        XCTAssertEqual(selectedNames, ["file"])
    }
}
