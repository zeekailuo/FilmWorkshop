import XCTest
import UIKit
import Photos

extension WorkshopUITests {
    #if targetEnvironment(simulator)
    @MainActor func testPartialIndexRequiresConfirmationBeforeEditing() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["--uitest-fixture", "--uitest-reset", "--uitest-partial-index"]
        app.launch()
        let intact = app.staticTexts["WorkshopTestScene_4.png"].firstMatch
        XCTAssertTrue(intact.waitForExistence(timeout: 12))
        app.terminate()
        app.launchArguments = ["--uitest-fixture"]
        app.launch()
        let repair = app.buttons["恢复可读记录"]
        XCTAssertTrue(repair.waitForExistence(timeout: 10))
        let picker = app.buttons["library-header-import"]
        XCTAssertTrue(picker.exists)
        XCTAssertFalse(picker.isEnabled)
        XCTAssertTrue(intact.exists)
        attach("Read-only-library", app: app)
        repair.tap()
        let confirm = app.buttons["保留副本并恢复"]
        XCTAssertTrue(confirm.waitForExistence(timeout: 5))
        XCTAssertFalse(picker.isEnabled)
        confirm.tap()
        XCTAssertTrue(repair.waitForNonExistence(timeout: 6))
        XCTAssertTrue(picker.isEnabled)
        app.terminate()
        app.launch()
        XCTAssertTrue(intact.waitForExistence(timeout: 10))
        XCTAssertFalse(repair.exists)
        XCTAssertTrue(picker.isEnabled)
    }

    @MainActor func testHeaderImportsFromSystemPhotoPicker() async throws {
        let albumName = "Film Workshop Picker Fixture"
        try XCTSkipUnless(PHPhotoLibrary.authorizationStatus(for: .readWrite) == .authorized,
                          "Grant the simulator UI test runner Photos access to create its own test album.")
        let options = PHFetchOptions()
        options.predicate = NSPredicate(format: "title == %@", albumName)
        if PHAssetCollection.fetchAssetCollections(with: .album, subtype: .any, options: options).firstObject == nil {
            let data = UIGraphicsImageRenderer(size: .init(width: 160, height: 110)).pngData { context in
                UIColor.systemTeal.setFill()
                context.fill(CGRect(x: 0, y: 0, width: 160, height: 110))
                UIColor.white.setFill()
                context.fill(CGRect(x: 66, y: 0, width: 12, height: 110))
            }
            try await PHPhotoLibrary.shared().performChanges { @Sendable in
                let asset = PHAssetCreationRequest.forAsset()
                let resource = PHAssetResourceCreationOptions()
                resource.originalFilename = "FilmWorkshop-Picker-Check.png"
                asset.addResource(with: .photo, data: data, options: resource)
                let album = PHAssetCollectionChangeRequest.creationRequestForAssetCollection(withTitle: albumName)
                if let created = asset.placeholderForCreatedAsset { album.addAssets([created] as NSArray) }
            }
        }
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["--uitest-fixture", "--uitest-reset"]
        app.launch()
        app.buttons["library-header-import"].tap()
        let albums = app.buttons.matching(NSPredicate(format: "label IN %@", ["Albums", "Collections", "相簿", "相册", "精选集"])).firstMatch
        XCTAssertTrue(albums.waitForExistence(timeout: 5), app.debugDescription)
        albums.tap()
        let album = app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS %@", albumName)).firstMatch
        XCTAssertTrue(album.waitForExistence(timeout: 5), app.debugDescription)
        album.tap()
        let item = app.scrollViews["photosView_content_scroll_view"].images.firstMatch
        XCTAssertTrue(item.waitForExistence(timeout: 5), app.debugDescription)
        item.tap()
        let add = app.buttons.matching(NSPredicate(format: "label IN %@", ["Done", "Add", "完成", "添加", "加入"])).firstMatch
        XCTAssertTrue(add.waitForExistence(timeout: 5), app.debugDescription)
        add.tap()
        XCTAssertTrue(app.staticTexts["5 张"].waitForExistence(timeout: 8), app.debugDescription)
        attach("Library-import-from-system-photos", app: app)
        app.terminate()
        app.launchArguments = ["--uitest-fixture"]
        app.launch()
        let added = app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH %@ OR label == %@", "Photo_5.", "FilmWorkshop-Picker-Check.png")).firstMatch
        XCTAssertTrue(added.waitForExistence(timeout: 5))
        added.tap()
        waitForPreview(app)
    }
    #endif

    @MainActor func testLibraryFavoriteCopyAndBatchUndo() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["--uitest-fixture", "--uitest-reset"]
        app.launch()
        app.staticTexts["WorkshopTestScene_4.png"].firstMatch.tap()
        waitForPreview(app)
        choose("stock", app: app)
        app.buttons["film-shelf"].tap()
        app.buttons.matching(identifier: "Fujifilm").element(boundBy: 0).tap()
        app.buttons["fujifilm_provia_100f"].tap()
        app.buttons["confirm-tool"].tap()
        app.buttons["更多照片操作"].tap()
        app.buttons["复制冲洗设置"].tap()
        app.buttons["复制"].tap()
        app.buttons["返回照片库"].tap()
        app.buttons["多选"].tap()
        app.buttons["WorkshopTestScene_2.png"].tap()
        app.buttons["WorkshopTestScene_3.png"].tap()
        app.buttons["所选照片操作"].tap()
        app.buttons["收藏所选照片"].tap()
        app.buttons["所选照片操作"].tap()
        app.buttons["套用已复制的设置"].tap()
        XCTAssertTrue(app.buttons["undo-batch-paste"].waitForExistence(timeout: 5))
        app.buttons["完成"].tap()
        app.buttons["gallery-filter"].tap()
        app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "收藏 · 2")).firstMatch.tap()
        XCTAssertTrue(app.staticTexts["WorkshopTestScene_2.png"].exists)
        XCTAssertFalse(app.staticTexts["WorkshopTestScene_4.png"].exists)
        app.buttons["gallery-filter"].tap()
        app.buttons.matching(NSPredicate(format: "label CONTAINS[c] %@", "Provia")).firstMatch.tap()
        XCTAssertTrue(app.staticTexts["WorkshopTestScene_2.png"].exists)
        app.buttons["undo-batch-paste"].tap()
        XCTAssertFalse(app.staticTexts["WorkshopTestScene_2.png"].exists)
        XCTAssertTrue(app.staticTexts["WorkshopTestScene_4.png"].exists)
    }
}

