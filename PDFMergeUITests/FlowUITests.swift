import XCTest

final class FlowUITests: XCTestCase {
    private let app = XCUIApplication()

    override func setUpWithError() throws { continueAfterFailure = false }

    private func launch(language: String = "zh-Hans", reset: Bool = true,
                        extras: [String] = [],
                        templateCode: String = "PDFMERGE1:eyJ2ZXJzaW9uIjoxLCJzbG90cyI6WyJtYXRlcmlhbCJdfQ") {
        let firstOpen = extras.contains("-first-paywall")
        app.launchArguments = ["-ui-testing", "-fixtures", "-AppleLanguages", "(\(language))", "-AppleLocale", "en_US"]
            + (reset ? ["-reset"] : []) + (firstOpen ? [] : ["-skip-first-paywall"]) + extras
        app.launchEnvironment["PDFMERGE_TEST_PASTE"] = "\n\(templateCode)\n"
        app.launch()
        if !firstOpen && !extras.contains("-paywall") {
            XCTAssertTrue(app.buttons["home.pick"].waitForExistence(timeout: 15))
        }
    }

    private func tap(_ id: String, scroll: Bool = false) {
        let button = app.buttons[id].firstMatch
        if scroll {
            for index in 0..<12 {
                if button.exists && button.isHittable { break }
                if index < 6 { app.swipeUp() } else { app.swipeDown() }
            }
        }
        XCTAssertTrue(button.waitForExistence(timeout: 20), id)
        let enabled = XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == true AND enabled == true"), object: button)
        XCTAssertEqual(XCTWaiter.wait(for: [enabled], timeout: 20), .completed, id)
        button.tap()
    }

    private func choose(_ indices: [Int], from button: String = "home.pick") {
        tap(button, scroll: button.hasPrefix("batch.slot"))
        indices.forEach { tap("fixtures.file.\($0)") }
        tap("fixtures.open")
    }

