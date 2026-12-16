import Foundation

/// Finds reasons to think twice before removing something.
public enum Protection {
    public enum Warning: Equatable, Sendable {
        case system(String)
        case personalFolder(String)
        case appLibrary(String)
        case cloudFolder(String)
        case gitUncommitted(String)
        case gitUnpushed(String)
        /// A repository whose state could not be determined.
        case gitUnknown(String)
    }

    /// What has to be looked at for the given items; needs the tree.
    public struct Findings: Sendable {
        var warnings: [Warning] = []
        var repositories: [String] = []
    }

    private static let maximumRepositories = 20
    private static let libraryExtensions: Set<String> = [
        "photoslibrary", "musiclibrary", "tvlibrary", "imovielibrary", "fcpbundle", "aplibrary", "theater",
    ]

    public static func inspect(_ nodes: [FileNode], home: String = NSHomeDirectory()) -> Findings {
        var findings = Findings()
        for node in nodes {
            let path = node.path
            if let warning = warning(for: path, home: home) { findings.warnings.append(warning) }
            if node.name == ".git", let parent = node.parent { findings.repositories.append(parent.path) }
            var stack = node.isDirectory ? [node] : []
            while let folder = stack.popLast() {
                for child in folder.children {
                    if child.name == ".git" {
                        if findings.repositories.count < maximumRepositories {
                            findings.repositories.append(folder.path)
                        }
                    } else if child.isDirectory {
                        if isLibrary(child.name) { findings.warnings.append(.appLibrary(child.path)) }
                        stack.append(child)
                    }
                }
            }
        }
        return findings
    }

    /// Adds the state of the repositories. Runs git, so call it in the background.
    /// Repositories that take longer than `timeLimit` in all are reported as unknown.
    public static func warnings(for findings: Findings, timeLimit: TimeInterval = 3) -> [Warning] {
        let repositories = findings.repositories
        let deadline = Date().addingTimeInterval(timeLimit)
        let lock = NSLock()
        var results = [Warning?](repeating: nil, count: repositories.count)
        DispatchQueue.concurrentPerform(iterations: repositories.count) { index in
            let warning = gitWarning(repositories[index], deadline: deadline)
            lock.lock()
            results[index] = warning
            lock.unlock()
        }
        return findings.warnings + results.compactMap { $0 }
    }

    private static func isLibrary(_ name: String) -> Bool {
        libraryExtensions.contains((name as NSString).pathExtension.lowercased())
    }

    static func warning(for path: String, home: String) -> Warning? {
        let temporary = ["/private/tmp", "/private/var/folders", "/private/var/tmp"]
        if temporary.contains(where: { path != $0 && isInside(path, $0) }) { return nil }
        let system = ["/System", "/Library", "/bin", "/sbin", "/private", "/usr", "/etc", "/var", "/cores", "/dev"]
        if path == "/" || path == "/Applications" || path == "/Users" || path == "/Volumes" || path == "/opt"
            || (system.contains { isInside(path, $0) } && !(path != "/usr/local" && isInside(path, "/usr/local"))) {
            return .system(path)
        }
        if (path as NSString).deletingLastPathComponent == "/Users" { return .personalFolder(path) }
        if path.split(separator: "/").contains(where: { isLibrary(String($0)) }) { return .appLibrary(path) }

        guard path != home, isInside(path, home) else { return path == home ? .personalFolder(path) : nil }
        let parts = path.dropFirst(home.count + 1).split(separator: "/").map(String.init)
        let standard: Set = ["Library", "Documents", "Desktop", "Downloads", "Pictures", "Movies", "Music",
                             "Public", "Applications"]
        if parts.count == 1 && standard.contains(parts[0]) { return .personalFolder(path) }
        guard parts[0] == "Library", parts.count > 1 else { return nil }
        switch parts[1] {
        case "Mobile Documents", "CloudStorage": return .cloudFolder(path)
        case "Caches", "Logs", "Developer": return parts.count > 2 || parts[1] != "Developer" ? nil : .appLibrary(path)
        default: return .appLibrary(path)
        }
    }

    // MARK: - Git

    /// Looked up directly because /usr/bin/git offers to install developer tools if missing.
    private static let git = [
        "/Library/Developer/CommandLineTools/usr/bin/git",
        "/Applications/Xcode.app/Contents/Developer/usr/bin/git",
        "/opt/homebrew/bin/git",
        "/usr/local/bin/git",
    ].first(where: FileManager.default.isExecutableFile)

    static func gitWarning(_ repository: String, deadline: Date) -> Warning? {
        // A repository's own settings can name programs that git would run, and the folder may
        // come from anywhere. Filters are the ones `status` uses, so leave such repositories alone.
        guard let settings = run(["config", "--list", "--show-scope", "--name-only"], in: repository, until: deadline),
              !settings.split(separator: "\n").contains(where: {
                  ($0.hasPrefix("local\t") || $0.hasPrefix("worktree\t")) && $0.contains("\tfilter.")
              }),
              let status = run(["status", "--porcelain", "--ignore-submodules=all"], in: repository, until: deadline)
        else { return .gitUnknown(repository) }
        if !status.isEmpty { return .gitUncommitted(repository) }
        guard let unpushed = run(["rev-list", "--count", "--branches", "--not", "--remotes"], in: repository, until: deadline)
        else { return .gitUnknown(repository) }
        return unpushed.trimmingCharacters(in: .whitespacesAndNewlines) == "0" ? nil : .gitUnpushed(repository)
    }

    private static func run(_ arguments: [String], in folder: String, until deadline: Date) -> String? {
        guard let git, deadline.timeIntervalSinceNow > 0 else { return nil }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: git)
        process.arguments = ["-C", folder, "-c", "core.fsmonitor=false", "-c", "core.hooksPath=/dev/null"] + arguments
        process.environment = [
            "HOME": NSHomeDirectory(), "LC_ALL": "C", "GIT_OPTIONAL_LOCKS": "0", "GIT_TERMINAL_PROMPT": "0",
            "GIT_NO_LAZY_FETCH": "1", "GIT_ALLOW_PROTOCOL": "none",
        ]
        let output = Pipe()
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        process.standardInput = FileHandle.nullDevice
        guard (try? process.run()) != nil else { return nil }
        DispatchQueue.global().asyncAfter(deadline: .now() + max(0, deadline.timeIntervalSinceNow)) {
            if process.isRunning { process.terminate() }
        }
        let data = output.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return process.terminationStatus == 0 ? String(decoding: data, as: UTF8.self) : nil
    }
}

/// Names an item on disk so that a path which meanwhile leads elsewhere is noticed.
public struct ItemIdentity: Equatable, Sendable {
    public struct Changed: Error {}

    public let path: String
    public let fileID: UInt64

    public init(_ node: FileNode) {
        path = node.path
        fileID = node.fileID
    }

    public func verify() throws {
        // A node that is no longer in a tree has no full path, only a name.
        guard path.hasPrefix("/") else { throw Changed() }
        var info = stat()
        guard lstat(path, &info) == 0 else {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
        guard fileID == 0 || UInt64(info.st_ino) == fileID else { throw Changed() }
    }
}
