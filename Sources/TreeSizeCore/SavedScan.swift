import CoreServices
import CryptoKit
import Foundation

/// A scan read back from disk.
public struct SavedScan: @unchecked Sendable {
    public struct Header: Codable, Sendable {
        var version = 1
        public let path: String
        public let date: Date
        let eventID: UInt64
        /// Identifies the volume's FSEvents log; ids from another log mean nothing.
        let volumeID: String?
        let exclusions: [String]
    }

    public let header: Header
    public let root: FileNode

    /// Whether reading only the changes since the scan is enough to bring it up to date.
    func canBeUpdated(exclusions current: Exclusions) -> Bool {
        // macOS prunes its change log, so old ids cannot be trusted.
        let isRecent = Date().timeIntervalSince(header.date) < 30 * 24 * 3600
        return isRecent && header.volumeID != nil && header.volumeID == Self.volumeID(for: header.path)
            && header.eventID <= FSEventsGetCurrentEventId() && header.exclusions == current.entries
    }

    static func volumeID(for path: String) -> String? {
        var info = stat()
        // "/" itself is the sealed system volume; everything that changes is on the data volume.
        guard stat(path == "/" ? "/System/Volumes/Data" : path, &info) == 0,
              let uuid = FSEventsCopyUUIDForDevice(info.st_dev) else { return nil }
        return CFUUIDCreateString(nil, uuid) as String
    }
}

/// Keeps the newest scan of each folder.
public struct ScanStore: Sendable {
    private let folder: URL

    public init(folder: URL) {
        self.folder = folder
    }

    public static let standard = ScanStore(
        folder: FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("MacTreeSize/Scans", isDirectory: true))

    private static func key(_ path: String) -> String {
        SHA256.hash(data: Data(path.utf8)).prefix(16).map { String(format: "%02x", $0) }.joined()
    }

    private func latestURL(_ path: String) -> URL {
        folder.appendingPathComponent(Self.key(path) + ".scan")
    }

    /// Leaves the previous scan in place if it is cancelled.
    func save(_ root: FileNode, header: SavedScan.Header, flag: CancelFlag = CancelFlag()) {
        write(root, header, to: latestURL(header.path), flag: flag)
    }

    public func load(_ path: String) -> SavedScan? { read(latestURL(path)) }

    /// A saved scan as listed in Settings.
    public struct Entry: Identifiable, Sendable {
        let url: URL
        /// The scanned folder, or nil if the file cannot be read (any more).
        public let path: String?
        public let date: Date
        /// Space the saved scan itself takes up.
        public let fileSize: Int64

        public var id: URL { url }
    }

    /// All saved scans, newest first. Reads only the start of each file.
    public func entries() -> [Entry] {
        let keys: Set<URLResourceKey> = [.fileSizeKey, .contentModificationDateKey]
        let files = (try? FileManager.default.contentsOfDirectory(
            at: folder, includingPropertiesForKeys: Array(keys), options: .skipsHiddenFiles)) ?? []
        return files.filter { $0.pathExtension == "scan" }.map { url in
            let values = try? url.resourceValues(forKeys: keys)
            let header = readHeader(url)
            return Entry(url: url, path: header?.path, date: header?.date ?? values?.contentModificationDate ?? .distantPast,
                         fileSize: Int64(values?.fileSize ?? 0))
        }.sorted { $0.date > $1.date }
    }

    /// Deletes these scans. Those that are gone already are fine.
    public func delete(_ entries: [Entry]) throws {
        for entry in entries {
            do {
                try FileManager.default.removeItem(at: entry.url)
            } catch CocoaError.fileNoSuchFile {}
        }
    }

    public func deleteAll() throws {
        if FileManager.default.fileExists(atPath: folder.path) {
            try FileManager.default.removeItem(at: folder)
        }
    }

    // MARK: - File format: length of header, JSON header, compressed nodes

