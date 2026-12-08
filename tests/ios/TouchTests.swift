import XCTest

extension LaunchTests {
    // The host driver copies geometry from the test mod in the game sandbox
    // into the test runner sandbox. Only XCTest produces the input events.
    func testTouchPurchase() throws {
        select("Custos Touch")
        let input = FileManager.default.temporaryDirectory.appendingPathComponent("custos-touch.json")
        try? FileManager.default.removeItem(at: input)
        app.buttons["launchGame"].tap()
        var last = ""
        let deadline = Date(timeIntervalSinceNow: 100)
        while Date() < deadline {
            Thread.sleep(forTimeInterval: 0.5)
            guard let data = try? Data(contentsOf: input),
                  let values = try? JSONSerialization.jsonObject(with: data) as? [String:Any],
                  let action = values["action"] as? String, action != last else { continue }
            if action == "done" { XCTAssertEqual(last,"drag"); return }
            guard let x=values["x"] as? Double, let y=values["y"] as? Double else { continue }
            let card = app.coordinate(withNormalizedOffset: CGVector(dx:x,dy:y))
            if action=="tap" || action=="play" {
                card.tap()
            } else if action=="drag", let tx=values["tx"] as? Double, let ty=values["ty"] as? Double {
                card.press(forDuration: 0.25, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx:tx,dy:ty)))
            }
            last=action
        }
        XCTFail("No purchase confirmation after \(last)")
    }
}
