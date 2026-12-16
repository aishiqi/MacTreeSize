import CoreServices
import Foundation

public final class CancelFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var cancelled = false

    public init() {}

    public var isCancelled: Bool {
        lock.lock()
        defer { lock.unlock() }
        return cancelled
    }

    public func cancel() {
        lock.lock()
        cancelled = true
        lock.unlock()
    }
}

/// The scanned tree of one folder, and the three ways to fill or update it:
/// a streaming full scan, a partial rescan of one folder, and an incremental refresh that
/// reads only folders macOS reported as changed.
@MainActor
public final class ScanSession {
    public enum Activity {
        case idle
        case scanning
        case rescanning(FileNode)
        case refreshing
    }

    public enum Outcome: Equatable {
        case finished
        case stopped
        /// The folder to scan no longer exists.
        case missing(String)
    }

    /// Kinds of background reading. Starting one cancels an earlier one of the same kind.
    public enum Analysis: Hashable, Sendable {
        case overview
        case save, export

        /// An export was asked for, so it is worth finishing even when the tree wants to change.
        /// Saving can be done again later.
        var isInterruptible: Bool { self != .export }
    }

    public let root: FileNode
    public private(set) var exclusions: Exclusions
    public private(set) var activity = Activity.idle
    /// Files read so far by the current or most recent operation.
    public private(set) var filesRead = 0
    /// Folders read by the current or most recent operation.
    public private(set) var foldersRead = 0
    /// A saved scan is on screen while macOS looks up what changed since.
    public private(set) var isCheckingHistory = false
    /// When everything in the tree was last known to be current.
    public private(set) var date: Date?

    /// The tree or the activity is different now.
    public var onUpdate: (() -> Void)?
    /// macOS reported changes on disk; `changedFolderCount` is different now.
    public var onChangesDetected: (() -> Void)?
    public var onFinish: ((Outcome) -> Void)?
    /// A rescan is about to empty this folder; its old contents can still be looked at.
    public var onWillClear: ((FileNode) -> Void)?

    private var watcher: ChangeWatcher!
    private var job: ScanJob?
    private var timer: Timer?
    private var changesInProgress: ChangeWatcher.Changes?
    private var operation = 0
    /// Folders a stopped scan missed and the current refresh does not read either.
    private var foldersToLeave: [FileNode] = []
    /// Names removed from folders whose listing may have been read before that.
    private var removedWhileListing: [ObjectIdentifier: Set<String>] = [:]

    /// The tree reflects every change up to this FSEvents id.
    private var eventID: UInt64
    /// What `eventID` becomes if the current operation succeeds.
    private var nextEventID: UInt64?
    private let savedScan: SavedScan?

    private var readers = 0
    private var analyses: [Analysis: CancelFlag] = [:]
    private var waitingChanges: [() -> Void] = []

    public init(url: URL, saved: SavedScan? = nil, exclusions: Exclusions = Exclusions()) {
        let path = Self.realPath(of: url)
        savedScan = saved?.root.name == path ? saved : nil
        self.exclusions = exclusions
        root = savedScan?.root ?? FileNode(name: path, kind: .directory)
        date = savedScan?.header.date
        eventID = FSEventsGetCurrentEventId()
        if let savedScan, savedScan.canBeUpdated(exclusions: exclusions) { eventID = savedScan.header.eventID }
        watcher = ChangeWatcher(rootPath: path, since: eventID, onChange: { [weak self] in
            DispatchQueue.main.async {
                MainActor.assumeIsolated { self?.onChangesDetected?() }
            }
        }, onHistoryDone: { [weak self] in
            DispatchQueue.main.async {
                MainActor.assumeIsolated { self?.historyDone() }
            }
        })
    }

    /// FSEvents reports real paths, so symlinks such as /tmp must be resolved up front.
    public static func realPath(of url: URL) -> String {
        guard let resolved = realpath(url.path, nil) else { return url.path }
        defer { free(resolved) }
        return String(cString: resolved)
    }

    public var isBusy: Bool {
        if case .idle = activity { return false }
        return true
    }

    public var isAnalyzing: Bool { readers > 0 }
    public var changedFolderCount: Int { watcher.count }
    /// True if a scan was stopped early, so some sizes are too small.
    public var isIncomplete: Bool { !isBusy && root.totals.pending > 0 }

    // MARK: - Operations

    /// Scans from scratch, or brings a saved scan up to date with as little work as possible.
    public func start() {
        guard let savedScan else { return startFullScan() }
        if savedScan.canBeUpdated(exclusions: exclusions) {
            isCheckingHistory = true  // `historyDone` continues.
            onUpdate?()
        } else {
            rescan(root)
        }
    }

    private func historyDone() {
        guard isCheckingHistory else { return }
        refreshChanges()
    }

