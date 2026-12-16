import AppKit
import XCTest
@testable import MacTreeSize
@testable import TreeSizeCore

/// Types into the search field of a window that is never shown.
@MainActor
final class SearchTests: XCTestCase {
    private var folder: URL!

    override func setUp() async throws {
        Settings.liveUpdates = false
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("SearchTests-\(UUID().uuidString)")
        for name in ["a/deep/needle.txt", "a/deep/other.bin", "b/else.txt"] {
            let url = folder.appendingPathComponent(name)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(count: 5_000).write(to: url)
        }
        let many = folder.appendingPathComponent("many/inside")
        try FileManager.default.createDirectory(at: many, withIntermediateDirectories: true)
        for index in 0..<300 { try Data(count: 10).write(to: many.appendingPathComponent("item\(index).dat")) }
    }

    override func tearDown() async throws { try FileManager.default.removeItem(at: folder) }

    private func wait(_ seconds: Double) { RunLoop.main.run(until: Date().addingTimeInterval(seconds)) }

    private func rows(_ controller: MainWindowController) -> [String] {
        let outline = controller.tree.outline
        return controller.tree.nodes(at: IndexSet(0..<outline.numberOfRows)).dropFirst().map(\.name)
    }

    /// Types like a user would, so that the whole way from the field to the tree is covered.
    private func type(_ text: String, in controller: MainWindowController) throws {
        let field = controller.searchItem.searchField
        XCTAssertTrue(try XCTUnwrap(controller.window).makeFirstResponder(field))
        let editor = try XCTUnwrap(field.currentEditor() as? NSTextView)
        editor.selectAll(nil)
        editor.insertText(text, replacementRange: editor.selectedRange())
        let deadline = Date().addingTimeInterval(10)
        repeat { wait(0.05) } while controller.appliedCriteria.text != text && Date() < deadline
        XCTAssertEqual(controller.appliedCriteria.text, text)
    }

    private func scan() -> MainWindowController {
        let controller = MainWindowController()
        controller.lastSave = .distantFuture  // Keeps test scans out of the user's saved scans.
        let session = ScanSession(url: folder)
        controller.begin(session)
        let deadline = Date().addingTimeInterval(10)
        repeat { wait(0.05) } while (session.isBusy || session.isAnalyzing) && Date() < deadline
        return controller
    }

    func testTypingShowsMatches() throws {
        let controller = scan()
        try type("NEEDLE", in: controller)
        XCTAssertEqual(rows(controller), ["a", "deep", "needle.txt"])
        try type("nothing like it", in: controller)
        XCTAssertEqual(rows(controller), [])
        try type("", in: controller)
        XCTAssertNil(controller.tree.filter)
        controller.closeSession()
    }

    func testManyMatchesAreShownToo() throws {
        let controller = scan()
        try type("item", in: controller)
        XCTAssertEqual(rows(controller).count, 302)
        controller.closeSession()
    }

    func testFoldersAreFoundByName() throws {
        try FileManager.default.createDirectory(at: folder.appendingPathComponent("b/deep empty"),
                                                withIntermediateDirectories: true)
        let controller = scan()
        try type("deep", in: controller)
        XCTAssertEqual(rows(controller), ["a", "deep", "b", "deep empty"], "and stay closed")
        controller.closeSession()
    }

    func testSearchTypedDuringScanIsApplied() throws {
        let controller = MainWindowController()
        controller.lastSave = .distantFuture
        controller.begin(ScanSession(url: folder))
        try type("needle", in: controller)
        XCTAssertEqual(rows(controller), ["a", "deep", "needle.txt"])
        controller.closeSession()
    }
}
