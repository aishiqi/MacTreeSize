import Foundation

/// A coarse file type, judged by the file name extension.
public enum FileCategory: String, CaseIterable, Sendable {
    case video, image, audio, document, archive, code, app, other

    private static let extensions: [FileCategory: String] = [
        .video: "mp4 mov m4v mkv avi wmv flv webm mpg mpeg mts m2ts 3gp vob braw r3d",
        .image: "jpg jpeg png gif heic heif tif tiff bmp webp svg psd ai raw dng cr2 cr3 nef arw raf ico icns xcf avif",
        .audio: "mp3 m4a wav aif aiff flac aac ogg opus wma caf mid midi",
        .document: "pdf doc docx xls xlsx ppt pptx pages numbers key txt rtf md csv tsv epub mobi odt ods odp html htm tex",
        .archive: "zip rar 7z tar gz tgz bz2 xz zst lz4 dmg iso pkg jar war sparseimage sparsebundle xip cab",
        .code: "swift c h cc cpp cxx hpp m mm js mjs cjs ts tsx jsx py pyc rb go rs java kt scala php sh zsh pl lua r "
            + "sql json yaml yml toml xml css scss less vue ipynb map lock gradle cmake plist strings",
        .app: "app dylib so a o framework exe dll bin rlib rmeta wasm node car nib metallib",
    ]

    private static let byExtension: [String: FileCategory] = {
        var result: [String: FileCategory] = [:]
        for (category, list) in extensions {
            for item in list.split(separator: " ") { result[String(item)] = category }
        }
        return result
    }()

    public init(fileName: String) {
        let utf8 = fileName.utf8
        guard let dot = utf8.lastIndex(of: UInt8(ascii: ".")), dot != utf8.startIndex,
              utf8.distance(from: dot, to: utf8.endIndex) <= 13 else {
            self = .other
            return
        }
        self = Self.byExtension[fileName[fileName.index(after: dot)...].lowercased()] ?? .other
    }
}
