import XCTest

final class LaunchTests: XCTestCase {
    let app = XCUIApplication(bundleIdentifier: "com.bernic.custos")
    override func setUp() {
        continueAfterFailure = false
        app.launch()

    }
    // Does not start a login or record a live QR challenge.
    func testSteamLibraryEntry() throws {
        let tab = app.tabBars.buttons["游戏库"]
        XCTAssertTrue(tab.waitForExistence(timeout: 15))
        tab.tap()
        let login = app.buttons["steamLogin"]
        let account = app.descendants(matching: .any)["steamAccount"]
        let present = NSPredicate { _, _ in login.exists || account.exists }
        let ready = XCTNSPredicateExpectation(predicate: present, object: app)
        XCTAssertEqual(XCTWaiter.wait(for: [ready], timeout: 30), .completed)
        XCTAssertFalse(app.buttons["检索 GitHub 版本"].exists)
        XCTAssertFalse(app.buttons["steamDownload"].exists && !account.exists)
    }

    func select(_ name: String) {
        let picker = app.buttons["instancePicker"]
        XCTAssertTrue(picker.waitForExistence(timeout: 20), app.debugDescription)
        picker.tap()
        let item = app.buttons[name].firstMatch
        XCTAssertTrue(item.waitForExistence(timeout: 3), app.debugDescription)
        item.tap()
    }
    // Install the --with-menu-quit fixtures before running this regression.
    func testRelaunchAfterMenuQuit() throws {
        let picker = app.buttons["instancePicker"]
        try XCTSkipUnless(picker.waitForExistence(timeout: 5))
        picker.tap()
        try XCTSkipUnless(app.buttons["Custos Quit A"].firstMatch.exists, "Requires menu-quit fixtures")
        app.buttons["Custos Quit A"].firstMatch.tap()
        for label in ["A", "A", "B"] {
            select("Custos Quit " + label)
            let launch = app.buttons["launchGame"]
            launch.tap()
            let inGame = XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == false"), object: launch)
            XCTAssertEqual(XCTWaiter.wait(for: [inGame], timeout: 20), .completed)
            XCTAssertTrue(launch.waitForExistence(timeout: 90))
            app.buttons["查看运行日志"].tap()
            let marker = NSPredicate(format: "label CONTAINS %@", "CUSTOS_RELAUNCH_MENU")
            XCTAssertTrue(app.staticTexts.matching(marker).firstMatch.waitForExistence(timeout: 8))
            app.buttons["完成"].tap()
        }
    }

    func testLanguageSwitch() throws {
        let picker = app.buttons["instancePicker"]
        try XCTSkipUnless(picker.waitForExistence(timeout: 5))
        picker.tap()
        let fixture = app.buttons["Custos Language A"].firstMatch
        try XCTSkipUnless(fixture.exists, "Requires --with-language fixtures")
        fixture.tap()
        let launch = app.buttons["launchGame"]
        launch.tap()
        let inGame = XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == false"), object: launch)
        XCTAssertEqual(XCTWaiter.wait(for: [inGame], timeout: 20), .completed)
        XCTAssertTrue(launch.waitForExistence(timeout: 180))
        app.buttons["查看运行日志"].tap()
        for marker in ["1\ten-us", "2\tzh_CN", "3\ten-us"] {
            let text = NSPredicate(format: "label CONTAINS %@", "CUSTOS_LANGUAGE_MENU\t" + marker)
            XCTAssertTrue(app.staticTexts.matching(text).firstMatch.waitForExistence(timeout: 10))
        }
    }

