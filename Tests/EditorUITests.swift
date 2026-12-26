import XCTest
import UIKit

extension WorkshopUITests {
    @MainActor func testFilmBrowserRecommendationAndManualPaper() throws {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["--uitest-fixture", "--uitest-reset"]
        app.launch()
        let tile = app.staticTexts["WorkshopTestScene_4.png"].firstMatch
        XCTAssertTrue(tile.waitForExistence(timeout: 20))
        tile.tap()
        waitForPreview(app)
        choose("stock", app: app)
        app.buttons["film-shelf"].tap()
        // iOS native menus expose item titles in section order.
        app.buttons.matching(identifier: "Fujifilm").element(boundBy: 0).tap()
        app.buttons["fujifilm_provia_100f"].tap()
        let printMenu = app.buttons["print-choice"]
        XCTAssertTrue(printMenu.label.contains("直接扫描胶片"), printMenu.label)
        printMenu.tap()
        app.buttons["Kodak Vision 2383"].firstMatch.tap()
        app.buttons["film-shelf"].tap()
        app.buttons["CineStill"].tap()
        app.buttons["cinestill_800t"].tap()
        XCTAssertTrue(printMenu.label.contains("手动"))
        XCTAssertTrue(printMenu.label.contains("2383"))
        printMenu.tap()
        app.buttons["使用胶片推荐"].tap()
        XCTAssertTrue(printMenu.label.contains("推荐"))
        attach("Grouped-Film-and-Print", app: app)
        app.buttons["confirm-tool"].tap()
    }

