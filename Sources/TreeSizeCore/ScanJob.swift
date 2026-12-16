import Foundation

/// Reads whole folder trees on several threads. It never changes the tree: results wait in
/// a queue that the owner drains on the main thread, which is how totals grow live.
final class ScanJob: @unchecked Sendable {
    struct Output {
        let folder: FileNode
        let result: Result<[FileNode], ReadError>
    }

    private let condition = NSCondition()
    private var work: [(node: FileNode, path: String)]
    private var unfinished: Int
    private var outputs: [Output] = []
    private var cancelled = false

    private let exclusions: Exclusions

    init(folders: [(node: FileNode, path: String)], exclusions: Exclusions) {
        self.exclusions = exclusions
        work = folders
        unfinished = folders.count
    }

    func start() {
        for _ in 0..<max(2, min(8, ProcessInfo.processInfo.activeProcessorCount)) {
            let thread = Thread { self.runWorker() }
            thread.qualityOfService = .userInitiated
            thread.start()
        }
    }

    func cancel() {
        condition.lock()
        cancelled = true
        work.removeAll()
        condition.broadcast()
        condition.unlock()
    }

    /// Returns results gathered since the last call, and whether these are the last ones.
    func drain() -> (outputs: [Output], finished: Bool) {
        condition.lock()
        defer { condition.unlock() }
        defer { outputs = [] }
        return (outputs, unfinished == 0)
    }

    private func runWorker() {
        while true {
            condition.lock()
            while work.isEmpty && unfinished > 0 && !cancelled { condition.wait() }
            guard !cancelled, let item = work.popLast() else {
                condition.unlock()
                return
            }
            condition.unlock()

            autoreleasepool {
                let result = DirectoryReader.list(item.path, excluding: exclusions)
                var subfolders: [(node: FileNode, path: String)] = []
                if case .success(let children) = result {
                    for child in children where child.state == .pending {
                        subfolders.append((child, joinPath(item.path, child.name)))
                    }
                }
                condition.lock()
                if !cancelled {
                    outputs.append(Output(folder: item.node, result: result))
                    work.append(contentsOf: subfolders)
                    unfinished += subfolders.count - 1
                    if unfinished == 0 || !subfolders.isEmpty { condition.broadcast() }
                }
                condition.unlock()
            }
        }
    }
}