    private func runGame(_ name: String) {
        select(name)
        let launch = app.buttons["launchGame"]
        if !launch.isHittable { app.swipeUp() }
        XCTAssertTrue(launch.waitForExistence(timeout: 4), app.debugDescription)
        launch.tap()
        // SDL draws the game. The acceptance driver checks the game-written save and log.
        XCTAssertTrue(NSPredicate(format:"exists == false").evaluate(with: launch) ||
            XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: NSPredicate(format:"exists == false"), object: launch)], timeout: 15) == .completed)
        Thread.sleep(forTimeInterval: 38)

    }
    private func reveal(_ element: XCUIElement) {
        for _ in 0..<8 {
            if element.exists && element.isHittable { return }
            let list = app.collectionViews.firstMatch
            let source = list.coordinate(withNormalizedOffset: CGVector(dx: 0.65, dy: 0.85))
            let target = list.coordinate(withNormalizedOffset: CGVector(dx: 0.65, dy: 0.20))
            source.press(forDuration: 0.05, thenDragTo: target)
            Thread.sleep(forTimeInterval: 0.3)
        }
    }
    func testFaultRecovery() {
        select("Custos B")
        app.buttons["launchGame"].tap()
        Thread.sleep(forTimeInterval: 15)
        app.terminate()
        app.launch()
        select("Custos B")
        let logs=app.buttons["查看运行日志"]
        reveal(logs)
        logs.tap()
        XCTAssertTrue(app.staticTexts.containing(NSPredicate(format:"label CONTAINS %@", "intentional startup failure")).firstMatch.waitForExistence(timeout:5) ||
            app.staticTexts.matching(NSPredicate(format:"label CONTAINS %@", "intentional startup failure")).firstMatch.exists)
        app.buttons["完成"].tap()
        app.tabBars.buttons["模组"].tap()
        let toggle=app.switches.matching(NSPredicate(format:"label CONTAINS %@", "Custos Fault")).firstMatch
        reveal(toggle)
        XCTAssertTrue(toggle.exists,app.debugDescription)
        let control = toggle.switches.firstMatch
        if control.exists {
            control.tap()
        } else {
            toggle.coordinate(withNormalizedOffset: CGVector(dx: 0.94, dy: 0.5)).tap()
        }
        let disabled = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value == '0'"), object: toggle)
        XCTAssertEqual(XCTWaiter.wait(for: [disabled], timeout: 6), .completed, app.debugDescription)
        app.terminate()
        app.launch()
        runGame("Custos A")
        app.terminate()
        app.launch()
        runGame("Custos B")
    }
    // With an empty game catalog, import a Steam .love placed in the app's Documents.
    func testFilesImport() {
        app.tabBars.buttons["游戏库"].tap()
        let button = app.buttons["导入 Steam 游戏文件"]
        reveal(button)
        button.tap()
        let nav = app.descendants(matching: .any)
        func match(_ labels: [String]) -> XCUIElement {
            nav.matching(NSPredicate(format: "label IN %@", labels)).firstMatch
        }
        let file = app.cells.matching(NSPredicate(format: "label BEGINSWITH[c] 'Balatro.love'")).firstMatch
        if !(file.exists && file.isHittable) {
            let local = app.cells.matching(NSPredicate(format: "label CONTAINS[c] 'iPhone' AND identifier BEGINSWITH 'DOC.sidebar.item'")).firstMatch
            for _ in 0..<12 {
                if local.exists && local.isHittable { break }
                let from = app.coordinate(withNormalizedOffset: CGVector(dx: 0.23, dy: 0.86))
                let to = app.coordinate(withNormalizedOffset: CGVector(dx: 0.23, dy: 0.62))
                from.press(forDuration: 0.05, thenDragTo: to)
            }
            XCTAssertTrue(local.exists && local.isHittable, app.debugDescription)
            local.tap()
            let folder = app.cells.matching(NSPredicate(format: "label BEGINSWITH[c] 'Custos'")).firstMatch
            for _ in 0..<18 {
                if (file.exists && file.isHittable) || (folder.exists && folder.isHittable) { break }
                let from = app.coordinate(withNormalizedOffset: CGVector(dx: 0.75, dy: 0.88))
                let to = app.coordinate(withNormalizedOffset: CGVector(dx: 0.75, dy: 0.43))
                from.press(forDuration: 0.05, thenDragTo: to)
            }
            if !(file.exists && file.isHittable) {
                XCTAssertTrue(folder.exists && folder.isHittable, app.debugDescription)
                folder.tap()
            }
        }
        XCTAssertTrue(file.waitForExistence(timeout: 4), app.debugDescription)
        file.tap()
        let open = match(["打开", "Open"])
        if open.waitForExistence(timeout: 2) && open.isHittable { open.tap() }
        XCTAssertTrue(app.textFields["实例名称"].waitForExistence(timeout: 12), app.debugDescription)
    }
    func testLauncherAndGameOrientation() {
        select("Custos 验收 0.2")
        XCTAssertLessThan(app.frame.width,app.frame.height)
        for name in ["游戏库","模组","整合包","实例"] {
            app.tabBars.buttons[name].tap()
        }
        let touch = app.switches.matching(NSPredicate(format:"label CONTAINS %@", "移动拖放操作")).firstMatch
        if touch.value as? String == "1" {
            let inner = touch.switches.firstMatch
            if inner.exists { inner.tap() } else { touch.tap() }
        }
        XCTAssertEqual(touch.value as? String,"0")
        app.buttons["launchGame"].tap()
        let deadline=Date(timeIntervalSinceNow:35)
        while Date()<deadline && app.frame.width <= app.frame.height { Thread.sleep(forTimeInterval:0.5) }
        XCTAssertGreaterThan(app.frame.width,app.frame.height)
        Thread.sleep(forTimeInterval:7)
        app.terminate()
        app.launch()
        XCTAssertTrue(app.tabBars.buttons["实例"].waitForExistence(timeout:10))
        XCTAssertLessThan(app.frame.width,app.frame.height)
    }
    func testA() { runGame("Custos A") }
    func testB() { runGame("Custos B") }
    func testResumeA() { runGame("Custos A") }
    func testResumeB() { runGame("Custos B") }
}
#if targetEnvironment(simulator)
// Uses the isolated library seeded by tests/catalog_live.py, never the user's account.
final class ModTests: XCTestCase {
    let app = XCUIApplication(bundleIdentifier: "com.bernic.custos")