    private func drag(_ source: XCUIElement, to target: XCUIElement) {
        let endpointsReady = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            source.exists && source.isHittable && source.isEnabled
                && target.exists && target.isHittable && target.isEnabled
        }, object: nil)
        XCTAssertEqual(XCTWaiter.wait(for: [endpointsReady], timeout: 12), .completed,
                       "Drag endpoints not ready: \(source) → \(target)")
        let center = CGVector(dx: 0.5, dy: 0.5)
        source.coordinate(withNormalizedOffset: center).press(
            forDuration: 1.2, thenDragTo: target.coordinate(withNormalizedOffset: center),
            withVelocity: .slow, thenHoldForDuration: 0.5
        )
    }

    private func assertLabel(_ label: String, on element: XCUIElement, file: StaticString = #filePath, line: UInt = #line) {
        let matches = XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == true AND label == %@", label), object: element)
        XCTAssertEqual(XCTWaiter.wait(for: [matches], timeout: 8), .completed, "Expected \(label) on \(element)", file: file, line: line)
    }

    private func shareRequested() {
        XCTAssertTrue(app.staticTexts["share.requested"].waitForExistence(timeout: 15))
    }

    private func tapPremiumPreviewButton(_ label: String) {
        let alert = app.alerts.matching(identifier: "Use this Premium feature once for free").firstMatch
        XCTAssertTrue(alert.waitForExistence(timeout: 10))
        XCTAssertEqual(app.alerts.count, 1)
        alert.buttons.matching(identifier: label).firstMatch.tap()
    }

    private func screenshot(_ name: String) {
        let attachment = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    func testImportCancelAppendRotateRemoveUndoAndShare() {
        launch(language: "en")
        tap("home.pick")
        tap("fixtures.cancel")
        XCTAssertTrue(app.buttons["home.pick"].exists)
        XCTAssertFalse(app.staticTexts["purchase.title"].exists)
        choose([0])
        choose([1], from: "edit.add")
        XCTAssertTrue(app.staticTexts["work.sourceBytes"].waitForExistence(timeout: 10))
        tap("edit.page.2")
        tap("edit.rotate")
        tap("edit.removePage")
        XCTAssertTrue(app.buttons["edit.undo"].isEnabled)
        tap("edit.undo")
        XCTAssertTrue(app.buttons["edit.page.2"].exists)
        tap("edit.generate")
        shareRequested()
        tap("work.back")
        tap("home.recent.0", scroll: true)
        XCTAssertFalse(app.staticTexts["share.requested"].exists)
        tap("result.share")
        shareRequested()
    }

    func testSavePDFPagesToPhotosWithoutWritingPhotoLibrary() {
        launch(language: "en", extras: ["-legacy-pro"])
        choose([0])
        tap("edit.photos.0")
        assertLabel("Save All Pages", on: app.buttons["photo.save"])
        tap("photo.page.1")
        assertLabel("Save Selected Pages", on: app.buttons["photo.save"])
        tap("photo.save")
        assertLabel("Images saved to Photos: 1", on: app.staticTexts["photo.saved"])
        tap("photo.close")

        tap("edit.generate")
        tap("result.photos", scroll: true)
        tap("photo.save")
        assertLabel("Images saved to Photos: 2", on: app.staticTexts["photo.saved"])
    }

    func testNewMergeCanShareOrderCardDirectly() {
        launch(language: "en")
        choose([0, 1])
        tap("edit.shareOrder")
        shareRequested()
        XCTAssertTrue(app.staticTexts["result.name"].exists)
        XCTAssertFalse(app.images["card.preview"].exists)
        tap("result.card", scroll: true)
        XCTAssertTrue(app.images["card.preview"].waitForExistence(timeout: 15))
        XCTAssertTrue(app.images["card.preview"].label.contains("#"))
    }

    func testCrossFileDragRegroupAndUndo() {
        launch(language: "en")
        choose([0, 1, 2])
        let mixedMessage = "Pages are mixed. Moving a file groups them again."
        let mixed = app.staticTexts.matching(NSPredicate(format: "identifier == %@", "edit.mixed")).firstMatch
        let mixedTexts = app.staticTexts.matching(
            NSPredicate(format: "identifier == %@ OR label == %@", "edit.mixed", mixedMessage)
        )
        let secondPage = app.buttons["edit.page.1"]
        let firstFile = app.buttons["edit.file.0"]

        func assertPageOrder(_ names: [String], line: UInt = #line) {
            for (index, name) in names.enumerated() {
                assertLabel("\(index + 1) · \(name).pdf", on: app.buttons["edit.page.\(index)"], line: line)
            }
        }

        let dropped = NSPredicate(format: "exists == true AND label == %@", "2 · Attachment.pdf")
        for _ in 0..<3 {
            drag(app.buttons["edit.page.3"], to: secondPage)
            if XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: dropped, object: secondPage)], timeout: 4) == .completed { break }
        }
        assertLabel("2 · Attachment.pdf", on: secondPage)
        assertLabel(mixedMessage, on: mixed)

        let attachmentFile = app.staticTexts["Attachment.pdf"]
        XCTAssertTrue(attachmentFile.waitForExistence(timeout: 8))
        attachmentFile.press(forDuration: 1)
        let moveToTop = app.descendants(matching: .any).matching(
            NSPredicate(format: "identifier == %@ OR label == %@", "edit.file.moveToTop", "Move to Top")
        ).firstMatch
        XCTAssertTrue(moveToTop.waitForExistence(timeout: 8))
        moveToTop.tap()
        assertLabel("Move Attachment.pdf", on: firstFile)
        assertPageOrder(["Attachment", "Attachment", "Attachment", "Application", "Application", "Receipt"])
        let regrouped = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in mixedTexts.count == 0 }, object: nil)
        XCTAssertEqual(XCTWaiter.wait(for: [regrouped], timeout: 8), .completed,
                       "Mixed notice still matched after regrouping: \(mixedTexts.debugDescription)")

        tap("edit.undo")
        assertLabel("Move Application.pdf", on: firstFile)
        assertPageOrder(["Application", "Attachment", "Application", "Receipt", "Attachment", "Attachment"])
        assertLabel(mixedMessage, on: mixed)
    }

    func testBadInputBlocksOutputAndDraftPersists() {
        launch(extras: ["-invalid-fixture"])
        choose([0, 3])
        XCTAssertTrue(app.buttons["edit.remove.1"].waitForExistence(timeout: 10))
        XCTAssertFalse(app.buttons["edit.generate"].isEnabled)
        tap("edit.remove.1")
        tap("work.back")
        app.terminate()
        launch(reset: false)
        tap("home.resume")
        tap("edit.generate")
        XCTAssertTrue(app.buttons["result.share"].waitForExistence(timeout: 10))
    }

    func testLegacyExpiryKeepsFilesAndTemplateAndOffersSingleBatch() {
        launch(language: "en", extras: ["-sample-template"])
        choose([0, 1])
        tap("edit.generate")
        XCTAssertTrue(app.buttons["result.share"].waitForExistence(timeout: 10))
        app.terminate()
        launch(language: "en", reset: false, extras: ["-expired", "-sample-template"])
        tap("home.recent.0", scroll: true)
        tap("result.rename")
        let dialog = app.alerts.firstMatch
        let field = dialog.textFields.firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        let length = (field.value as? String)?.count ?? 35
        field.coordinate(withNormalizedOffset: CGVector(dx: 0.97, dy: 0.5)).tap()
        field.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: length + 2) + "Packet")
        dialog.buttons["Save"].tap()
        XCTAssertEqual(app.staticTexts["result.name"].label, "Packet.pdf")
        tap("result.share")
        shareRequested()
        tap("work.back")
        tap("home.templates")
        XCTAssertTrue(app.buttons["template.slot.0"].waitForExistence(timeout: 10))
        tap("template.batch", scroll: true)
        XCTAssertTrue(app.buttons["batch.done"].waitForExistence(timeout: 10))
    }

    func testTemplateCodeMilestoneAndShares() {
        launch()
        tap("home.templates")
        tap("template.paste")
        XCTAssertTrue(app.buttons["template.slot.0"].waitForExistence(timeout: 10))
        choose([0], from: "template.slot.0")
        tap("template.apply", scroll: true)
        for index in 1...5 {
            if index > 1 { tap("home.resume"); tap("edit.page.0"); tap("edit.rotate") }
            tap("edit.generate")
            shareRequested()
            if index < 5 { tap("work.back") }
        }
        tap("result.milestone", scroll: true)
        XCTAssertTrue(app.images["card.preview"].waitForExistence(timeout: 15))
        tap("card.share")
        shareRequested()
        tap("card.done")
        tap("result.card", scroll: true)
        tap("card.template", scroll: true)
        shareRequested()
    }

    func testTemplateFileBatchPartialFailureAndRetry() {
        launch(language: "en", extras: ["-invalid-fixture", "-legacy-pro"])
        tap("home.templates")
        choose([0], from: "template.openFile")
        tap("template.batch", scroll: true)
        choose([0], from: "batch.slot.0.0")
        tap("batch.add", scroll: true)
        choose([3], from: "batch.slot.1.0")
        tap("batch.generate", scroll: true)
        XCTAssertTrue(app.buttons["batch.output.0"].waitForExistence(timeout: 10))
        XCTAssertTrue(app.buttons["batch.retry.1"].waitForExistence(timeout: 10))
        XCTAssertFalse(app.buttons["batch.output.1"].exists)
        choose([1], from: "batch.slot.1.0")
        tap("batch.retry.1", scroll: true)
        tap("batch.output.1", scroll: true)
        tap("batch.share")
        shareRequested()
    }

    func testFirstLaunchCanContinueForFreeAndUpgradeLater() {
        launch(language: "en", extras: ["-first-paywall"])
        XCTAssertTrue(app.staticTexts["purchase.title"].waitForExistence(timeout: 12))
        assertLabel("Continue for Free", on: app.buttons["purchase.continueFree"])
        tap("purchase.continueFree")
        choose([0, 1])
        tap("edit.generate")
        shareRequested()
        XCTAssertFalse(app.buttons["purchase.done"].exists)
        tap("work.back")
        tap("home.settings")
        tap("settings.pro")
        XCTAssertTrue(app.buttons["purchase.buy"].waitForExistence(timeout: 10))
        tap("purchase.done")

        app.terminate()
        launch(language: "en", reset: false, extras: ["-first-paywall"])
        XCTAssertTrue(app.buttons["home.pick"].waitForExistence(timeout: 15))
        XCTAssertFalse(app.staticTexts["purchase.title"].waitForExistence(timeout: 3))
    }

    func testFirstOpenShowsClosablePaywallOnce() {
        launch(extras: ["-first-paywall"])
        XCTAssertTrue(app.staticTexts["purchase.title"].waitForExistence(timeout: 12))
        tap("purchase.close")
        tap("home.pick")
        tap("fixtures.cancel")

        app.terminate()
        launch(reset: false, extras: ["-first-paywall"])
        XCTAssertTrue(app.buttons["home.pick"].waitForExistence(timeout: 15))
        XCTAssertFalse(app.staticTexts["purchase.title"].waitForExistence(timeout: 3))
    }

    func testUntranslatedLanguageShowsEnglish() {
        launch(language: "tr")
        tap("home.settings")
        XCTAssertTrue(app.buttons["settings.pro"].waitForExistence(timeout: 10))
        let labels = [app.staticTexts, app.buttons].flatMap { $0.allElementsBoundByIndex.map { $0.label } }
        XCTAssertEqual(labels.filter { $0.unicodeScalars.contains { (0x4E00...0x9FFF).contains($0.value) } }, [])
        XCTAssertEqual(labels.filter { $0.hasPrefix("settings.") || $0.hasPrefix("home.") }, [])
    }

    func testLegacyAndPurchasedUsersAlsoStartOnHome() {
        for argument in ["-legacy-pro", "-expired", "-owned-pro"] {
            launch(language: "en", extras: ["-first-paywall", argument])
            XCTAssertTrue(app.buttons["home.pick"].waitForExistence(timeout: 15))
            XCTAssertFalse(app.staticTexts["purchase.title"].waitForExistence(timeout: 3), argument)
            tap("home.settings")
            XCTAssertTrue(app.buttons["settings.pro"].waitForExistence(timeout: 10))
            XCTAssertFalse(app.buttons["purchase.done"].exists)
            app.terminate()
        }
    }

    func testOversizedSelectionCanReselectUpgradeOrKeepAvailableFiles() {
        launch(language: "en", extras: ["-sample-template"])
        assertLabel("Free PDF slots remaining: 5", on: app.staticTexts["limit.remaining"])
        choose([0, 1, 2])
        assertLabel("Free PDF slots remaining: 2", on: app.staticTexts["limit.remaining"])
        choose([0, 1, 2], from: "edit.add")
        let overflow = app.alerts["PDF selection exceeds the free limit"]
        XCTAssertTrue(overflow.waitForExistence(timeout: 25))
        let reselect = overflow.buttons["Choose again"].firstMatch
        XCTAssertTrue(reselect.waitForExistence(timeout: 10))
        if reselect.isHittable { reselect.tap() } else { reselect.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap() }
        tap("fixtures.cancel")
        XCTAssertFalse(app.buttons["edit.file.3"].exists)
        choose([0, 1, 2], from: "edit.add")
        XCTAssertTrue(overflow.waitForExistence(timeout: 25))
        let unlock = overflow.buttons["Unlock Premium"].firstMatch
        XCTAssertTrue(unlock.waitForExistence(timeout: 10))
        unlock.tap()
        XCTAssertTrue(app.buttons["purchase.done"].waitForExistence(timeout: 10))
        tap("purchase.done")
        XCTAssertFalse(app.buttons["edit.file.3"].exists)
        choose([0, 1, 2], from: "edit.add")
        XCTAssertTrue(overflow.waitForExistence(timeout: 25))
        let keep = overflow.buttons["Keep first 2"].firstMatch
        XCTAssertTrue(keep.waitForExistence(timeout: 10))
        keep.tap()
        XCTAssertTrue(app.buttons["edit.file.4"].waitForExistence(timeout: 10))
        XCTAssertFalse(app.buttons["edit.file.5"].exists)
        tap("edit.add")
        tap("purchase.done")
        tap("work.back")
        choose([1])
        XCTAssertFalse(app.buttons["edit.file.1"].exists)
        tap("work.back")
        tap("home.templates")
        tap("template.new", scroll: true)
        XCTAssertTrue(app.buttons["purchase.done"].waitForExistence(timeout: 10))
        XCTAssertFalse(app.alerts.firstMatch.exists)
    }

    func testOversizedTemplateDisallowsBatchWithoutConsumingPreview() throws {
        let data = try JSONSerialization.data(withJSONObject: ["version": 1, "slots": Array(repeating: "material", count: 6)])
        let code = "PDFMERGE1:" + data.base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
        launch(language: "en", templateCode: code)
        tap("home.templates")
        tap("template.paste")
        XCTAssertTrue(app.staticTexts["limit.template"].waitForExistence(timeout: 10))
        XCTAssertFalse(app.buttons["template.apply"].exists)
        tap("template.batch", scroll: true)
        tap("purchase.done")
        XCTAssertFalse(app.buttons["batch.generate"].exists)

        app.terminate()
        launch(language: "en", reset: false)
        tap("home.templates")
        tap("template.paste")
        tap("template.batch", scroll: true)
        choose([0], from: "batch.slot.0.0")
        tap("batch.generate", scroll: true)
        tapPremiumPreviewButton("Use once for free")
        XCTAssertTrue(app.buttons["batch.output.0"].waitForExistence(timeout: 10))
    }

    func testFailedShareCanRetryAndCancelledSaveKeepsResult() {
        launch(language: "en", extras: ["-delivery-outcomes"])
        choose([0])
        tap("edit.generate")
        let name = app.staticTexts["result.name"]
        XCTAssertTrue(name.waitForExistence(timeout: 10))
        let originalName = name.label
        XCTAssertTrue(app.staticTexts["delivery.failed"].waitForExistence(timeout: 10))
        tap("delivery.retry")
        shareRequested()
        XCTAssertFalse(app.staticTexts["delivery.failed"].exists)
        tap("result.saveFiles")
        XCTAssertTrue(name.exists)
        XCTAssertEqual(name.label, originalName)
        XCTAssertFalse(app.staticTexts["delivery.failed"].exists)
        XCTAssertFalse(app.buttons["delivery.retry"].exists)
        XCTAssertFalse(app.staticTexts["share.requested"].exists)
    }

    func testSinglePhotoUsePersistsAndBatchHasItsOwnUse() {
        launch(language: "en")
        choose([0])
        tap("edit.photos.0")
        tap("photo.save")
        tapPremiumPreviewButton("Cancel")
        tap("photo.save")
        tapPremiumPreviewButton("Use once for free")
        assertLabel("Images saved to Photos: 2", on: app.staticTexts["photo.saved"])

        app.terminate()
        launch(language: "en", reset: false)
        tap("home.resume")
        tap("edit.photos.0")
        tap("purchase.done")
        tap("work.back")
        tap("home.templates")
        tap("template.paste")
        tap("template.batch", scroll: true)
        choose([0], from: "batch.slot.0.0")
        tap("batch.generate", scroll: true)
        tapPremiumPreviewButton("Use once for free")
        XCTAssertTrue(app.buttons["batch.output.0"].waitForExistence(timeout: 10))
        tap("batch.done")
        tap("template.batch", scroll: true)
        XCTAssertTrue(app.buttons["purchase.done"].waitForExistence(timeout: 10))
    }

    func testStampIsFreeOnceThenShowsPaywall() {
        launch(language: "en")
        choose([0])
        tap("edit.generate")
        shareRequested()
        tap("result.stamp", scroll: true)
        let name = app.textFields["stamp.name"]
        XCTAssertTrue(name.waitForExistence(timeout: 10))
        name.tap()
        name.typeText("Sato\n")
        tap("stamp.apply", scroll: true)
        tapPremiumPreviewButton("Use once for free")
        XCTAssertTrue(app.buttons["stamp.shareLink"].waitForExistence(timeout: 20))
        screenshot("paid-02-stamped")
        tap("stamp.done")
        tap("result.stamp", scroll: true)
        XCTAssertTrue(app.buttons["purchase.done"].waitForExistence(timeout: 10))
    }

    func testFullHistoryCanBeOpenedOnce() {
        launch(language: "en")
        choose([0])
        tap("edit.generate")
        shareRequested()
        app.terminate()

        launch(language: "en", reset: false, extras: ["-later"])
        XCTAssertFalse(app.buttons["home.recent.0"].exists)
        tap("home.fullHistory", scroll: true)
        tapPremiumPreviewButton("Use once for free")
        XCTAssertTrue(app.navigationBars["Full history"].waitForExistence(timeout: 10))
        app.navigationBars["Full history"].buttons["Done"].tap()
        tap("home.fullHistory", scroll: true)
        XCTAssertTrue(app.buttons["purchase.done"].waitForExistence(timeout: 10))
    }

    func testAutomaticNamingCanBeUsedOnceAndBasicGenerationRemainsFree() {
        launch(language: "en")
        tap("home.templates")
        tap("template.paste")
        tap("template.editActive", scroll: true)
        let prefix = app.textFields["template.prefix"]
        XCTAssertTrue(prefix.waitForExistence(timeout: 10))
        prefix.tap()
        prefix.typeText("Packet")
        tap("template.save")
        choose([0], from: "template.slot.0")
        tap("template.apply", scroll: true)
        tap("edit.generateNamed")
        tapPremiumPreviewButton("Use once for free")
        assertLabel("Packet.pdf", on: app.staticTexts["result.name"])
        tap("work.back")
        tap("home.resume")
        tap("edit.page.0")
        tap("edit.rotate")
        tap("edit.generateNamed")
        tap("purchase.done")
        tap("edit.generate")
        shareRequested()
        XCTAssertNotEqual(app.staticTexts["result.name"].label, "Packet.pdf")
    }

    private func store(_ language: String) {
        launch(language: language, extras: ["-sample-template", "-store-shots"])
        tap("home.pick")
        for index in 0...2 { tap("fixtures.file.\(index)") }
        screenshot("store-\(language)-01-select")
        tap("fixtures.open")
        XCTAssertTrue(app.buttons["edit.page.5"].waitForExistence(timeout: 15))
        screenshot("store-\(language)-02-arrange")
        tap("edit.generate")
        XCTAssertTrue(app.buttons["result.share"].waitForExistence(timeout: 12))
        screenshot("store-\(language)-03-result")
        tap("result.card", scroll: true)
        XCTAssertTrue(app.images["card.preview"].waitForExistence(timeout: 30))
        XCTAssertTrue(app.images["card.preview"].isHittable)
        screenshot("store-\(language)-05-card")
        tap("card.done")
        tap("work.back")
        tap("home.templates")
        let preview = app.staticTexts["template.namingPreview"]
        for _ in 0..<4 {
            if preview.exists && preview.isHittable { break }
            app.swipeUp()
        }
        XCTAssertTrue(preview.waitForExistence(timeout: 8))
        screenshot("store-\(language)-04-template")
    }

    func testStoreSimplified() { store("zh-Hans") }
    func testStoreTraditional() { store("zh-Hant") }
    func testStoreEnglish() { store("en") }
    func testStoreJapanese() { store("ja") }

    func testPaidScreenshot() {
        launch(extras: ["-paywall"])
        XCTAssertTrue(app.staticTexts["purchase.title"].waitForExistence(timeout: 12))
        XCTAssertTrue(app.buttons["purchase.buy"].exists)
        XCTAssertTrue(app.buttons["purchase.restore"].exists)
        XCTAssertFalse(app.staticTexts["purchase.remaining"].exists)
        screenshot("paid-01-paywall")
    }
}
