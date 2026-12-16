import AppKit
import XCTest
@testable import MacTreeSize
@testable import TreeSizeCore

/// Draws the map into a bitmap; no window is shown.
@MainActor
final class TreemapTests: XCTestCase {
    private var folder: URL!
    private var showsTreemap = true

    override func setUp() async throws {
        Settings.liveUpdates = false
        showsTreemap = Settings.showsTreemap
        Settings.showsTreemap = true
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("TreemapTests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        for name in ["a.mp4", "b.swift", "c.zip"] {
            try Data(count: 500_000).write(to: folder.appendingPathComponent(name))
        }
    }

    override func tearDown() async throws {
        Settings.showsTreemap = showsTreemap
        try FileManager.default.removeItem(at: folder)
    }

    /// The number of clearly different colors on a grid of points; an empty map has one.
    private func colors(_ view: NSView) throws -> Int {
        view.window?.layoutIfNeeded()
        let bitmap = try XCTUnwrap(view.bitmapImageRepForCachingDisplay(in: view.bounds))
        view.cacheDisplay(in: view.bounds, to: bitmap)
        var found: Set<[Int]> = []
        for x in stride(from: 5, to: bitmap.pixelsWide, by: 11) {
            for y in stride(from: 5, to: bitmap.pixelsHigh, by: 11) {
                guard let color = bitmap.colorAt(x: x, y: y)?.usingColorSpace(.deviceRGB) else { continue }
                found.insert([color.redComponent, color.greenComponent, color.blueComponent].map { Int($0 * 8) })
            }
        }
        return found.count
    }

    private func makeRoot() -> FileNode {
        let root = FileNode(name: "/r", kind: .directory)
        root.setChildren(["a.mp4", "b.swift", "c.zip"].map {
            FileNode(name: $0, kind: .file, allocatedSize: 1_000_000, logicalSize: 1_000_000)
        }, state: .scanned)
        return root
    }

    private func wait(for session: ScanSession) {
        let deadline = Date().addingTimeInterval(10)
        repeat { RunLoop.main.run(until: Date().addingTimeInterval(0.05)) }
        while (session.isBusy || session.isAnalyzing) && Date() < deadline
    }

    private func scan(in controller: MainWindowController) {
        controller.lastSave = .distantFuture  // Keeps test scans out of the user's saved scans.
        controller.start.view.isHidden = true
        controller.browser.isHidden = false
        let session = ScanSession(url: folder)
        controller.begin(session)
        wait(for: session)
    }

    func testResizedAfterContentArrived() throws {
        let map = TreemapView()
        map.show(makeRoot(), size: { $0.allocatedSize }, children: { $0.children })
        map.frame = NSRect(x: 0, y: 0, width: 600, height: 200)
        XCTAssertGreaterThanOrEqual(try colors(map), 3)
    }

    func testShownWhileHidden() throws {
        let parent = NSView(frame: NSRect(x: 0, y: 0, width: 600, height: 200))
        let map = TreemapView(frame: parent.bounds)
        parent.addSubview(map)
        parent.isHidden = true
        map.show(makeRoot(), size: { $0.allocatedSize }, children: { $0.children })
        parent.isHidden = false
        XCTAssertGreaterThanOrEqual(try colors(map), 3)
    }

    func testOpeningFolder() throws {
        let controller = MainWindowController()
        scan(in: controller)
        XCTAssertGreaterThanOrEqual(try colors(controller.treemap), 3)
        controller.closeSession()
    }

    func testEmptyMapSaysWhy() throws {
        let map = TreemapView(frame: NSRect(x: 0, y: 0, width: 60, height: 20))
        XCTAssertEqual(try colors(map), 1)
        map.message = "████████████"
        XCTAssertGreaterThan(try colors(map), 1)
    }

    /// Hiding the map in one window must not leave an empty one in another.
    func testMapHiddenInOtherWindow() throws {
        let controller = MainWindowController(), other = MainWindowController()
        other.toggleTreemap(nil)
        XCTAssertTrue(other.treemap.isHidden)
        scan(in: controller)
        XCTAssertFalse(controller.treemap.isHidden)
        XCTAssertGreaterThanOrEqual(try colors(controller.treemap), 3)
        controller.toggleTreemap(nil)
        XCTAssertTrue(controller.treemap.isHidden, "one click hides it")
        controller.closeSession()
    }
}
