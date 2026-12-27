import XCTest

/// Taps through the app on a phone, which shows one column at a time, or on an
/// iPad, where the sidebar can be open beside a task. A button there can do its
/// work on a screen nobody can see, and the Mac tests cannot tell. Nothing here
/// needs an API key or an empty library.
@MainActor final class PhoneNavigationTests: XCTestCase {
    private let app = XCUIApplication()
    private var isPhone: Bool { UIDevice.current.userInterfaceIdiom == .phone }

    override func setUp() async throws {
        continueAfterFailure = false
        app.launch()
    }

    func testChoosingASectionLeavesATaskOnAnIPad() throws {
        try XCTSkipIf(isPhone, "A phone never shows the sidebar beside a task.")
        app.buttons["New Deck"].firstMatch.tap()
        assertVisible(app.staticTexts["PROMPT"])
        app.buttons["Show Sidebar"].firstMatch.tap()
        app.staticTexts["Library Lab"].firstMatch.tap()
        assertVisible(app.buttons["Run Demo"].firstMatch)

        // Including the section the task was started from.
        app.buttons["New Deck"].firstMatch.tap()
        assertVisible(app.staticTexts["PROMPT"])
        if app.buttons["Show Sidebar"].firstMatch.exists { app.buttons["Show Sidebar"].firstMatch.tap() }
        app.staticTexts["Library Lab"].firstMatch.tap()
        assertVisible(app.buttons["Run Demo"].firstMatch)
    }

    func testTheSidebarOpensEveryScreenItNames() throws {
        try XCTSkipUnless(isPhone, "An iPad shows the sidebar beside its screens.")
        assertVisible(app.staticTexts["Recent Decks"])

        openSidebar()
        app.buttons["New Deck"].firstMatch.tap()
        assertVisible(app.staticTexts["PROMPT"])
        // One way back, to the library, rather than a second one that leaves
        // the task open behind the sidebar.
        XCTAssertEqual(app.navigationBars.buttons.count, 1)
        app.navigationBars.buttons.firstMatch.tap()
        assertVisible(app.staticTexts["Recent Decks"])

        // Including the section that is already showing.
        openSidebar()
        app.staticTexts["Recent"].firstMatch.tap()
        assertVisible(app.staticTexts["Recent Decks"])

        openSidebar()
        app.staticTexts["Library Lab"].firstMatch.tap()
        XCTAssertTrue(app.buttons["New Deck"].firstMatch.waitForNonExistence(timeout: 10))
    }

    /// Files hands over a deck while Settings covers the sidebar.
    func testADeckOpenedFromFilesComesToTheFront() throws {
        let deck = try XCTUnwrap(Bundle(for: Self.self).url(forResource: "hello", withExtension: "pptx", subdirectory: "Fixtures"))
        if isPhone { openSidebar() }
        app.buttons["Settings"].firstMatch.tap()
        assertVisible(app.buttons["Done"].firstMatch)
        app.open(deck)
        assertVisible(app.staticTexts["hello.pptx"].firstMatch)
    }

    private func openSidebar() {
        app.navigationBars.buttons.firstMatch.tap()
        assertVisible(app.buttons["New Deck"].firstMatch)
    }

    private func assertVisible(_ element: XCUIElement, line: UInt = #line) {
        let visible = XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == true AND hittable == true"), object: element)
        XCTAssertEqual(XCTWaiter.wait(for: [visible], timeout: 30), .completed, "\(element) is not on screen", line: line)
    }
}