    public func startFullScan() {
        change { [self] in
            guard !isBusy else { return }
            begin(.scanning)
            nextEventID = FSEventsGetCurrentEventId()
            run([(root, root.name)])
        }
    }

    /// Empties one folder and scans it again with everything below it, leaving the rest of the
    /// tree alone. Like a first scan, it fills in while it runs.
    public func rescan(_ folder: FileNode) {
        change { [self] in
            guard !isBusy, folder.isDirectory, !folder.isNotEntered, root.contains(folder) else { return }
            let path = folder.path
            onWillClear?(folder)
            folder.setChildren([], state: .pending)
            begin(.rescanning(folder))
            if folder === root { nextEventID = FSEventsGetCurrentEventId() }
            changesInProgress = watcher.take(under: path)
            run([(folder, path)])
        }
    }

    /// Re-reads only the folders that changed, and completes any that a stopped scan missed
    /// unless told to leave those alone.
    public func refreshChanges(resumingStoppedScan: Bool = true) {
        change { [self] in
            guard !isBusy else { return }
            foldersToLeave = resumingStoppedScan ? [] : root.pendingFolders()
            begin(.refreshing)
            startRefresh()
        }
    }

    /// Refreshes with some folders that are known to have changed, reported or not.
    public func refresh(folders: [String]) {
        watcher.putBack(.init(folders: Set(folders.filter { isInside($0, root.name) })))
        refreshChanges()
    }

    private func startRefresh() {
        watcher.flush()
        let changes = watcher.take(under: root.name)
        changesInProgress = changes
        nextEventID = changes.eventID
        for path in changes.subtrees {
            if let node = root.find(path: path), node.isDirectory, !node.isNotEntered {
                node.setChildren([], state: .pending)
            }
        }
        let folders = changes.folders.compactMap { path -> (node: FileNode, path: String)? in
            guard let node = root.find(path: path), node.isDirectory,
                  node.state == .scanned || node.state == .unreadable else { return nil }
            return (node, path)
        }

        removedWhileListing = [:]
        let current = operation
        let exclusions = exclusions
        DispatchQueue.global(qos: .userInitiated).async {
            let lock = NSLock()
            var listings: [ScanJob.Output] = []
            DispatchQueue.concurrentPerform(iterations: folders.count) { index in
                let result = DirectoryReader.list(folders[index].path, excluding: exclusions)
                lock.lock()
                listings.append(.init(folder: folders[index].node, result: result))
                lock.unlock()
            }
            let finished = listings
            DispatchQueue.main.async {
                MainActor.assumeIsolated { self.finishRefresh(finished, operation: current) }
            }
        }
    }

    private func finishRefresh(_ listings: [ScanJob.Output], operation expected: Int) {
        guard operation == expected, isBusy else { return }  // Stopped in the meantime.
        for listing in listings {
            foldersRead += 1
            switch listing.result {
            case .success(let children):
                filesRead += children.lazy.filter { !$0.isDirectory }.count
                let removed = removedWhileListing[ObjectIdentifier(listing.folder)] ?? []
                listing.folder.reconcile(with: removed.isEmpty ? children : children.filter { !removed.contains($0.name) })
            case .failure(let error) where error.code == ENOENT || error.code == ENOTDIR:
                // Its parent changed too, and that listing removes it.
                if listing.folder === root { return end(.missing(root.name)) }
            case .failure:
                listing.folder.setChildren([], state: .unreadable)
            }
        }
        // From here on, anything left undone is marked `.pending` in the tree itself.
        changesInProgress = nil
        let left = Set(foldersToLeave.map(ObjectIdentifier.init))
        foldersToLeave = []
        run(root.pendingFolders().filter { !left.contains(ObjectIdentifier($0)) }.map { ($0, $0.path) })
    }

    /// Stops the current operation. What was read so far stays, and `refreshChanges()` reads
    /// the rest.
    public func stop() {
        isCheckingHistory = false
        guard isBusy else { return }
        job?.cancel()
        if let job { apply(job.drain().outputs) }
        if let changesInProgress { watcher.putBack(changesInProgress) }
        end(.stopped)
    }

    /// Drops items that were deleted on disk. Works at any time, also during a scan.
    public func remove(_ nodes: [FileNode], completion: (() -> Void)? = nil) {
        change { [self] in
            let hadLinks = nodes.contains { $0.totals.linked > 0 }
            for node in nodes {
                guard let parent = node.parent else { continue }
                if case .refreshing = activity {
                    removedWhileListing[ObjectIdentifier(parent), default: []].insert(node.name)
                }
                parent.remove(node)
            }
            if hadLinks { root.countLinkedFilesOnce() }
            onUpdate?()
            completion?()
        }
    }

