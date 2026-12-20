import XCTest

final class PageTiming: XCTestCase {
  func testPageTiming() {
    continueAfterFailure = false
    let app: XCUIApplication = XCUIApplication()
    app.launchEnvironment["MAGPIE_UI_TEST"] = "1"
    let now: () -> Double = { ProcessInfo.processInfo.systemUptime }
    let start: Double = now()
    app.launch()
    let reload: XCUIElement = app.buttons["magpie.web.refresh"].firstMatch
    let heading: XCUIElement = app.staticTexts["magpie.web.pageTitle"].firstMatch
    XCTAssertTrue(reload.wait(for: \.isEnabled, toEqual: true, timeout: 90))
    XCTAssertTrue(heading.wait(for: \.label, toEqual: "供应商", timeout: 20))
    let ready: Double = now() - start
    let tabs: XCUIElement = app.tabBars.firstMatch
    let modern: Bool = tabs.buttons["插件"].exists
    let homeTabName: String = tabs.buttons["工作台"].exists ? "工作台" : "Magpie"
    let menu: XCUIElement = app.buttons["magpie.web.instanceMenu"].firstMatch
    let discover: XCUIElement = app.webViews.switches["发现"].firstMatch
    var open: [Double] = []
    var close: [Double] = []
    for _ in 0..<4 {
      let begin: Double = now()
      if modern {
        tabs.buttons["插件"].tap()
      } else {
        menu.tap()
        let item: XCUIElement = app.buttons["插件管理与运行"].firstMatch
        if !item.waitForExistence(timeout: 4), menu.isHittable { menu.tap() }
        item.tap()
      }
      XCTAssertTrue(discover.wait(for: \.isHittable, toEqual: true, timeout: 40))
      let loaded: Double = now()
      open.append(loaded - begin)
      if modern { tabs.buttons[homeTabName].tap() }
      else { app.buttons["magpie.plugins.dismiss"].firstMatch.tap() }
      if modern {
        XCTAssertTrue(tabs.buttons[homeTabName].wait(for: \.isSelected, toEqual: true, timeout: 60))
      } else {
        XCTAssertTrue(app.buttons["magpie.plugins.dismiss"].firstMatch.waitForNonExistence(timeout: 60))
      }
      XCTAssertTrue(heading.wait(for: \.label, toEqual: "供应商", timeout: 20))
      XCTAssertTrue(reload.wait(for: \.isEnabled, toEqual: true, timeout: 60))
      let onScreen: NSPredicate = NSPredicate { _, _ in
        guard reload.exists, heading.exists else { return false }
        let frame: CGRect = reload.frame
        return !frame.isEmpty && app.frame.contains(frame) && app.frame.intersects(heading.frame)
      }
      let visible: XCTNSPredicateExpectation = XCTNSPredicateExpectation(predicate: onScreen, object: reload)
      XCTAssertEqual(XCTWaiter.wait(for: [visible], timeout: 60), .completed)
      XCTAssertTrue(reload.wait(for: \.isHittable, toEqual: true, timeout: 60))
      close.append(now() - loaded)
    }
    print("MAGPIE_TIMING {\"independent\":\(modern),\"launch\":\(ready),\"open\":\(open),\"return\":\(close)}")
    app.terminate()
  }
}
