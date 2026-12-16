import AppKit
import XCTest
@testable import MacTreeSize

@MainActor
final class RecentMenuTests: XCTestCase {
    func testListsFoldersAndClear() {
        let items = MainMenu.recentItems([NSHomeDirectory() + "/Movies", "/Applications"])
        XCTAssertEqual(items.map(\.title), ["~/Movies", "/Applications", "", "Clear Menu"])
        XCTAssertEqual(items[0].representedObject as? String, NSHomeDirectory() + "/Movies")
        for index in [0, 1, 3] {
            XCTAssertTrue(AppDelegate.instancesRespond(to: items[index].action!))
        }
    }

    func testClearIsDimmedWithoutFolders() {
        let items = MainMenu.recentItems([])
        XCTAssertEqual(items.map(\.title), ["Clear Menu"])
        XCTAssertNil(items[0].action)
    }
}
