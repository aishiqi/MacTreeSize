import AppKit
import XCTest
@testable import MacTreeSize

@MainActor
final class LanguageTests: XCTestCase {
    func testFollowsSystemUnlessChosen() {
        XCTAssertEqual(Language.system.translation(systemLanguages: ["zh-Hans-US", "en-US"]), "zh-Hans")
        XCTAssertEqual(Language.system.translation(systemLanguages: ["en-GB", "zh-Hans"]), "en")
        XCTAssertEqual(Language.system.translation(systemLanguages: ["fr-FR"]), "en")
        XCTAssertEqual(Language.english.translation(systemLanguages: ["zh-Hans-CN"]), "en")
        XCTAssertEqual(Language.simplifiedChinese.translation(systemLanguages: ["en-US"]), "zh-Hans")
    }

    func testChoiceIsStoredWithoutTouchingOtherSettings() {
        let domain = "LanguageTests-\(UUID().uuidString)"
        defer { UserDefaults.standard.removePersistentDomain(forName: domain) }
        UserDefaults.standard.setPersistentDomain(["other": 1], forName: domain)
        XCTAssertEqual(Language.chosen(in: domain), .system)
        for language in [Language.simplifiedChinese, .english, .system] {
            Language.choose(language, in: domain)
            XCTAssertEqual(Language.chosen(in: domain), language)
        }
        let left = UserDefaults.standard.persistentDomain(forName: domain)
        XCTAssertEqual(left?.keys.sorted(), ["other"], "following the system leaves nothing behind")
    }

    func testSettingsOfferAllLanguages() {
        let settings = SettingsWindowController()
        XCTAssertEqual(settings.languages.itemTitles, ["Same as System", "English", "简体中文"])
    }

    /// Every text in the code has a Chinese translation with the same placeholders.
    func testChineseIsComplete() throws {
        let project = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent()
        let table = project.appendingPathComponent("Resources/zh-Hans.lproj/Localizable.strings")
        let chinese = try XCTUnwrap(NSDictionary(contentsOf: table) as? [String: String])
        let sources = project.appendingPathComponent("Sources/MacTreeSize")
        // Texts are passed to `L`, to the menu's `item`, or listed with the toolbar buttons.
        let pattern = try NSRegularExpression(pattern: #"(?:\bL\(\s*|\bitem\(|^\s*\("\w+", )"((?:[^"\\]|\\.)*)""#,
                                              options: .anchorsMatchLines)
        var count = 0
        for file in try FileManager.default.contentsOfDirectory(at: sources, includingPropertiesForKeys: nil)
        where file.pathExtension == "swift" {
            let code = try String(contentsOf: file, encoding: .utf8)
            for match in pattern.matches(in: code, range: NSRange(code.startIndex..., in: code)) {
                let key = (code as NSString).substring(with: match.range(at: 1))
                let translation = chinese[key]
                XCTAssertNotNil(translation, "\(file.lastPathComponent): “\(key)” is not translated")
                XCTAssertEqual(translation?.components(separatedBy: "%@").count, key.components(separatedBy: "%@").count, key)
                count += 1
            }
        }
        XCTAssertGreaterThan(count, 100, "the texts were found")
    }
}
