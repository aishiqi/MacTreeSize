import AppKit
import XCTest
@testable import MacTreeSize
@testable import TreeSizeCore

/// Uses a store of its own, never the user's saved scans.
@MainActor
final class SavedScansTests: XCTestCase {
    private var folder: URL!
    private var store: ScanStore!

    override func setUp() async throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("SavedScansTests-\(UUID().uuidString)")
        store = ScanStore(folder: folder)
        for (age, path) in ["/new", "/middle", "/old"].enumerated() {
            let header = SavedScan.Header(path: path, date: Date(timeIntervalSince1970: 1_000_000 - Double(age) * 1000),
                                          eventID: 1, volumeID: nil, exclusions: [])
            store.save(FileNode(name: path, kind: .directory), header: header)
        }
    }

    override func tearDown() async throws { try? FileManager.default.removeItem(at: folder) }

    func testListsNewestFirst() {
        let entries = store.entries()
        XCTAssertEqual(entries.map(\.path), ["/new", "/middle", "/old"])
        XCTAssertTrue(entries.allSatisfy { $0.fileSize > 0 })
        XCTAssertEqual(entries[0].date, Date(timeIntervalSince1970: 1_000_000))
    }

    func testDeletesOnlySelectedScans() {
        let view = SavedScansView(store: store)
        XCTAssertFalse(view.deleteButton.isEnabled)
        view.table.selectRowIndexes([0, 2], byExtendingSelection: false)
        XCTAssertTrue(view.deleteButton.isEnabled)
        view.deleteSelected()
        XCTAssertEqual(view.table.numberOfRows, 1)
        XCTAssertEqual(store.entries().map(\.path), ["/middle"])
        XCTAssertNotNil(store.load("/middle"))
        XCTAssertNil(store.load("/new"))
        XCTAssertFalse(view.deleteButton.isEnabled)
    }

    func testDeletesAll() {
        let view = SavedScansView(store: store)
        view.deleteAll()
        XCTAssertEqual(view.table.numberOfRows, 0)
        XCTAssertEqual(store.entries().count, 0)
        XCTAssertFalse(view.deleteAllButton.isEnabled)
    }

    func testReloadKeepsSelectionAndDamagedFilesCanBeDeleted() throws {
        let view = SavedScansView(store: store)
        view.table.selectRowIndexes([1], byExtendingSelection: false)  // "/middle"
        try Data([0xFF, 0xFF, 0xFF, 0xFF, 1]).write(to: folder.appendingPathComponent("broken.scan"))
        view.reload()
        XCTAssertEqual(view.table.selectedRowIndexes, [2], "a newer file pushed it down")
        XCTAssertNil(store.entries()[0].path)
        view.table.selectRowIndexes([0], byExtendingSelection: false)
        view.deleteSelected()
        XCTAssertEqual(store.entries().map(\.path), ["/new", "/middle", "/old"])
    }

    func testSavedScansHaveTheirOwnSettingsTab() throws {
        let settings = SettingsWindowController()
        let window = try XCTUnwrap(settings.window), tabs = settings.tabs
        func find(_ view: NSView) -> SavedScansView? {
            view as? SavedScansView ?? view.subviews.lazy.compactMap(find).first
        }
        XCTAssertEqual(tabs.tabViewItems.map(\.label), ["General", "Saved Scans"])
        XCTAssertNil(find(try XCTUnwrap(tabs.tabViewItems[0].viewController).view))
        XCTAssertEqual(window.contentLayoutRect.width, 560, "right from the start")
        for (index, item) in tabs.tabViewItems.enumerated() {
            tabs.selectedTabViewItemIndex = index
            RunLoop.main.run(until: Date().addingTimeInterval(0.5))  // The window changes its size.
            window.layoutIfNeeded()
            XCTAssertEqual(window.title, item.label)
            let page = try XCTUnwrap(item.viewController).view
            XCTAssertEqual(page.bounds.width, 560, "both tabs are equally wide")
            XCTAssertEqual(window.contentLayoutRect.width, 560)
            for view in page.subviews[0].subviews {
                // Labels extend 2 points past their text on either side.
                XCTAssertTrue(page.bounds.insetBy(dx: 18, dy: 10).contains(view.convert(view.bounds, to: page)), "\(view)")
                guard let label = view as? NSTextField, let cell = label.cell else { continue }
                let needed = cell.cellSize(forBounds: NSRect(x: 0, y: 0, width: label.bounds.width, height: 1000))
                XCTAssertGreaterThanOrEqual(label.bounds.height, needed.height, "cut off: \(label.stringValue)")
            }
            XCTAssertGreaterThanOrEqual(page.bounds.width, page.fittingSize.width)
            XCTAssertGreaterThanOrEqual(page.bounds.height, page.fittingSize.height)
            XCTAssertLessThan(page.bounds.height, 600, "fits a small screen")
        }
        let list = try XCTUnwrap(find(try XCTUnwrap(tabs.tabViewItems[1].viewController).view))
        let table = list.table
        XCTAssertLessThanOrEqual(table.rect(ofColumn: 2).maxX, table.enclosingScrollView!.contentView.bounds.width + 0.5)
        let date = "2026年12月28日 23:59" as NSString
        let font = NSFont.monospacedDigitSystemFont(ofSize: NSFont.systemFontSize, weight: .regular)
        XCTAssertLessThan(date.size(withAttributes: [.font: font]).width, table.tableColumns[1].width - 8)
    }
}
