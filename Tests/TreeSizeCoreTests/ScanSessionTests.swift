import XCTest
@testable import TreeSizeCore

@MainActor
final class ScanSessionTests: XCTestCase {
    private var folder: URL!
    private let files = FileManager.default

    override func setUp() async throws {
        folder = files.temporaryDirectory.appendingPathComponent("MacTreeSizeTests-\(UUID().uuidString)")
        try files.createDirectory(at: folder, withIntermediateDirectories: true)
        try write("small.txt", 10)
        try write("a/one.bin", 50_000)
        try write("a/deep/two.bin", 200_000)
        try write("b/three.bin", 100_000)
    }

    override func tearDown() async throws {
        chmod(folder.appendingPathComponent("a").path, 0o755)
        try files.removeItem(at: folder)
    }

    private func write(_ path: String, _ size: Int) throws {
        let url = folder.appendingPathComponent(path)
        try files.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(repeating: 1, count: size).write(to: url)
    }

    @discardableResult
    private func wait(_ session: ScanSession, _ start: () -> Void) -> ScanSession.Outcome? {
        let done = expectation(description: "finished")
        var outcome: ScanSession.Outcome?
        session.onFinish = { outcome = $0; done.fulfill() }
        start()
        wait(for: [done], timeout: 20)
        return outcome
    }

    private func scanned() -> ScanSession {
        let session = ScanSession(url: folder)
        XCTAssertEqual(wait(session) { session.startFullScan() }, .finished)
        return session
    }

    private func node(_ session: ScanSession, _ path: String) -> FileNode? {
        session.root.find(path: session.root.name + "/" + path)
    }

    /// Totals kept up to date by deltas must equal totals added up from scratch.
    private func assertConsistent(_ node: FileNode, line: UInt = #line) {
        guard node.isDirectory else { return }
        XCTAssertEqual(node.logicalSize, node.children.reduce(0) { $0 + $1.logicalSize }, node.name, line: line)
        XCTAssertEqual(node.allocatedSize, node.children.reduce(0) { $0 + $1.allocatedSize }, node.name, line: line)
        XCTAssertEqual(node.fileCount, node.children.reduce(0) { $0 + $1.fileCount }, node.name, line: line)
        for child in node.children {
            XCTAssertTrue(child.parent === node, line: line)
            assertConsistent(child, line: line)
        }
    }

    private func waitForEvents(_ session: ScanSession) {
        let deadline = Date().addingTimeInterval(10)
        while session.changedFolderCount == 0 && Date() < deadline {
            RunLoop.main.run(until: Date().addingTimeInterval(0.1))
        }
        RunLoop.main.run(until: Date().addingTimeInterval(1.5))
    }

    func testFullScanSumsAndSortsBySize() {
        let session = scanned()
        XCTAssertEqual(session.root.logicalSize, 350_010)
        XCTAssertEqual(session.root.fileCount, 4)
        XCTAssertEqual(session.root.childrenSortedBySize(.logical).map(\.name), ["a", "b", "small.txt"])
        XCTAssertEqual(node(session, "a")?.childrenSortedBySize(.logical).map(\.name), ["deep", "one.bin"])
        assertConsistent(session.root)
    }

    func testAllocatedSizeMatchesStat() throws {
        let session = scanned()
        for path in ["small.txt", "a/one.bin", "a/deep/two.bin", "b/three.bin"] {
            var info = stat()
            XCTAssertEqual(lstat(folder.appendingPathComponent(path).path, &info), 0)
            XCTAssertEqual(node(session, path)?.allocatedSize, Int64(info.st_blocks) * 512, path)
        }
    }

    func testSymlinksAreNotFollowed() throws {
        try files.createSymbolicLink(at: folder.appendingPathComponent("loop"), withDestinationURL: folder)
        let session = scanned()
        XCTAssertEqual(node(session, "loop")?.kind, .symlink)
        XCTAssertEqual(node(session, "loop")?.children.count, 0)
    }

    func testRescanOnlyTouchesThatFolder() throws {
        let session = scanned()
        let a = node(session, "a"), b = node(session, "b")
        try write("a/deep/new.bin", 7_000)
        try write("b/new.bin", 9_000)
        try files.removeItem(at: folder.appendingPathComponent("a/one.bin"))

        wait(session) { session.rescan(a!) }
        XCTAssertEqual(session.foldersRead, 2)
        XCTAssertEqual(a?.logicalSize, 207_000)
        XCTAssertNil(node(session, "b/new.bin"))
        XCTAssertEqual(session.root.logicalSize, 307_010)
        XCTAssertTrue(node(session, "a") === a)
        XCTAssertTrue(node(session, "b/three.bin")?.parent === b)
        assertConsistent(session.root)
    }