    private func capture(_ name: String) {
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    // Measure one actual user scroll per page. Exclude page switches and
    // accessibility queries from the measured interval.
    func testCatalogScrolling() {
        continueAfterFailure = false
        app.launchArguments = ["-CustosModTests", "-CustosScrollProbe"]
        app.launch()
        let online = app.segmentedControls.buttons["在线目录"]
        XCTAssertTrue(online.waitForExistence(timeout: 10))
        online.tap()
        let next = app.buttons["nextPage"]
        XCTAssertTrue(next.waitForExistence(timeout: 5))
        let options = XCTMeasureOptions()
        options.iterationCount = 5
        options.invocationOptions = [.manuallyStart, .manuallyStop]
        measure(metrics: [XCTOSSignpostMetric.scrollingAndDecelerationMetric], options: options) {
            XCTAssertTrue(next.isEnabled)
            startMeasuring()
            app.swipeUp()
            stopMeasuring()
            // XCTest may return while the view is still decelerating.
            // Keep the page change outside that scroll phase.
            Thread.sleep(forTimeInterval: 3.5)
            next.tap()
            XCTAssertTrue(app.textFields["modSearch"].isHittable)
        }
    }

    func testPageDuringDeceleration() {
        continueAfterFailure = false
        app.launchArguments = ["-CustosModTests", "-CustosScrollProbe"]
        app.launch()
        let online = app.segmentedControls.buttons["在线目录"]
        XCTAssertTrue(online.waitForExistence(timeout: 10))
        online.tap()
        let next = app.buttons["nextPage"]
        XCTAssertTrue(next.waitForExistence(timeout: 5))
        let hit = next.frame
        let touch = app.coordinate(withNormalizedOffset: .zero)
            .withOffset(CGVector(dx: hit.midX, dy: hit.midY))
        for page in 2...7 {
            app.swipeUp()
            touch.tap()
            let label = app.buttons["pageNumber"].label
            XCTAssertTrue(label.hasPrefix("\(page) /"), "Unexpected page \(label)")
            XCTAssertTrue(app.textFields["modSearch"].isHittable)
        }
    }

    func testModBrowser() throws {
        continueAfterFailure = false
        app.launchArguments = ["-CustosModTests"]
        app.launch()
        let debug = app.buttons["modTile-local:DebugPlus"]
        XCTAssertTrue(debug.waitForExistence(timeout: 10), "Seed the isolated catalog fixture first")
        debug.tap()
        XCTAssertTrue(app.buttons["modDetailToggle"].waitForExistence(timeout: 4))
        XCTAssertTrue(app.buttons["modRemove"].exists)
        capture("local-details")
        app.buttons["modDetailToggle"].tap()
        let toggle = app.switches["modToggle-DebugPlus"].firstMatch
        XCTAssertTrue(toggle.waitForExistence(timeout: 4))
        XCTAssertEqual(toggle.value as? String, "0")
        toggle.tap()
        let enabled = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value == '1'"), object: toggle)
        XCTAssertEqual(XCTWaiter.wait(for: [enabled], timeout: 5), .completed)
        app.segmentedControls.buttons["在线目录"].tap()
        let next = app.buttons["nextPage"]
        let previous = app.buttons["previousPage"]
        XCTAssertTrue(next.waitForExistence(timeout: 5))
        XCTAssertFalse(previous.isEnabled)
        capture("catalog")
        app.swipeUp()
        app.swipeUp()
        next.tap()
        XCTAssertTrue(previous.isEnabled)
        XCTAssertTrue(app.textFields["modSearch"].isHittable)
        capture("second-page")
        previous.tap()
        XCTAssertFalse(previous.isEnabled)
        let search = app.textFields["modSearch"]
        search.tap()
        search.typeText("Fickle\n")
        let result = app.buttons["modTile-bmi:1RedOne@FickleFox"]
        XCTAssertTrue(result.waitForExistence(timeout: 5))
        XCTAssertFalse(next.exists)
        result.tap()
        XCTAssertTrue(app.buttons["modInstall"].waitForExistence(timeout: 5))
        capture("catalog-details")
        app.buttons["完成"].tap()
        app.buttons["清空搜索"].tap()
        XCTAssertTrue(next.waitForExistence(timeout: 5))
        app.buttons["modSources"].tap()
        let store = app.buttons.matching(NSPredicate(format: "label CONTAINS 'Thunderstore'")).firstMatch
        XCTAssertTrue(store.waitForExistence(timeout: 5))
        store.tap()
        XCTAssertTrue(app.buttons["modSources"].label.contains("Thunderstore"))
        capture("thunderstore")
    }
}
final class RuntimeTests: XCTestCase {
    // Seed Custos-RuntimeTests with tests/fixtures.py. Never enters a Steam session.
    func testSaveAndQuit() {
        continueAfterFailure = false
        let app = XCUIApplication(bundleIdentifier: "com.bernic.custos")
        app.launchArguments = ["-CustosRuntimeTests"]
        app.launchEnvironment["CUSTOS_TEST_SAVE_QUIT"] = "1"
        app.launch()
        func select(_ instance: String) {
            let picker = app.buttons["instancePicker"]
            XCTAssertTrue(picker.waitForExistence(timeout: 14))
            if picker.label.contains(instance) { return }
            picker.tap()
            let item = app.buttons[instance].firstMatch
            XCTAssertTrue(item.waitForExistence(timeout: 4))
            item.tap()
            XCTAssertTrue(picker.label.contains(instance))
        }
        for (instance, expected) in [("Custos A", "CUSTOS_QUEUED"), ("Custos A", "CUSTOS_RESUMED"),
                                     ("Custos B", "CUSTOS_QUEUED"), ("Custos B", "CUSTOS_RESUMED")] {
            select(instance)
            let launch = app.buttons["launchGame"]
            launch.tap()
            let gone = XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == false"), object: launch)
            XCTAssertEqual(XCTWaiter.wait(for: [gone], timeout: 25), .completed)
            // Let SDL render without repeated accessibility-tree queries.
            Thread.sleep(forTimeInterval: 10)
            XCTAssertTrue(launch.waitForExistence(timeout: 240))
            // The isolated library never persists the user's selection. A
            // freshly recreated launcher defaults to the first UUID.
            select(instance)
            app.buttons["查看运行日志"].tap()
            let marker = NSPredicate(format: "label CONTAINS %@", expected)
            XCTAssertTrue(app.staticTexts.matching(marker).firstMatch.waitForExistence(timeout: 8))
            app.buttons["完成"].tap()
        }
    }
}
#endif
