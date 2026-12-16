import Foundation

public enum ExportFormat: String, Sendable { case csv, json }

public enum Exporter {
    public static func export(_ folder: FileNode, as format: ExportFormat, to url: URL) throws {
        guard FileManager.default.createFile(atPath: url.path, contents: nil) else {
            throw CocoaError(.fileWriteUnknown, userInfo: [NSFilePathErrorKey: url.path])
        }
        var output = Output(file: try FileHandle(forWritingTo: url))
        switch format {
        case .csv:
            output.text += "Path,Kind,Size on Disk,File Size,Files,Modified\r\n"
            try writeCSV(folder, folder.path, to: &output)
        case .json:
            try writeJSON(folder, name: folder.path, to: &output)
            output.text += "\n"
        }
        try output.flush()
        try output.file.close()
    }

    private struct Output {
        let file: FileHandle
        var text = ""

        mutating func flushIfLarge() throws {
            if text.utf8.count > 1 << 20 { try flush() }
        }

        mutating func flush() throws {
            try file.write(contentsOf: Data(text.utf8))
            text = ""
        }
    }

    private static func kind(_ node: FileNode) -> String {
        switch node.kind {
        case .file: "file"
        case .directory: "folder"
        case .symlink: "symlink"
        case .other: "other"
        }
    }

    private static func date(_ node: FileNode) -> String {
        node.modified == .distantPast ? "" : node.modified.formatted(.iso8601)
    }

    private static func writeCSV(_ node: FileNode, _ path: String, to output: inout Output) throws {
        let quoted = "\"" + path.replacingOccurrences(of: "\"", with: "\"\"") + "\""
        output.text += "\(quoted),\(kind(node)),\(node.allocatedSize),\(node.logicalSize),\(node.fileCount),\(date(node))\r\n"
        try output.flushIfLarge()
        for child in node.childrenSortedBySize(.allocated) {
            try writeCSV(child, joinPath(path, child.name), to: &output)
        }
    }

    private static func writeJSON(_ node: FileNode, name: String, to output: inout Output) throws {
        output.text += "{\"name\":\(quote(name)),\"kind\":\"\(kind(node))\",\"sizeOnDisk\":\(node.allocatedSize),"
            + "\"fileSize\":\(node.logicalSize),\"modified\":\"\(date(node))\""
        if node.isDirectory {
            output.text += ",\"files\":\(node.fileCount),\"children\":["
            for (index, child) in node.childrenSortedBySize(.allocated).enumerated() {
                output.text += index == 0 ? "\n" : ",\n"
                try writeJSON(child, name: child.name, to: &output)
            }
            output.text += "]"
        }
        output.text += "}"
        try output.flushIfLarge()
    }

    private static func quote(_ text: String) -> String {
        var result = "\""
        for scalar in text.unicodeScalars {
            switch scalar {
            case "\"": result += "\\\""
            case "\\": result += "\\\\"
            case _ where scalar.value < 0x20: result += String(format: "\\u%04x", scalar.value)
            default: result.unicodeScalars.append(scalar)
            }
        }
        return result + "\""
    }
}