    func testRescanClearsFirstAndThenFillsIn() {
        let session = scanned()
        var cleared: FileNode?, filesWhenCleared = 0, sizes: [Int64] = []
        session.onWillClear = { cleared = $0; filesWhenCleared = $0.fileCount }
        session.onUpdate = { sizes.append(session.root.logicalSize) }
        wait(session) { session.rescan(session.root) }
        XCTAssertTrue(cleared === session.root)
        XCTAssertEqual(filesWhenCleared, 4, "the old contents are still there when the rescan is announced")
        XCTAssertEqual(sizes.first, 0, "the tree is empty when the rescan starts")
        XCTAssertEqual(sizes.last, 350_010)

        sizes = []
        wait(session) { session.rescan(node(session, "a")!) }
        XCTAssertEqual(sizes.first, 100_010, "only the rescanned folder is emptied")
        XCTAssertEqual(sizes.last, 350_010)
        assertConsistent(session.root)
    }

    func testRescanOfDeletedFolderRemovesIt() throws {
        let session = scanned()
        let a = node(session, "a")!
        try files.removeItem(at: folder.appendingPathComponent("a"))
        guard case .missing = wait(session, { session.rescan(a) }) else { return XCTFail("expected .missing") }
        XCTAssertNil(node(session, "a"))
        XCTAssertEqual(session.root.logicalSize, 100_010)
    }

    func testStoppedRescanCanBeResumed() throws {
        let session = scanned()
        try write("a/new.bin", 7_000)
        XCTAssertEqual(wait(session) { session.rescan(node(session, "a")!); session.stop() }, .stopped)
        wait(session) { session.refreshChanges() }
        XCTAssertFalse(session.isIncomplete)
        XCTAssertEqual(session.root.logicalSize, 357_010)
        assertConsistent(session.root)
    }

    func testStoppedScanCanBeResumed() {
        let session = ScanSession(url: folder)
        XCTAssertEqual(wait(session) { session.startFullScan(); session.stop() }, .stopped)
        wait(session) { session.refreshChanges() }
        XCTAssertFalse(session.isIncomplete)
        XCTAssertEqual(session.root.logicalSize, 350_010)
        assertConsistent(session.root)
    }

    func testRefreshReadsOnlyChangedFolders() throws {
        for index in 0..<30 { try write("quiet/\(index)/file", 100) }
        RunLoop.main.run(until: Date().addingTimeInterval(2))
        let session = scanned()
        waitForSettledWatcher(session)
        let quiet = node(session, "quiet/7")

        try write("a/deep/fresh/four.bin", 5_000)
        let handle = try FileHandle(forWritingTo: folder.appendingPathComponent("b/three.bin"))
        try handle.seekToEnd()
        try handle.write(contentsOf: Data(count: 1_000))
        try handle.close()
        try files.removeItem(at: folder.appendingPathComponent("small.txt"))
        waitForEvents(session)

        XCTAssertEqual(wait(session) { session.refreshChanges() }, .finished)
        XCTAssertEqual(session.root.logicalSize, 350_000 + 3_000 + 5_000 + 1_000)
        XCTAssertNil(node(session, "small.txt"))
        XCTAssertEqual(node(session, "a/deep/fresh/four.bin")?.logicalSize, 5_000)
        XCTAssertLessThan(session.foldersRead, 10, "unchanged folders must not be read again")
        XCTAssertTrue(node(session, "quiet/7") === quiet)
        XCTAssertEqual(session.changedFolderCount, 0)
        assertConsistent(session.root)
    }

    private func waitForSettledWatcher(_ session: ScanSession) {
        RunLoop.main.run(until: Date().addingTimeInterval(1.5))
        wait(session) { session.refreshChanges() }
    }

    func testUnreadableFolderIsCounted() {
        chmod(folder.appendingPathComponent("a").path, 0)
        let session = scanned()
        XCTAssertEqual(node(session, "a")?.state, .unreadable)
        XCTAssertEqual(session.root.unreadableCount, 1)
        XCTAssertEqual(session.root.logicalSize, 100_010)
    }

