import XCTest

final class CaptureFlowTests: XCTestCase {
    func testFlashModeRemainsAvailable() {
        let app = XCUIApplication()
        app.launch()
        app.buttons["闪光双拍"].tap()
        app.buttons["试用模拟包装盒"].tap()
        app.buttons["日光示例"].tap()
        XCTAssertTrue(app.staticTexts["双拍估色"].waitForExistence(timeout: 10))
        XCTAssertFalse(app.staticTexts["三帧估色"].exists)
    }

    func testStablePickAndCompareUnderChangingLight() {
        let app = XCUIApplication()
        app.launch()
        func demo(_ light: String) {
            let menu = app.buttons["试用模拟包装盒"]
            XCTAssertTrue(menu.waitForExistence(timeout: 10))
            menu.tap()
            app.buttons[light].tap()
        }
        func tapIfNeeded(_ button: XCUIElement) {
            if !button.isHittable { app.swipeUp() }
            button.tap()
        }
        func save() {
            let button = app.buttons["保存色号"]
            XCTAssertTrue(button.waitForExistence(timeout: 10))
            tapIfNeeded(button)
        }
        demo("日光示例")
        let hex = app.staticTexts["color-hex"]
        XCTAssertTrue(hex.waitForExistence(timeout: 12))
        XCTAssertTrue(app.staticTexts["三帧估色"].exists)
        let center = hex.label
        XCTAssertTrue(center.range(of: "^#[0-9A-F]{6}$", options: .regularExpression) != nil)
        let image = app.descendants(matching: .any)["sample-photo"].firstMatch
        image.coordinate(withNormalizedOffset: CGVector(dx: 0.50, dy: 0.21)).tap()
        let newColor = NSPredicate(format: "label != %@ AND label BEGINSWITH '#'", center)
        expectation(for: newColor, evaluatedWith: hex)
        waitForExpectations(timeout: 5)
        image.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        expectation(for: NSPredicate(format: "label == %@", center), evaluatedWith: hex)
        waitForExpectations(timeout: 5)
        save()
        let again = app.buttons["换灯再测同一处"]
        XCTAssertTrue(again.waitForExistence(timeout: 8))
        tapIfNeeded(again)
        demo("暖灯示例")
        XCTAssertTrue(hex.waitForExistence(timeout: 12))
        XCTAssertEqual(hex.label, center)
        let delta = app.staticTexts.containing(NSPredicate(format: "label BEGINSWITH '最大通道差 0 / 255'")).firstMatch
        XCTAssertTrue(delta.waitForExistence(timeout: 5))
        save()
        XCTAssertTrue(again.waitForExistence(timeout: 10))
        tapIfNeeded(again)
        demo("日光示例")
        XCTAssertTrue(hex.waitForExistence(timeout: 10))
        XCTAssertEqual(hex.label, center)
        save()
        XCTAssertTrue(app.staticTexts["同一处 · 3 次有效拍摄"].waitForExistence(timeout: 10))
        app.terminate()
        app.launch()
        app.tabBars.buttons["记录"].tap()
        let entry = app.buttons.matching(NSPredicate(format: "label CONTAINS %@ AND label CONTAINS %@", center, "日光")).firstMatch
        XCTAssertTrue(entry.waitForExistence(timeout: 10)); entry.tap()
        XCTAssertTrue(hex.waitForExistence(timeout: 10))
        XCTAssertEqual(hex.label, center)
        XCTAssertTrue(delta.exists)
        XCTAssertTrue(app.staticTexts["同一处 · 3 次有效拍摄"].exists)
        tapIfNeeded(app.buttons["重新点选照片取色"])
        XCTAssertTrue(app.staticTexts["三帧估色"].waitForExistence(timeout: 12))
        XCTAssertTrue(hex.waitForExistence(timeout: 12))
        XCTAssertEqual(hex.label, center)
    }
}