    private func write(_ root: FileNode, _ header: SavedScan.Header, to url: URL, flag: CancelFlag) {
        var writer = NodeWriter(flag: flag)
        writer.write(root)
        guard !flag.isCancelled, let json = try? JSONEncoder().encode(header),
              let body = try? (Data(writer.bytes) as NSData).compressed(using: .lz4) else { return }
        var file = withUnsafeBytes(of: UInt32(json.count).littleEndian) { Data($0) }
        file.append(json)
        file.append(body as Data)
        // File names are private, so other users get no access.
        let files = FileManager.default
        try? files.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true,
                                   attributes: [.posixPermissions: 0o700])
        try? file.write(to: url, options: .atomic)
        try? files.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    }

    private func headerLength(_ start: Data) -> Int {
        Int(start.prefix(4).reversed().reduce(UInt32(0)) { $0 << 8 | UInt32($1) })
    }

    private func decodeHeader(_ json: Data) -> SavedScan.Header? {
        guard let header = try? JSONDecoder().decode(SavedScan.Header.self, from: json),
              header.version == 1 else { return nil }
        return header
    }

    private func readHeader(_ url: URL) -> SavedScan.Header? {
        guard let file = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? file.close() }
        guard let start = try? file.read(upToCount: 4), start.count == 4 else { return nil }
        // A damaged file may claim any length; real headers are far smaller than this.
        let length = headerLength(start)
        guard length < 10_000_000, let json = try? file.read(upToCount: length), json.count == length else { return nil }
        return decodeHeader(json)
    }

    private func read(_ url: URL) -> SavedScan? {
        guard let file = try? Data(contentsOf: url), file.count > 4 else { return nil }
        let length = headerLength(file)
        guard file.count > 4 + length, let header = decodeHeader(file.subdata(in: 4..<4 + length)),
              let body = try? (file.subdata(in: 4 + length..<file.count) as NSData).decompressed(using: .lz4)
        else { return nil }
        let root = (body as Data).withUnsafeBytes { bytes -> FileNode? in
            var reader = NodeReader(bytes: bytes)
            return reader.read()
        }
        guard let root, root.name == header.path else { return nil }
        return SavedScan(header: header, root: root)
    }
}

private struct NodeWriter {
    let flag: CancelFlag
    var bytes: [UInt8] = []

    private mutating func append<T>(_ value: T) {
        withUnsafeBytes(of: value) { bytes.append(contentsOf: $0) }
    }

    mutating func write(_ node: FileNode) {
        // Checked per folder only; a cancelled result is incomplete and must not be used.
        guard !node.isDirectory || !flag.isCancelled else { return }
        bytes.append(node.kind.rawValue | node.state.rawValue << 2 | (node.link == nil ? 0 : 0x80))
        append(node.fileID)
        append(node.modified.timeIntervalSinceReferenceDate)
        append(node.totals.allocated)
        append(node.totals.logical)
        let name = Array(node.name.utf8)
        append(UInt32(name.count))
        bytes.append(contentsOf: name)
        if let link = node.link {
            append(link.device)
            append(link.allocated)
            append(link.logical)
        }
        guard node.isDirectory else { return }
        append(node.totals.files)
        append(node.totals.unreadable)
        append(node.totals.pending)
        append(node.totals.linked)
        append(UInt32(node.children.count))
        for child in node.children { write(child) }
    }
}

private struct NodeReader {
    let bytes: UnsafeRawBufferPointer
    var offset = 0

    init(bytes: UnsafeRawBufferPointer) { self.bytes = bytes }

    private mutating func next<T>(_ type: T.Type) -> T? {
        let size = MemoryLayout<T>.size
        guard bytes.count - offset >= size else { return nil }
        defer { offset += size }
        return bytes.loadUnaligned(fromByteOffset: offset, as: type)
    }

    /// Returns nil for a damaged file.
    mutating func read() -> FileNode? {
        guard let flags = next(UInt8.self),
              let kind = FileNode.Kind(rawValue: flags & 0x3),
              let state = FileNode.State(rawValue: flags >> 2 & 0x7),
              let fileID = next(UInt64.self), let modified = next(Double.self),
              let allocated = next(Int64.self), let logical = next(Int64.self),
              let nameLength = next(UInt32.self), bytes.count - offset >= Int(nameLength) else { return nil }
        let name = String(decoding: bytes[offset..<offset + Int(nameLength)], as: UTF8.self)
        offset += Int(nameLength)
        var link: LinkInfo?
        if flags & 0x80 != 0 {
            guard let device = next(Int32.self), let linkAllocated = next(Int64.self),
                  let linkLogical = next(Int64.self) else { return nil }
            link = LinkInfo(device: device, allocated: linkAllocated, logical: linkLogical)
        }
        let node = FileNode(name: name, kind: kind, fileID: fileID,
                            modified: Date(timeIntervalSinceReferenceDate: modified),
                            allocatedSize: allocated, logicalSize: logical, state: state, link: link)
        guard kind == .directory else { return node }
        guard let files = next(Int32.self), let unreadable = next(Int32.self), let pending = next(Int32.self),
              let linked = next(Int32.self), let count = next(UInt32.self) else { return nil }
        node.totals.files = files
        node.totals.unreadable = unreadable
        node.totals.pending = pending
        node.totals.linked = linked
        node.children.reserveCapacity(min(Int(count), bytes.count - offset))
        for _ in 0..<count {
            guard let child = read() else { return nil }
            child.parent = node
            node.children.append(child)
        }
        return node
    }
}
