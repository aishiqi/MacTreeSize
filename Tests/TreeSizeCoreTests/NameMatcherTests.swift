import XCTest
@testable import TreeSizeCore

final class NameMatcherTests: XCTestCase {
    /// The quick comparison must agree with Foundation's search.
    func testAgreesWithFoundation() {
        let names = ["Report.PDF", "report", "repo", "Café.txt", "Cafe\u{301}.txt", "cafe", "下载", "我的下载 2.zip",
                     "a", "", "aab", "x_[1].txt", "@`{", "Ünïcode.TXT", "Straße"]
        let texts = ["report", "PDF", "café", "cafe", "CAFÉ", "下载", "aab", "ab", "[1]", "@", "`", "ü", "txt", ".", "report.pdf.x"]
        for text in texts {
            let matcher = NameMatcher(text)
            for name in names {
                let expected = name.range(of: text, options: [.caseInsensitive, .diacriticInsensitive]) != nil
                XCTAssertEqual(matcher.matches(name), expected, "\(text) in \(name)")
            }
        }
        XCTAssertTrue(NameMatcher("").matches("anything"))
    }
}
