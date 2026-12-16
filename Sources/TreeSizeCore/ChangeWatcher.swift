import CoreServices
import Foundation

/// Collects, through FSEvents, which folders changed since they were last scanned.
final class ChangeWatcher: @unchecked Sendable {
    struct Changes {
        /// Folders whose direct contents changed.
        var folders: Set<String> = []
        /// Folders for which macOS lost track of details, so everything below is suspect.
        var subtrees: Set<String> = []
        /// Everything up to this FSEvents id is covered once these changes are processed.
        var eventID: UInt64?
    }

    private final class WeakBox {
        weak var watcher: ChangeWatcher?
        init(watcher: ChangeWatcher) { self.watcher = watcher }
    }

    private let rootPath: String
    private let queue = DispatchQueue(label: "MacTreeSize.ChangeWatcher")
    private let lock = NSLock()
    private var changes = Changes()
    private var historyDone = false
    private var newestEventID: UInt64 = 0
    private var stream: FSEventStreamRef?
    private let onChange: @Sendable () -> Void
    private let onHistoryDone: @Sendable () -> Void

    /// Reports changes made after event `since`, including those from before the app started.
    init(rootPath: String, since: UInt64, onChange: @escaping @Sendable () -> Void,
         onHistoryDone: @escaping @Sendable () -> Void) {
        self.rootPath = rootPath
        self.onChange = onChange
        self.onHistoryDone = onHistoryDone
        // The stream owns a box with a weak reference, so a callback that is already under way
        // on `queue` is harmless while the watcher goes away.
        let box = Unmanaged.passRetained(WeakBox(watcher: self))
        var context = FSEventStreamContext(
            version: 0, info: box.toOpaque(),
            retain: { info in
                _ = Unmanaged<WeakBox>.fromOpaque(info!).retain()
                return info
            },
            release: { Unmanaged<WeakBox>.fromOpaque($0!).release() },
            copyDescription: nil)
        defer { box.release() }
        let callback: FSEventStreamCallback = { _, info, count, paths, flags, ids in
            guard let watcher = Unmanaged<WeakBox>.fromOpaque(info!).takeUnretainedValue().watcher else { return }
            let paths = Unmanaged<CFArray>.fromOpaque(paths).takeUnretainedValue() as! [String]
            watcher.record((0..<count).map { (paths[$0], flags[$0], ids[$0]) })
        }
        stream = FSEventStreamCreate(nil, callback, &context, [rootPath] as CFArray,
                                     since, 1.0,
                                     FSEventStreamCreateFlags(kFSEventStreamCreateFlagUseCFTypes))
        if let stream {
            FSEventStreamSetDispatchQueue(stream, queue)
            FSEventStreamStart(stream)
        }
    }

    deinit {
        guard let stream else { return }
        FSEventStreamStop(stream)
        FSEventStreamInvalidate(stream)
        FSEventStreamRelease(stream)
    }

    private func record(_ events: [(path: String, flags: FSEventStreamEventFlags, id: UInt64)]) {
        func has(_ flags: FSEventStreamEventFlags, _ flag: Int) -> Bool {
            flags & FSEventStreamEventFlags(flag) != 0
        }
        var finishedHistory = false
        lock.lock()
        for event in events {
            if has(event.flags, kFSEventStreamEventFlagHistoryDone) {
                // A marker without a meaningful path.
                finishedHistory = true
                historyDone = true
                continue
            }
            newestEventID = max(newestEventID, event.id)
            let path = normalize(event.path)
            if has(event.flags, kFSEventStreamEventFlagEventIdsWrapped) {
                changes.subtrees.insert(rootPath)
            } else if has(event.flags, kFSEventStreamEventFlagMustScanSubDirs) {
                // The reported folder may lie above the scanned one.
                changes.subtrees.insert(isInside(path, rootPath) ? path : rootPath)
            } else if isInside(path, rootPath) {
                changes.folders.insert(path)
            }
        }
        lock.unlock()
        onChange()
        if finishedHistory { onHistoryDone() }
    }

    private func normalize(_ path: String) -> String {
        var path = path
        while path.count > 1 && path.hasSuffix("/") { path.removeLast() }
        let dataVolume = "/System/Volumes/Data"
        if path.hasPrefix(dataVolume + "/") && !isInside(rootPath, dataVolume) {
            path.removeFirst(dataVolume.count)
        }
        return path
    }

    var count: Int {
        lock.lock()
        defer { lock.unlock() }
        return changes.folders.count + changes.subtrees.count
    }

    /// Delivers events macOS is still holding back. Must not be called on `queue`.
    func flush() {
        if let stream { FSEventStreamFlushSync(stream) }
    }

    /// Removes and returns recorded changes at or below `path`.
    func take(under path: String) -> Changes {
        lock.lock()
        defer { lock.unlock() }
        var taken = Changes()
        taken.folders = changes.folders.filter { isInside($0, path) }
        taken.subtrees = changes.subtrees.filter { isInside($0, path) }
        changes.folders.subtract(taken.folders)
        changes.subtrees.subtract(taken.subtrees)
        // Past events may arrive out of order, so the id means nothing until all are in.
        if historyDone && newestEventID > 0 { taken.eventID = newestEventID }
        return taken
    }

    /// Adds changes, such as taken ones that could not be processed after all.
    func putBack(_ taken: Changes) {
        lock.lock()
        changes.folders.formUnion(taken.folders)
        changes.subtrees.formUnion(taken.subtrees)
        lock.unlock()
    }
}