#if targetEnvironment(simulator)
extension WorkshopUITests {
    @MainActor func testTrashBatchRestoreAndCancelPermanentRemoval() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["--uitest-fixture", "--uitest-reset"]
        app.launch()
        XCTAssertTrue(app.staticTexts["WorkshopTestScene_4.png"].waitForExistence(timeout: 12))
        app.buttons["多选"].tap()
        app.buttons["WorkshopTestScene_4.png"].tap()
        app.buttons["WorkshopTestScene_2.png"].tap()
        app.buttons["移除 2 项编辑记录"].tap()
        XCTAssertTrue(app.buttons["recently-deleted"].waitForExistence(timeout: 8))
        app.buttons["recently-deleted"].tap()
        app.buttons["全选"].tap()
        attach("Recent-Selection", app: app)
        app.buttons["永久删除"].tap()
        XCTAssertTrue(app.alerts.buttons["取消"].waitForExistence(timeout: 3))
        app.alerts.buttons["取消"].tap()
        app.buttons["restore-deleted"].tap()
        XCTAssertTrue(app.staticTexts["WorkshopTestScene_4.png"].waitForExistence(timeout: 8))
        XCTAssertTrue(app.staticTexts["WorkshopTestScene_2.png"].exists)
        XCTAssertFalse(app.buttons["recently-deleted"].exists)
    }

    @MainActor func testFailedBackKeepsEditorUntilRetryAndPrivacyMenu() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["--uitest-fixture", "--uitest-reset", "--uitest-fail-edit"]
        app.launch()
        let tile = app.staticTexts["WorkshopTestScene_4.png"].firstMatch
        XCTAssertTrue(tile.waitForExistence(timeout: 12))
        tile.tap()
        waitForPreview(app)
        choose("border", app: app)
        app.switches["border-enabled"].tap()
        app.buttons["返回照片库"].tap()
        XCTAssertTrue(app.alerts.buttons["重试保存"].waitForExistence(timeout: 5))
        attach("Editor-Save-Failure", app: app)
        app.alerts.buttons["重试保存"].tap()
        XCTAssertTrue(tile.waitForExistence(timeout: 10))
        tile.tap()
        waitForPreview(app)
        app.buttons["export"].tap()
        let privacy = app.buttons["export-privacy"]
        XCTAssertTrue(privacy.waitForExistence(timeout: 5))
        XCTAssertTrue(privacy.label.contains("移除位置"))
        privacy.tap()
        attach("Export-Privacy", app: app)
        app.buttons["不含拍摄信息"].firstMatch.tap()
        XCTAssertTrue(privacy.label.contains("不含拍摄信息"))
        app.buttons["更改配方"].tap()
        app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'HEIF Display P3'")).firstMatch.tap()
        XCTAssertTrue(privacy.label.contains("不含拍摄信息"))

    }
}
#endif

#if targetEnvironment(simulator)
extension WorkshopUITests {
    @MainActor func testActiveSearchSurvivesSmallLibraryThreshold() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["--uitest-fixture", "--uitest-reset", "--uitest-seven-photos"]
        app.launch()
        let search = app.textFields["搜索照片"]
        XCTAssertTrue(search.waitForExistence(timeout: 12))
        search.tap()
        search.typeText("7\n")
        XCTAssertTrue(app.staticTexts["1 张"].waitForExistence(timeout: 5))
        app.buttons["多选"].tap()
        app.buttons["WorkshopTestScene_7.png"].tap()
        app.buttons["移除 1 项编辑记录"].tap()
        XCTAssertTrue(app.staticTexts["没有匹配的照片"].waitForExistence(timeout: 5))
        XCTAssertTrue(search.exists)
        app.buttons["清除搜索"].tap()
        XCTAssertTrue(app.staticTexts["6 张"].waitForExistence(timeout: 5))
    }

    @MainActor func testRemovingLastFavoriteClearsHiddenSelection() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["--uitest-fixture", "--uitest-reset"]
        app.launch()
        XCTAssertTrue(app.buttons["多选"].waitForExistence(timeout: 12))
        app.buttons["多选"].tap()
        let cell = app.buttons["WorkshopTestScene_4.png"]
        cell.tap()
        app.buttons["所选照片操作"].tap()
        app.buttons["收藏所选照片"].tap()
        app.buttons["完成"].tap()
        app.buttons["gallery-filter"].tap()
        app.buttons.matching(NSPredicate(format: "label BEGINSWITH '收藏 ·'")).firstMatch.tap()
        app.buttons["多选"].tap()
        cell.tap()
        app.buttons["所选照片操作"].tap()
        app.buttons["取消收藏所选照片"].tap()
        XCTAssertTrue(app.staticTexts["没有匹配的照片"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["contact-sheet"].isEnabled)
        XCTAssertFalse(app.buttons["移除 1 项编辑记录"].exists)
    }
}
#endif
