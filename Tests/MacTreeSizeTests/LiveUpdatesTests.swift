import AppKit
import XCTest
@testable import MacTreeSize
@testable import TreeSizeCore

/// Creates the window in memory without showing it.
@MainActor
final class LiveUpdatesTests: XCTestCase {
    private var folder: URL!

    override func setUp() async throws {
        Settings.liveUpdates = false
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("LiveUpdatesTests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    override func tearDown() async throws {
        Settings.liveUpdates = false
        try FileManager.default.removeItem(at: folder)
    }

    private func wait(_ seconds: TimeInterval, until condition: () -> Bool) -> Bool {
        let deadline = Date().addingTimeInterval(seconds)
        while !condition() && Date() < deadline { RunLoop.main.run(until: Date().addingTimeInterval(0.05)) }
        return condition()
    }

    func testButtonFollowsSettingInEveryWindow() {
        let first = MainWindowController(), second = MainWindowController()
        XCTAssertEqual(first.liveButton.state, .off)
        first.toggleLiveUpdates(nil)
        XCTAssertEqual(first.liveButton.state, .on)
        XCTAssertEqual(second.liveButton.state, .on)
        second.toggleLiveUpdates(nil)
        XCTAssertEqual(first.liveButton.state, .off)
    }

    func testChangesAppearOnlyWhileTurnedOn() throws {
        let controller = MainWindowController()
        controller.lastSave = .distantFuture  // Keeps test scans out of the user's saved scans.
        let session = ScanSession(url: folder)
        controller.begin(session)
        XCTAssertTrue(wait(10) { !session.isBusy && !session.isAnalyzing && session.date != nil })

        try Data(count: 5_000).write(to: folder.appendingPathComponent("new.bin"))
        XCTAssertTrue(wait(10) { session.changedFolderCount > 0 })
        XCTAssertEqual(session.root.logicalSize, 0, "nothing updates by itself while this is off")

        controller.toggleLiveUpdates(nil)
        XCTAssertTrue(wait(15) { session.root.logicalSize == 5_000 }, "turning it on catches up")
        try Data(count: 7_000).write(to: folder.appendingPathComponent("more.bin"))
        XCTAssertTrue(wait(20) { session.root.logicalSize == 12_000 }, "later changes follow by themselves")
        controller.closeSession()
    }

    /// A window on a scan that was stopped before it had read much.
    private func stoppedScan() throws -> (MainWindowController, ScanSession) {
        for index in 0..<2_000 {
            try FileManager.default.createDirectory(at: folder.appendingPathComponent("d\(index)/inner"),
                                                    withIntermediateDirectories: true)
        }
        let controller = MainWindowController()
        controller.lastSave = .distantFuture
        let session = ScanSession(url: folder)
        controller.begin(session)
        return (controller, session)
    }

    func testTurningItOnFinishesStoppedScan() throws {
        let (controller, session) = try stoppedScan()
        controller.stopScan(nil)
        XCTAssertTrue(session.isIncomplete)
        controller.liveButton.performClick(nil)
        XCTAssertTrue(wait(10) { !session.isBusy && !session.isIncomplete })
        try Data(count: 5_000).write(to: folder.appendingPathComponent("new.bin"))
        XCTAssertTrue(wait(20) { session.root.logicalSize == 5_000 })
        controller.closeSession()
    }

    func testChangesAppearAfterStoppingWithoutResuming() throws {
        let (controller, session) = try stoppedScan()
        XCTAssertTrue(wait(10) { !session.isBusy && !session.isAnalyzing })
        controller.toggleLiveUpdates(nil)
        XCTAssertTrue(wait(20) { !session.isBusy && !session.isAnalyzing && session.changedFolderCount == 0 })
        let skipped = try XCTUnwrap(session.root.find(path: session.root.name + "/d7"))
        session.rescan(skipped)
        controller.stopScan(nil)
        XCTAssertEqual(skipped.state, .pending)

        let new = folder.appendingPathComponent("new/deep")
        try FileManager.default.createDirectory(at: new, withIntermediateDirectories: true)
        try Data(count: 5_000).write(to: new.appendingPathComponent("new.bin"))
        XCTAssertTrue(wait(20) { session.root.logicalSize == 5_000 }, "new folders are read completely")
        XCTAssertEqual(skipped.state, .pending, "what was stopped stays stopped")
        controller.closeSession()
    }
}
