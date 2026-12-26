import XCTest
import UIKit

extension WorkshopUITests {
    @MainActor func testTablePinchAndLoupeSampleDifferentFrames() throws {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["--uitest-fixture", "--uitest-reset"]
        app.launch()
        app.buttons["多选"].tap()
        let firstName = "WorkshopTestScene_2.png"
        let secondName = "WorkshopTestScene_4.png"
        app.buttons[firstName].tap()
        app.buttons[secondName].tap()
        app.buttons["观片台"].tap()
        let frame = app.buttons[firstName].firstMatch
        XCTAssertTrue(frame.waitForExistence(timeout: 5))
        let before = frame.frame
        app.pinch(withScale: 2.0, velocity: 1.5)
        let fit = app.buttons["适应台面"]
        XCTAssertTrue(fit.waitForExistence(timeout: 3))
        XCTAssertGreaterThan(try XCTUnwrap(Double(fit.value as? String ?? "")), 1.4)
        XCTAssertGreaterThan(frame.frame.width, before.width * 1.4)
        fit.tap()
        XCTAssertEqual(frame.frame.midX, before.midX, accuracy: 2)
        XCTAssertEqual(frame.frame.midY, before.midY, accuracy: 2)
        let centre = app.coordinate(withNormalizedOffset: .zero)
        let second = app.buttons[secondName].frame
        let start = centre.withOffset(.init(dx: before.midX, dy: before.midY))
        let end = centre.withOffset(.init(dx: second.midX, dy: second.midY))
        frame.tap()
        app.buttons["打开放大镜"].tap()
        let lens = app.descendants(matching: .any).matching(NSPredicate(format: "label == %@", "三倍放大镜")).firstMatch
        XCTAssertTrue(lens.waitForExistence(timeout: 3))
        XCTAssertEqual(lens.value as? String, firstName)
        start.press(forDuration: 0.15, thenDragTo: end)
        XCTAssertEqual(lens.value as? String, secondName)
        attach("Light-table-3x-loupe", app: app)
        app.buttons["关闭放大镜"].tap()
        XCTAssertFalse(lens.exists)
    }

    @MainActor func testTableDragEditReturnAndRelaunch() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["--uitest-fixture", "--uitest-reset"]
        app.launch()
        app.buttons["多选"].tap()
        app.buttons["WorkshopTestScene_2.png"].tap()
        app.buttons["WorkshopTestScene_4.png"].tap()
        app.buttons["所选照片操作"].tap()
        app.buttons["放上观片台"].tap()
        let frame = app.buttons["WorkshopTestScene_2.png"].firstMatch
        XCTAssertTrue(frame.waitForExistence(timeout: 8))
        let before = frame.frame
        let start = frame.coordinate(withNormalizedOffset: .init(dx: 0.5, dy: 0.5))
        start.press(forDuration: 0.25, thenDragTo: start.withOffset(.init(dx: 62, dy: -85)))
        XCTAssertTrue(app.buttons["冲洗"].exists)
        let moved = frame.frame
        XCTAssertGreaterThan(moved.midX - before.midX, 40)
        XCTAssertGreaterThan(before.midY - moved.midY, 50)
        app.buttons["冲洗"].tap()
        waitForPreview(app)
        app.buttons["返回观片台"].tap()
        XCTAssertTrue(frame.waitForExistence(timeout: 5))
        XCTAssertEqual(frame.frame.midX, moved.midX, accuracy: 2)
        XCTAssertEqual(frame.frame.midY, moved.midY, accuracy: 2)
        attach("Light-table-after-develop", app: app)
        app.terminate()
        app.launchArguments = ["--uitest-fixture"]
        app.launch()
        app.buttons["观片台"].tap()
        XCTAssertTrue(frame.waitForExistence(timeout: 5))
        XCTAssertEqual(frame.frame.midX, moved.midX, accuracy: 2)
        app.buttons["整理"].tap()
        XCTAssertTrue(app.buttons["撤销台面操作"].isEnabled)
        app.buttons["撤销台面操作"].tap()
        XCTAssertEqual(frame.frame.midY, moved.midY, accuracy: 2)
        frame.tap()
        app.buttons["从台面取下"].tap()
        XCTAssertFalse(frame.exists)
        XCTAssertTrue(app.buttons["WorkshopTestScene_4.png"].exists)
    }

    @MainActor func testContactSheetFromOrderedSelection() throws {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["--uitest-fixture", "--uitest-reset"]
        app.launch()
        let select = app.buttons["多选"]
        XCTAssertTrue(select.waitForExistence(timeout: 15))
        select.tap()
        let first = app.buttons["WorkshopTestScene_2.png"], second = app.buttons["WorkshopTestScene_4.png"]
        first.tap()
        second.tap()
        XCTAssertEqual(second.value as? String, "第2张")
        app.buttons["contact-sheet"].tap()
        XCTAssertTrue(app.buttons["分享印样"].waitForExistence(timeout: 50))
        attach("Contact-Sheet", app: app)
        let labels = app.switches["显示胶片型号"]
        XCTAssertEqual(labels.value as? String, "1")
        labels.coordinate(withNormalizedOffset: CGVector(dx: 0.93, dy: 0.5)).tap()
        XCTAssertEqual(labels.value as? String, "0")
        let save = app.buttons["存入相册"]
        XCTAssertTrue(save.waitForExistence(timeout: 15))
        save.tap()
        let permission = XCUIApplication(bundleIdentifier: "com.apple.springboard").alerts.firstMatch
        if permission.waitForExistence(timeout: 3) {
            let allow = permission.buttons.matching(NSPredicate(format: "label BEGINSWITH[c] 'Allow' OR label BEGINSWITH '允许' OR label BEGINSWITH '好'"))
            if allow.firstMatch.exists { allow.firstMatch.tap() }
        }
        XCTAssertTrue(app.buttons["已存入相册"].waitForExistence(timeout: 15))
        app.navigationBars["接触印样"].buttons["完成"].tap()
        XCTAssertEqual(first.value as? String, "第1张")
    }
}