    /// Applies new exclusions, which can affect any folder, by scanning again.
    public func setExclusions(_ new: Exclusions) {
        guard new != exclusions else { return }
        stop()
        exclusions = new
        rescan(root)
    }

    // MARK: - Reading the tree in the background

    /// Runs `work` on a background thread while the tree is guaranteed not to change.
    /// Afterwards either `completion` or, if the tree had to change meanwhile, `cancelled` is
    /// called. Returns false while a scan is under way; ask again when it has finished.
    @discardableResult
    public func analyze<T>(_ kind: Analysis, _ work: @escaping @Sendable (FileNode, CancelFlag) -> T,
                           completion: @escaping @MainActor (T) -> Void,
                           cancelled: @escaping @MainActor () -> Void = {}) -> Bool {
        guard !isBusy, waitingChanges.isEmpty else { return false }
        analyses[kind]?.cancel()
        let flag = CancelFlag()
        analyses[kind] = flag
        readers += 1
        let root = root
        DispatchQueue.global(qos: .userInitiated).async {
            let result = work(root, flag)
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    self.readers -= 1
                    if self.analyses[kind] === flag { self.analyses[kind] = nil }
                    if flag.isCancelled { cancelled() } else { completion(result) }
                    if self.readers == 0 {
                        let changes = self.waitingChanges
                        self.waitingChanges = []
                        changes.forEach { $0() }
                    }
                    self.onChangesDetected?()
                }
            }
        }
        return true
    }

    /// Runs a change to the tree as soon as no background thread is reading it.
    private func change(_ action: @escaping () -> Void) {
        guard readers > 0 else { return action() }
        for (kind, flag) in analyses where kind.isInterruptible { flag.cancel() }
        waitingChanges.append(action)
    }

    /// Saves the tree so that it can be shown at once next time.
    public func save(to store: ScanStore, cancelled: @escaping @MainActor () -> Void = {},
                     completion: @escaping @MainActor () -> Void = {}) {
        guard !isIncomplete, let date else { return }
        let header = SavedScan.Header(path: root.name, date: date, eventID: eventID,
                                      volumeID: SavedScan.volumeID(for: root.name),
                                      exclusions: exclusions.entries)
        analyze(.save, { root, flag in store.save(root, header: header, flag: flag) },
                completion: completion, cancelled: cancelled)
    }

    // MARK: - Internals

    private func begin(_ newActivity: Activity) {
        operation += 1
        activity = newActivity
        isCheckingHistory = false
        filesRead = 0
        foldersRead = 0
        nextEventID = nil
        onUpdate?()
    }

    private func run(_ folders: [(node: FileNode, path: String)]) {
        let job = ScanJob(folders: folders, exclusions: exclusions)
        self.job = job
        job.start()
        // A default-mode timer pauses while a menu is open, so rows never move under it.
        let timer = Timer(timeInterval: 0.1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
        RunLoop.main.add(timer, forMode: .default)
        self.timer = timer
    }

    private func tick() {
        guard let job else { return }
        let (outputs, finished) = job.drain()
        if case .rescanning(let folder) = activity,
           let own = outputs.first(where: { $0.folder === folder }),
           case .failure(let error) = own.result, error.code == ENOENT || error.code == ENOTDIR {
            let path = folder.path
            job.cancel()
            folder.parent?.remove(folder)
            return end(.missing(path))
        }
        apply(outputs)
        if finished {
            if root.state == .unreadable && !FileManager.default.fileExists(atPath: root.name) {
                return end(.missing(root.name))
            }
            end(.finished)
        } else if !outputs.isEmpty {
            onUpdate?()
        }
    }

    private func apply(_ outputs: [ScanJob.Output]) {
        for output in outputs {
            foldersRead += 1
            switch output.result {
            case .success(let children):
                filesRead += children.lazy.filter { !$0.isDirectory }.count
                output.folder.setChildren(children)
            case .failure(let error) where error.code == ENOENT && output.folder.parent != nil:
                // Deleted while the scan was running.
                output.folder.parent?.remove(output.folder)
            case .failure:
                output.folder.setChildren([], state: .unreadable)
            }
        }
    }

    private func end(_ outcome: Outcome) {
        timer?.invalidate()
        timer = nil
        job = nil
        changesInProgress = nil
        root.countLinkedFilesOnce()
        var coversEverything = true
        if case .rescanning(let folder) = activity { coversEverything = folder === root }
        if outcome == .finished && coversEverything && root.totals.pending == 0 {
            date = Date()
            // Without a new id the old one stays, which only means re-reading a little more.
            if let nextEventID { eventID = nextEventID }
        }
        activity = .idle
        onUpdate?()
        onFinish?(outcome)
    }
}
