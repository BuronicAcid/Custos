import XCTest

final class LaunchTests: XCTestCase {
    let app = XCUIApplication(bundleIdentifier: "com.bernic.custos")
    override func setUp() {
        continueAfterFailure = false
        app.launch()

    }
    func select(_ name: String) {
        let picker = app.buttons["instancePicker"]
        XCTAssertTrue(picker.waitForExistence(timeout: 20), app.debugDescription)
        picker.tap()
        let item = app.buttons[name].firstMatch
        XCTAssertTrue(item.waitForExistence(timeout: 3), app.debugDescription)
        item.tap()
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
    func testCloudRoundTrip() { roundTrip(usingCloud:true) }
    func testFolderRoundTrip() { roundTrip(usingCloud:false) }
    private func roundTrip(usingCloud: Bool) {
        app.tabBars.buttons["同步"].tap()
        let choose = app.buttons["选择共用文件夹"]
        if choose.exists {
            choose.tap()
            let destination = usingCloud ? "iCloud" : "iPhone"
            let local = app.cells.matching(NSPredicate(format:"label CONTAINS[c] %@ AND identifier BEGINSWITH 'DOC.sidebar.item'",destination)).firstMatch
            for _ in 0..<5 {
                if local.exists && local.isHittable { break }
                let back = app.navigationBars.buttons.matching(NSPredicate(format:"label IN %@",["浏览","返回","Browse","Back"])).firstMatch
                if back.exists && back.isHittable { back.tap() } else { app.swipeUp() }
            }
            XCTAssertTrue(local.exists,app.debugDescription)
            local.tap()
            let folders = ["Custos"]
            for name in folders {
                let folder=app.cells.matching(NSPredicate(format:"label BEGINSWITH[c] %@", name+",")).firstMatch
                if app.navigationBars.buttons.matching(NSPredicate(format:"label BEGINSWITH[c] %@",name+",")).firstMatch.exists { continue }
                for _ in 0..<14 {
                    if folder.exists && folder.isHittable { break }
                    let from=app.coordinate(withNormalizedOffset:CGVector(dx:0.75,dy:0.8))
                    let to=app.coordinate(withNormalizedOffset:CGVector(dx:0.75,dy:0.4))
                    from.press(forDuration:0.08,thenDragTo:to)
                }
                XCTAssertTrue(folder.exists,app.debugDescription)
                if name == folders.last { folder.tap() } else { folder.doubleTap() }
                Thread.sleep(forTimeInterval:0.7)
            }
            let open=app.buttons.matching(NSPredicate(format:"label IN %@",["打开","Open","选取","选择","完成"])).firstMatch
            XCTAssertTrue(open.waitForExistence(timeout:5),app.debugDescription)
            open.tap()
        }
        let snapshot=app.buttons.matching(NSPredicate(format:"label CONTAINS 'Custos 同步验收'")).firstMatch
        for _ in 0..<8 {
            if snapshot.exists && snapshot.isHittable { break }
            app.buttons["刷新快照"].tap()
            Thread.sleep(forTimeInterval:1)
        }
        XCTAssertTrue(snapshot.exists, app.debugDescription)
        snapshot.tap()
        XCTAssertTrue(app.buttons["launchGame"].waitForExistence(timeout:30),app.debugDescription)
        XCTAssertTrue(app.buttons["instancePicker"].label.contains("Custos 同步验收") ||
                      String(describing:app.buttons["instancePicker"].value).contains("Custos 同步验收"))
        app.tabBars.buttons["同步"].tap()
        app.buttons["上传当前快照"].tap()
        let second=app.buttons.matching(NSPredicate(format:"label CONTAINS 'Custos 同步验收'")).element(boundBy:1)
        XCTAssertTrue(second.waitForExistence(timeout:30),app.debugDescription)
        if !usingCloud { app.buttons["断开文件夹"].tap() }
    }
    // The fixture has a marker file in its save directory. Verify it on-device after restoring.
    func testSelectedFolderSnapshot() {
        select("Custos 验收 0.2")
        app.tabBars.buttons["同步"].tap()
        let upload=app.buttons["上传当前快照"]
        XCTAssertTrue(upload.exists && upload.isEnabled)
        upload.tap()
        Thread.sleep(forTimeInterval:2)
        let snapshot=app.buttons.matching(NSPredicate(format:"label BEGINSWITH '20' AND label CONTAINS 'Custos 验收 0.2'")).firstMatch
        XCTAssertTrue(snapshot.waitForExistence(timeout:10))
        snapshot.tap()
        XCTAssertTrue(app.buttons["launchGame"].waitForExistence(timeout:15),app.debugDescription)
        app.buttons["launchGame"].tap()
        Thread.sleep(forTimeInterval:8)
        app.terminate()
        app.launch()
    }
    func testLauncherAndGameOrientation() {
        select("Custos 验收 0.2")
        XCTAssertLessThan(app.frame.width,app.frame.height)
        for name in ["游戏库","模组","整合包","同步","实例"] {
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
