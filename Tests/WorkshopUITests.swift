import XCTest
import UIKit

final class WorkshopUITests: XCTestCase {
    @MainActor func enterNumber(_ text: String, app: XCUIApplication) {
        let field = app.alerts.textFields.firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        field.tap()
        field.typeText(text)
        XCTAssertEqual(field.value as? String, text)
        let apply = app.alerts.buttons["应用"]
        XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: NSPredicate(format: "enabled == true"), object: apply)], timeout: 5), .completed)
        apply.tap()
        XCTAssertTrue(app.alerts.firstMatch.waitForNonExistence(timeout: 5))
    }

    @MainActor func choose(_ id:String,app:XCUIApplication) {
        let button=app.buttons["tool-\(id)"]
        let strip=app.scrollViews["tool-strip"]
        func visible() -> Bool { let f=button.frame;return !f.isEmpty && f.midX>app.frame.minX+28 && f.midX<app.frame.maxX-28 }
        for _ in 0..<6 { if visible() { break };strip.swipeLeft() }
        if !visible() { for _ in 0..<6 { if visible() { break };strip.swipeRight() } }
        XCTAssertTrue(visible(),"Tool \(id) reachable")
        button.tap()
        XCTAssertTrue(app.buttons["confirm-tool"].waitForExistence(timeout:5))
    }
    @MainActor func waitForPreview(_ app:XCUIApplication) {
        let ready=app.staticTexts.matching(NSPredicate(format:"label BEGINSWITH '预览 '")).firstMatch
        XCTAssertTrue(ready.waitForExistence(timeout:60),"Real rendered preview must finish")
    }
    @MainActor func attach(_ name:String,app:XCUIApplication) {
        let a=XCTAttachment(screenshot:app.screenshot());a.name=name;a.lifetime = .keepAlways;add(a)
    }
}
