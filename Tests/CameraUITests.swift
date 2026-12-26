import XCTest
import UIKit

extension WorkshopUITests {
    @MainActor func testDeviceSaveTwoOriginalsThenOpenForDevelopment() throws {
#if targetEnvironment(simulator)
        throw XCTSkip("需要真实摄像头")
#else
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["--uitest-fixture", "--uitest-reset"]
        app.launch()
        app.buttons["打开相机拍摄"].tap()
        let shutter = app.buttons["快门"]
        let ready = NSPredicate(format: "exists == true AND enabled == true")
        let lenses = app.buttons.matching(NSPredicate(format: "label BEGINSWITH '切换到 ' AND label ENDSWITH ' 镜头'"))
        XCTAssertTrue(lenses.firstMatch.waitForExistence(timeout: 10))
        let names = lenses.allElementsBoundByIndex.map(\.label)
        XCTAssertGreaterThanOrEqual(names.count, 3)
        for name in [names[2], names[0], names[1]] {
            let lens = app.buttons[name]
            XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: ready, object: lens)], timeout: 10), .completed)
            lens.tap()
            XCTAssertEqual(lenses.count, names.count)
        }
        for _ in 0..<2 {
            XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: ready, object: shutter)], timeout: 20), .completed)
            shutter.tap()
            XCTAssertTrue(app.staticTexts["已保存原件，打开照片后冲洗"].waitForExistence(timeout: 20))
        }
        app.buttons["最近照片，打开编辑器"].tap()
        waitForPreview(app)
