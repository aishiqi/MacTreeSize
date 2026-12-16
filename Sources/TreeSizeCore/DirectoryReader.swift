import Darwin
import Foundation

struct ReadError: Error {
    let code: Int32
}

/// Lists one folder with `getattrlistbulk`, which returns names and sizes together and so
/// avoids a `stat` call per file.
enum DirectoryReader {
    private static let bufferSize = 256 * 1024

    /// Without this, merely listing an iCloud folder could make macOS download it.
    static let disableCloudDownloads: Void = {
        _ = setiopolicy_np(IOPOL_TYPE_VFS_MATERIALIZE_DATALESS_FILES, IOPOL_SCOPE_PROCESS,
                           IOPOL_MATERIALIZE_DATALESS_FILES_OFF)
    }()

    /// As `list(_:)`, with the user's excluded folders marked so that nobody enters them.
    static func list(_ path: String, excluding exclusions: Exclusions) -> Result<[FileNode], ReadError> {
        list(path).map { children in
            if !exclusions.isEmpty {
                for child in children where child.isDirectory && exclusions.contains(child.name, in: path) {
                    child.exclude()
                }
            }
            return children
        }
    }

    static func list(_ path: String) -> Result<[FileNode], ReadError> {
        _ = disableCloudDownloads
        let fd = open(path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard fd >= 0 else { return .failure(ReadError(code: errno)) }
        defer { close(fd) }

        func bits<T: BinaryInteger>(_ values: T...) -> attrgroup_t {
            values.reduce(0) { $0 | attrgroup_t(truncatingIfNeeded: $1) }
        }
        var request = attrlist()
        request.bitmapcount = UInt16(ATTR_BIT_MAP_COUNT)
        request.commonattr = bits(ATTR_CMN_RETURNED_ATTRS) | bits(ATTR_CMN_ERROR) | bits(ATTR_CMN_NAME)
            | bits(ATTR_CMN_DEVID) | bits(ATTR_CMN_OBJTYPE) | bits(ATTR_CMN_MODTIME) | bits(ATTR_CMN_FLAGS) | bits(ATTR_CMN_FILEID)
        request.dirattr = bits(ATTR_DIR_MOUNTSTATUS)
        request.fileattr = bits(ATTR_FILE_LINKCOUNT) | bits(ATTR_FILE_TOTALSIZE) | bits(ATTR_FILE_ALLOCSIZE)

        let buffer = UnsafeMutableRawPointer.allocate(byteCount: bufferSize, alignment: 8)
        defer { buffer.deallocate() }
        var nodes: [FileNode] = []
        while true {
            let count = getattrlistbulk(fd, &request, buffer, bufferSize, 0)
            if count == 0 { return .success(nodes) }
            if count < 0 {
                if errno == EINTR { continue }
                return .failure(ReadError(code: errno))
            }
            var entry = UnsafeRawPointer(buffer)
            for _ in 0..<count {
                if let node = parse(entry) { nodes.append(node) }
                entry += Int(entry.loadUnaligned(as: UInt32.self))
            }
        }
    }

    /// Attributes are packed in a fixed order, and only those flagged as returned are present.
    private static func parse(_ entry: UnsafeRawPointer) -> FileNode? {
        var cursor = entry + MemoryLayout<UInt32>.size
        func read<T>(_ type: T.Type) -> T {
            defer { cursor += MemoryLayout<T>.size }
            return cursor.loadUnaligned(as: type)
        }
        func has<T: BinaryInteger>(_ set: attrgroup_t, _ flag: T) -> Bool {
            set & attrgroup_t(truncatingIfNeeded: flag) != 0
        }

        let returned = read(attribute_set_t.self)
        if has(returned.commonattr, ATTR_CMN_ERROR) { _ = read(UInt32.self) }
        guard has(returned.commonattr, ATTR_CMN_NAME) else { return nil }
        let nameStart = cursor
        let nameRef = read(attrreference_t.self)
        let name = String(cString: (nameStart + Int(nameRef.attr_dataoffset)).assumingMemoryBound(to: CChar.self))

        let device = has(returned.commonattr, ATTR_CMN_DEVID) ? read(Int32.self) : 0
        let type = has(returned.commonattr, ATTR_CMN_OBJTYPE) ? read(UInt32.self) : 0
        var modified = Date.distantPast
        if has(returned.commonattr, ATTR_CMN_MODTIME) {
            let time = read(timespec.self)
            modified = Date(timeIntervalSince1970: Double(time.tv_sec) + Double(time.tv_nsec) / 1e9)
        }
        let flags = has(returned.commonattr, ATTR_CMN_FLAGS) ? read(UInt32.self) : 0
        let fileID = has(returned.commonattr, ATTR_CMN_FILEID) ? read(UInt64.self) : 0

        if type == VDIR.rawValue {
            let mount = has(returned.dirattr, ATTR_DIR_MOUNTSTATUS) ? read(UInt32.self) : 0
            let isOtherVolume = mount & UInt32(DIR_MNTSTATUS_MNTPOINT | DIR_MNTSTATUS_TRIGGER) != 0
            let isCloudOnly = flags & UInt32(SF_DATALESS) != 0
            return FileNode(name: name, kind: .directory, fileID: fileID, modified: modified,
                            state: isOtherVolume || isCloudOnly ? .skipped : .pending)
        }

        let linkCount = has(returned.fileattr, ATTR_FILE_LINKCOUNT) ? read(UInt32.self) : 1
        let logical = has(returned.fileattr, ATTR_FILE_TOTALSIZE) ? read(Int64.self) : 0
        let allocated = has(returned.fileattr, ATTR_FILE_ALLOCSIZE) ? read(Int64.self) : 0
        let kind: FileNode.Kind = type == VREG.rawValue ? .file : type == VLNK.rawValue ? .symlink : .other
        return FileNode(name: name, kind: kind, fileID: fileID, modified: modified,
                        allocatedSize: allocated, logicalSize: logical,
                        link: linkCount > 1
                            ? LinkInfo(device: device, allocated: allocated, logical: logical) : nil)
    }
}