    @MainActor func testStoredSignaturePreviewAndShareAfterExport() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["--uitest-fixture", "--uitest-reset", "--uitest-stored-signature"]
        app.launch()
        let tile = app.staticTexts["WorkshopTestScene_4.png"].firstMatch
        XCTAssertTrue(tile.waitForExistence(timeout: 15))
        tile.tap()
        waitForPreview(app)
        app.buttons["export"].tap()
        let toggle = app.switches["成片签名"]
        XCTAssertTrue(toggle.waitForExistence(timeout: 5))
        toggle.tap()
        let left = app.segmentedControls.buttons["左上"]
        XCTAssertTrue(left.waitForExistence(timeout: 5))
        left.tap()
        app.sliders["签名大小"].adjust(toNormalizedSliderPosition: 0.65)
        attach("Signature-Preview", app: app)
        let generate = app.buttons["生成原始尺寸导出"]
        if !generate.isHittable { app.scrollViews.firstMatch.swipeUp() }
        generate.tap()
        XCTAssertTrue(app.buttons["保存到文件或分享"].waitForExistence(timeout: 60))
        if !toggle.isHittable { app.scrollViews.firstMatch.swipeDown() }
        toggle.tap()
        XCTAssertFalse(app.buttons["保存到文件或分享"].exists, "Changing the signature must invalidate the previous file")
    }

    @MainActor func testEditorModesToolsTransactionsAndOriginalExport() {
        continueAfterFailure=false
        let app=XCUIApplication();app.launchArguments=["--uitest-fixture","--uitest-reset"];app.launch()
        XCTAssertTrue(app.staticTexts["照片库"].firstMatch.waitForExistence(timeout:15))
        app.buttons["关于胶片工坊"].tap()
        XCTAssertTrue(app.staticTexts["关于与许可"].waitForExistence(timeout:5))
        app.buttons["完成"].tap()
        app.staticTexts["WorkshopTestScene_4.png"].firstMatch.tap()
        XCTAssertTrue(app.segmentedControls["editor-mode"].waitForExistence(timeout:10))
        waitForPreview(app)
        attach("Workbench-Develop",app:app)
        XCTAssertTrue(app.otherElements["rgb-histogram"].exists)
        for tool in ["stock","development","format","effects","border","date"] {
            choose(tool,app:app)
            if tool=="border" { app.switches["border-enabled"].tap() }
            if tool=="date" { app.switches["date-enabled"].tap() }
            waitForPreview(app)
            attach("Develop-\(tool)",app:app)
            if tool=="border" || tool=="date" { app.buttons["cancel-tool"].tap() }
            else { app.buttons["confirm-tool"].tap() }
        }
        app.segmentedControls["editor-mode"].buttons["编辑"].tap()
        if !app.buttons["tool-brightness"].waitForExistence(timeout: 3) {
            app.segmentedControls["editor-mode"].buttons["编辑"].tap()
        }
        choose("brightness",app:app)
        app.buttons["value-亮度"].tap()
        enterNumber("32", app: app)
        let brightness = app.buttons["value-亮度"]
        XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: NSPredicate(format: "label == '32'"), object: brightness)], timeout: 5), .completed, "亮度输入确认后的值为 \(brightness.label)")
        app.buttons["value-曝光"].tap()
        enterNumber("1", app: app)
        app.buttons["撤销"].tap()
        XCTAssertEqual(app.buttons["value-曝光"].label, "0.00 EV")
        XCTAssertEqual(app.buttons["value-亮度"].label, "32")
        app.buttons["cancel-tool"].tap()
        choose("brightness",app:app)
        XCTAssertEqual(app.buttons["value-亮度"].label,"0")
        app.buttons["value-亮度"].tap()
        enterNumber("18", app: app)
        app.buttons["confirm-tool"].tap()
        waitForPreview(app)
        attach("Workbench-Edit",app:app)
        for tool in ["temperature","curves","balance","vignette"] {
            choose(tool,app:app)
            if tool=="curves" { app.otherElements["curve-canvas"].coordinate(withNormalizedOffset:CGVector(dx:0.5,dy:0.4)).tap() }
            if tool=="balance" { app.otherElements["color-balance-pad"].coordinate(withNormalizedOffset:CGVector(dx:0.65,dy:0.5)).tap() }
            waitForPreview(app)
            attach("Edit-\(tool)",app:app)
            app.buttons["confirm-tool"].tap()
        }
        app.buttons["照片信息"].tap()
        XCTAssertTrue(app.staticTexts["未记录"].firstMatch.waitForExistence(timeout:5))
        attach("Photo-Info",app:app)
        app.buttons["完成"].tap()
        waitForPreview(app)
        let export=app.buttons["export"]
        XCTAssertTrue(export.isEnabled)
        export.tap()
        app.buttons["生成原始尺寸导出"].tap()
        XCTAssertTrue(app.buttons["保存到文件或分享"].waitForExistence(timeout:60))
        attach("Export-With-Grade",app:app)
    }
    @MainActor func testCommittedGradeAndBookmarkExportAfterProcessRelaunch() {
        continueAfterFailure = false
        let app = XCUIApplication()
        // Establish its own committed fixture so this case is independent of
        // test order. Reset is restricted to the isolated test library.
        app.launchArguments = ["--uitest-fixture", "--uitest-reset"]
        app.launch()
        XCTAssertTrue(app.staticTexts["WorkshopTestScene_4.png"].firstMatch.waitForExistence(timeout: 20))
        app.staticTexts["WorkshopTestScene_4.png"].firstMatch.tap()
        waitForPreview(app)
        app.segmentedControls["editor-mode"].buttons["编辑"].tap()
        choose("brightness", app: app)
        app.buttons["value-亮度"].tap()
        enterNumber("18", app: app)
        app.buttons["confirm-tool"].tap()
        choose("curves", app: app)
        app.otherElements["curve-canvas"].coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.4)).tap()
        app.buttons["confirm-tool"].tap()
        choose("balance", app: app)
        app.otherElements["color-balance-pad"].coordinate(withNormalizedOffset: CGVector(dx: 0.65, dy: 0.5)).tap()
        app.buttons["confirm-tool"].tap()
        waitForPreview(app)
        attach("Device-Before-Relaunch", app: app)
        // Restart empties the decoded originals cache. The saved file bookmark
        // must now resolve the source without resetting or reseeding the library.
        app.terminate()
        app.launchArguments = ["--uitest-fixture"]
        app.launch()

        let scene = app.staticTexts["WorkshopTestScene_4.png"].firstMatch
        XCTAssertTrue(scene.waitForExistence(timeout: 20), "Existing isolated test library must survive relaunch")
        scene.tap()
        XCTAssertTrue(app.segmentedControls["editor-mode"].waitForExistence(timeout: 10))
        waitForPreview(app)

        app.segmentedControls["editor-mode"].buttons["编辑"].tap()
        choose("brightness", app: app)
        XCTAssertEqual(app.buttons["value-亮度"].label, "18", "Committed brightness must survive process restart")
        attach("Device-Relaunch-Brightness18", app: app)
        app.buttons["cancel-tool"].tap()

        choose("curves", app: app)
        XCTAssertTrue(app.otherElements["curve-canvas"].waitForExistence(timeout: 5))
        // Canvas has no accessible point values. Keep visible evidence; host
        // Scripts/verify-device-export.swift verifies the saved curve JSON after the run.
        attach("Device-Relaunch-SavedMasterCurve", app: app)
        app.buttons["cancel-tool"].tap()
        waitForPreview(app)

        let export = app.buttons["export"]
        XCTAssertTrue(export.waitForExistence(timeout: 5))
        let enabled = NSPredicate(format: "enabled == true")
        XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: enabled, object: export)], timeout: 60), .completed)
        export.tap()
        app.buttons["生成原始尺寸导出"].tap()
        XCTAssertTrue(app.buttons["保存到文件或分享"].waitForExistence(timeout: 90), "Reopened bookmark original must render and finish JPEG writing")
        attach("Device-Relaunch-OriginalJPEGGenerated", app: app)
        // Leave this isolated fixture running until the host copies artifacts.
        // After collection, relaunch without flags to restore the normal app.
    }
    @MainActor func testEditorBorderSwitchAndDirectPhotosExportButton() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["--uitest-fixture", "--uitest-reset"]
        app.launch()
        XCTAssertTrue(app.staticTexts["WorkshopTestScene_4.png"].firstMatch.waitForExistence(timeout: 20))
        app.staticTexts["WorkshopTestScene_4.png"].firstMatch.tap()
        XCTAssertTrue(app.segmentedControls["editor-mode"].waitForExistence(timeout: 10))
        waitForPreview(app)

        // Toggle border and switch aspect ratios in the same editing session.
        choose("border", app: app)
        app.switches["border-enabled"].tap()
        waitForPreview(app)
        app.buttons["6x6"].tap()
        waitForPreview(app)
        app.buttons["6x9"].tap()
        waitForPreview(app)
        app.buttons["confirm-tool"].tap()
        waitForPreview(app)

        // Export sheet has recipe management, direct ShareLink, and Photos save.
        app.buttons["export"].tap()
        XCTAssertTrue(app.buttons["管理"].waitForExistence(timeout: 5))
        app.buttons["管理"].tap()
        XCTAssertTrue(app.buttons["新建配方"].waitForExistence(timeout: 5))
        app.navigationBars["导出配方"].buttons["完成"].tap()
        XCTAssertTrue(app.buttons["生成原始尺寸导出"].waitForExistence(timeout: 5))
        app.buttons["生成原始尺寸导出"].tap()
        XCTAssertTrue(app.buttons["保存到文件或分享"].waitForExistence(timeout: 60))
        XCTAssertTrue(app.buttons["存入系统相册"].exists)
    }

    @MainActor func testBorderRulersScrollVerticallyAndAdjustOnlyFromHandle() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["--uitest-fixture", "--uitest-reset"]
        app.launch()
        app.staticTexts["WorkshopTestScene_4.png"].firstMatch.tap()
        waitForPreview(app)
        choose("border", app: app)
        app.switches["border-enabled"].tap()
        waitForPreview(app)

        func ruler(_ name: String) -> XCUIElement {
            app.descendants(matching: .any).matching(NSPredicate(format: "label == %@", name)).firstMatch
        }
        // Touch the tick marks below the label, using screen coordinates so
        // XCTest cannot scroll a ruler into view before synthesizing a drag.
        func trackPoint(_ ruler: XCUIElement, fraction: CGFloat) -> XCUICoordinate {
            let frame = ruler.frame
            return app.coordinate(withNormalizedOffset: .zero).withOffset(
                CGVector(dx: frame.minX + fraction * frame.width, dy: frame.maxY - 18))
        }

        let crop = ruler("画幅裁剪位置")
        let fog = ruler("片基雾度")
        let leaks = ruler("边缘漏光")
        XCTAssertEqual(crop.value as? String, "0.50")
        let outside = trackPoint(crop, fraction: 0.85)
        outside.tap()
        outside.press(forDuration: 0.08, thenDragTo: trackPoint(crop, fraction: 0.35))
        XCTAssertEqual(crop.value as? String, "0.50", "Crossing the handle from the track must not move it")

        let valueLabel = app.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: crop.frame.maxX - 10, dy: crop.frame.minY + 8))
        valueLabel.tap()
        XCTAssertFalse(app.alerts.firstMatch.exists)
        trackPoint(crop, fraction: 0.5).doubleTap()
        XCTAssertEqual(crop.value as? String, "0.50")
        let previousY = crop.frame.midY
        let center = trackPoint(crop, fraction: 0.5)
        center.press(forDuration: 0.08, thenDragTo: center.withOffset(CGVector(dx: 20, dy: -115)),
                     withVelocity: .slow, thenHoldForDuration: 0.4)
        XCTAssertLessThan(crop.frame.midY, previousY - 20, "A vertical drag starting on the handle must scroll the panel")
        XCTAssertEqual(crop.value as? String, "0.50")
        XCTAssertEqual(fog.value as? String, "0.00 ×")
        XCTAssertEqual(leaks.value as? String, "0.00 ×")

        // A short scroll can leave the lower controls behind the fixed footer on iPhone.
        // Reveal them before targeting the actual thumb and let scrolling settle.
        let panel = app.scrollViews["parameter-panel"]
        if leaks.frame.maxY > panel.frame.maxY - 4 {
            let from = panel.coordinate(withNormalizedOffset: CGVector(dx: 0.68, dy: 0.8))
            let to = panel.coordinate(withNormalizedOffset: CGVector(dx: 0.68, dy: 0.22))
            from.press(forDuration: 0.08, thenDragTo: to, withVelocity: .slow, thenHoldForDuration: 0.4)
        }
        XCTAssertTrue(panel.frame.contains(CGPoint(x: fog.frame.midX, y: fog.frame.maxY - 18)))
        attach("Border-Rulers-Visible", app: app)
        let start = app.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: panel.frame.minX + 34, dy: fog.frame.maxY - 18))
        start.press(forDuration: 0.08, thenDragTo: start.withOffset(CGVector(dx: fog.frame.width * 0.5, dy: 0)))
        let adjusted = Double((fog.value as? String ?? "").components(separatedBy: " ").first ?? "")
        XCTAssertGreaterThan(adjusted ?? 0, 1.0, "The fog handle must respond to a horizontal drag")
        XCTAssertEqual(crop.value as? String, "0.50")
        XCTAssertEqual(leaks.value as? String, "0.00 ×")
        let scrolledY = crop.frame.midY
        let leakHandle = app.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: panel.frame.minX + 34, dy: leaks.frame.maxY - 18))
        leakHandle.press(forDuration: 0.08, thenDragTo: leakHandle.withOffset(CGVector(dx: 14, dy: 125)))
        XCTAssertGreaterThan(crop.frame.midY, scrolledY + 20, "Downward drags must scroll the panel back")
        XCTAssertEqual(leaks.value as? String, "0.00 ×")
        XCTAssertEqual(fog.value as? String, String(format: "%.2f ×", adjusted ?? 0))
    }
}
