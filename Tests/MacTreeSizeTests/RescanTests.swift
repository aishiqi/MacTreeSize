import AppKit
import XCTest
@testable import MacTreeSize
@testable import TreeSizeCore

/// Uses the window's views in memory without showing them.
@MainActor
final class RescanTests: XCTestCase {
    private var folder: URL!

    override func setUp() async throws {
        Settings.liveUpdates = false
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("RescanTests-\(UUID().uuidString)")
        let inner = folder.appendingPathComponent("outer/inner")
        try FileManager.default.createDirectory(at: inner, withIntermediateDirectories: true)
        try Data(count: 5_000).write(to: inner.appendingPathComponent("file.bin"))
    }

    override func tearDown() async throws {
        try FileManager.default.removeItem(at: folder)
    }

    private func waitUntilIdle(_ session: ScanSession) {
        let deadline = Date().addingTimeInterval(10)
        repeat { RunLoop.main.run(until: Date().addingTimeInterval(0.05)) }
        while (session.isBusy || session.isAnalyzing) && Date() < deadline
        XCTAssertFalse(session.isBusy)
    }

    private func rows(_ controller: MainWindowController) -> [String] {
        let outline = controller.tree.outline
        return controller.tree.nodes(at: IndexSet(0..<outline.numberOfRows)).dropFirst().map(\.name)
    }

    func testRescanEmptiesTreeThenReopensFolders() throws {
        let controller = MainWindowController()
        controller.lastSave = .distantFuture  // Keeps test scans out of the user's saved scans.
        let session = ScanSession(url: folder)
        controller.begin(session)
        waitUntilIdle(session)
        controller.tree.reveal(try XCTUnwrap(session.root.find(path: session.root.name + "/outer/inner/file.bin")))
        XCTAssertEqual(rows(controller), ["outer", "inner", "file.bin"])

        // With a filter on, old results must not linger either.
        controller.searchItem.searchField.stringValue = "file"
        controller.filterChanged()
        waitUntilIdle(session)
        XCTAssertNotNil(controller.tree.filter)

        controller.rescanAll(nil)
        XCTAssertEqual(rows(controller), [], "cleared as soon as the rescan starts")
        waitUntilIdle(session)
        XCTAssertEqual(rows(controller), ["outer", "inner", "file.bin"])
        XCTAssertNotNil(controller.tree.filter)
        controller.closeSession()
    }

    func testFocusedFolderReturnsAfterRescan() throws {
        let controller = MainWindowController()
        controller.lastSave = .distantFuture
        let session = ScanSession(url: folder)
        controller.begin(session)
        waitUntilIdle(session)
        controller.focus(on: try XCTUnwrap(session.root.find(path: session.root.name + "/outer")))
        waitUntilIdle(session)
        controller.rescanAll(nil)
        XCTAssertTrue(controller.tree.root === session.root)
        waitUntilIdle(session)
        XCTAssertEqual(controller.tree.root?.name, "outer")
        controller.closeSession()
    }
}
