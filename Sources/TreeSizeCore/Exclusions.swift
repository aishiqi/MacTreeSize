import Foundation

/// Folders the user does not want scanned: full paths, or names that apply anywhere.
public struct Exclusions: Equatable, Sendable {
    public let entries: [String]
    private let paths: Set<String>
    private let names: Set<String>

    public init(_ lines: [String] = []) {
        entries = lines.map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        var paths = Set<String>(), names = Set<String>()
        for entry in entries {
            if entry.hasPrefix("/") || entry.hasPrefix("~") {
                var path = (entry as NSString).expandingTildeInPath
                while path.count > 1 && path.hasSuffix("/") { path.removeLast() }
                paths.insert(path)
            } else {
                names.insert(entry)
            }
        }
        self.paths = paths
        self.names = names
    }

    var isEmpty: Bool { entries.isEmpty }

    func contains(_ name: String, in folder: String) -> Bool {
        names.contains(name) || (!paths.isEmpty && paths.contains(joinPath(folder, name)))
    }
}