    func testRemoveUpdatesTotals() {
        let session = scanned()
        session.remove([node(session, "a/deep")!])
        XCTAssertEqual(session.root.logicalSize, 150_010)
        XCTAssertEqual(session.root.fileCount, 3)
        assertConsistent(session.root)
    }

    // MARK: - Hard links, exclusions, stale nodes

    func testHardLinksCountOnce() throws {
        try files.linkItem(at: folder.appendingPathComponent("b/three.bin"),
                           to: folder.appendingPathComponent("a/link.bin"))
        let session = scanned()
        XCTAssertEqual(session.root.logicalSize, 350_010)
        let names = [node(session, "b/three.bin")!, node(session, "a/link.bin")!]
        XCTAssertEqual(names.filter(\.isExtraLink).count, 1)
        assertConsistent(session.root)

        // The size moves to the remaining name when the counted one goes away.
        session.remove([names.first { !$0.isExtraLink }!])
        XCTAssertEqual(session.root.logicalSize, 350_010)
        assertConsistent(session.root)
    }

    func testExclusionsByNameAndPath() {
        let byName = ScanSession(url: folder, exclusions: Exclusions(["deep"]))
        wait(byName) { byName.startFullScan() }
        XCTAssertEqual(node(byName, "a/deep")?.state, .excluded)
        XCTAssertEqual(byName.root.logicalSize, 150_010)

        let path = byName.root.name + "/b/"
        wait(byName) { byName.setExclusions(Exclusions([path])) }
        XCTAssertEqual(node(byName, "b")?.state, .excluded)
        XCTAssertEqual(byName.root.logicalSize, 250_010)
    }

    func testDroppedNodesAreNotPartOfTheTree() throws {
        let session = scanned()
        let one = node(session, "a/one.bin")!, deepFile = node(session, "a/deep/two.bin")!
        try files.removeItem(at: folder.appendingPathComponent("a/one.bin"))
        try files.removeItem(at: folder.appendingPathComponent("a/deep"))
        wait(session) { session.rescan(session.root) }
        XCTAssertFalse(session.root.contains(one))
        XCTAssertFalse(session.root.contains(deepFile))
        XCTAssertTrue(session.root.contains(node(session, "a")!))
    }

    func testIdentityNoticesReplacedFile() throws {
        let session = scanned()  // Paths are only valid while the session is alive.
        let identity = ItemIdentity(node(session, "small.txt")!)
        XCTAssertNoThrow(try identity.verify())
        // Keep the old file around so that its number cannot be reused.
        try files.moveItem(at: folder.appendingPathComponent("small.txt"), to: folder.appendingPathComponent("old"))
        try write("small.txt", 10)
        XCTAssertThrowsError(try identity.verify())
    }

    func testIdentityRejectsNodeWithoutTree() {
        // Such a node has only a name for a path, which must never be used for deleting.
        XCTAssertThrowsError(try ItemIdentity(FileNode(name: "tmp", kind: .directory)).verify())
    }

    func testChangesWaitForReaders() {
        let session = scanned()
        let cancelled = expectation(description: "cancelled")
        XCTAssertTrue(session.analyze(.overview, { _, flag in
            while !flag.isCancelled { usleep(1000) }
        }, completion: { XCTFail("must not complete") }, cancelled: { cancelled.fulfill() }))
        session.remove([node(session, "b")!])
        XCTAssertNotNil(node(session, "b"), "the tree must not change while it is being read")
        wait(for: [cancelled], timeout: 5)
        RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        XCTAssertNil(node(session, "b"))
    }

    // MARK: - Saved scans

    private func makeStore() -> ScanStore {
        ScanStore(folder: folder.deletingLastPathComponent()
            .appendingPathComponent(folder.lastPathComponent + "-store"))
    }

    private func save(_ session: ScanSession, to store: ScanStore) {
        let saved = expectation(description: "saved")
        session.save(to: store, completion: { saved.fulfill() })
        wait(for: [saved], timeout: 10)
    }

