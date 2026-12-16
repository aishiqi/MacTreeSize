import AppKit
import XCTest
@testable import MacTreeSize
@testable import TreeSizeCore

/// Uses the window's views in memory, and a stand-in for the user's Trash.
@MainActor
final class TrashTests: XCTestCase {
    private var base: URL!
    private var folder: URL!
    private var controller: MainWindowController!
    private var session: ScanSession!

    override func setUp() async throws {
        Settings.liveUpdates = false
        base = FileManager.default.temporaryDirectory.appendingPathComponent("TrashTests-\(UUID().uuidString)")
        folder = base.appendingPathComponent("scanned")
        let trash = base.appendingPathComponent("trash")
        try FileManager.default.createDirectory(at: trash, withIntermediateDirectories: true)
        for name in ["a", "b", "c"] {
            let inner = folder.appendingPathComponent(name)
            try FileManager.default.createDirectory(at: inner, withIntermediateDirectories: true)
            try Data(count: 5_000).write(to: inner.appendingPathComponent("file.bin"))
        }
        controller = MainWindowController()
        controller.lastSave = .distantFuture  // Keeps test scans out of the user's saved scans.
        controller.trashItem = { url in
            let target = trash.appendingPathComponent(url.lastPathComponent)
            try FileManager.default.moveItem(at: url, to: target)
            return target
        }
        session = ScanSession(url: folder)
    }

    /// Not part of `setUp`: that is asynchronous, so nothing else gets to run on the main queue.
    private func scan() {
        controller.begin(session)
        XCTAssertTrue(wait { !self.session.isBusy && !self.session.isAnalyzing && self.session.date != nil })
    }

    override func tearDown() async throws {
        controller.closeSession()
        try FileManager.default.removeItem(at: base)
    }

    private func wait(_ condition: () -> Bool) -> Bool {
        let deadline = Date().addingTimeInterval(10)
        while !condition() && Date() < deadline { RunLoop.main.run(until: Date().addingTimeInterval(0.01)) }
        return condition()
    }

    private func trash(_ name: String) throws {
        controller.tree.reveal(try XCTUnwrap(session.root.find(path: session.root.name + "/" + name)))
        let item = NSMenuItem(title: "", action: #selector(MainWindowController.moveToTrash(_:)), keyEquivalent: "")
        XCTAssertTrue(controller.validateMenuItem(item), "the command is available")
        controller.moveToTrash(nil)
    }

    private var names: [String] { session.root.children.map(\.name).sorted() }

    private func exists(_ name: String) -> Bool {
        FileManager.default.fileExists(atPath: folder.appendingPathComponent(name).path)
    }

    func testWorksDuringRefresh() throws {
        scan()
        session.refresh(folders: [session.root.name])
        XCTAssertTrue(session.isBusy)
        try trash("a")
        XCTAssertTrue(wait { !self.controller.isChangingFiles && !self.session.isBusy })
        XCTAssertEqual(names, ["b", "c"])
        XCTAssertFalse(exists("a"))
        XCTAssertEqual(session.root.logicalSize, 10_000)
    }

    func testListingReadBeforeRemovalDoesNotBringItemBack() throws {
        scan()
        session.refresh(folders: [session.root.name])
        usleep(200_000)  // The listing is complete, but has not been applied yet.
        session.remove([try XCTUnwrap(session.root.find(path: session.root.name + "/a"))])
        XCTAssertTrue(wait { !self.session.isBusy })
        XCTAssertEqual(names, ["b", "c"])
    }

    func testRefreshThatStartsMeanwhileDoesNotCancelIt() throws {
        scan()
        try trash("a")
        session.refresh(folders: [session.root.name])
        XCTAssertTrue(wait { !self.controller.isChangingFiles && !self.session.isBusy })
        XCTAssertEqual(names, ["b", "c"])
        XCTAssertFalse(exists("a"))
    }

    func testSeveralInARow() throws {
        scan()
        try trash("a")
        try trash("b")
        try trash("c")
        XCTAssertTrue(wait { !self.controller.isChangingFiles })
        XCTAssertEqual(names, [])
        XCTAssertFalse(exists("a") || exists("b") || exists("c"))
        XCTAssertTrue(controller.itemsBeingRemoved.isEmpty)
    }

    func testItemThatIsGoneAlreadyJustDisappears() throws {
        scan()
        try FileManager.default.removeItem(at: folder.appendingPathComponent("a"))
        try trash("a")
        XCTAssertTrue(wait { !self.controller.isChangingFiles })
        XCTAssertEqual(names, ["b", "c"])
        XCTAssertNil(controller.window?.attachedSheet)
    }

    func testRemovalDoesNotWaitForSaving() throws {
        scan()
        let cancelled = expectation(description: "cancelled")
        XCTAssertTrue(session.analyze(.save, { _, flag in
            let end = Date().addingTimeInterval(5)
            while !flag.isCancelled && Date() < end { usleep(1000) }
        }, completion: { XCTFail("must not complete") }, cancelled: { cancelled.fulfill() }))
        try trash("a")
        wait(for: [cancelled], timeout: 2)
        XCTAssertTrue(wait { self.names == ["b", "c"] })
    }

    func testSlowRepositoryIsReportedInsteadOfAwaited() throws {
        scan()
        try FileManager.default.createDirectory(at: folder.appendingPathComponent("a/.git"),
                                                withIntermediateDirectories: true)
        session.refresh(folders: [session.root.name + "/a"])
        XCTAssertTrue(wait { !self.session.isBusy && !self.session.isAnalyzing })
        let path = session.root.name + "/a"
        let findings = Protection.inspect([try XCTUnwrap(session.root.find(path: path))])
        XCTAssertEqual(Protection.warnings(for: findings, timeLimit: 0), [.gitUnknown(path)])
    }

    func testInspectingALargeFolderIsFast() {
        let root = FileNode(name: "/big", kind: .directory)
        root.setChildren((0..<20_000).map { index in
            let inner = FileNode(name: "folder\(index)", kind: .directory)
            inner.setChildren((0..<25).map { FileNode(name: "file\($0).txt", kind: .file) })
            return inner
        })
        let start = Date()
        XCTAssertEqual(Protection.inspect([root], home: "/Users/me").repositories, [])
        XCTAssertLessThan(Date().timeIntervalSince(start), 2)
    }
}