#endif
    }

    @MainActor func testLensButtonsTapScrubAndKeepFullPreviewInPro() throws {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["--uitest-fixture", "--uitest-reset"]
        #if targetEnvironment(simulator)
        app.launchArguments.append("--uitest-lens-dial")
        #endif
        app.launch()
        app.buttons["打开相机拍摄"].tap()
        let buttons = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@ AND label ENDSWITH %@", "切换到 ", " mm 镜头"))
        XCTAssertTrue(buttons.firstMatch.waitForExistence(timeout: 10))
        let stops = buttons.allElementsBoundByIndex.sorted { $0.frame.midX < $1.frame.midX }
        try XCTSkipUnless(stops.count >= 3, "此用例验证三摄焦段圆钮")
        let short = stops[0], wide = stops[1], long = try XCTUnwrap(stops.last)
        let preview = app.images["取景画面"]
        XCTAssertTrue(preview.waitForExistence(timeout: 5))
        let normal = preview.frame
        XCTAssertEqual(normal.width, app.frame.width, accuracy: 2)
        XCTAssertEqual(normal.height, normal.width * 4 / 3, accuracy: 2)
        func checkBottomRow() {
            let bounds = preview.frame
            for stop in stops {
                XCTAssertTrue(bounds.contains(stop.frame))
                XCTAssertEqual(bounds.maxY - stop.frame.maxY, 8, accuracy: 2)
            }
            XCTAssertEqual((short.frame.minX + long.frame.maxX) / 2, bounds.midX, accuracy: 2)
        }
        checkBottomRow()
        print("VIEWFINDER normal", normal, "lens", wide.frame)
        XCTAssertFalse(app.sliders["连续焦距"].exists)
        func settle(_ button: XCUIElement) {
            let expected = button.label.replacingOccurrences(of: "切换到 ", with: "").replacingOccurrences(of: " 镜头", with: "")
            let match = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value == %@", expected), object: button)
            XCTAssertEqual(XCTWaiter.wait(for: [match], timeout: 5), .completed)
        }
        func mm(_ button: XCUIElement) -> Double {
            Double((button.value as? String ?? "").components(separatedBy: " ").first ?? "") ?? 0
        }
        long.tap()
        settle(long)
        short.tap()
        settle(short)
        wide.tap()
        settle(wide)
        let native = mm(wide)
        let start = wide.coordinate(withNormalizedOffset: .init(dx: 0.5, dy: 0.5))
        start.press(forDuration: 0.12, thenDragTo: start.withOffset(.init(dx: 35, dy: 0)))
        XCTAssertGreaterThan(mm(wide), native)
        let maximum = try XCTUnwrap(Double(long.label.split(separator: " ")[1]))
        let increased = mm(wide)
        XCTAssertLessThan(increased, maximum)
        attach("Camera-integrated-focal-dial", app: app)
        start.press(forDuration: 0.12, thenDragTo: start.withOffset(.init(dx: -22, dy: 0)))
        XCTAssertGreaterThan(mm(wide), native)
        XCTAssertLessThan(mm(wide), increased)
        wide.tap()
        settle(wide)
        start.press(forDuration: 0.12, thenDragTo: start.withOffset(.init(dx: 1, dy: -30)))
        XCTAssertEqual(mm(wide), native)
        app.buttons["打开专业模式"].tap()
        XCTAssertTrue(app.buttons["快门·ISO工具"].exists)
        XCTAssertEqual(preview.frame, normal)
        checkBottomRow()
        print("VIEWFINDER pro", preview.frame, "lens", wide.frame)
        let permission = app.buttons["打开系统设置"]
        if permission.exists { XCTAssertLessThan(permission.frame.maxY, app.buttons["快门·ISO工具"].frame.minY) }
        long.tap()
        settle(long)
        let fromLong = long.coordinate(withNormalizedOffset: .init(dx: 0.5, dy: 0.5))
        fromLong.press(forDuration: 0.1, thenDragTo: fromLong.withOffset(.init(dx: -160, dy: 0)))
        settle(short)
        let fromShort = short.coordinate(withNormalizedOffset: .init(dx: 0.5, dy: 0.5))
        fromShort.press(forDuration: 0.1, thenDragTo: fromShort.withOffset(.init(dx: 160, dy: 0)))
        settle(long)
    }

    @MainActor func testCameraNavigationSettingsPreviewSizeAndExportRecipesCRUD() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["--uitest-fixture", "--uitest-reset"]
        app.launch()

        XCTAssertTrue(app.buttons["打开相机拍摄"].waitForExistence(timeout: 15))
        app.buttons["打开相机拍摄"].tap()
        #if targetEnvironment(simulator)
        let simulatorCameraState = app.staticTexts.matching(
            NSPredicate(format: "label == '此设备没有可用摄像头' OR label == '需要相机权限'")
        ).firstMatch
        XCTAssertTrue(simulatorCameraState.waitForExistence(timeout: 10))
        attach("Camera-Simulator-State", app: app)
        #else
        let shutter = app.buttons["快门"]
        let running = XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == true AND enabled == true"), object: shutter)
        XCTAssertEqual(XCTWaiter.wait(for: [running], timeout: 20), .completed)
        #endif

        app.buttons["film-shelf"].tap()
        app.buttons.matching(identifier: "Fujifilm").element(boundBy: 0).tap()
        app.buttons["胶片 Fujifilm Provia 100F"].tap()
        let paper = app.buttons["print-choice"]
        XCTAssertTrue(paper.label.contains("直接扫描胶片"), paper.label)
        paper.tap()
        let manualPaper = app.buttons["Kodak Vision 2383"].firstMatch
        XCTAssertTrue(manualPaper.isHittable)
        manualPaper.tap()
        XCTAssertTrue(paper.label.contains("手动") && paper.label.contains("2383"), paper.label)
        paper.tap()
        app.buttons["使用胶片推荐"].tap()
        XCTAssertTrue(paper.label.contains("推荐") && paper.label.contains("直接扫描胶片"), paper.label)

        // Open Pro controls panel and verify manual tabs exist cleanly.
        app.buttons["打开专业模式"].tap()
        XCTAssertTrue(app.buttons["快门·ISO工具"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["对焦工具"].exists)
        XCTAssertTrue(app.buttons["曝光补偿工具"].exists)
        XCTAssertTrue(app.buttons["白平衡工具"].exists)
        attach("Camera-Pro-Controls", app: app)
        app.buttons["关闭专业模式"].tap()

        // Open More menu -> Focal Length / Grid / Level / Settings (CAM-06).
        app.buttons["更多相机选项"].tap()
        XCTAssertTrue(app.buttons["焦距"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["相机设置"].waitForExistence(timeout: 5))
        app.buttons["相机设置"].tap()
        XCTAssertTrue(app.navigationBars["相机设置"].waitForExistence(timeout: 5))

        // Preview size selection & persistence across navigation (CAM-12).
        app.buttons["预览尺寸"].tap()
        XCTAssertTrue(app.buttons["preview-size-2560"].waitForExistence(timeout: 5))
        app.buttons["preview-size-2560"].tap()
        XCTAssertEqual(app.buttons["preview-size-2560"].value as? String, "selected")
        app.navigationBars.buttons.element(boundBy: 0).tap()
        app.buttons["预览尺寸"].tap()
        XCTAssertEqual(app.buttons["preview-size-2560"].value as? String, "selected")
        app.buttons["preview-size-1600"].tap()
        app.navigationBars.buttons.element(boundBy: 0).tap()

        // Default film page (CAM-11).
        app.buttons["新照片的默认胶片"].tap()
        XCTAssertTrue(app.staticTexts["Fujifilm Provia 100F"].waitForExistence(timeout: 5))
        app.navigationBars.buttons.element(boundBy: 0).tap()

        // Photo sources page (CAM-09).
        app.buttons["照片来源"].tap()
        XCTAssertTrue(app.staticTexts["相机拍摄（App 内原件）"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["打开系统设置管理权限"].exists)
        app.navigationBars.buttons.element(boundBy: 0).tap()

        // Storage page (CAM-10).
        app.buttons["储存空间"].tap()
        XCTAssertTrue(app.buttons["清理缩略图缓存"].waitForExistence(timeout: 5))
        app.navigationBars.buttons.element(boundBy: 0).tap()

        // Export recipes CRUD (CAM-13).
        app.buttons["导出配方"].tap()
        XCTAssertTrue(app.buttons["新建配方"].waitForExistence(timeout: 5))
        app.buttons["新建配方"].tap()
        let nameField = app.textFields.firstMatch
        XCTAssertTrue(nameField.waitForExistence(timeout: 5))
        nameField.tap()
        nameField.typeText("UITest P3")
        app.buttons["保存"].tap()
        XCTAssertTrue(app.staticTexts["UITest P3"].waitForExistence(timeout: 5))
        app.buttons["查看或编辑 UITest P3"].tap()
        XCTAssertTrue(app.buttons["删除配方"].waitForExistence(timeout: 5))
        app.buttons["删除配方"].tap()
        XCTAssertFalse(app.staticTexts["UITest P3"].waitForExistence(timeout: 2))
        app.navigationBars.buttons.element(boundBy: 0).tap()

        app.buttons["完成"].tap()
        XCTAssertTrue(app.buttons["收起相机，返回照片库"].waitForExistence(timeout: 5))
        app.buttons["收起相机，返回照片库"].tap()
        XCTAssertTrue(app.staticTexts["照片库"].waitForExistence(timeout: 5))
    }

    @MainActor func testReturnFromCameraStillEditsBrightness() throws {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["--uitest-fixture","--uitest-reset"]
        app.launch()
        app.staticTexts["WorkshopTestScene_4.png"].firstMatch.tap()
        waitForPreview(app)
        app.buttons["打开相机拍摄"].firstMatch.tap()
        let close = app.buttons["收起相机，返回照片库"]
        XCTAssertTrue(close.waitForExistence(timeout: 10))
        close.tap()
        XCTAssertTrue(app.segmentedControls["editor-mode"].waitForExistence(timeout: 8))
        app.segmentedControls["editor-mode"].buttons["编辑"].tap()
        if !app.buttons["tool-brightness"].waitForExistence(timeout: 3) {
            app.segmentedControls["editor-mode"].buttons["编辑"].tap()
        }
        choose("brightness",app:app)
        app.buttons["value-亮度"].tap()
        enterNumber("32",app:app)
        let brightness = app.buttons["value-亮度"]
        let result = XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: NSPredicate(format:"label == '32'"),object:brightness)], timeout:5)
        XCTAssertEqual(result,.completed,"Brightness after camera \(brightness.label)")
    }
}