    func testSavedScanIsUpdatedIncrementally() throws {
        for index in 0..<30 { try write("quiet/\(index)/file", 100) }
        RunLoop.main.run(until: Date().addingTimeInterval(2))
        let store = makeStore()
        defer { try? store.deleteAll() }
        let first = scanned()
        waitForSettledWatcher(first)
        save(first, to: store)

        try write("b/later.bin", 4_000)
        RunLoop.main.run(until: Date().addingTimeInterval(2))
        let saved = try XCTUnwrap(store.load(first.root.name))
        XCTAssertEqual(saved.root.totals, first.root.totals)
        assertConsistent(saved.root)

        let second = ScanSession(url: folder, saved: saved)
        XCTAssertEqual(wait(second) { second.start() }, .finished)
        XCTAssertEqual(second.root.logicalSize, 350_010 + 3_000 + 4_000)
        XCTAssertLessThan(second.foldersRead, 10)
        assertConsistent(second.root)
    }

    func testDamagedSavedScanIsIgnored() throws {
        let store = makeStore()
        defer { try? store.deleteAll() }
        let session = scanned()
        save(session, to: store)
        let storeFolder = folder.deletingLastPathComponent()
            .appendingPathComponent(folder.lastPathComponent + "-store")
        for file in try files.contentsOfDirectory(at: storeFolder, includingPropertiesForKeys: nil)
        where file.pathExtension == "scan" {
            let data = try Data(contentsOf: file)
            try data.prefix(data.count / 2).write(to: file)
        }
        XCTAssertNil(store.load(session.root.name))
    }

    // MARK: - Lists

    func testOverviewFilters() throws {
        try write("a/movie.MP4", 30_000)
        let session = scanned()
        var criteria = FilterCriteria()
        func overview() -> Overview {
            Overview.make(of: session.root, criteria: criteria, metric: .logical, flag: CancelFlag())
        }
        XCTAssertNil(overview().filter)
        XCTAssertEqual(overview().largestFiles.map(\.name),
                       ["two.bin", "three.bin", "one.bin", "movie.MP4", "small.txt"])

        criteria.category = .video
        XCTAssertEqual(overview().filter?.total.logical, 30_000)
        XCTAssertEqual(overview().categories[.document]?.logical, 10, "other types stay visible")

        criteria = FilterCriteria()
        criteria.text = "DEEP"
        XCTAssertEqual(overview().largestFiles.map(\.name), ["two.bin"], "a matching folder brings its contents")

        criteria = FilterCriteria()
        criteria.minimumSize = 100_000
        XCTAssertEqual(overview().filter?.total.files, 2)
        XCTAssertEqual(overview().filter?.children(of: session.root).map(\.name).sorted(), ["a", "b"])
    }

    func testExport() throws {
        try write("odd \"name\",x.txt", 5)
        let session = scanned()
        let json = folder.appendingPathComponent("out.json"), csv = folder.appendingPathComponent("out.csv")
        try Exporter.export(session.root, as: .json, to: json)
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: json)) as? [String: Any])
        XCTAssertEqual(object["fileSize"] as? Int, 350_015)
        try Exporter.export(session.root, as: .csv, to: csv)
        let text = try String(contentsOf: csv, encoding: .utf8)
        XCTAssertTrue(text.contains("/odd \"\"name\"\",x.txt\",file,"))
    }

    // MARK: - Warnings

    func testPathWarnings() {
        func warning(_ path: String) -> Protection.Warning? { Protection.warning(for: path, home: "/Users/me") }
        XCTAssertEqual(warning("/System/Library"), .system("/System/Library"))
        XCTAssertEqual(warning("/Applications"), .system("/Applications"))
        XCTAssertNil(warning("/Applications/Some.app"))
        XCTAssertEqual(warning("/Users/me"), .personalFolder("/Users/me"))
        XCTAssertEqual(warning("/Users/me/Documents"), .personalFolder("/Users/me/Documents"))
        XCTAssertNil(warning("/Users/me/Documents/old"))
        XCTAssertNil(warning("/Users/me/Library/Caches/thing"))
        XCTAssertEqual(warning("/Users/me/Library/Mail"), .appLibrary("/Users/me/Library/Mail"))
        XCTAssertEqual(warning("/Users/me/Library/Mobile Documents/x"), .cloudFolder("/Users/me/Library/Mobile Documents/x"))
        XCTAssertEqual(warning("/Users/me/Pictures/P.photoslibrary/originals"),
                       .appLibrary("/Users/me/Pictures/P.photoslibrary/originals"))
        XCTAssertNil(warning("/private/tmp/x"))
    }
}
