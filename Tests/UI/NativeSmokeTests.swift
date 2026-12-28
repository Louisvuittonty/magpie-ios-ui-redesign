import XCTest

final class NativeSmokeTests: XCTestCase {
  override func setUpWithError() throws {
    continueAfterFailure = false
  }

  private func capture(_ app: XCUIApplication, _ name: String) {
    let image = XCTAttachment(screenshot: app.screenshot())
    image.name = name
    image.lifetime = .keepAlways
    add(image)
  }

  private func openPageMenu(_ app: XCUIApplication, file: StaticString = #filePath, line: UInt = #line) {
    let menu = app.buttons["magpie.web.instanceMenu"].firstMatch
    let ready = app.buttons["magpie.web.enterFullscreen"].firstMatch
    let loading = app.descendants(matching: .any)["magpie.web.preparing"].firstMatch
    XCTAssertTrue(loading.waitForNonExistence(timeout: 20), file: file, line: line)
    XCTAssertTrue(menu.wait(for: \.isHittable, toEqual: true, timeout: 20), file: file, line: line)
    menu.tap()
    if !ready.waitForExistence(timeout: 5), !app.buttons["切换页面"].exists, menu.isHittable {
      capture(app, "Magpie-Menu-Not-Expanded")
      if !ready.exists, menu.isHittable { menu.tap() }
    }
    XCTAssertTrue(ready.waitForExistence(timeout: 12), file: file, line: line)
  }

  private func expandMenu(_ app: XCUIApplication, _ title: String, _ id: String) {
    let item = app.buttons.matching(NSPredicate(format: "identifier == %@ OR label == %@", id, title)).firstMatch
    XCTAssertTrue(item.wait(for: \.isHittable, toEqual: true, timeout: 10))
    item.tap()
  }

  private func assertPage(_ title: String, in app: XCUIApplication) {
    let heading = app.staticTexts["magpie.web.pageTitle"].firstMatch
    XCTAssertTrue(heading.waitForExistence(timeout: 15))
    XCTAssertTrue(heading.wait(for: \.label, toEqual: title, timeout: 20))
    XCTAssertFalse(heading.frame.isEmpty)
    XCTAssertTrue(app.frame.intersects(heading.frame))
  }

  private func assertRootTabs(in app: XCUIApplication, selected: String) {
    let buttons: XCUIElementQuery = app.tabBars.firstMatch.buttons
    XCTAssertTrue(buttons[selected].wait(for: \.isSelected, toEqual: true, timeout: 10))
    XCTAssertEqual(buttons.count, 4)
    XCTAssertEqual(buttons.allElementsBoundByIndex.map(\.label), ["工作台", "插件", "连接", "设置"])
  }

  private func assertLocalPlugins(in app: XCUIApplication) {
    assertRootTabs(in: app, selected: "插件")
    let mode: XCUIElement = app.segmentedControls["magpie.plugins.mode"].firstMatch
    XCTAssertTrue(mode.buttons["本机"].isSelected)
    XCTAssertFalse(mode.buttons["远程实例"].isSelected)
    XCTAssertFalse(app.buttons["magpie.plugins.dismiss"].exists)
  }

  private func loadedDocument(_ page: String, in app: XCUIApplication, replacing previous: UUID? = nil) throws -> UUID {
    let menu: XCUIElement = app.buttons["magpie.web.instanceMenu"].firstMatch
    func documentID() -> UUID? {
      guard let value = menu.value as? String, value.hasPrefix("\(page)，"),
            let marker = value.range(of: "，已加载，文档:"),
            let id = UUID(uuidString: String(value[marker.upperBound...])), id != previous else { return nil }
      return id
    }
    if let id = documentID() { return id }
    let ready = NSPredicate { _, _ in documentID() != nil }
    let loaded = XCTNSPredicateExpectation(predicate: ready, object: menu)
    XCTAssertEqual(XCTWaiter.wait(for: [loaded], timeout: 20), .completed, "\(page) 未就绪：\(String(describing: menu.value))")
    return try XCTUnwrap(documentID())
  }

  private func launchWorkbench(withProviderFixtures: Bool = false, withRoutingDecisionFixture: Bool = false,
                               withGroupPatternFixture: Bool = false, withGroupFilterFixture: Bool = false) -> XCUIApplication {
    let app = XCUIApplication()
    if withProviderFixtures { app.launchEnvironment["MAGPIE_UI_LONG_PROVIDERS"] = "1" }
    if withRoutingDecisionFixture { app.launchEnvironment["MAGPIE_UI_ROUTING_DECISION_FIXTURE"] = "1" }
    if withGroupPatternFixture { app.launchEnvironment["MAGPIE_UI_GROUP_PATTERN_FIXTURE"] = "1" }
    if withGroupFilterFixture { app.launchEnvironment["MAGPIE_UI_GROUP_FILTER_FIXTURE"] = "1" }
    app.launchEnvironment["MAGPIE_UI_TEST"] = "1"
    app.launchEnvironment["MAGPIE_UI_FORCE_DASHBOARD"] = "1"
    app.launchEnvironment["MAGPIE_UI_APPEARANCE"] = "light"
    app.launch()
    assertRootTabs(in: app, selected: "工作台")
    return app
  }

  private func waitForWorkbenchDocument(_ id: String, in app: XCUIApplication, file: StaticString = #filePath, line: UInt = #line) {
    let ready = app.descendants(matching: .any).matching(NSPredicate(
      format: "identifier == %@ AND value == %@", "magpie.workbench.serviceStatus", "管理页面已就绪"
    )).firstMatch
    XCTAssertTrue(ready.waitForExistence(timeout: 45), "管理页面未就绪：\(id)", file: file, line: line)
  }

  private func openWorkbenchPage(_ id: String, in app: XCUIApplication, file: StaticString = #filePath, line: UInt = #line) -> XCUIElement {
    let entry = app.buttons["magpie.workbench.page.\(id)"].firstMatch
    let dashboard = app.scrollViews["magpie.workbench"].firstMatch
    XCTAssertTrue(dashboard.waitForExistence(timeout: 15), file: file, line: line)
    waitForWorkbenchDocument(id, in: app, file: file, line: line)
    for _ in 0..<5 {
      if entry.isHittable { break }
      dashboard.swipeUp()
    }
    XCTAssertTrue(entry.wait(for: \.isHittable, toEqual: true, timeout: 10), file: file, line: line)
    entry.tap()
    return entry
  }

  func testWorkbenchCategoriesAndReturnsFromManagement() {
    let app = launchWorkbench()
    XCTAssertTrue(app.staticTexts["管理你的 AI 工作流"].waitForExistence(timeout: 15))
    XCTAssertTrue(app.staticTexts["接入与网关"].exists)
    XCTAssertTrue(app.staticTexts["路由与策略"].exists)
    XCTAssertTrue(app.staticTexts["数据与工作区"].exists)
    let settingsMore = app.buttons["magpie.workbench.more"]
    XCTAssertTrue(settingsMore.wait(for: \.isHittable, toEqual: true, timeout: 10))
    settingsMore.tap()
    let magpieSettingsButton = app.buttons["Magpie 设置"]
    XCTAssertTrue(magpieSettingsButton.wait(for: \.isHittable, toEqual: true, timeout: 10))
    magpieSettingsButton.tap()
    XCTAssertTrue(app.navigationBars["网页设置"].waitForExistence(timeout: 15))
    let settingsControl = app.descendants(matching: .any).matching(identifier: "magpie.native.settings.colorblind").firstMatch
    if settingsControl.waitForExistence(timeout: 35) {
      XCTAssertTrue(app.descendants(matching: .any).matching(identifier: "magpie.native.settings.reduceMotion").firstMatch.exists)
      XCTAssertTrue(app.descendants(matching: .any).matching(identifier: "magpie.native.settings.inUncached").firstMatch.exists)
      XCTAssertFalse(app.descendants(matching: .any).matching(identifier: "magpie.native.settings.noSavings").firstMatch.exists)
      XCTAssertFalse(app.staticTexts["network"].exists)
      capture(app, "Magpie-Native-Safe-Settings")
    } else {
      let settingsError = app.descendants(matching: .any).matching(identifier: "magpie.native.page.error").firstMatch
      XCTAssertTrue(settingsError.waitForExistence(timeout: 10), app.debugDescription)
      app.buttons["重试"].tap()
      XCTAssertTrue(settingsControl.waitForExistence(timeout: 35), app.debugDescription)
    }
    XCTAssertTrue(app.descendants(matching: .any).matching(identifier: "magpie.native.settings.reduceMotion").firstMatch.exists)
    XCTAssertTrue(app.descendants(matching: .any).matching(identifier: "magpie.native.settings.inUncached").firstMatch.exists)
    XCTAssertFalse(app.descendants(matching: .any).matching(identifier: "magpie.native.settings.noSavings").firstMatch.exists)
    XCTAssertFalse(app.staticTexts["network"].exists)
    capture(app, "Magpie-Native-Safe-Settings")
    let settingsBack = app.coordinate(withNormalizedOffset: CGVector(dx: 0.01, dy: 0.5))
    let settingsHome = app.coordinate(withNormalizedOffset: CGVector(dx: 0.76, dy: 0.5))
    settingsBack.press(forDuration: 0.05, thenDragTo: settingsHome)
    let dashboardTitle = app.staticTexts["管理你的 AI 工作流"]
    if !dashboardTitle.waitForExistence(timeout: 5) {
      let settingsNavigationBack = app.navigationBars["网页设置"].buttons.firstMatch
      XCTAssertTrue(settingsNavigationBack.waitForExistence(timeout: 5), app.debugDescription)
      settingsNavigationBack.tap()
    }
    XCTAssertTrue(dashboardTitle.waitForExistence(timeout: 10))

    let providers = app.buttons["magpie.workbench.page.providers"].firstMatch
    XCTAssertTrue(providers.wait(for: \.isHittable, toEqual: true, timeout: 15))
    capture(app, "Magpie-Workbench-Categories")

    providers.tap()
    let page = app.descendants(matching: .any).matching(identifier: "magpie.native.page.providers").firstMatch
    XCTAssertTrue(page.waitForExistence(timeout: 35))
    XCTAssertTrue(app.navigationBars["供应商"].waitForExistence(timeout: 10))
    XCTAssertTrue(app.buttons["magpie.native.providers.refresh"].exists)
    let legacy = app.buttons["magpie.native.providers.legacy"].firstMatch
    XCTAssertTrue(legacy.exists)
    capture(app, "Magpie-Native-Providers")

    legacy.tap()
    XCTAssertTrue(app.buttons["magpie.web.refresh"].waitForExistence(timeout: 30))
    assertPage("供应商", in: app)
    app.buttons["magpie.web.workbench"].tap()
    XCTAssertTrue(page.waitForExistence(timeout: 15))

    let start = app.coordinate(withNormalizedOffset: CGVector(dx: 0.01, dy: 0.5))
    let end = app.coordinate(withNormalizedOffset: CGVector(dx: 0.76, dy: 0.5))
    start.press(forDuration: 0.05, thenDragTo: end)
    XCTAssertTrue(providers.wait(for: \.isHittable, toEqual: true, timeout: 8))
    XCTAssertTrue(app.staticTexts["路由与策略"].exists)
    app.scrollViews.firstMatch.swipeUp()
    let routing = app.buttons["magpie.workbench.page.routing"].firstMatch
    XCTAssertTrue(routing.wait(for: \.isHittable, toEqual: true, timeout: 10))
    routing.tap()
    XCTAssertTrue(app.navigationBars["路由"].waitForExistence(timeout: 15))
    XCTAssertTrue(app.staticTexts["实时路由决策"].waitForExistence(timeout: 15))
    XCTAssertTrue(app.descendants(matching: .any).matching(identifier: "magpie.native.routing.search").firstMatch.waitForExistence(timeout: 10))
    capture(app, "Magpie-Native-Routing")
    let routingBack = app.coordinate(withNormalizedOffset: CGVector(dx: 0.01, dy: 0.5))
    let routingHome = app.coordinate(withNormalizedOffset: CGVector(dx: 0.76, dy: 0.5))
    routingBack.press(forDuration: 0.05, thenDragTo: routingHome)
    XCTAssertTrue(routing.wait(for: \.isHittable, toEqual: true, timeout: 10))
    let groups = app.buttons["magpie.workbench.page.groups"].firstMatch
    for _ in 0..<6 where !groups.isHittable {
      app.scrollViews.firstMatch.swipeUp()
    }
    XCTAssertTrue(groups.wait(for: \.isHittable, toEqual: true, timeout: 10))
    groups.tap()
    XCTAssertTrue(app.navigationBars["路由组"].waitForExistence(timeout: 15))
    XCTAssertTrue(app.descendants(matching: .any).matching(identifier: "magpie.native.groups.summary").firstMatch.waitForExistence(timeout: 15))
    XCTAssertTrue(app.staticTexts["路由组摘要"].exists)
    XCTAssertTrue(app.descendants(matching: .any).matching(identifier: "magpie.native.groups.search").firstMatch.exists)
    XCTAssertTrue(app.descendants(matching: .any).matching(identifier: "magpie.native.groups.filter").firstMatch.exists)
    let groupsSearch = app.descendants(matching: .any).matching(identifier: "magpie.native.groups.search").firstMatch
    groupsSearch.tap()
    groupsSearch.typeText("不存在的路由组")
    XCTAssertTrue(app.descendants(matching: .any).matching(identifier: "magpie.native.groups.summary").firstMatch.exists)
    let clearGroupsSearch = groupsSearch.buttons["清除文本"]
    if clearGroupsSearch.exists { clearGroupsSearch.tap() }
    capture(app, "Magpie-Native-Groups-ReadOnly")
    let groupsBack = app.coordinate(withNormalizedOffset: CGVector(dx: 0.01, dy: 0.5))
    let groupsHome = app.coordinate(withNormalizedOffset: CGVector(dx: 0.76, dy: 0.5))
    groupsBack.press(forDuration: 0.05, thenDragTo: groupsHome)
    XCTAssertTrue(groups.wait(for: \.isHittable, toEqual: true, timeout: 10))
    let masking = app.buttons["magpie.workbench.page.masking"].firstMatch
    for _ in 0..<6 where !masking.isHittable {
      app.scrollViews.firstMatch.swipeUp()
    }
    XCTAssertTrue(masking.wait(for: \.isHittable, toEqual: true, timeout: 10))
    masking.tap()
    XCTAssertTrue(app.navigationBars["脱敏"].waitForExistence(timeout: 15))
    XCTAssertTrue(app.descendants(matching: .any).matching(identifier: "magpie.native.masking.summary").firstMatch.waitForExistence(timeout: 15))
    XCTAssertTrue(app.staticTexts["聚合统计"].exists)
    capture(app, "Magpie-Native-Masking-Summary")
    let maskingBack = app.coordinate(withNormalizedOffset: CGVector(dx: 0.01, dy: 0.5))
    let maskingHome = app.coordinate(withNormalizedOffset: CGVector(dx: 0.76, dy: 0.5))
    maskingBack.press(forDuration: 0.05, thenDragTo: maskingHome)
    XCTAssertTrue(masking.wait(for: \.isHittable, toEqual: true, timeout: 10))

    app.scrollViews.firstMatch.swipeDown()
    let gateway = app.buttons["magpie.workbench.page.gateway"].firstMatch
    XCTAssertTrue(gateway.wait(for: \.isHittable, toEqual: true, timeout: 10))
    gateway.tap()
    let gatewayPage = app.descendants(matching: .any).matching(identifier: "magpie.native.page.gateway").firstMatch
    XCTAssertTrue(gatewayPage.waitForExistence(timeout: 15))
    XCTAssertTrue(app.descendants(matching: .any).matching(identifier: "magpie.native.gateway.search").firstMatch.waitForExistence(timeout: 10))
    XCTAssertTrue(app.staticTexts["网关网络状态"].waitForExistence(timeout: 15))
    XCTAssertTrue(app.descendants(matching: .any).matching(identifier: "magpie.native.gateway.usage-visibility").firstMatch.waitForExistence(timeout: 10))
    XCTAssertTrue(app.descendants(matching: .any).matching(identifier: "magpie.native.gateway.account-groups.summary").firstMatch.waitForExistence(timeout: 10))
    let addGatewayKey = app.buttons["magpie.native.gateway.add"]
    XCTAssertTrue(addGatewayKey.exists)
    addGatewayKey.tap()
    XCTAssertTrue(app.navigationBars["新建网关密钥"].waitForExistence(timeout: 10))
    XCTAssertTrue(app.descendants(matching: .any).matching(identifier: "magpie.native.gateway.create.name").firstMatch.exists)
    app.buttons["取消"].tap()
    XCTAssertTrue(app.buttons["magpie.native.gateway.legacy"].exists)
    capture(app, "Magpie-Native-Gateway")
    let gatewayBack = app.coordinate(withNormalizedOffset: CGVector(dx: 0.01, dy: 0.5))
    let gatewayHome = app.coordinate(withNormalizedOffset: CGVector(dx: 0.76, dy: 0.5))
    gatewayBack.press(forDuration: 0.05, thenDragTo: gatewayHome)
    XCTAssertTrue(gateway.wait(for: \.isHittable, toEqual: true, timeout: 10))

    app.scrollViews.firstMatch.swipeUp()
    let artifacts = app.buttons["magpie.workbench.page.artifacts"].firstMatch
    XCTAssertTrue(artifacts.wait(for: \.isHittable, toEqual: true, timeout: 10))
    artifacts.tap()
    XCTAssertTrue(app.navigationBars["制品"].waitForExistence(timeout: 15))
    XCTAssertTrue(app.descendants(matching: .any).matching(identifier: "magpie.native.artifacts.search").firstMatch.waitForExistence(timeout: 10))
    XCTAssertTrue(app.staticTexts["资源库制品"].exists)
    capture(app, "Magpie-Native-Artifacts")
    let artifactBack = app.coordinate(withNormalizedOffset: CGVector(dx: 0.01, dy: 0.5))
    let artifactHome = app.coordinate(withNormalizedOffset: CGVector(dx: 0.76, dy: 0.5))
    artifactBack.press(forDuration: 0.05, thenDragTo: artifactHome)
    XCTAssertTrue(artifacts.wait(for: \.isHittable, toEqual: true, timeout: 10))
  }

  func testWorkbenchArtifactVisibilityFilterAndReset() {
    let app = launchWorkbench()
    _ = openWorkbenchPage("artifacts", in: app)
    XCTAssertTrue(app.navigationBars["制品"].waitForExistence(timeout: 15))
    let filter = app.buttons["magpie.native.artifacts.visibility-filter"].firstMatch
    XCTAssertTrue(filter.wait(for: \.isHittable, toEqual: true, timeout: 35))
    XCTAssertEqual(filter.value as? String, "全部制品")
    filter.tap()
    let shared = app.buttons["已公开"].firstMatch
    XCTAssertTrue(shared.wait(for: \.isHittable, toEqual: true, timeout: 5))
    shared.tap()
    let reset = app.buttons["magpie.native.artifacts.reset-filters"].firstMatch
    XCTAssertTrue(reset.wait(for: \.isHittable, toEqual: true, timeout: 5))
    XCTAssertEqual(filter.value as? String, "已公开")
    reset.tap()
    XCTAssertTrue(reset.wait(for: \.exists, toEqual: false, timeout: 5))
    XCTAssertEqual(filter.value as? String, "全部制品")
  }

  func testWorkbenchRoutingGroupsSummaryFilters() {
    let app = launchWorkbench()
    _ = openWorkbenchPage("groups", in: app)
    XCTAssertTrue(app.navigationBars["路由组"].waitForExistence(timeout: 15))
    XCTAssertTrue(app.staticTexts["路由组摘要"].waitForExistence(timeout: 15))
    let summary = app.descendants(matching: .any).matching(identifier: "magpie.native.groups.summary").firstMatch
    XCTAssertTrue(summary.exists)
    let search = app.descendants(matching: .any).matching(identifier: "magpie.native.groups.search").firstMatch
    let filter = app.segmentedControls["magpie.native.groups.filter"].firstMatch
    XCTAssertTrue(search.waitForExistence(timeout: 10))
    XCTAssertTrue(filter.waitForExistence(timeout: 10))
    let count = app.descendants(matching: .any)["magpie.native.groups.count"].firstMatch
    XCTAssertTrue(count.waitForExistence(timeout: 5))
    let total = Int((count.label as String).replacingOccurrences(of: " 个", with: "")) ?? 0
    search.tap()
    search.typeText("zzzz_no_route_group_987654321")
    XCTAssertTrue(summary.exists)
    let noMatches = app.descendants(matching: .any)["magpie.native.groups.no-matches"].firstMatch
    if total > 0 { XCTAssertTrue(noMatches.waitForExistence(timeout: 5)) }
    filter.buttons["可用"].tap()
    XCTAssertTrue(filter.buttons["可用"].isSelected)
    if total > 0 { XCTAssertTrue(noMatches.exists) }
    let reset = app.buttons["magpie.native.groups.reset-filters"].firstMatch
    XCTAssertTrue(reset.wait(for: \.isHittable, toEqual: true, timeout: 5))
    reset.tap()
    XCTAssertTrue(reset.wait(for: \.exists, toEqual: false, timeout: 5))
    XCTAssertTrue(filter.buttons["全部"].isSelected)
    XCTAssertEqual(count.label, "\(total) 个")
    if total > 0 { XCTAssertFalse(noMatches.exists) }
    filter.buttons["需处理"].tap()
    XCTAssertTrue(filter.buttons["需处理"].isSelected)
    XCTAssertTrue(count.label.hasSuffix(" / \(total) 个"))
    XCTAssertTrue(reset.wait(for: \.isHittable, toEqual: true, timeout: 5))
    reset.tap()
    XCTAssertTrue(reset.wait(for: \.exists, toEqual: false, timeout: 5))
    XCTAssertTrue(filter.buttons["全部"].isSelected)
    XCTAssertEqual(count.label, "\(total) 个")
    capture(app, "Magpie-Native-Routing-Groups-Filters")
  }

  func testWorkbenchRoutingGroupsSyntheticFilterFixture() {
    let app = launchWorkbench(withGroupFilterFixture: true)
    let entry = app.buttons["magpie.test.group-filter"].firstMatch
    XCTAssertTrue(entry.wait(for: \.isHittable, toEqual: true, timeout: 20))
    entry.tap()
    XCTAssertTrue(app.navigationBars["路由组筛选样例"].waitForExistence(timeout: 15))
    let filter = app.segmentedControls["magpie.native.groups.filter"].firstMatch
    XCTAssertTrue(filter.wait(for: \.isHittable, toEqual: true, timeout: 10))
    let search = app.descendants(matching: .any)["magpie.native.groups.search"].firstMatch
    XCTAssertTrue(search.wait(for: \.isHittable, toEqual: true, timeout: 5))
    XCTAssertEqual(search.label, "搜索路由组")
    XCTAssertEqual(search.placeholderValue, "搜索路由组或徽章")
    XCTAssertEqual(filter.label, "路由组状态筛选")
    XCTAssertEqual(filter.value as? String, "全部")
    let count = app.descendants(matching: .any)["magpie.native.groups.count"].firstMatch
    XCTAssertTrue(count.waitForExistence(timeout: 5))
    XCTAssertEqual(count.label, "5 个")
    XCTAssertEqual(count.value as? String, "5 个")
    XCTAssertTrue(app.staticTexts["规则总数 4"].waitForExistence(timeout: 5))
    XCTAssertTrue(app.staticTexts["匹配模式 2"].exists)
    XCTAssertTrue(app.staticTexts["规则总数 0"].exists)
    XCTAssertTrue(app.staticTexts["匹配模式 0"].exists)

    search.tap()
    search.typeText("图片")
    XCTAssertTrue(count.wait(for: \.label, toEqual: "1 / 5 个", timeout: 5))
    XCTAssertTrue(app.staticTexts["图片 1"].exists)
    XCTAssertTrue(app.staticTexts["magpie.test.group-filter.row.1"].exists)
    for id in ["2", "3", "4", "5"] {
      XCTAssertFalse(app.staticTexts["magpie.test.group-filter.row.\(id)"].exists)
    }
    let imageRuleReset = app.buttons["magpie.native.groups.reset-filters"].firstMatch
    XCTAssertTrue(imageRuleReset.wait(for: \.isHittable, toEqual: true, timeout: 5))
    imageRuleReset.tap()
    XCTAssertTrue(imageRuleReset.wait(for: \.exists, toEqual: false, timeout: 5))
    XCTAssertTrue(count.wait(for: \.label, toEqual: "5 个", timeout: 5))

    search.tap()
    search.typeText("Token 2")
    XCTAssertTrue(count.wait(for: \.label, toEqual: "1 / 5 个", timeout: 5))
    XCTAssertTrue(app.staticTexts["Token 2"].exists)
    XCTAssertTrue(app.staticTexts["magpie.test.group-filter.row.1"].exists)
    let tokenConditionReset = app.buttons["magpie.native.groups.reset-filters"].firstMatch
    XCTAssertTrue(tokenConditionReset.wait(for: \.isHittable, toEqual: true, timeout: 5))
    tokenConditionReset.tap()
    XCTAssertTrue(tokenConditionReset.wait(for: \.exists, toEqual: false, timeout: 5))
    XCTAssertTrue(count.wait(for: \.label, toEqual: "5 个", timeout: 5))

    search.tap()
    search.typeText("分类器")
    XCTAssertTrue(count.wait(for: \.label, toEqual: "1 / 5 个", timeout: 5))
    XCTAssertTrue(app.staticTexts["分类器"].exists)
    XCTAssertTrue(app.staticTexts["magpie.test.group-filter.row.5"].exists)
    XCTAssertFalse(app.staticTexts["magpie.test.group-filter.row.1"].exists)
    let classifierReset = app.buttons["magpie.native.groups.reset-filters"].firstMatch
    XCTAssertTrue(classifierReset.wait(for: \.isHittable, toEqual: true, timeout: 5))
    classifierReset.tap()
    XCTAssertTrue(classifierReset.wait(for: \.exists, toEqual: false, timeout: 5))
    XCTAssertTrue(count.wait(for: \.label, toEqual: "5 个", timeout: 5))

    search.tap()
    search.typeText("3")
    XCTAssertTrue(count.wait(for: \.label, toEqual: "1 / 5 个", timeout: 5))
    XCTAssertEqual(app.staticTexts["magpie.test.group-filter.summary.1"].label, "3 个候选成员 · 智能 · 会话保持")
    XCTAssertTrue(app.staticTexts["magpie.test.group-filter.row.1"].exists)
    for id in ["2", "3", "4", "5"] {
      XCTAssertFalse(app.staticTexts["magpie.test.group-filter.row.\(id)"].exists)
    }
    let memberCountReset = app.buttons["magpie.native.groups.reset-filters"].firstMatch
    XCTAssertTrue(memberCountReset.wait(for: \.isHittable, toEqual: true, timeout: 5))
    memberCountReset.tap()
    XCTAssertTrue(memberCountReset.wait(for: \.exists, toEqual: false, timeout: 5))
    XCTAssertTrue(count.wait(for: \.label, toEqual: "5 个", timeout: 5))

    search.tap()
    search.typeText("   ")
    XCTAssertTrue(count.wait(for: \.label, toEqual: "5 个", timeout: 5))
    XCTAssertTrue(app.staticTexts["magpie.test.group-filter.row.1"].exists)
    let whitespaceOnlyReset = app.buttons["magpie.native.groups.reset-filters"].firstMatch
    XCTAssertTrue(whitespaceOnlyReset.wait(for: \.isHittable, toEqual: true, timeout: 5))
    whitespaceOnlyReset.tap()
    XCTAssertTrue(whitespaceOnlyReset.wait(for: \.exists, toEqual: false, timeout: 5))
    XCTAssertTrue(filter.buttons["全部"].isSelected)
    XCTAssertTrue(count.wait(for: \.label, toEqual: "5 个", timeout: 5))

    let attention = filter.buttons["需处理"]
    attention.tap()
    XCTAssertTrue(attention.wait(for: \.isSelected, toEqual: true, timeout: 5))
    XCTAssertEqual(filter.value as? String, "需处理")
    XCTAssertTrue(count.wait(for: \.label, toEqual: "3 / 5 个", timeout: 5))
    XCTAssertEqual(count.value as? String, "3 / 5 个")
    for id in ["2", "3", "4"] {
      XCTAssertTrue(app.staticTexts["magpie.test.group-filter.row.\(id)"].waitForExistence(timeout: 5))
    }
    XCTAssertFalse(app.staticTexts["magpie.test.group-filter.row.1"].exists)
    XCTAssertFalse(app.staticTexts["magpie.test.group-filter.row.5"].exists)

    let reset = app.buttons["magpie.native.groups.reset-filters"].firstMatch
    XCTAssertTrue(reset.wait(for: \.isHittable, toEqual: true, timeout: 5))
    reset.tap()
    XCTAssertTrue(reset.wait(for: \.exists, toEqual: false, timeout: 5))
    XCTAssertTrue(filter.buttons["全部"].isSelected)
    XCTAssertEqual(filter.value as? String, "全部")
    XCTAssertTrue(count.wait(for: \.label, toEqual: "5 个", timeout: 5))
    XCTAssertEqual(count.value as? String, "5 个")

    let ready = filter.buttons["可用"]
    ready.tap()
    XCTAssertTrue(ready.wait(for: \.isSelected, toEqual: true, timeout: 5))
    XCTAssertEqual(filter.value as? String, "可用")
    XCTAssertTrue(count.wait(for: \.label, toEqual: "4 / 5 个", timeout: 5))
    XCTAssertEqual(count.value as? String, "4 / 5 个")
    XCTAssertTrue(app.staticTexts["magpie.test.group-filter.row.1"].exists)
    XCTAssertTrue(app.staticTexts["magpie.test.group-filter.row.3"].exists)
    XCTAssertTrue(app.staticTexts["magpie.test.group-filter.row.4"].exists)
    XCTAssertTrue(app.staticTexts["magpie.test.group-filter.row.5"].exists)
    XCTAssertFalse(app.staticTexts["magpie.test.group-filter.row.2"].exists)

    let resetReady = app.buttons["magpie.native.groups.reset-filters"].firstMatch
    XCTAssertTrue(resetReady.wait(for: \.isHittable, toEqual: true, timeout: 5))
    resetReady.tap()
    XCTAssertTrue(resetReady.wait(for: \.exists, toEqual: false, timeout: 5))
    XCTAssertTrue(filter.buttons["全部"].isSelected)
    XCTAssertTrue(count.wait(for: \.label, toEqual: "5 个", timeout: 5))

    filter.buttons["需处理"].tap()
    search.tap()
    search.typeText("需处理")
    XCTAssertTrue(count.wait(for: \.label, toEqual: "3 / 5 个", timeout: 5))
    XCTAssertEqual(count.value as? String, "3 / 5 个")
    XCTAssertEqual(filter.value as? String, "需处理")
    XCTAssertTrue(app.staticTexts["magpie.test.group-filter.row.2"].exists)
    XCTAssertTrue(app.staticTexts["magpie.test.group-filter.row.3"].exists)
    XCTAssertTrue(app.staticTexts["magpie.test.group-filter.row.4"].exists)
    XCTAssertFalse(app.staticTexts["magpie.test.group-filter.row.1"].exists)
    let attentionReset = app.buttons["magpie.native.groups.reset-filters"].firstMatch
    XCTAssertTrue(attentionReset.wait(for: \.isHittable, toEqual: true, timeout: 5))
    attentionReset.tap()
    XCTAssertTrue(attentionReset.wait(for: \.exists, toEqual: false, timeout: 5))
    XCTAssertTrue(filter.buttons["全部"].isSelected)
    XCTAssertTrue(count.wait(for: \.label, toEqual: "5 个", timeout: 5))

    search.tap()
    search.typeText("可用")
    XCTAssertTrue(count.wait(for: \.label, toEqual: "4 / 5 个", timeout: 5))
    XCTAssertEqual(count.value as? String, "4 / 5 个")
    XCTAssertEqual(filter.value as? String, "全部")
    for id in ["1", "3", "4", "5"] {
      XCTAssertTrue(app.staticTexts["magpie.test.group-filter.row.\(id)"].exists)
    }
    XCTAssertFalse(app.staticTexts["magpie.test.group-filter.row.2"].exists)
    let readyTextReset = app.buttons["magpie.native.groups.reset-filters"].firstMatch
    XCTAssertTrue(readyTextReset.wait(for: \.isHittable, toEqual: true, timeout: 5))
    readyTextReset.tap()
    XCTAssertTrue(readyTextReset.wait(for: \.exists, toEqual: false, timeout: 5))
    XCTAssertTrue(filter.buttons["全部"].isSelected)
    XCTAssertTrue(count.wait(for: \.label, toEqual: "5 个", timeout: 5))

    filter.buttons["需处理"].tap()
    search.tap()
    search.typeText("   ")
    XCTAssertTrue(count.wait(for: \.label, toEqual: "3 / 5 个", timeout: 5))
    for id in ["2", "3", "4"] {
      XCTAssertTrue(app.staticTexts["magpie.test.group-filter.row.\(id)"].exists)
    }
    let whitespaceReset = app.buttons["magpie.native.groups.reset-filters"].firstMatch
    XCTAssertTrue(whitespaceReset.wait(for: \.isHittable, toEqual: true, timeout: 5))
    whitespaceReset.tap()
    XCTAssertTrue(whitespaceReset.wait(for: \.exists, toEqual: false, timeout: 5))
    XCTAssertTrue(filter.buttons["全部"].isSelected)
    XCTAssertTrue(count.wait(for: \.label, toEqual: "5 个", timeout: 5))

    let patternCountSearch = search
    patternCountSearch.tap()
    patternCountSearch.typeText("2")
    XCTAssertTrue(count.wait(for: \.label, toEqual: "1 / 5 个", timeout: 5))
    XCTAssertEqual(count.value as? String, "1 / 5 个")
    XCTAssertTrue(app.staticTexts["magpie.test.group-filter.row.1"].exists)
    for id in ["2", "3", "4", "5"] {
      XCTAssertFalse(app.staticTexts["magpie.test.group-filter.row.\(id)"].exists)
    }
    let patternCountReset = app.buttons["magpie.native.groups.reset-filters"].firstMatch
    XCTAssertTrue(patternCountReset.wait(for: \.isHittable, toEqual: true, timeout: 5))
    patternCountReset.tap()
    XCTAssertTrue(patternCountReset.wait(for: \.exists, toEqual: false, timeout: 5))
    XCTAssertTrue(filter.buttons["全部"].isSelected)
    XCTAssertTrue(count.wait(for: \.label, toEqual: "5 个", timeout: 5))

    let ruleCountSearch = search
    ruleCountSearch.tap()
    ruleCountSearch.typeText("4")
    XCTAssertTrue(count.wait(for: \.label, toEqual: "1 / 5 个", timeout: 5))
    XCTAssertEqual(count.value as? String, "1 / 5 个")
    XCTAssertEqual(filter.value as? String, "全部")
    XCTAssertTrue(app.staticTexts["magpie.test.group-filter.row.1"].exists)
    for id in ["2", "3", "4", "5"] {
      XCTAssertFalse(app.staticTexts["magpie.test.group-filter.row.\(id)"].exists)
    }
    let ruleCountReset = app.buttons["magpie.native.groups.reset-filters"].firstMatch
    XCTAssertTrue(ruleCountReset.wait(for: \.isHittable, toEqual: true, timeout: 5))
    ruleCountReset.tap()
    XCTAssertTrue(ruleCountReset.wait(for: \.exists, toEqual: false, timeout: 5))
    XCTAssertTrue(filter.buttons["全部"].isSelected)
    XCTAssertTrue(count.wait(for: \.label, toEqual: "5 个", timeout: 5))

    let checkTextField = search
    checkTextField.tap()
    checkTextField.typeText("需检查")
    XCTAssertTrue(count.wait(for: \.label, toEqual: "2 / 5 个", timeout: 5))
    XCTAssertTrue(app.staticTexts["magpie.test.group-filter.row.2"].exists)
    XCTAssertTrue(app.staticTexts["magpie.test.group-filter.row.4"].exists)
    XCTAssertFalse(app.staticTexts["magpie.test.group-filter.row.3"].exists)
    let checkTextReset = app.buttons["magpie.native.groups.reset-filters"].firstMatch
    XCTAssertTrue(checkTextReset.wait(for: \.isHittable, toEqual: true, timeout: 5))
    checkTextReset.tap()
    XCTAssertTrue(checkTextReset.wait(for: \.exists, toEqual: false, timeout: 5))
    XCTAssertTrue(count.wait(for: \.label, toEqual: "5 个", timeout: 5))

    filter.buttons["需处理"].tap()
    search.tap()
    search.typeText("可用")
    XCTAssertTrue(count.wait(for: \.label, toEqual: "2 / 5 个", timeout: 5))
    XCTAssertTrue(app.staticTexts["magpie.test.group-filter.row.3"].exists)
    XCTAssertTrue(app.staticTexts["magpie.test.group-filter.row.4"].exists)
    XCTAssertFalse(app.staticTexts["magpie.test.group-filter.row.1"].exists)
    XCTAssertFalse(app.staticTexts["magpie.test.group-filter.row.2"].exists)
    XCTAssertFalse(app.staticTexts["magpie.test.group-filter.row.5"].exists)
    let overlapReset = app.buttons["magpie.native.groups.reset-filters"].firstMatch
    XCTAssertTrue(overlapReset.wait(for: \.isHittable, toEqual: true, timeout: 5))
    overlapReset.tap()
    XCTAssertTrue(overlapReset.wait(for: \.exists, toEqual: false, timeout: 5))
    XCTAssertTrue(filter.buttons["全部"].isSelected)
    XCTAssertTrue(count.wait(for: \.label, toEqual: "5 个", timeout: 5))

    filter.buttons["需处理"].tap()
    search.tap()
    search.typeText("Aurora")
    XCTAssertTrue(count.wait(for: \.label, toEqual: "0 / 5 个", timeout: 5))
    let noMatches = app.descendants(matching: .any)["magpie.native.groups.no-matches"].firstMatch
    XCTAssertTrue(noMatches.waitForExistence(timeout: 5))
    let resetSearch = app.buttons["magpie.native.groups.reset-filters"].firstMatch
    XCTAssertTrue(resetSearch.wait(for: \.isHittable, toEqual: true, timeout: 5))
    resetSearch.tap()
    XCTAssertTrue(resetSearch.wait(for: \.exists, toEqual: false, timeout: 5))
    XCTAssertTrue(filter.buttons["全部"].isSelected)
    XCTAssertTrue(count.wait(for: \.label, toEqual: "5 个", timeout: 5))
    XCTAssertFalse(noMatches.exists)
    capture(app, "Magpie-Native-Routing-Groups-Synthetic-Filter")
  }

  func testWorkbenchMaskingPeriodAndDailyMetrics() {
    let app = launchWorkbench()
    _ = openWorkbenchPage("masking", in: app)
    XCTAssertTrue(app.navigationBars["脱敏"].waitForExistence(timeout: 15))
    let period = app.segmentedControls["magpie.native.masking.period"].firstMatch
    let month = app.staticTexts["近 30 日脱敏活动"].firstMatch
    XCTAssertTrue(month.waitForExistence(timeout: 35))
    XCTAssertTrue(period.buttons["近 7 日"].wait(for: \.isHittable, toEqual: true, timeout: 10))
    period.buttons["近 7 日"].tap()
    let week = app.staticTexts["近 7 日脱敏活动"].firstMatch
    XCTAssertTrue(week.waitForExistence(timeout: 35))
    XCTAssertFalse(month.exists)
    let metric = app.segmentedControls["magpie.native.masking.daily-metric"].firstMatch
    let distinct = metric.buttons["不同值"].firstMatch
    XCTAssertTrue(distinct.wait(for: \.isHittable, toEqual: true, timeout: 10))
    distinct.tap()
    XCTAssertTrue(distinct.wait(for: \.isSelected, toEqual: true, timeout: 5))
    period.buttons["近 30 日"].tap()
    XCTAssertTrue(month.waitForExistence(timeout: 35))
    XCTAssertFalse(week.exists)
    capture(app, "Magpie-Native-Masking-Daily")
  }

  func testProviderBudgetShowsDistinctReasonsAndAnonymousProgress() {
    let app = XCUIApplication()
    app.launchEnvironment["MAGPIE_UI_TEST"] = "1"
    app.launchEnvironment["MAGPIE_UI_FORCE_DASHBOARD"] = "1"
    app.launchEnvironment["MAGPIE_UI_PROVIDER_BUDGET_FIXTURE"] = "1"
    app.launch()
    let fixture = app.buttons["magpie.test.provider-budget"].firstMatch
    guard fixture.wait(for: \.isHittable, toEqual: true, timeout: 20) else {
      XCTFail("未找到预算测试样例"); return
    }
    fixture.tap()
    let elements = app.descendants(matching: .any)
    let prefix = "magpie.native.providers.budget."
    XCTAssertTrue(elements[prefix + "held"].firstMatch.waitForExistence(timeout: 8))
    for (period, title, status) in [("day", "日预算", "已用 38%"), ("week", "周预算", "预算已用尽"),
                                    ("month", "月预算", "用量记录不可读")] {
      let row = elements[prefix + period].firstMatch
      XCTAssertTrue(row.waitForExistence(timeout: 5))
      XCTAssertEqual(row.label, title)
      XCTAssertEqual(row.value as? String, status)
    }
    XCTAssertFalse(elements[prefix + "incomplete"].firstMatch.exists)
    capture(app, "Magpie-Native-Provider-Budgets")
  }

  func testProviderImageLimitsShowOnlyAnonymousConfiguration() {
    let app = XCUIApplication()
    app.launchEnvironment["MAGPIE_UI_TEST"] = "1"
    app.launchEnvironment["MAGPIE_UI_FORCE_DASHBOARD"] = "1"
    app.launchEnvironment["MAGPIE_UI_PROVIDER_LIMITS_FIXTURE"] = "1"
    app.launchEnvironment["MAGPIE_UI_PROVIDER_IMAGES_FIXTURE"] = "1"
    app.launch()
    let fixture = app.buttons["magpie.test.provider-limits"].firstMatch
    guard fixture.wait(for: \.isHittable, toEqual: true, timeout: 20) else { XCTFail("未找到请求限制样例"); return }
    fixture.tap()
    let disclosure = app.buttons["请求限制"].firstMatch
    guard disclosure.wait(for: \.isHittable, toEqual: true, timeout: 8) else { XCTFail("请求限制无法展开"); return }
    disclosure.tap()
    let elements = app.descendants(matching: .any)
    let prefix = "magpie.native.providers.limits."
    for (key, title, value) in [("maxImages", "每次请求图片数（通用）", "8 张"),
                                ("imageOverrides", "单独设置上限的模型", "1 个"),
                                ("imageSide", "内嵌图片长边目标", "1500 px")] {
      let row = elements[prefix + key].firstMatch
      XCTAssertTrue(row.waitForExistence(timeout: 6), key)
      XCTAssertEqual(row.label, title)
      XCTAssertEqual(row.value as? String, value)
    }
    // This sample carries the image fields only: no concurrency limit, no
    // absent-default claim and no warning about a field it never had.
    for hidden in ["requests", "accounts", "rpm", "rateWait", "sessions", "queue", "size", "wait",
                   "firstToken", "unassigned", "incomplete"] {
      XCTAssertFalse(elements[prefix + hidden].firstMatch.exists, hidden)
    }
    // The configured model id is never shown; only its count is.
    XCTAssertFalse(elements.matching(NSPredicate(format: "label CONTAINS %@", "image-fixture-only")).firstMatch.exists)
    XCTAssertFalse(elements.matching(NSPredicate(format: "value CONTAINS %@", "image-fixture-only")).firstMatch.exists)
    capture(app, "Magpie-Native-Provider-Image-Limits")
  }

  func testProviderPricingDisplaysOnlyAnAnonymousServerSnapshot() {
    let app = XCUIApplication()
    app.launchEnvironment["MAGPIE_UI_TEST"] = "1"
    app.launchEnvironment["MAGPIE_UI_FORCE_DASHBOARD"] = "1"
    app.launchEnvironment["MAGPIE_UI_PROVIDER_PRICING_FIXTURE"] = "1"
    app.launch()
    let fixture = app.buttons["magpie.test.provider-pricing"].firstMatch
    guard fixture.wait(for: \.isHittable, toEqual: true, timeout: 20) else {
      XCTFail("未找到隔离计价样例"); return
    }
    fixture.tap()
    let disclosure = app.buttons["magpie.native.providers.pricing.disclosure"].firstMatch
    guard disclosure.wait(for: \.isHittable, toEqual: true, timeout: 8) else {
      XCTFail("计价倍率区域无法展开"); return
    }
    let elements = app.descendants(matching: .any)
    let base = elements["magpie.native.providers.pricing.base"].firstMatch
    XCTAssertEqual(disclosure.label, "计价倍率与时段")
    XCTAssertEqual(disclosure.value as? String, "已折叠，基础 0.75× · 上次加载通用 0.000001×")
    XCTAssertFalse(base.exists)
    disclosure.tap()
    XCTAssertTrue(base.waitForExistence(timeout: 8))
    XCTAssertEqual(disclosure.value as? String, "已展开")
    disclosure.tap()
    XCTAssertTrue(base.waitForNonExistence(timeout: 6))
    disclosure.tap()
    XCTAssertTrue(base.waitForExistence(timeout: 8))
    // Walk the Form in order. Rows can be virtualized or present just below the viewport.
    func visible(_ row: XCUIElement) -> Bool {
      let start = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.72))
      let end = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.45))
      for attempt in 0...8 {
        if row.waitForExistence(timeout: 0.75), !row.frame.isEmpty,
           app.frame.insetBy(dx: 0, dy: 36).contains(CGPoint(x: row.frame.midX, y: row.frame.midY)) {
          return true
        }
        if attempt < 8 {
          start.press(forDuration: 0.05, thenDragTo: end, withVelocity: .slow, thenHoldForDuration: 0.15)
        }
      }
      return false
    }
    let prefix = "magpie.native.providers.pricing."
    for (key, title, value) in [("base", "基础倍率", "0.75×"),
                                ("current", "上次加载通用倍率", "0.000001×"),
                                ("windows", "计价时段", "2 个"),
                                ("scoped", "其中限定模型的时段", "1 个")] {
      let row = elements[prefix + key].firstMatch
      XCTAssertTrue(visible(row), key)
      XCTAssertEqual(row.label, title)
      XCTAssertEqual(row.value as? String, value)
    }
    let billingKind = elements["magpie.native.providers.billing.kind"].firstMatch
    XCTAssertTrue(visible(billingKind))
    XCTAssertEqual(billingKind.label, "计费方式")
    XCTAssertEqual(billingKind.value as? String, "套餐 + 按量付费")
    let billingSource = elements["magpie.native.providers.billing.source"].firstMatch
    XCTAssertTrue(visible(billingSource))
    XCTAssertEqual(billingSource.value as? String, "上游判定")
    XCTAssertFalse(elements.matching(NSPredicate(format: "label CONTAINS %@ OR value CONTAINS %@", "billingKind", "private-billing")).firstMatch.exists)
    XCTAssertFalse(elements.matching(NSPredicate(format: "value CONTAINS %@", "mixed")).firstMatch.exists)
    let keyOverride = elements["magpie.native.providers.key-price-overrides.count"].firstMatch
    XCTAssertTrue(visible(keyOverride))
    XCTAssertEqual(keyOverride.label, "单独设置价格倍率的 Key")
    XCTAssertEqual(keyOverride.value as? String, "2 把")
    XCTAssertFalse(elements.matching(NSPredicate(format: "label CONTAINS %@ OR value CONTAINS %@", "private-key", "private-key")).firstMatch.exists)
    let endpointCount = elements["magpie.native.providers.endpoint-price-overrides.count"].firstMatch
    XCTAssertTrue(visible(endpointCount))
    XCTAssertEqual(endpointCount.label, "单独设置倍率的 API 端点")
    XCTAssertEqual(endpointCount.value as? String, "2 个")
    XCTAssertFalse(elements.matching(NSPredicate(format: "label CONTAINS %@ OR value CONTAINS %@", "endpointPriceRates", "chat")).firstMatch.exists)
    let relayConversion = elements["magpie.native.providers.key-rate-factors.conversion"].firstMatch
    XCTAssertTrue(visible(relayConversion))
    XCTAssertEqual(relayConversion.label, "Relay 代充换算")
    XCTAssertEqual(relayConversion.value as? String, "已设置")
    let relayFactors = elements["magpie.native.providers.key-rate-factors.count"].firstMatch
    XCTAssertTrue(visible(relayFactors))
    XCTAssertEqual(relayFactors.label, "单 Key 因子覆盖")
    XCTAssertEqual(relayFactors.value as? String, "2 把")
    XCTAssertFalse(elements.matching(NSPredicate(format: "label CONTAINS %@ OR value CONTAINS %@", "keyRateFactors", "0.0714")).firstMatch.exists)
    let readKeys = elements["magpie.native.providers.key-rate-factors.read-count"].firstMatch
    XCTAssertTrue(visible(readKeys))
    XCTAssertEqual(elements.matching(identifier: "magpie.native.providers.key-rate-factors.read-count").count, 1)
    XCTAssertEqual(readKeys.label, "已读取组倍率的 Key")
    XCTAssertEqual(readKeys.value as? String, "1 把")
    let interval = elements["magpie.native.providers.key-rate-factors.interval"].firstMatch
    XCTAssertTrue(visible(interval))
    XCTAssertEqual(interval.label, "组倍率读取间隔")
    XCTAssertEqual(interval.value as? String, "6 小时（已设置）")
    for hidden in ["private-relay-key-a", "private-relay-key-b", "1.25", "0.8", "0.0714",
                   "private-relay-group", "7.6543", "keyGroupRates", "rateReadHours"] {
      XCTAssertFalse(elements.matching(NSPredicate(format: "label CONTAINS %@ OR value CONTAINS %@", hidden, hidden)).firstMatch.exists, hidden)
    }
    XCTAssertFalse(elements.matching(NSPredicate(format: "label CONTAINS %@", "private-fixture-model")).firstMatch.exists)
    XCTAssertFalse(elements.matching(NSPredicate(format: "value CONTAINS %@", "private-fixture-model")).firstMatch.exists)
    for hidden in ["magpie.native.providers.limits.requests", "magpie.native.providers.pool.open"] {
      XCTAssertFalse(elements[hidden].firstMatch.exists, hidden)
    }
    capture(app, "Magpie-Native-Provider-Pricing")
  }

  private func choosePoolStatus(_ title: String, group: String, matches: Int, in app: XCUIApplication,
                                file: StaticString = #filePath, line: UInt = #line) {
    let prefix = "magpie.native.providers.pool.filter"
    let picker = app.buttons[prefix].firstMatch
    XCTAssertTrue(picker.wait(for: \.isHittable, toEqual: true, timeout: 8), file: file, line: line)
    picker.tap()
    let search = app.textFields[prefix + ".search"].firstMatch
    XCTAssertTrue(search.wait(for: \.isHittable, toEqual: true, timeout: 8), file: file, line: line)
    search.tap()
    search.typeText(title)
    let section = app.descendants(matching: .any)[prefix + ".group." + group].firstMatch
    let choice = app.buttons[prefix + ".option." + title].firstMatch
    XCTAssertTrue(choice.wait(for: \.isHittable, toEqual: true, timeout: 8), title, file: file, line: line)
    XCTAssertTrue(section.exists, group, file: file, line: line)
    XCTAssertEqual(choice.label, title, file: file, line: line)
    XCTAssertEqual(choice.value as? String, "\(matches) 条", file: file, line: line)
    choice.tap()
    XCTAssertTrue(search.waitForNonExistence(timeout: 8), file: file, line: line)
    XCTAssertTrue(picker.wait(for: \.isHittable, toEqual: true, timeout: 8), file: file, line: line)
    XCTAssertEqual(picker.value as? String, title, file: file, line: line)
  }

  func testProviderRequestLimitsSeparateQueueFromConsumptionAndRateWait() {
    let app = XCUIApplication()
    app.launchEnvironment["MAGPIE_UI_TEST"] = "1"
    app.launchEnvironment["MAGPIE_UI_FORCE_DASHBOARD"] = "1"
    app.launchEnvironment["MAGPIE_UI_PROVIDER_LIMITS_FIXTURE"] = "1"
    app.launch()
    let fixture = app.buttons["magpie.test.provider-limits"].firstMatch
    guard fixture.wait(for: \.isHittable, toEqual: true, timeout: 20) else { XCTFail("未找到请求限制样例"); return }
    fixture.tap()
    let elements = app.descendants(matching: .any)
    let disclosure = app.buttons["请求限制"].firstMatch
    guard disclosure.wait(for: \.isHittable, toEqual: true, timeout: 8) else { XCTFail("请求限制无法展开"); return }
    disclosure.tap()
    let readings = [("requests", "3 · 插件默认"), ("accounts", "不限 · 供应商设置"), ("rpm", "60"),
                    ("rateWait", "30 秒"), ("sessions", "4"), ("size", "8"), ("wait", "30 秒"), ("firstToken", "9 秒")]
    for (field, value) in readings {
      let row = elements["magpie.native.providers.limits." + field].firstMatch
      XCTAssertTrue(row.waitForExistence(timeout: 6))
      XCTAssertEqual(row.value as? String, value)
    }
    capture(app, "Magpie-Native-Provider-Limits")
    let pool = app.buttons["magpie.test.provider-limits.pool"].firstMatch
    guard pool.wait(for: \.isHittable, toEqual: true, timeout: 8) else { XCTFail("未显示账户池入口"); return }
    pool.tap()
    let prefix = "magpie.native.providers.pool."
    let count = app.staticTexts[prefix + "count"].firstMatch
    let tests = [("并发已满", 1, "login.1", "并发占用 3 · 排队 2 · 并发已满 · 并发上限：3 · 插件默认"),
                 ("有请求排队", 1, "login.1", "并发占用 3 · 排队 2 · 并发已满 · 并发上限：3 · 插件默认"),
                 ("占用并发名额", 2, "key.1", "并发占用 4 · 排队 0 · 并发上限：不限 · 单独设置"),
                 ("单独设置并发", 2, "key.2", "并发上限：1 · 单独设置")]
    for (option, n, id, status) in tests {
      choosePoolStatus(option, group: "并发与排队", matches: n, in: app)
      XCTAssertTrue(count.wait(for: \.label, toEqual: "显示 \(n) / 3 条", timeout: 6))
      let load = elements[prefix + id + ".lane"].firstMatch
      XCTAssertTrue(load.waitForExistence(timeout: 6))
      XCTAssertEqual(load.value as? String, status)
    }
    choosePoolStatus("权重大于 1", group: "池内状态", matches: 1, in: app)
    XCTAssertTrue(count.wait(for: \.label, toEqual: "显示 1 / 3 条", timeout: 6))
    let share = elements[prefix + "key.2.weight"].firstMatch
    XCTAssertTrue(share.waitForExistence(timeout: 6))
    XCTAssertEqual(share.label, "Key 2，按权重路由")
    XCTAssertEqual(share.value as? String, "路由权重 3 · 配置占比 75%")
  }

  func testProviderPoolFiltersByStatusWithoutRenumbering() {
    let app = XCUIApplication()
    app.launchEnvironment["MAGPIE_UI_TEST"] = "1"
    app.launchEnvironment["MAGPIE_UI_FORCE_DASHBOARD"] = "1"
    app.launchEnvironment["MAGPIE_UI_PROVIDER_POOL_FIXTURE"] = "1"
    app.launch()
    let fixture = app.buttons["magpie.test.provider-pool"].firstMatch
    guard fixture.wait(for: \.isHittable, toEqual: true, timeout: 20) else {
      XCTFail("未找到本地账户池样例"); return
    }
    fixture.tap()
    let prefix = "magpie.native.providers.pool."
    let count = app.staticTexts[prefix + "count"].firstMatch
    let reset = app.buttons[prefix + "reset"].firstMatch
    let elements = app.descendants(matching: .any)
    XCTAssertTrue(count.wait(for: \.label, toEqual: "显示 6 / 6 条", timeout: 8))
    for (filter, selected) in [("登录失效", ["login.2"]), ("厂商已停用", ["login.3"]), ("休息中", ["login.1", "key.3"]),
                               ("限制提醒", ["login.2", "key.2"]), ("模型级限制", ["login.1", "key.1"]),
                               ("达到上限", ["key.2", "key.3"])] {
      choosePoolStatus(filter, group: "通用状态", matches: selected.count, in: app)
      XCTAssertTrue(count.wait(for: \.label, toEqual: "显示 \(selected.count) / 6 条", timeout: 6))
      for id in selected {
        XCTAssertTrue(elements[prefix + id].firstMatch.waitForExistence(timeout: 6))
      }
    }
    // The previous selection is still active behind the sheet. Search must never apply it again or reset it.
    let picker = app.buttons[prefix + "filter"].firstMatch
    picker.tap()
    let search = app.textFields[prefix + "filter.search"].firstMatch
    XCTAssertTrue(search.wait(for: \.isHittable, toEqual: true, timeout: 8))
    let scope = app.staticTexts[prefix + "filter.scope"].firstMatch
    XCTAssertEqual(scope.label, "全部类型 · 6 条")
    search.tap()
    search.typeText("zzzz_no_status")
    let empty = app.staticTexts[prefix + "filter.empty"].firstMatch
    XCTAssertTrue(empty.waitForExistence(timeout: 6))
    app.buttons[prefix + "filter.clear"].firstMatch.tap()
    XCTAssertTrue(empty.waitForNonExistence(timeout: 6))
    let all = app.buttons[prefix + "filter.option.全部状态"].firstMatch
    XCTAssertTrue(all.waitForExistence(timeout: 6))
    XCTAssertEqual(all.value as? String, "6 条")
    search.tap()
    search.typeText("手填余额")
    let low = app.buttons[prefix + "filter.option.余额为零或负数"].firstMatch
    XCTAssertTrue(low.waitForExistence(timeout: 6))
    XCTAssertEqual(low.value as? String, "1 条")
    XCTAssertFalse(all.exists)
    capture(app, "Magpie-Native-Pool-Filter-Preview")
    app.buttons[prefix + "filter.cancel"].firstMatch.tap()
    XCTAssertTrue(search.waitForNonExistence(timeout: 8))
    XCTAssertEqual(picker.value as? String, "达到上限")
    XCTAssertTrue(count.wait(for: \.label, toEqual: "显示 2 / 6 条", timeout: 6))
    let usage = elements[prefix + "key.3.usage"].firstMatch
    for option in ["已达用量上限", "达限但部分模型豁免"] {
      choosePoolStatus(option, group: "Key 用量上限", matches: 1, in: app)
      XCTAssertTrue(count.wait(for: \.label, toEqual: "显示 1 / 6 条", timeout: 6))
      XCTAssertTrue(usage.waitForExistence(timeout: 6))
      XCTAssertEqual(usage.label, "Key 3，已达用量上限，部分模型豁免")
      XCTAssertEqual(usage.value as? String, "窗口已用 82.5% · 上限 79.9%")
    }
    let logins = app.segmentedControls[prefix + "kind"].buttons["登录记录"].firstMatch
    guard logins.wait(for: \.isHittable, toEqual: true, timeout: 6) else { XCTFail("未显示账户池类型"); return }
    logins.tap()
    XCTAssertTrue(count.wait(for: \.label, toEqual: "显示 3 / 6 条", timeout: 6))
    XCTAssertFalse(usage.exists)
    reset.tap()
    XCTAssertTrue(count.wait(for: \.label, toEqual: "显示 6 / 6 条", timeout: 6))
    XCTAssertFalse(reset.exists)
  }

  func testProviderPoolSeparatesManualBalancesFromSpendCaps() {
    let app = XCUIApplication()
    app.launchEnvironment["MAGPIE_UI_TEST"] = "1"
    app.launchEnvironment["MAGPIE_UI_FORCE_DASHBOARD"] = "1"
    app.launchEnvironment["MAGPIE_UI_PROVIDER_POOL_FIXTURE"] = "1"
    app.launch()
    let fixture = app.buttons["magpie.test.provider-pool"].firstMatch
    guard fixture.wait(for: \.isHittable, toEqual: true, timeout: 20) else {
      XCTFail("未找到本地账户池样例"); return
    }
    fixture.tap()
    let prefix = "magpie.native.providers.pool."
    let count = app.staticTexts[prefix + "count"].firstMatch
    let elements = app.descendants(matching: .any)
    for (option, key, reading) in [("余额为零或负数", 1, "余额为负"), ("余额未知", 2, "余额未知，同步用量不完整")] {
      choosePoolStatus(option, group: "Key 手填余额", matches: 1, in: app)
      XCTAssertTrue(count.wait(for: \.label, toEqual: "显示 1 / 6 条", timeout: 6))
      let id = prefix + "key.\(key)"
      let estimate = elements[id + ".balance"].firstMatch
      XCTAssertTrue(estimate.waitForExistence(timeout: 8))
      XCTAssertEqual(estimate.label, "Key \(key)，手填余额估算")
      XCTAssertEqual(estimate.value as? String, reading)
      XCTAssertEqual(elements[id + ".spend"].firstMatch.value as? String, key == 1 ? "已用 38%" : "已达消费上限 · 不自动重置")
    }
  }

  func testProviderPoolShowsKeySpendProgressAndFiltersItSeparately() {
    let app = XCUIApplication()
    app.launchEnvironment["MAGPIE_UI_TEST"] = "1"
    app.launchEnvironment["MAGPIE_UI_FORCE_DASHBOARD"] = "1"
    app.launchEnvironment["MAGPIE_UI_PROVIDER_POOL_FIXTURE"] = "1"
    app.launch()
    let fixture = app.buttons["magpie.test.provider-pool"].firstMatch
    guard fixture.wait(for: \.isHittable, toEqual: true, timeout: 20) else {
      XCTFail("未找到本地账户池样例"); return
    }
    fixture.tap()
    let prefix = "magpie.native.providers.pool."
    let count = app.staticTexts[prefix + "count"].firstMatch
    let elements = app.descendants(matching: .any)
    for (option, total) in [("已设消费上限", 2), ("已达消费上限", 1)] {
      choosePoolStatus(option, group: "Key 消费上限", matches: total, in: app)
      XCTAssertTrue(count.wait(for: \.label, toEqual: "显示 \(total) / 6 条", timeout: 6))
      let held = elements[prefix + "key.2.spend"].firstMatch
      XCTAssertTrue(held.waitForExistence(timeout: 8))
      XCTAssertEqual(held.label, "Key 2，累计消费上限")
      XCTAssertEqual(held.value as? String, "已达消费上限 · 不自动重置")
      let day = elements[prefix + "key.1.spend"].firstMatch
      if total == 2 {
        XCTAssertTrue(day.waitForExistence(timeout: 8))
        XCTAssertEqual(day.label, "Key 1，每日消费上限")
        XCTAssertEqual(day.value as? String, "已用 38%")
      } else { XCTAssertFalse(day.exists) }
      XCTAssertFalse(elements[prefix + "key.3"].firstMatch.exists)
    }
  }

  func testRemoteClientFixtureFiltersOrdersAndResetsLocally() {
    let app = XCUIApplication()
    app.launchEnvironment["MAGPIE_UI_TEST"] = "1"
    app.launchEnvironment["MAGPIE_UI_FORCE_DASHBOARD"] = "1"
    app.launchEnvironment["MAGPIE_UI_REMOTE_CLIENT_FIXTURE"] = "1"
    app.launch()
    let fixture = app.buttons["magpie.test.remote-clients"].firstMatch
    XCTAssertTrue(fixture.wait(for: \.isHittable, toEqual: true, timeout: 20))
    XCTAssertFalse(app.buttons["magpie.workbench.page.agents"].exists)
    fixture.tap()
    let prefix = "magpie.native.agents."
    let filter = app.buttons[prefix + "filter"].firstMatch
    let order = app.buttons[prefix + "order"].firstMatch
    let reset = app.buttons[prefix + "reset"].firstMatch
    let count = app.staticTexts[prefix + "count"].firstMatch
    XCTAssertTrue(filter.wait(for: \.isHittable, toEqual: true, timeout: 10))
    XCTAssertEqual(count.label, "客户端 3 / 3 条")
    filter.tap()
    let reported = app.buttons["已关联报告"].firstMatch
    XCTAssertTrue(reported.wait(for: \.isHittable, toEqual: true, timeout: 5))
    reported.tap()
    XCTAssertTrue(count.wait(for: \.label, toEqual: "客户端 1 / 3 条", timeout: 5))
    XCTAssertTrue(order.wait(for: \.isHittable, toEqual: true, timeout: 5))
    order.tap()
    let recent = app.buttons["最近调用"].firstMatch
    XCTAssertTrue(recent.wait(for: \.isHittable, toEqual: true, timeout: 5))
    recent.tap()
    XCTAssertTrue(reset.wait(for: \.isHittable, toEqual: true, timeout: 5))
    XCTAssertEqual(filter.value as? String, "已关联报告")
    XCTAssertEqual(order.value as? String, "最近调用")
    capture(app, "Magpie-Native-Remote-Clients-Fixture")
    reset.tap()
    XCTAssertTrue(reset.wait(for: \.exists, toEqual: false, timeout: 5))
    XCTAssertEqual(count.label, "客户端 3 / 3 条")
    XCTAssertEqual(filter.value as? String, "全部客户端")
    XCTAssertEqual(order.value as? String, "原顺序")
  }

  func testRoutingDecisionSummaryShowsAnonymousFixtureOnly() {
    let app = launchWorkbench(withRoutingDecisionFixture: true)
    let entry = app.buttons["magpie.test.routing-decision"].firstMatch
    XCTAssertTrue(entry.wait(for: \.isHittable, toEqual: true, timeout: 20))
    entry.tap()
    let candidates = app.descendants(matching: .any)["magpie.native.routing.event.fixture.candidates"].firstMatch
    XCTAssertTrue(candidates.wait(for: \.label, toEqual: "候选 4 项 · 尚未尝试 1 项", timeout: 10))
    let marks = app.descendants(matching: .any)["magpie.native.routing.event.fixture.attempt-marks"].firstMatch
    XCTAssertTrue(marks.wait(for: \.label, toEqual: "尝试结果：限流 1 次 · 服务过载 1 次 · 不支持该推理级别 1 次", timeout: 10))
    XCTAssertTrue(app.descendants(matching: .any)["magpie.native.routing.event.fixture.decision-incomplete"].firstMatch.exists)
    let tree = app.debugDescription
    XCTAssertFalse(tree.contains("provider-key-id"))
    XCTAssertFalse(tree.contains("private-fixture"))
    XCTAssertFalse(tree.contains("upstream error"))
  }

  func testGroupPatternPreviewFixtureShowsAnonymousCountsAndSafeRefusal() {
    let app = launchWorkbench(withGroupPatternFixture: true)
    let entry = app.buttons["magpie.test.group-pattern-preview"].firstMatch
    XCTAssertTrue(entry.wait(for: \.isHittable, toEqual: true, timeout: 20))
    entry.tap()
    XCTAssertTrue(app.navigationBars["路由组预览样例"].waitForExistence(timeout: 10))
    let first = app.descendants(matching: .any)["magpie.native.groups.preview.count.fixture.0"].firstMatch
    let second = app.descendants(matching: .any)["magpie.native.groups.preview.count.fixture.1"].firstMatch
    XCTAssertTrue(first.wait(for: \.label, toEqual: "规则 1：3 个模型", timeout: 10))
    XCTAssertTrue(second.wait(for: \.label, toEqual: "规则 2：0 个模型", timeout: 5))
    let refusal = app.descendants(matching: .any).matching(NSPredicate(
      format: "label CONTAINS %@", "第 2 条规则无法解析，请在原版页面检查。"
    )).firstMatch
    XCTAssertTrue(refusal.waitForExistence(timeout: 5))
    let loading = app.descendants(matching: .any)["magpie.native.groups.preview.loading.loading"].firstMatch
    XCTAssertTrue(loading.waitForExistence(timeout: 5))
    let safeFallback = app.descendants(matching: .any).matching(NSPredicate(
      format: "label CONTAINS %@", "暂时无法安全核对，请刷新或打开完整原版页面。"
    )).firstMatch
    XCTAssertTrue(safeFallback.waitForExistence(timeout: 5))
    let tree = app.debugDescription
    XCTAssertFalse(tree.contains("建议模型"))
    XCTAssertFalse(tree.contains("拒绝原文"))
    capture(app, "Magpie-Native-Group-Pattern-Preview-Fixture")
  }

  func testWorkbenchRoutingStatusFilterAndReset() {
    let app = launchWorkbench()
    _ = openWorkbenchPage("routing", in: app)
    XCTAssertTrue(app.navigationBars["路由"].waitForExistence(timeout: 15))
    let filter = app.buttons["magpie.native.routing.status-filter"].firstMatch
    XCTAssertTrue(filter.wait(for: \.isHittable, toEqual: true, timeout: 35))
    XCTAssertEqual(filter.value as? String, "全部状态")
    let sort = app.buttons["magpie.native.routing.sort"].firstMatch
    XCTAssertTrue(sort.wait(for: \.isHittable, toEqual: true, timeout: 5))
    XCTAssertEqual(sort.value as? String, "最新优先")
    sort.tap()
    let queue = app.buttons["排队耗时"].firstMatch
    XCTAssertTrue(queue.wait(for: \.isHittable, toEqual: true, timeout: 5))
    queue.tap()
    let reset = app.buttons["magpie.native.routing.reset-filters"].firstMatch
    XCTAssertTrue(reset.wait(for: \.isHittable, toEqual: true, timeout: 5))
    XCTAssertEqual(sort.value as? String, "排队耗时")
    let coverage = app.staticTexts["magpie.native.routing.timing-count"].firstMatch
    XCTAssertTrue(coverage.waitForExistence(timeout: 5))
    filter.tap()
    let processing = app.buttons["处理中"].firstMatch
    XCTAssertTrue(processing.wait(for: \.isHittable, toEqual: true, timeout: 5))
    processing.tap()
    XCTAssertTrue(reset.wait(for: \.isHittable, toEqual: true, timeout: 5))
    XCTAssertEqual(filter.value as? String, "处理中")
    XCTAssertEqual(sort.value as? String, "排队耗时")
    reset.tap()
    XCTAssertTrue(reset.wait(for: \.exists, toEqual: false, timeout: 5))
    XCTAssertEqual(filter.value as? String, "全部状态")
    XCTAssertEqual(sort.value as? String, "最新优先")
    XCTAssertTrue(coverage.wait(for: \.exists, toEqual: false, timeout: 5))
  }

  func testProviderDraftDoesNotCommitOnCancel() {
    let app = launchWorkbench(withProviderFixtures: true)
    _ = openWorkbenchPage("providers", in: app)
    let prefix = "magpie.native.providers."
    let row = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@ AND NOT (label ENDSWITH %@)",
                                               "列表供应商 ", "操作")).firstMatch
    guard row.wait(for: \.isHittable, toEqual: true, timeout: 35) else {
      XCTFail("没有找到隔离的测试供应商"); return
    }
    row.tap()
    let availability = app.buttons[prefix + "availability"].firstMatch
    let save = app.buttons[prefix + "save"].firstMatch
    XCTAssertTrue(availability.wait(for: \.isHittable, toEqual: true, timeout: 12))
    XCTAssertTrue(save.waitForExistence(timeout: 5))
    XCTAssertFalse(save.isEnabled)
    availability.tap()
    let cancel = app.alerts.buttons["取消"].firstMatch
    guard cancel.wait(for: \.isHittable, toEqual: true, timeout: 5) else {
      XCTFail("没有显示供应商启停确认"); return
    }
    cancel.tap()
    let models = app.buttons[prefix + "models"].firstMatch
    XCTAssertTrue(models.wait(for: \.isHittable, toEqual: true, timeout: 8))
    models.tap()
    let clear = app.buttons[prefix + "models.clear"].firstMatch
    XCTAssertTrue(clear.wait(for: \.isHittable, toEqual: true, timeout: 8))
    clear.tap()
    let done = app.buttons[prefix + "models.done"].firstMatch
    XCTAssertTrue(done.wait(for: \.isEnabled, toEqual: false, timeout: 5))
    let elements = app.descendants(matching: .any)
    let rule = elements[prefix + "patterns.input"].firstMatch
    if !rule.isHittable { app.swipeUp() }
    guard rule.wait(for: \.isHittable, toEqual: true, timeout: 6) else {
      XCTFail("未找到匹配规则输入框"); return
    }
    rule.tap()
    rule.typeText("fixture-*")
    let check = app.buttons[prefix + "patterns.check"].firstMatch
    if !check.isHittable { app.swipeUp() }
    guard check.wait(for: \.isHittable, toEqual: true, timeout: 6) else {
      XCTFail("未找到规则预览入口"); return
    }
    XCTAssertFalse(done.isEnabled)
    check.tap()
    let summary = elements[prefix + "patterns.summary"].firstMatch
    XCTAssertTrue(summary.waitForExistence(timeout: 10), "校验没有产生规则摘要")
    XCTAssertFalse(elements[prefix + "patterns.issue"].firstMatch.exists)
    XCTAssertTrue(done.wait(for: \.isEnabled, toEqual: true, timeout: 5), "校验成功后仍无法完成选择")
    app.navigationBars["模型选择"].buttons["取消"].firstMatch.tap()
    XCTAssertTrue(availability.wait(for: \.isHittable, toEqual: true, timeout: 8))
    XCTAssertTrue(availability.isEnabled)
    XCTAssertFalse(save.isEnabled)
  }

  func testWorkbenchProviderPoolSummary() {
    let app = launchWorkbench(withProviderFixtures: true)
    _ = openWorkbenchPage("providers", in: app)
    XCTAssertTrue(app.navigationBars["供应商"].waitForExistence(timeout: 15))
    let filter = app.buttons["magpie.native.providers.pool-filter"].firstMatch
    XCTAssertTrue(filter.wait(for: \.isHittable, toEqual: true, timeout: 35))
    XCTAssertEqual(filter.value as? String, "全部供应商")
    let elements = app.descendants(matching: .any)
    XCTAssertTrue(elements["magpie.native.providers.pool-summary"].firstMatch.waitForExistence(timeout: 10))
    let count = elements["magpie.native.providers.count"].firstMatch
    XCTAssertTrue(count.waitForExistence(timeout: 5))
    let total = count.label
    capture(app, "Magpie-Native-Provider-Pools")
    filter.tap()
    let multiple = app.buttons["多个 Key"].firstMatch
    XCTAssertTrue(multiple.wait(for: \.isHittable, toEqual: true, timeout: 5))
    multiple.tap()
    let reset = app.buttons["magpie.native.providers.reset-filters"].firstMatch
    XCTAssertTrue(reset.wait(for: \.isHittable, toEqual: true, timeout: 5))
    XCTAssertEqual(filter.value as? String, "多个 Key")
    let empty = elements["magpie.native.providers.no-matches"].firstMatch
    XCTAssertTrue(empty.waitForExistence(timeout: 5))
    XCTAssertTrue(count.label.hasPrefix("0 / "))
    reset.tap()
    XCTAssertTrue(reset.wait(for: \.exists, toEqual: false, timeout: 5))
    XCTAssertEqual(filter.value as? String, "全部供应商")
    XCTAssertFalse(empty.exists)
    XCTAssertEqual(count.label, total)
    filter.tap()
    let budgets = app.buttons["供应商预算"].firstMatch
    guard budgets.wait(for: \.isHittable, toEqual: true, timeout: 5) else {
      XCTFail("未显示预算筛选分组"); return
    }
    budgets.tap()
    let exhausted = app.buttons["供应商预算已用尽"].firstMatch
    guard exhausted.wait(for: \.isHittable, toEqual: true, timeout: 5) else {
      XCTFail("未显示预算筛选条件"); return
    }
    exhausted.tap()
    XCTAssertTrue(reset.wait(for: \.isHittable, toEqual: true, timeout: 5))
    XCTAssertEqual(filter.value as? String, "供应商预算已用尽")
    reset.tap()
    XCTAssertTrue(count.wait(for: \.label, toEqual: total, timeout: 5))
  }

  func testWorkbenchAppearanceDraftCancelsWithoutChangingSettings() {
    let app = launchWorkbench()
    waitForWorkbenchDocument("settings", in: app)
    app.buttons["magpie.workbench.more"].tap()
    let settings = app.buttons["Magpie 设置"].firstMatch
    XCTAssertTrue(settings.wait(for: \.isHittable, toEqual: true, timeout: 10))
    settings.tap()
    let row = app.buttons["magpie.native.settings.appearance"].firstMatch
    XCTAssertTrue(row.wait(for: \.isHittable, toEqual: true, timeout: 35))
    let previous = row.label
    row.tap()
    let theme = app.segmentedControls["magpie.native.settings.theme"].firstMatch
    let contrast = app.segmentedControls["magpie.native.settings.contrast"].firstMatch
    let language = app.descendants(matching: .any).matching(identifier: "magpie.native.settings.language").firstMatch
    let save = app.buttons["magpie.native.settings.appearance.save"].firstMatch
    let cancel = app.buttons["magpie.native.settings.appearance.cancel"].firstMatch
    XCTAssertTrue(theme.waitForExistence(timeout: 10))
    XCTAssertTrue(contrast.exists)
    XCTAssertTrue(language.exists)
    XCTAssertTrue(save.exists)
    XCTAssertFalse(save.isEnabled)
    let nextTheme = theme.buttons["深色"].isSelected ? "浅色" : "深色"
    let nextContrast = contrast.buttons["增强"].isSelected ? "标准" : "增强"
    theme.buttons[nextTheme].tap()
    contrast.buttons[nextContrast].tap()
    XCTAssertTrue(theme.buttons[nextTheme].isSelected)
    XCTAssertTrue(contrast.buttons[nextContrast].isSelected)
    let teal = app.buttons["magpie.native.settings.accent.0d9488"].firstMatch
    teal.tap()
    XCTAssertTrue(teal.isSelected)
    XCTAssertTrue(save.isEnabled)
    XCTAssertTrue(app.buttons["magpie.native.settings.accent.default"].exists)
    capture(app, "Magpie-Native-Settings-Web-Appearance")
    cancel.tap()
    XCTAssertTrue(row.wait(for: \.isHittable, toEqual: true, timeout: 10))
    XCTAssertEqual(row.label, previous)
    row.tap()
    XCTAssertTrue(theme.waitForExistence(timeout: 10))
    XCTAssertFalse(theme.buttons[nextTheme].isSelected)
    XCTAssertFalse(contrast.buttons[nextContrast].isSelected)
    XCTAssertTrue(save.exists)
    XCTAssertFalse(save.isEnabled)
    cancel.tap()
  }

  func testWorkbenchQuotaDisplayPersistsAcrossIndependentReentry() {
    let app = launchWorkbench()
    app.tabBars.buttons["设置"].tap()
    let isolation = app.descendants(matching: .any).matching(
      NSPredicate(format: "label == %@", "当前处于 UI 测试模式，使用独立临时数据目录并关闭远程网络。")
    ).firstMatch
    // A SwiftUI Form need not expose a UITableView (notably on iOS 26).
    // Never exercise a save unless the app itself confirms UI-test isolation.
    XCTAssertTrue(app.navigationBars["设置"].waitForExistence(timeout: 10))
    for _ in 0..<8 {
      if isolation.exists { break }
      app.swipeUp()
    }
    guard isolation.waitForExistence(timeout: 10) else {
      XCTFail("未确认独立测试目录及远程网络隔离，不执行额度设置测试")
      return
    }
    // Scrolling the Form may minimize the iOS 26 tab bar to just Settings.
    let workbenchTab = app.tabBars.buttons["工作台"].firstMatch
    if !workbenchTab.isHittable {
      app.swipeDown()
      let currentTab = app.tabBars.buttons["设置"].firstMatch
      if !workbenchTab.wait(for: \.isHittable, toEqual: true, timeout: 2),
         currentTab.isHittable, currentTab.isSelected {
        currentTab.tap()
      }
    }
    guard workbenchTab.wait(for: \.isHittable, toEqual: true, timeout: 10) else {
      XCTFail("设置页滚动后未恢复工作台标签，不执行额度设置测试")
      return
    }
    workbenchTab.tap()
    XCTAssertTrue(workbenchTab.wait(for: \.isSelected, toEqual: true, timeout: 10))
    waitForWorkbenchDocument("settings", in: app)

    func openMagpieSettings() -> XCUIElement {
      app.buttons["magpie.workbench.more"].tap()
      let entry = app.buttons["Magpie 设置"].firstMatch
      XCTAssertTrue(entry.wait(for: \.isHittable, toEqual: true, timeout: 10))
      entry.tap()
      XCTAssertTrue(app.navigationBars["网页设置"].waitForExistence(timeout: 15))
      return app.segmentedControls["magpie.native.settings.quotaLeft"].firstMatch
    }
    func waitSelected(_ picker: XCUIElement, _ value: String, timeout: TimeInterval = 20) {
      let selected = picker.buttons[value].firstMatch
      XCTAssertTrue(selected.wait(for: \.isSelected, toEqual: true, timeout: timeout))
    }
    func finishSave(_ picker: XCUIElement, expected: String) {
      waitSelected(picker, expected)
      let success = app.alerts["Magpie"]
      XCTAssertTrue(success.waitForExistence(timeout: 20))
      XCTAssertEqual(success.staticTexts["额度显示已保存。"].exists, true)
      success.buttons.firstMatch.tap()
      XCTAssertFalse(success.waitForExistence(timeout: 3))
    }
    func leaveSettings() {
      let back = app.navigationBars["网页设置"].buttons.firstMatch
      if back.wait(for: \.isHittable, toEqual: true, timeout: 3) { back.tap() }
      else {
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.01, dy: 0.5))
          .press(forDuration: 0.05, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.76, dy: 0.5)))
      }
      XCTAssertTrue(app.buttons["magpie.workbench.more"].wait(for: \.isHittable, toEqual: true, timeout: 15))
      waitForWorkbenchDocument("settings", in: app)
    }

    let quota = openMagpieSettings()
    XCTAssertTrue(quota.wait(for: \.isHittable, toEqual: true, timeout: 35))
    XCTAssertTrue(quota.buttons["已用"].exists)
    XCTAssertTrue(quota.buttons["剩余"].exists)
    let initiallyUsed = quota.buttons["已用"].isSelected
    XCTAssertNotEqual(initiallyUsed, quota.buttons["剩余"].isSelected)
    let firstTarget = initiallyUsed ? "剩余" : "已用"
    quota.buttons[firstTarget].tap()
    finishSave(quota, expected: firstTarget)
    app.buttons["magpie.native.settings.refresh"].tap()
    waitSelected(quota, firstTarget)
    leaveSettings()

    let afterReentry = openMagpieSettings()
    XCTAssertTrue(afterReentry.wait(for: \.isHittable, toEqual: true, timeout: 35))
    waitSelected(afterReentry, firstTarget)
    let secondTarget = firstTarget == "已用" ? "剩余" : "已用"
    afterReentry.buttons[secondTarget].tap()
    finishSave(afterReentry, expected: secondTarget)
    leaveSettings()

    let finalEntry = openMagpieSettings()
    XCTAssertTrue(finalEntry.wait(for: \.isHittable, toEqual: true, timeout: 35))
    waitSelected(finalEntry, secondTarget)
  }

  func testWorkbenchSessionActivityPeriodsAndDismissal() {
    let app = launchWorkbench()
    _ = openWorkbenchPage("sessions", in: app)
    let prefix = "magpie.native.sessions.overview"
    let button = app.buttons[prefix].firstMatch
    XCTAssertTrue(button.wait(for: \.isHittable, toEqual: true, timeout: 20))
    button.tap()
    XCTAssertTrue(app.navigationBars["会话活动"].waitForExistence(timeout: 10))
    let picker = app.segmentedControls[prefix + ".period"].firstMatch
    let month = app.staticTexts["近 30 日概览"].firstMatch
    XCTAssertTrue(month.waitForExistence(timeout: 35))
    let messages = app.segmentedControls[prefix + ".metric"].buttons["消息"].firstMatch
    XCTAssertTrue(messages.wait(for: \.isHittable, toEqual: true, timeout: 10))
    messages.tap()
    XCTAssertTrue(messages.wait(for: \.isSelected, toEqual: true, timeout: 5))
    picker.buttons["近 7 日"].tap()
    XCTAssertTrue(app.staticTexts["近 7 日概览"].waitForExistence(timeout: 35))
    XCTAssertFalse(month.exists)
    capture(app, "Magpie-Native-Session-Overview")
    app.buttons[prefix + ".close"].firstMatch.tap()
    XCTAssertTrue(button.wait(for: \.isHittable, toEqual: true, timeout: 10))
    XCTAssertTrue(app.textFields["magpie.native.sessions.fulltext-query"].firstMatch.exists)
  }

  func testWorkbenchSessionSearchControls() {
    let app = launchWorkbench()
    let sessions = openWorkbenchPage("sessions", in: app)
    XCTAssertTrue(app.navigationBars["会话"].waitForExistence(timeout: 15))
    XCTAssertTrue(app.descendants(matching: .any).matching(identifier: "magpie.native.sessions.search").firstMatch.waitForExistence(timeout: 10))
    XCTAssertTrue(app.descendants(matching: .any).matching(identifier: "magpie.native.sessions.search-scope").firstMatch.waitForExistence(timeout: 10))
    let fullTextSearch = app.descendants(matching: .any).matching(identifier: "magpie.native.sessions.fulltext").firstMatch
    XCTAssertTrue(fullTextSearch.waitForExistence(timeout: 10))
    let fullTextQuery = app.textFields["magpie.native.sessions.fulltext-query"].firstMatch
    let fullTextSubmit = app.buttons["magpie.native.sessions.fulltext-submit"].firstMatch
    XCTAssertTrue(fullTextQuery.waitForExistence(timeout: 10))
    XCTAssertTrue(fullTextSubmit.waitForExistence(timeout: 10))
    XCTAssertFalse(fullTextSubmit.isEnabled)
    XCTAssertTrue(app.switches["magpie.native.sessions.only-typed"].firstMatch.exists)
    XCTAssertTrue(app.switches["magpie.native.sessions.recording"].firstMatch.exists)
    let sessionProgress = app.descendants(matching: .any).matching(identifier: "magpie.native.sessions.progress").firstMatch
    if sessionProgress.waitForExistence(timeout: 5) {
      XCTAssertTrue(app.descendants(matching: .any).matching(identifier: "magpie.native.sessions.progress.status").firstMatch.exists)
    }
    capture(app, "Magpie-Native-Sessions")
    let sessionsBack = app.coordinate(withNormalizedOffset: CGVector(dx: 0.01, dy: 0.5))
    let sessionsHome = app.coordinate(withNormalizedOffset: CGVector(dx: 0.76, dy: 0.5))
    sessionsBack.press(forDuration: 0.05, thenDragTo: sessionsHome)
    XCTAssertTrue(sessions.wait(for: \.isHittable, toEqual: true, timeout: 10))
  }

  func testWorkbenchUsageTokenModesAndTrends() {
    let app = launchWorkbench()
    let usage = openWorkbenchPage("usage", in: app)
    XCTAssertTrue(app.navigationBars["用量"].waitForExistence(timeout: 15))
    let usagePeriod = app.segmentedControls["magpie.native.usage.period"].firstMatch
    let periodTitle = app.staticTexts["magpie.native.usage.period-title"].firstMatch
    let usagePage = app.scrollViews["magpie.native.page.usage"].firstMatch
    func reveal(_ element: XCUIElement, line: UInt = #line) {
      // Keep the first drag and the real hit test from the scroll regression; check visibility,
      // not just presence in the accessibility tree, on the actual simulator.
      for _ in 0..<6 {
        if element.exists && element.isHittable { break }
        let start = usagePage.coordinate(withNormalizedOffset: CGVector(dx: 0.82, dy: 0.78))
        let end = usagePage.coordinate(withNormalizedOffset: CGVector(dx: 0.82, dy: 0.38))
        start.press(forDuration: 0.05, thenDragTo: end, withVelocity: .slow, thenHoldForDuration: 0.1)
      }
      XCTAssertTrue(element.wait(for: \.isHittable, toEqual: true, timeout: 10), line: line)
    }
    func checkMetric(_ identifier: String, line: UInt = #line) {
      let metric = usagePage.descendants(matching: .any).matching(identifier: identifier).firstMatch
      XCTAssertTrue(metric.waitForExistence(timeout: 10), identifier, line: line)
    }
    func selectPeriod(_ button: String, title: String, line: UInt = #line) {
      let target = usagePeriod.buttons[button]
      for _ in 0..<4 {
        if target.isHittable { break }
        usagePage.swipeDown(velocity: .slow)
      }
      XCTAssertTrue(target.wait(for: \.isHittable, toEqual: true, timeout: 10), line: line)
      target.tap()
      XCTAssertTrue(periodTitle.wait(for: \.label, toEqual: title, timeout: 15), line: line)
      XCTAssertTrue(target.isSelected, line: line)
    }
    XCTAssertTrue(usagePeriod.waitForExistence(timeout: 15))
    XCTAssertTrue(usagePeriod.buttons["30 天"].isSelected)
    XCTAssertTrue(periodTitle.wait(for: \.label, toEqual: "近 30 日", timeout: 30))
    let tokenMode = app.segmentedControls["magpie.native.usage.token-mode"].firstMatch
    XCTAssertTrue(tokenMode.waitForExistence(timeout: 20))
    let originalMode = tokenMode.buttons["含缓存"].isSelected ? "含缓存" : "不含缓存"
    let otherMode = originalMode == "含缓存" ? "不含缓存" : "含缓存"
    let total = app.descendants(matching: .any).matching(identifier: "magpie.native.usage.token-total").firstMatch
    XCTAssertTrue(total.waitForExistence(timeout: 10))
    tokenMode.buttons[otherMode].tap()
    XCTAssertTrue(tokenMode.buttons[otherMode].isSelected)
    XCTAssertTrue(usagePeriod.buttons["30 天"].isSelected)
    tokenMode.buttons[originalMode].tap()
    XCTAssertTrue(tokenMode.buttons[originalMode].isSelected)
    reveal(usagePage.descendants(matching: .any).matching(identifier: "magpie.native.usage.cache-write-5m").firstMatch)
    for identifier in [
      "magpie.native.usage.retried", "magpie.native.usage.canceled",
      "magpie.native.usage.loops", "magpie.native.usage.cache-unknown-calls",
      "magpie.native.usage.cache-write-5m", "magpie.native.usage.cache-write-1h",
      "magpie.native.usage.cache-hit-rate"
    ] {
      checkMetric(identifier)
    }
    capture(app, "Magpie-Native-Usage-Metrics")
    let prefix = "magpie.native.usage.trend."
    let next = app.buttons[prefix + "next"].firstMatch
    for _ in 0..<5 {
      if next.isHittable { break }
      usagePage.swipeDown(velocity: .slow)
    }
    XCTAssertTrue(next.wait(for: \.isHittable, toEqual: true, timeout: 10))
    let previous = app.buttons[prefix + "previous"].firstMatch
    let range = app.buttons[prefix + "range"].firstMatch
    let periodTotal = total.label
    XCTAssertFalse(previous.isEnabled)
    next.tap()
    func checkWindow(_ index: Int, line: UInt = #line) {
      for series in ["point.", "tokens.point.", "cache.point."] {
        let id = prefix + series + String(index)
        XCTAssertTrue(usagePage.descendants(matching: .any).matching(identifier: id).firstMatch
          .waitForExistence(timeout: 10), id, line: line)
      }
      XCTAssertEqual(total.label, periodTotal, line: line)
    }
    checkWindow(5)
    XCTAssertFalse(app.buttons[prefix + "tokens.point.0"].firstMatch.exists)
    range.tap()
    let cancel = app.buttons[prefix + "cancel"].firstMatch
    XCTAssertTrue(cancel.wait(for: \.isHittable, toEqual: true, timeout: 10))
    cancel.tap()
    XCTAssertTrue(range.wait(for: \.isHittable, toEqual: true, timeout: 10))
    checkWindow(5)
    range.tap()
    let third = app.buttons[prefix + "range.10"].firstMatch
    XCTAssertTrue(third.wait(for: \.isHittable, toEqual: true, timeout: 10))
    third.tap()
    XCTAssertTrue(previous.wait(for: \.isHittable, toEqual: true, timeout: 10))
    checkWindow(10)
    previous.tap()
    checkWindow(5)
    selectPeriod("7 天", title: "近 7 日")
    XCTAssertTrue(tokenMode.buttons[originalMode].isSelected)
    selectPeriod("全部", title: "全部")
    XCTAssertTrue(app.descendants(matching: .any).matching(identifier: "magpie.native.usage.trend").firstMatch.waitForExistence(timeout: 10))
    XCTAssertTrue(app.descendants(matching: .any).matching(identifier: "magpie.native.usage.trend.point.0").firstMatch.exists)
    XCTAssertTrue(app.descendants(matching: .any).matching(identifier: "magpie.native.usage.trend.tokens.point.0").firstMatch.exists)
    XCTAssertTrue(app.descendants(matching: .any).matching(identifier: "magpie.native.usage.trend.cache.point.0").firstMatch.exists)
    let firstBar = app.buttons["magpie.native.usage.trend.tokens.point.0"].firstMatch
    reveal(firstBar)
    firstBar.tap()
    let selection = app.descendants(matching: .any).matching(identifier: "magpie.native.usage.trend.tokens.selection").firstMatch
    XCTAssertTrue(selection.waitForExistence(timeout: 5))
    tokenMode.buttons[otherMode].tap()
    XCTAssertTrue(tokenMode.buttons[otherMode].isSelected)
    XCTAssertTrue(selection.exists)
    XCTAssertEqual(selection.label.contains("缓存读取"), otherMode == "含缓存")
    tokenMode.buttons[originalMode].tap()
    XCTAssertTrue(tokenMode.buttons[originalMode].isSelected)
    XCTAssertEqual(selection.label.contains("缓存读取"), originalMode == "含缓存")
    selectPeriod("7 天", title: "近 7 日")
    XCTAssertFalse(selection.exists)
    XCTAssertTrue(tokenMode.buttons[originalMode].isSelected)
    selectPeriod("全部", title: "全部")
    XCTAssertTrue(app.descendants(matching: .any).matching(identifier: "magpie.native.usage.trend.tokens.point.0").firstMatch.exists)
    capture(app, "Magpie-Native-Usage")
    let usageBack = app.coordinate(withNormalizedOffset: CGVector(dx: 0.01, dy: 0.5))
    let usageHome = app.coordinate(withNormalizedOffset: CGVector(dx: 0.76, dy: 0.5))
    usageBack.press(forDuration: 0.05, thenDragTo: usageHome)
    XCTAssertTrue(usage.wait(for: \.isHittable, toEqual: true, timeout: 10))
  }

  func testWorkbenchMemoryPeriodKeepsBaseSummary() {
    let app = launchWorkbench()
    _ = openWorkbenchPage("library", in: app)
    let sections = app.scrollViews["magpie.native.library.sections"]
    let memory = app.buttons["magpie.native.library.section.memory"].firstMatch
    XCTAssertTrue(sections.waitForExistence(timeout: 15))
    for _ in 0..<16 where !memory.isHittable { sections.swipeLeft() }
    XCTAssertTrue(memory.wait(for: \.isHittable, toEqual: true, timeout: 10))
    memory.tap()
    let prefix = "magpie.native.library.memory."
    let counts = app.descendants(matching: .any).matching(identifier: prefix + "summary").firstMatch
    XCTAssertTrue(counts.waitForExistence(timeout: 20))
    let picker = app.segmentedControls[prefix + "period"].firstMatch
    let week = picker.buttons["近 7 日"].firstMatch
    let month = picker.buttons["近 30 日"].firstMatch
    for _ in 0..<4 where !week.isHittable { app.swipeUp() }
    XCTAssertTrue(app.staticTexts["近 30 日记忆活动"].waitForExistence(timeout: 20))
    XCTAssertTrue(week.wait(for: \.isHittable, toEqual: true, timeout: 10))
    XCTAssertTrue(week.wait(for: \.isEnabled, toEqual: true, timeout: 10))
    week.tap()
    XCTAssertTrue(app.staticTexts["近 7 日记忆活动"].waitForExistence(timeout: 25))
    XCTAssertTrue(counts.exists)
    for metric in ["hit-rate", "cleanup-rate", "coverage"] {
      XCTAssertTrue(app.descendants(matching: .any).matching(identifier: prefix + "stats." + metric).firstMatch.exists)
    }
    month.tap()
    XCTAssertTrue(app.staticTexts["近 30 日记忆活动"].waitForExistence(timeout: 25))
    XCTAssertTrue(counts.exists)
    capture(app, "Magpie-Native-Memory-Activity")
  }

  func testWorkbenchLibrarySections() {
    let app = launchWorkbench()
    let library = openWorkbenchPage("library", in: app)
    XCTAssertTrue(app.buttons["magpie.native.library.section.skills"].waitForExistence(timeout: 15))
    XCTAssertTrue(app.buttons["magpie.native.library.section.memory"].exists)
    let directory = "magpie.native.library.directory."
    let open = app.buttons[directory + "open"].firstMatch
    let grid = app.scrollViews[directory + "grid"].firstMatch
    let skills = app.buttons["magpie.native.library.section.skills"].firstMatch
    XCTAssertTrue(open.wait(for: \.isHittable, toEqual: true, timeout: 10))
    open.tap()
    XCTAssertTrue(app.buttons[directory + "skills"].firstMatch.wait(for: \.isSelected, toEqual: true, timeout: 10))
    app.buttons[directory + "cancel"].firstMatch.tap()
    XCTAssertTrue(grid.waitForNonExistence(timeout: 10))
    XCTAssertTrue(skills.isSelected)

    func choose(_ id: String, inDirectory: Bool = false, line: UInt = #line) {
      let chip = app.buttons["magpie.native.library.section." + id].firstMatch
      if !inDirectory && chip.isHittable {
        chip.tap()
      } else {
        XCTAssertTrue(open.wait(for: \.isHittable, toEqual: true, timeout: 10), line: line)
        open.tap()
        XCTAssertTrue(grid.waitForExistence(timeout: 10), line: line)
        let tile = app.buttons[directory + id].firstMatch
        for _ in 0..<6 {
          if tile.isHittable { break }
          grid.swipeUp(velocity: .slow)
        }
        XCTAssertTrue(tile.wait(for: \.isHittable, toEqual: true, timeout: 10), id, line: line)
        tile.tap()
        XCTAssertTrue(grid.waitForNonExistence(timeout: 10), line: line)
      }
      XCTAssertTrue(chip.wait(for: \.isSelected, toEqual: true, timeout: 10), id, line: line)
      XCTAssertTrue(chip.wait(for: \.isHittable, toEqual: true, timeout: 10), id, line: line)
    }
    choose("memory")
    XCTAssertTrue(app.descendants(matching: .any).matching(identifier: "magpie.native.library.memory.summary").firstMatch.waitForExistence(timeout: 15))
    let memoryStats = app.descendants(matching: .any).matching(identifier: "magpie.native.library.memory.stats").firstMatch
    XCTAssertTrue(memoryStats.waitForExistence(timeout: 25))
    let created = memoryStats.descendants(matching: .any).matching(identifier: "magpie.native.library.memory.stats.created").firstMatch
    XCTAssertTrue(created.waitForExistence(timeout: 10))
    XCTAssertTrue(created.label.contains("新增"))
    choose("env")
    XCTAssertTrue(app.descendants(matching: .any).matching(identifier: "magpie.native.library.env.summary").firstMatch.waitForExistence(timeout: 15))
    XCTAssertTrue(app.descendants(matching: .any).matching(identifier: "magpie.native.library.env.search").firstMatch.exists)
    let hiddenVariableCount = app.descendants(matching: .any).matching(identifier: "magpie.native.library.env.hidden-count").firstMatch
    if hiddenVariableCount.exists { XCTAssertFalse(hiddenVariableCount.label.contains("API_KEY")) }
    choose("agents")
    XCTAssertTrue(app.descendants(matching: .any).matching(identifier: "magpie.native.library.local-agents.summary").firstMatch.waitForExistence(timeout: 15))
    choose("memory")
    XCTAssertTrue(app.descendants(matching: .any).matching(identifier: "magpie.native.library.memory.summary").firstMatch.waitForExistence(timeout: 15))
    choose("subagents")
    XCTAssertTrue(app.descendants(matching: .any).matching(identifier: "magpie.native.library.subagents.summary").firstMatch.waitForExistence(timeout: 15))
    XCTAssertTrue(app.descendants(matching: .any).matching(identifier: "magpie.native.library.subagents.search").firstMatch.exists)
    choose("projects", inDirectory: true)
    XCTAssertTrue(app.descendants(matching: .any).matching(identifier: "magpie.native.library.projects.summary").firstMatch.waitForExistence(timeout: 15))
    XCTAssertTrue(app.descendants(matching: .any).matching(identifier: "magpie.native.library.projects.search").firstMatch.exists)
    choose("commands")
    XCTAssertTrue(app.descendants(matching: .any).matching(identifier: "magpie.native.library.commands.summary").firstMatch.waitForExistence(timeout: 15))
    XCTAssertTrue(app.descendants(matching: .any).matching(identifier: "magpie.native.library.commands.search").firstMatch.exists)
    choose("plugins")
    XCTAssertTrue(app.descendants(matching: .any).matching(identifier: "magpie.native.library.plugins.summary").firstMatch.waitForExistence(timeout: 15))
    XCTAssertTrue(app.descendants(matching: .any).matching(identifier: "magpie.native.library.plugins.search").firstMatch.exists)
    choose("skillGroups")
    XCTAssertTrue(app.descendants(matching: .any).matching(identifier: "magpie.native.library.skill-groups.summary").firstMatch.waitForExistence(timeout: 15))
    choose("instructions")
    XCTAssertTrue(app.descendants(matching: .any).matching(identifier: "magpie.native.library.instructions.summary").firstMatch.waitForExistence(timeout: 15))
    choose("memory")
    XCTAssertTrue(app.descendants(matching: .any).matching(identifier: "magpie.native.library.memory.summary").firstMatch.waitForExistence(timeout: 15))
    choose("sameNameSkills")
    XCTAssertTrue(app.descendants(matching: .any).matching(identifier: "magpie.native.library.same-name-skills.summary").firstMatch.waitForExistence(timeout: 15))
    choose("servers")
    XCTAssertTrue(app.descendants(matching: .any).matching(identifier: "magpie.native.library.servers.summary").firstMatch.waitForExistence(timeout: 15))
    XCTAssertTrue(app.descendants(matching: .any).matching(identifier: "magpie.native.library.servers.search").firstMatch.exists)
    choose("rules")
    XCTAssertTrue(app.descendants(matching: .any).matching(identifier: "magpie.native.library.rules.summary").firstMatch.waitForExistence(timeout: 15))
    XCTAssertTrue(app.descendants(matching: .any).matching(identifier: "magpie.native.library.rules.search").firstMatch.exists)
    choose("hooks")
    XCTAssertTrue(app.descendants(matching: .any).matching(identifier: "magpie.native.library.hooks.summary").firstMatch.waitForExistence(timeout: 15))
    XCTAssertTrue(app.descendants(matching: .any).matching(identifier: "magpie.native.library.hooks.search").firstMatch.exists)
    choose("foundServers")
    XCTAssertTrue(app.descendants(matching: .any).matching(identifier: "magpie.native.library.found-servers.summary").firstMatch.waitForExistence(timeout: 15))
    XCTAssertTrue(app.descendants(matching: .any).matching(identifier: "magpie.native.library.found-servers.search").firstMatch.exists)
    choose("foundSkills")
    XCTAssertTrue(app.descendants(matching: .any).matching(identifier: "magpie.native.library.found-skills.summary").firstMatch.waitForExistence(timeout: 15))
    XCTAssertTrue(app.descendants(matching: .any).matching(identifier: "magpie.native.library.found-skills.search").firstMatch.exists)
    choose("foundHooks")
    XCTAssertTrue(app.descendants(matching: .any).matching(identifier: "magpie.native.library.found-hooks.summary").firstMatch.waitForExistence(timeout: 15))
    XCTAssertTrue(app.descendants(matching: .any).matching(identifier: "magpie.native.library.found-hooks.search").firstMatch.exists)
    let libraryBack = app.coordinate(withNormalizedOffset: CGVector(dx: 0.01, dy: 0.5))
    let libraryHome = app.coordinate(withNormalizedOffset: CGVector(dx: 0.76, dy: 0.5))
    libraryBack.press(forDuration: 0.05, thenDragTo: libraryHome)
    XCTAssertTrue(library.wait(for: \.isHittable, toEqual: true, timeout: 10))
  }

  func testWorkbenchBuiltinPluginFilteringDoesNotToggleSettings() {
    let app = launchWorkbench()
    _ = openWorkbenchPage("plugins", in: app)
    let prefix = "magpie.native.plugins."
    let filter = app.buttons[prefix + "filter"].firstMatch
    let count = app.staticTexts[prefix + "count"].firstMatch
    XCTAssertTrue(filter.wait(for: \.isHittable, toEqual: true, timeout: 35))
    let initial = count.label
    XCTAssertEqual(filter.value as? String, "全部内置插件")
    filter.tap()
    let settings = app.buttons["可打开设置"].firstMatch
    XCTAssertTrue(settings.wait(for: \.isHittable, toEqual: true, timeout: 5))
    settings.tap()
    let reset = app.buttons[prefix + "reset"].firstMatch
    XCTAssertTrue(reset.wait(for: \.isHittable, toEqual: true, timeout: 5))
    XCTAssertEqual(filter.value as? String, "可打开设置")
    let search = app.textFields[prefix + "search"].firstMatch
    XCTAssertTrue(search.wait(for: \.isHittable, toEqual: true, timeout: 5))
    search.tap()
    search.typeText("unmatched-fixture-987")
    let empty = app.staticTexts[prefix + "no-matches"].firstMatch
    XCTAssertTrue(empty.waitForExistence(timeout: 5))
    reset.tap()
    XCTAssertTrue(reset.wait(for: \.exists, toEqual: false, timeout: 5))
    XCTAssertFalse(empty.exists)
    XCTAssertEqual(count.label, initial)
    XCTAssertEqual(filter.value as? String, "全部内置插件")
    XCTAssertTrue(app.buttons[prefix + "builtin.gateway.settings"].firstMatch.waitForExistence(timeout: 10))
  }

  func testWorkbenchBuiltinPluginSettings() {
    let app = launchWorkbench()
    _ = openWorkbenchPage("plugins", in: app)
    XCTAssertTrue(app.descendants(matching: .any).matching(identifier: "magpie.native.page.plugins").firstMatch.waitForExistence(timeout: 15))
    XCTAssertTrue(app.navigationBars["插件"].exists)
    XCTAssertTrue(app.descendants(matching: .any).matching(identifier: "magpie.native.plugins.builtin.library").firstMatch.waitForExistence(timeout: 15))
    capture(app, "Magpie-Native-Plugins")
    let gatewayPluginSettings = app.buttons["magpie.native.plugins.builtin.gateway.settings"].firstMatch
    for _ in 0..<8 where !gatewayPluginSettings.isHittable {
      app.scrollViews.firstMatch.swipeUp()
    }
    XCTAssertTrue(gatewayPluginSettings.wait(for: \.isHittable, toEqual: true, timeout: 12))
    gatewayPluginSettings.tap()
    XCTAssertTrue(app.navigationBars["Gateway page设置"].waitForExistence(timeout: 12))
    let gateway = "magpie.native.plugins.builtin.gateway."
    let pageSize = app.descendants(matching: .any).matching(identifier: gateway + "field.callsPage").firstMatch
    XCTAssertTrue(pageSize.waitForExistence(timeout: 12))
    XCTAssertTrue(app.buttons[gateway + "save"].firstMatch.isEnabled)
    capture(app, "Magpie-Native-Plugin-Settings")
    app.buttons[gateway + "close"].firstMatch.tap()
    XCTAssertTrue(pageSize.waitForNonExistence(timeout: 10))
    XCTAssertTrue(gatewayPluginSettings.wait(for: \.isHittable, toEqual: true, timeout: 10))
  }

  func testWebsiteUsageOriginalPageAndConsent() throws {
    try checkWebsiteUsage(hot: false)
  }

  func testInstallPageAfterHomeLoadedKeepsCurrentDocument() throws {
    try checkWebsiteUsage(hot: true)
  }

  private func checkWebsiteUsage(hot: Bool) throws {
    let resource = try XCTUnwrap(Bundle(for: NativeSmokeTests.self).url(forResource: "ChatGPT-Usage-1.1.0", withExtension: "zip"))
    let app = XCUIApplication()
    app.launchEnvironment["MAGPIE_UI_TEST"] = "1"
    if hot { app.launchEnvironment["MAGPIE_UI_HOT_IMPORT"] = "1" }
    app.launchEnvironment["MAGPIE_UI_ORIGINAL_PAGE"] = try Data(contentsOf: resource).base64EncodedString()
    app.launch()
    let reload = app.buttons["magpie.web.refresh"].firstMatch
    XCTAssertTrue(reload.wait(for: \.isEnabled, toEqual: true, timeout: 90))
    assertPage("供应商", in: app)
    let before = try loadedDocument("供应商", in: app)
    let item = app.buttons["magpie.web.pluginPage.plugin-magpie-chatgpt-usage"].firstMatch
    openPageMenu(app)
    if hot {
      XCTAssertTrue(app.buttons["magpie.web.refreshPluginPages"].firstMatch.waitForExistence(timeout: 10))
      XCTAssertFalse(item.exists)
      capture(app, "Usage-Hot-Before")
      app.buttons["magpie.test.importOriginal"].firstMatch.tap()
      let done = app.alerts.buttons["知道了"].firstMatch
      XCTAssertTrue(done.waitForExistence(timeout: 25))
      XCTAssertTrue(app.alerts.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "已启用")).firstMatch.exists)
      done.tap()
      _ = try loadedDocument("插件", in: app)
      XCTAssertTrue(app.tabBars.buttons["插件"].isSelected)
      openPageMenu(app)
      XCTAssertTrue(item.wait(for: \.isHittable, toEqual: true, timeout: 12))
      capture(app, "Usage-Hot-Plugins")
      app.buttons["magpie.web.refreshPluginPages"].firstMatch.tap()
      XCTAssertTrue(done.waitForExistence(timeout: 20))
      XCTAssertTrue(app.alerts.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "已找到 1 个页面插件")).firstMatch.exists)
      done.tap()
      app.tabBars.buttons["工作台"].tap()
      XCTAssertEqual(try loadedDocument("供应商", in: app), before)
      openPageMenu(app)
    }
    if !item.waitForExistence(timeout: 10) { capture(app,"Usage-Plugin-Missing") }
    XCTAssertTrue(item.exists)
    if hot { capture(app, "Usage-Hot-After") }
    item.tap()
    let grant = app.alerts.buttons["本次允许"].firstMatch
    if !grant.waitForExistence(timeout: 20) { capture(app, "Usage-Missing-Consent") }
    XCTAssertTrue(grant.exists)
    capture(app, "Usage-Original-Consent")
    grant.tap()
    assertPage("ChatGPT 用量", in: app)
    let empty = app.webViews.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "使用 ChatGPT 或 ChatGPT API 登录后刷新")).firstMatch
    if !empty.waitForExistence(timeout: 22) { capture(app, "Usage-Original-Error") }
    XCTAssertTrue(empty.exists)
    capture(app, hot ? "Usage-Hot-Empty" : "Usage-Original-Empty")
    XCTAssertEqual(try loadedDocument("ChatGPT 用量", in: app), before)
    openPageMenu(app)
    let returnButton = app.buttons["返回插件列表"].firstMatch
    XCTAssertTrue(returnButton.waitForExistence(timeout: 12))
    returnButton.tap()
    assertPage("插件", in: app)
  }

  func testPageMenuWebNavigationBackAndReload() throws {
    let app = XCUIApplication()
    app.launchEnvironment["MAGPIE_UI_TEST"] = "1"
    app.launchEnvironment["MAGPIE_UI_APPEARANCE"] = "dark"
    app.launch()
    let web = app.webViews.firstMatch
    let reload = app.buttons["magpie.web.refresh"].firstMatch
    XCTAssertTrue(app.wait(for: .runningForeground, timeout: 60))
    XCTAssertTrue(reload.waitForExistence(timeout: 60))
    XCTAssertTrue(web.waitForExistence(timeout: 60))
    XCTAssertTrue(reload.wait(for: \.isEnabled, toEqual: true, timeout: 90))
    assertPage("供应商", in: app)
    XCTAssertFalse(web.staticTexts["没有找到 Agent"].exists)
    XCTAssertFalse(web.staticTexts.containing(NSPredicate(format: "label CONTAINS %@", "安装其他 Agent")).firstMatch.exists)
    openPageMenu(app)
    XCTAssertFalse(app.buttons["本机 Magpie"].exists)
    XCTAssertFalse(app.buttons["magpie.web.back"].exists)
    capture(app, "Magpie-Local-Compact-Menu")
    expandMenu(app, "切换页面", "magpie.web.pages")
    XCTAssertTrue(app.buttons["供应商"].firstMatch.waitForExistence(timeout: 10))
    XCTAssertFalse(app.buttons["智能体"].exists)
    capture(app, "Magpie-Local-Providers-Menu")
    app.buttons["路由"].firstMatch.tap()
    assertPage("路由", in: app)
    try checkRoutingLinks(in: app)
  }

  private func checkRoutingLinks(in app: XCUIApplication) throws {
    let web = app.webViews.firstMatch
    let settings = web.buttons.matching(NSPredicate(format: "label BEGINSWITH %@ OR identifier == %@", "设置", "rtToSet")).firstMatch
    XCTAssertTrue(settings.waitForExistence(timeout: 15))
    settings.tap()
    assertPage("网页设置", in: app)
    capture(app, "Magpie-Web-Settings")
    openPageMenu(app)
    let back: XCUIElement = app.buttons["magpie.web.back"].firstMatch
    XCTAssertTrue(back.wait(for: \.isHittable, toEqual: true, timeout: 10))
    back.tap()
    assertPage("路由", in: app)
    let groups = web.buttons.matching(NSPredicate(format: "label BEGINSWITH %@ OR identifier == %@", "路由组", "rtToGroups")).firstMatch
    XCTAssertTrue(groups.waitForExistence(timeout: 15))
    groups.tap()
    assertPage("路由组", in: app)
    let reload: XCUIElement = app.buttons["magpie.web.refresh"].firstMatch
    let before: UUID = try loadedDocument("路由组", in: app)
    reload.tap()
    XCTAssertTrue(reload.wait(for: \.isEnabled, toEqual: true, timeout: 90))
    assertPage("路由组", in: app)
    let after: UUID = try loadedDocument("路由组", in: app, replacing: before)
    XCTAssertNotEqual(after, before, "刷新必须更换主文档标识")
    openPageMenu(app)
    expandMenu(app, "切换页面", "magpie.web.pages")
    XCTAssertTrue(app.buttons["路由组"].firstMatch.waitForExistence(timeout: 10))
    capture(app, "Magpie-Groups-Menu-After-Reload")
    app.buttons["供应商"].firstMatch.tap()
    assertPage("供应商", in: app)
  }

  private func launchProviders(_ appearance: String) -> XCUIApplication {
    let app = XCUIApplication()
    app.launchEnvironment["MAGPIE_UI_TEST"] = "1"
    app.launchEnvironment["MAGPIE_UI_APPEARANCE"] = appearance
    app.launch()
    XCTAssertTrue(app.buttons["magpie.web.refresh"].firstMatch.wait(for: \.isEnabled, toEqual: true, timeout: 90))
    XCTAssertTrue(app.webViews.firstMatch.waitForExistence(timeout: 60))
    assertPage("供应商", in: app)
    return app
  }

  private func providerButton(in web: XCUIElement) -> XCUIElement {
    web.buttons.matching(NSPredicate(format: "identifier == %@ OR label CONTAINS %@ OR label == %@", "addProvider", "添加供应商", "自定义供应商")).firstMatch
  }

  func testAddProviderScrollsWithLongList() {
    let app = XCUIApplication()
    app.launchEnvironment["MAGPIE_UI_TEST"] = "1"
    app.launchEnvironment["MAGPIE_UI_LONG_PROVIDERS"] = "1"
    app.launchEnvironment["MAGPIE_UI_APPEARANCE"] = "dark"
    app.launch()
    XCTAssertTrue(app.buttons["magpie.web.refresh"].firstMatch.wait(for: \.isEnabled, toEqual: true, timeout: 90))
    assertPage("供应商", in: app)
    let web = app.webViews.firstMatch
    let first = web.staticTexts["列表供应商 1"].firstMatch
    let last = web.staticTexts["列表供应商 48"].firstMatch
    let add: XCUIElement = web.buttons.matching(NSPredicate(format: "identifier == %@ OR label == %@ OR label == %@", "addProvider", "添加供应商", "＋ 添加供应商")).firstMatch
    let custom: XCUIElement = web.buttons["自定义供应商"].firstMatch
    let tab: XCUIElement = app.tabBars.firstMatch.buttons["工作台"]
    capture(app, "Magpie-Providers-Start")
    XCTAssertTrue(first.wait(for: \.isHittable, toEqual: true, timeout: 45))
    XCTAssertTrue(tab.isHittable)
    XCTAssertTrue(add.wait(for: \.isHittable, toEqual: true, timeout: 15))
    XCTAssertLessThanOrEqual(add.frame.maxY, first.frame.minY)
    XCTAssertLessThanOrEqual(add.frame.maxY, tab.frame.minY)
    let origin: XCUICoordinate = app.coordinate(withNormalizedOffset: .zero)
    let visible: CGRect = web.frame.intersection(app.frame)
    let start: XCUICoordinate = origin.withOffset(CGVector(dx: visible.midX, dy: visible.minY + visible.height * 0.68))
    let end: XCUICoordinate = origin.withOffset(CGVector(dx: visible.midX, dy: visible.minY + visible.height * 0.28))
    func advance() {
      start.press(forDuration: 0.02, thenDragTo: end, withVelocity: .slow, thenHoldForDuration: 0.35)
    }
    advance()
    if first.exists && first.isHittable { web.swipeUp(velocity: .slow) }
    XCTAssertFalse(first.exists && first.isHittable)
    XCTAssertFalse(last.exists && last.isHittable)
    XCTAssertFalse(add.exists && add.isHittable, "添加供应商不应悬浮在列表中间")
    capture(app, "Magpie-Providers-Mid-List")
    for _ in 0..<22 {
      if last.exists && last.isHittable && last.frame.maxY <= tab.frame.minY { break }
      if last.exists && last.isHittable { advance() }
      else { web.swipeUp() }
    }
    XCTAssertTrue(last.isHittable)
    XCTAssertLessThanOrEqual(last.frame.maxY, tab.frame.minY)
    XCTAssertFalse(add.exists && add.isHittable)
    capture(app, "Magpie-Providers-List-End")
    for _ in 0..<12 {
      web.swipeDown()
      if add.exists && add.isHittable { break }
    }
    XCTAssertTrue(add.isHittable)
    add.tap()
    XCTAssertTrue(custom.wait(for: \.isHittable, toEqual: true, timeout: 20))
    XCTAssertFalse(first.exists && first.isHittable)
    XCTAssertLessThanOrEqual(custom.frame.maxY, tab.frame.minY)
    capture(app, "Magpie-Providers-Add-Sheet")
  }

  func testProvidersViewportFullscreenAndTabRecovery() {
    let app = launchProviders("light")
    let web = app.webViews.firstMatch
    let tabs = app.tabBars.firstMatch
    let enter = app.buttons.matching(NSPredicate(format: "identifier == %@ OR label == %@", "magpie.web.enterFullscreen", "全屏浏览")).firstMatch
    let close = app.buttons["magpie.web.exitFullscreen"].firstMatch
    let addProvider: XCUIElement = providerButton(in: web)
    XCTAssertTrue(addProvider.wait(for: \.isHittable, toEqual: true, timeout: 20))
    XCTAssertTrue(tabs.waitForExistence(timeout: 10))
    XCTAssertLessThanOrEqual(addProvider.frame.maxY, tabs.buttons["工作台"].frame.minY)
    XCTAssertGreaterThanOrEqual(web.frame.maxY, tabs.buttons["工作台"].frame.midY)
    let originalHeight = web.frame.height
    capture(app, "Magpie-Providers-Tab-Spacing")
    let menu: XCUIElement = app.buttons["magpie.web.instanceMenu"].firstMatch
    let menuItem: XCUIElement = app.buttons["切换页面"].firstMatch
    for _ in 0..<2 {
      XCTAssertTrue(menu.wait(for: \.isHittable, toEqual: true, timeout: 10))
      menu.tap()
      if !enter.waitForExistence(timeout: 5), !menuItem.exists, menu.isHittable {
        capture(app, "Magpie-Providers-Menu-Closed")
        menu.tap()
      }
      XCTAssertTrue(enter.wait(for: \.isHittable, toEqual: true, timeout: 10))
      enter.tap()
      XCTAssertTrue(close.wait(for: \.isHittable, toEqual: true, timeout: 10))
      XCTAssertTrue(tabs.buttons["工作台"].firstMatch.waitForNonExistence(timeout: 10))
      XCTAssertGreaterThan(web.frame.height, originalHeight + 30)
      XCTAssertTrue(addProvider.isHittable)
      capture(app, "Magpie-Providers-Fullscreen")
      close.tap()
      XCTAssertTrue(tabs.buttons["工作台"].wait(for: \.isHittable, toEqual: true, timeout: 10))
      assertRootTabs(in: app, selected: "工作台")
      assertPage("供应商", in: app)
      XCTAssertEqual(web.frame.height, originalHeight, accuracy: 2)
    }
    capture(app, "Magpie-Providers-Tabs-Restored")
  }

  func testCompactPluginWebTabsAndReturnToProviders() {
    let app = launchProviders("dark")
    openPageMenu(app)
    let manage = app.buttons["magpie.web.plugins"].firstMatch
    XCTAssertTrue(manage.wait(for: \.isHittable, toEqual: true, timeout: 10))
    XCTAssertEqual(manage.label, "插件管理与运行")
    manage.tap()
    let mode = app.segmentedControls["magpie.plugins.mode"].firstMatch
    XCTAssertTrue(mode.waitForExistence(timeout: 10))
    assertLocalPlugins(in: app)
    let web = app.webViews.containing(.switch, identifier: "发现").firstMatch
    let installed = web.switches.matching(NSPredicate(format: "label BEGINSWITH %@", "已安装")).firstMatch
    capture(app, "Magpie-Plugin-Entry")
    XCTAssertTrue(installed.wait(for: \.isHittable, toEqual: true, timeout: 35))
    XCTAssertGreaterThan(web.frame.height, app.frame.height * 0.70)
    XCTAssertGreaterThanOrEqual(installed.frame.minY, mode.frame.maxY)
    XCTAssertLessThan(installed.frame.minY - mode.frame.maxY, 64)
    XCTAssertTrue(app.buttons["magpie.plugins.importLocal"].firstMatch.isHittable)
    capture(app, "Magpie-Plugins-Dark-Installed")
    web.switches["内置"].firstMatch.tap()
    let search = web.searchFields.matching(NSPredicate(format: "label BEGINSWITH %@", "搜索插件")).firstMatch
    XCTAssertTrue(search.waitForNonExistence(timeout: 10))
    capture(app, "Magpie-Plugins-Built-In")
    web.switches["发现"].firstMatch.tap()
    XCTAssertTrue(search.wait(for: \.isHittable, toEqual: true, timeout: 15))
    XCTAssertTrue(web.frame.contains(CGPoint(x: search.frame.midX, y: search.frame.midY)))
    capture(app, "Magpie-Plugins-Discover")
    installed.tap()
    XCTAssertTrue(search.wait(for: \.isHittable, toEqual: true, timeout: 10))
    app.tabBars.buttons["工作台"].tap()
    XCTAssertTrue(mode.waitForNonExistence(timeout: 10))
    assertPage("供应商", in: app)
    XCTAssertTrue(app.buttons["magpie.web.refresh"].firstMatch.wait(for: \.isEnabled, toEqual: true, timeout: 90))
    XCTAssertTrue(app.tabBars.buttons["工作台"].isSelected)
    capture(app, "Magpie-After-Plugin-Dismiss")
  }

  func testPluginManualKeyboardRestoresViewport() throws {
    let app: XCUIApplication = launchProviders("dark")
    app.tabBars.buttons["插件"].tap()
    let web: XCUIElement = app.webViews.firstMatch
    XCTAssertTrue(web.waitForExistence(timeout: 60))
    _ = try loadedDocument("插件", in: app)
    let discover: XCUIElement = web.switches["发现"].firstMatch
    XCTAssertTrue(discover.wait(for: \.isHittable, toEqual: true, timeout: 90))
    if !isPressed(discover) { discover.tap() }
    let id: UUID = try loadedDocument("插件", in: app)
    XCTAssertTrue(isPressed(discover), "发现页开关未处于选中状态")
    let field: XCUIElement = web.textFields.matching(NSPredicate(format: "placeholderValue CONTAINS[c] 'npm' OR label == 'Plugin' OR label == '插件' OR identifier == 'magpie-plugins-manual'")).firstMatch
    let height: CGFloat = web.frame.height
    for _ in 0..<18 {
      if field.exists && field.isHittable { break }
      web.swipeUp()
    }
    guard field.wait(for: \.isHittable, toEqual: true, timeout: 8) else { capture(app, "Magpie-Manual-Missing"); XCTFail("没找到安装输入框"); return }
    field.tap()
    let keyboard: XCUIElement = app.keyboards.firstMatch
    XCTAssertTrue(keyboard.waitForExistence(timeout: 8))
    capture(app,"Magpie-Manual-Keyboard")
    let submit: XCUIElement = keyboard.buttons.matching(NSPredicate(format:"label IN %@",["Return","return","换行","Go","前往","完成","Done"])).firstMatch
    if submit.exists && submit.isHittable { submit.tap() }
    if keyboard.exists {
      web.coordinate(withNormalizedOffset: CGVector(dx:0.015,dy:0.21)).tap()
    }
    XCTAssertTrue(keyboard.waitForNonExistence(timeout: 10))
    XCTAssertEqual(try loadedDocument("插件", in: app), id)
    XCTAssertGreaterThanOrEqual(web.frame.height, height - 4)
    XCTAssertTrue(discover.wait(for: \.isHittable, toEqual: true, timeout: 8))
    XCTAssertLessThan(discover.frame.minY-web.frame.minY, 120)
    for _ in 0..<18 {
      if field.exists && field.isHittable { break }
      web.swipeUp()
    }
    XCTAssertTrue(field.wait(for: \.isHittable, toEqual: true, timeout: 8))
    XCTAssertGreaterThan(field.frame.midY, web.frame.minY + height * 0.52)
    capture(app,"Magpie-Manual-Restored")
  }

  func testFiftyTabSwitchesKeepBothDocumentsAndPluginSearch() throws {
    let app: XCUIApplication = launchProviders("light")
    let tabs: XCUIElement = app.tabBars.firstMatch
    let home: XCUIElement = tabs.buttons["工作台"]
    let plugins: XCUIElement = tabs.buttons["插件"]
    let web: XCUIElement = app.webViews.firstMatch
    let provider: XCUIElement = providerButton(in: web)
    XCTAssertTrue(provider.wait(for: \.isHittable, toEqual: true, timeout: 20))
    let homeID: UUID = try loadedDocument("供应商", in: app)
    let providerFrame: CGRect = provider.frame
    assertNoPageDrift(web, anchor: provider, in: app)
    capture(app, "Magpie-Providers-Before-50-Switches")

    openPageMenu(app)
    let manage = app.buttons["magpie.web.plugins"].firstMatch
    XCTAssertTrue(manage.wait(for: \.isHittable, toEqual: true, timeout: 10))
    XCTAssertEqual(manage.label, "插件管理与运行")
    manage.tap()
    let pluginWeb: XCUIElement = app.webViews.containing(.switch, identifier: "发现").firstMatch
    let discover: XCUIElement = pluginWeb.switches["发现"].firstMatch
    let installed: XCUIElement = pluginWeb.switches.matching(NSPredicate(format: "label BEGINSWITH %@", "已安装")).firstMatch
    let search: XCUIElement = pluginWeb.searchFields.matching(NSPredicate(format: "label BEGINSWITH %@", "搜索插件")).firstMatch
    XCTAssertTrue(discover.wait(for: \.isHittable, toEqual: true, timeout: 35))
    assertLocalPlugins(in: app)
    let pluginID: UUID = try loadedDocument("插件", in: app)
    XCTAssertNotEqual(homeID, pluginID)
    discover.tap()
    XCTAssertTrue(search.wait(for: \.isHittable, toEqual: true, timeout: 15))
    let query: String = "7"
    search.tap()
    XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 15))
    search.typeText(query)
    let typed = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value == %@", query), object: search)
    let result: XCTWaiter.Result = XCTWaiter.wait(for: [typed], timeout: 12)
    if result != .completed { capture(app, "Magpie-Search-Input-Missing") }
    XCTAssertEqual(result, .completed)
    XCTAssertEqual(search.value as? String, query)
    if app.keyboards.firstMatch.exists {
      let submit: XCUIElement = app.keyboards.buttons.matching(NSPredicate(format: "label IN %@", ["搜索", "Search", "return", "换行", "完成"])).firstMatch
      if submit.exists { submit.tap() }
    }
    XCTAssertFalse(isPressed(installed))
    installed.tap()
    XCTAssertTrue(isPressed(installed))
    XCTAssertTrue(home.wait(for: \.isHittable, toEqual: true, timeout: 10))
    let searchFrame: CGRect = search.frame
    assertNoPageDrift(pluginWeb, anchor: search, in: app)
    capture(app, "Magpie-Plugins-Before-50-Switches")

    for pair in 1...25 {
      home.tap()
      XCTAssertEqual(try loadedDocument("供应商", in: app), homeID, "第 \(pair) 轮首页重载")
      XCTAssertTrue(home.isSelected, "第 \(pair) 轮未回到首页")
      if pair == 25 {
        assertPage("供应商", in: app)
        XCTAssertTrue(provider.isHittable)
        XCTAssertEqual(provider.frame.midX, providerFrame.midX, accuracy: 2)
        XCTAssertEqual(provider.frame.midY, providerFrame.midY, accuracy: 2)
        capture(app, "Magpie-Providers-Return-25")
      }
      plugins.tap()
      XCTAssertEqual(try loadedDocument("插件", in: app), pluginID, "第 \(pair) 轮插件重载")
      XCTAssertTrue(plugins.isSelected, "第 \(pair) 轮未进入插件")
      XCTAssertEqual(search.value as? String, query, "第 \(pair) 轮搜索内容丢失")
      XCTAssertTrue(isPressed(installed), "第 \(pair) 轮已安装页签丢失")
    }
    assertLocalPlugins(in: app)
    XCTAssertTrue(search.isHittable)
    XCTAssertEqual(search.frame.midX, searchFrame.midX, accuracy: 2)
    XCTAssertEqual(search.frame.midY, searchFrame.midY, accuracy: 2)
    capture(app, "Magpie-Plugins-After-50-Switches")
  }

  private func isPressed(_ element: XCUIElement) -> Bool {
    let value: Any? = element.value
    if let number = value as? NSNumber { return number.boolValue }
    switch value as? String {
    case "1", "true": return true
    case "0", "false": return false
    default: return element.isSelected
    }
  }

  private func assertNoPageDrift(_ web: XCUIElement, anchor: XCUIElement, in app: XCUIApplication) {
    let viewport: CGRect = web.frame
    let initial: CGRect = anchor.frame
    XCTAssertTrue(anchor.isHittable)
    XCTAssertEqual(viewport.midX, app.frame.midX, accuracy: 2)
    XCTAssertGreaterThanOrEqual(initial.minX, viewport.minX)
    XCTAssertLessThanOrEqual(initial.maxX, viewport.maxX)
    for direction in ["左", "右"] {
      if direction == "左" { web.swipeLeft() } else { web.swipeRight() }
      let current: CGRect = anchor.frame
      XCTAssertEqual(web.frame.minX, viewport.minX, accuracy: 2, "向\(direction)滑后网页偏移")
      XCTAssertEqual(current.minX, initial.minX, accuracy: 2, "向\(direction)滑后内容偏移")
      XCTAssertEqual(current.maxX, initial.maxX, accuracy: 2)
      XCTAssertTrue(anchor.isHittable)
    }
  }

  func testInlineTitlesStayVisibleOnTabChangesAndScroll() {
    let app = XCUIApplication()
    app.launchEnvironment["MAGPIE_UI_TEST"] = "1"
    app.launchEnvironment["MAGPIE_UI_APPEARANCE"] = "dark"
    app.launch()
    XCTAssertTrue(app.buttons["magpie.web.refresh"].firstMatch.wait(for: \.isEnabled, toEqual: true, timeout: 90))
    for name in ["连接", "设置"] {
      app.tabBars.buttons[name].tap()
      let bar = app.navigationBars[name].firstMatch
      let title = bar.staticTexts[name].firstMatch
      XCTAssertTrue(title.waitForExistence(timeout: 10))
      XCTAssertTrue(bar.frame.contains(CGPoint(x: title.frame.midX, y: title.frame.midY)))
      capture(app, "Magpie-\(name)-Inline")
      app.swipeUp()
      XCTAssertTrue(title.waitForExistence(timeout: 5))
      XCTAssertTrue(bar.frame.contains(CGPoint(x: title.frame.midX, y: title.frame.midY)))
    }
    let home: XCUIElement = app.tabBars.buttons["工作台"].firstMatch
    if !home.isHittable {
      app.swipeDown()
      if !home.wait(for: \.isHittable, toEqual: true, timeout: 4) {
        app.tabBars.buttons["设置"].firstMatch.tap()
      }
    }
    XCTAssertTrue(home.wait(for: \.isHittable, toEqual: true, timeout: 10))
    home.tap()
    assertPage("供应商", in: app)
  }

  func testDarkStartAndLocalUsage() {
    let app: XCUIApplication = XCUIApplication()
    app.launchEnvironment["MAGPIE_UI_TEST"] = "1"
    app.launchEnvironment["MAGPIE_UI_APPEARANCE"] = "dark"
    app.launch()
    XCTAssertTrue(app.webViews.firstMatch.waitForExistence(timeout: 60))
    let reload: XCUIElement = app.buttons["magpie.web.refresh"].firstMatch
    XCTAssertTrue(reload.waitForExistence(timeout: 20))
    XCTAssertTrue(reload.wait(for: \.isEnabled, toEqual: true, timeout: 90))
    XCTAssertTrue(app.descendants(matching: .any)["magpie.web.preparing"].firstMatch.waitForNonExistence(timeout: 10))
    let home: XCTAttachment = XCTAttachment(screenshot: app.screenshot())
    home.name = "Magpie-Dark-Home"
    home.lifetime = .keepAlways
    add(home)
    openPageMenu(app)
    let usage: XCUIElement = app.buttons["magpie.web.usageSummary"].firstMatch
    if usage.waitForExistence(timeout: 3) { usage.tap() } else { app.buttons["用量速览"].firstMatch.tap() }
    let calls: XCUIElement = app.descendants(matching: .any)["magpie.usage.calls"].firstMatch
    XCTAssertTrue(calls.waitForExistence(timeout: 35), app.debugDescription)
    let stats: XCTAttachment = XCTAttachment(screenshot: app.screenshot())
    stats.name = "Magpie-Dark-Usage"
    stats.lifetime = .keepAlways
    add(stats)
    app.buttons["magpie.usage.dismiss"].firstMatch.tap()
    XCTAssertTrue(reload.waitForExistence(timeout: 10))
    XCUIDevice.shared.press(.home)
    XCTAssertTrue(app.wait(for: .runningBackground, timeout: 8) || app.state == .runningBackgroundSuspended)
    app.activate()
    XCTAssertTrue(app.webViews.firstMatch.waitForExistence(timeout: 30))
    XCTAssertTrue(reload.wait(for: \.isEnabled, toEqual: true, timeout: 45))
  }

  func testLocalCoreStartsAndRealWebUIResponds() throws {
    let app: XCUIApplication = XCUIApplication()
    app.launchEnvironment["MAGPIE_UI_TEST"] = "1"
    app.launchEnvironment["MAGPIE_UI_APPEARANCE"] = "light"
    app.launch()
    assertRootTabs(in: app, selected: "工作台")
    XCTAssertTrue(app.tabBars.buttons["插件"].isHittable)
    let web: XCUIElement = app.webViews.firstMatch
    XCTAssertTrue(web.waitForExistence(timeout: 20))
    let reload: XCUIElement = app.buttons["magpie.web.refresh"].firstMatch
    XCTAssertTrue(reload.waitForExistence(timeout: 10))
    let pageReady: XCTNSPredicateExpectation = XCTNSPredicateExpectation(predicate: NSPredicate(format: "isEnabled == true"), object: reload)
    XCTAssertEqual(XCTWaiter.wait(for: [pageReady], timeout: 90), .completed)
    XCTAssertEqual(app.staticTexts["magpie.web.serviceStatus"].label, "本地服务运行中")
    XCTAssertTrue(app.staticTexts["magpie.web.pageStatus"].waitForExistence(timeout: 10))
    let screenshot: XCTAttachment = XCTAttachment(screenshot: app.screenshot())
    screenshot.name = "Magpie 本地核心、状态卡与原版 Web 界面"
    screenshot.lifetime = .keepAlways
    add(screenshot)
    openPageMenu(app)
    expandMenu(app, "更多操作", "magpie.web.more")
    capture(app, "Magpie-Menu-More")
    let browser: XCUIElement = app.buttons["magpie.web.browser"].firstMatch
    if browser.waitForExistence(timeout: 2) { browser.tap() } else { app.buttons["内置浏览器"].tap() }
    let address: XCUIElement = app.textFields["magpie.browser.address"]
    XCTAssertTrue(address.waitForExistence(timeout: 12))
    XCTAssertTrue(app.buttons["magpie.browser.openInSystem"].exists)
    app.buttons["magpie.browser.openInApp"].tap()
    XCTAssertTrue(app.staticTexts["magpie.browser.validation"].waitForExistence(timeout: 5))
    app.navigationBars["浏览网页"].buttons["完成"].tap()
    XCTAssertTrue(app.buttons["magpie.web.instanceMenu"].waitForExistence(timeout: 10))
    let homeID: UUID = try loadedDocument("供应商", in: app)
    app.tabBars.buttons["插件"].tap()
    let pluginMode: XCUIElement = app.segmentedControls["magpie.plugins.mode"]
    XCTAssertTrue(pluginMode.waitForExistence(timeout: 10), app.debugDescription)
    assertLocalPlugins(in: app)
    let localPluginImport: XCUIElement = app.buttons["magpie.plugins.importLocal"]
    XCTAssertTrue(localPluginImport.waitForExistence(timeout: 15), app.debugDescription)
    XCTAssertTrue(localPluginImport.isEnabled)
    XCTAssertFalse(app.staticTexts.containing(NSPredicate(format: "label CONTAINS %@", "完整 Bun")).firstMatch.exists)
    let help = app.buttons["magpie.plugins.help"].firstMatch
    XCTAssertTrue(help.wait(for: \.isHittable, toEqual: true, timeout: 10))
    XCTAssertLessThan(abs(pluginMode.frame.midY - localPluginImport.frame.midY), 12)
    XCTAssertLessThan(abs(help.frame.midY - pluginMode.frame.midY), 12)
    help.tap()
    let closeHelp = app.buttons["magpie.plugins.help.dismiss"].firstMatch
    XCTAssertTrue(closeHelp.waitForExistence(timeout: 10))
    XCTAssertTrue(app.staticTexts.containing(NSPredicate(format: "label CONTAINS %@", "Bun 请求钩子")).firstMatch.exists)
    XCTAssertTrue(app.staticTexts.containing(NSPredicate(format: "label CONTAINS %@", "完整 Bun")).firstMatch.exists)
    XCTAssertTrue(app.staticTexts.containing(NSPredicate(format: "label CONTAINS %@", ".bundle.js")).firstMatch.exists)
    XCTAssertTrue(app.staticTexts["magpie.plugins.localStatus"].firstMatch.exists)
    capture(app, "Magpie-Plugin-Import-Guide")
    closeHelp.tap()
    XCTAssertTrue(help.wait(for: \.isHittable, toEqual: true, timeout: 10))
    XCTAssertTrue(app.webViews.switches["发现"].firstMatch.waitForExistence(timeout: 25))
    capture(app, "Magpie-Local-Plugins")
    pluginMode.buttons["远程实例"].tap()
    XCTAssertTrue(app.staticTexts["没有已保存的远程实例"].waitForExistence(timeout: 10))
    XCTAssertTrue(pluginMode.buttons["远程实例"].isSelected)
    XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "插件管理与执行由远程实例负责")).firstMatch.exists)
    XCTAssertFalse(localPluginImport.exists)
    capture(app, "Magpie-Plugin-Remote-Empty")
    app.tabBars.buttons["工作台"].tap()
    assertPage("供应商", in: app)
    XCTAssertEqual(try loadedDocument("供应商", in: app), homeID)
    XCTAssertEqual(app.staticTexts["magpie.web.serviceStatus"].label, "本地服务运行中")
    app.tabBars.buttons["插件"].tap()
    XCTAssertTrue(app.staticTexts["没有已保存的远程实例"].waitForExistence(timeout: 10))
    XCTAssertTrue(pluginMode.buttons["远程实例"].isSelected)
    XCTAssertFalse(localPluginImport.exists)
    pluginMode.buttons["本机"].tap()
    XCTAssertTrue(localPluginImport.waitForExistence(timeout: 10))
    assertLocalPlugins(in: app)
    app.tabBars.buttons["工作台"].tap()
    assertPage("供应商", in: app)
    app.tabBars.buttons["连接"].tap()
    XCTAssertTrue(app.navigationBars["连接"].waitForExistence(timeout: 10))
    app.tabBars.buttons["设置"].tap()
    XCTAssertTrue(app.navigationBars["设置"].waitForExistence(timeout: 10))
    let status: XCUIElement = app.descendants(matching: .any)["magpie.status"]
    XCTAssertTrue(status.waitForExistence(timeout: 10))
    XCTAssertEqual(status.value as? String, "本地服务运行中")
    let backgroundGrace: XCUIElement = app.switches["magpie.settings.backgroundGrace"]
    XCTAssertTrue(backgroundGrace.waitForExistence(timeout: 10))
    XCTAssertTrue(app.switches["magpie.settings.keepAwake"].firstMatch.waitForExistence(timeout: 5))
    if #available(iOS 26.0, *) {
      let automaticGateway: XCUIElement = app.switches["magpie.settings.autoGatewayContinuation"].firstMatch
      XCTAssertTrue(automaticGateway.waitForExistence(timeout: 5))
      XCTAssertFalse(automaticGateway.isEnabled)
      XCTAssertTrue(app.staticTexts["magpie.settings.continueStatus"].exists)
    }
    let localAddress: XCUIElement = app.buttons["magpie.settings.localGateway.address"]
    XCTAssertTrue(localAddress.waitForExistence(timeout: 10))
    XCTAssertTrue(localAddress.label.hasPrefix("http://127.0.0.1:"))
    XCTAssertTrue(localAddress.label.hasSuffix("/v1"))
    XCTAssertFalse(app.staticTexts["magpie.settings.localGateway.apiKey"].exists)
    let lanToggle: XCUIElement = app.switches["magpie.settings.localGateway.enabled"].firstMatch
    if !lanToggle.exists { app.swipeUp() }
    XCTAssertTrue(lanToggle.waitForExistence(timeout: 5))
    XCTAssertFalse(lanToggle.isEnabled)
    XCTAssertTrue(app.buttons["magpie.settings.localGateway.rotateKey"].exists)
    let shareToggle: XCUIElement = app.switches["magpie.webShare.enabled"].firstMatch
    for _ in 0..<3 where !shareToggle.exists { app.swipeUp() }
    XCTAssertTrue(shareToggle.waitForExistence(timeout: 5))
    XCTAssertFalse(shareToggle.isEnabled)
    XCTAssertFalse(app.staticTexts["magpie.webShare.key"].exists)
    let settingsScreenshot: XCTAttachment = XCTAttachment(screenshot: app.screenshot())
    settingsScreenshot.name = "Magpie 手机版后台与局域网设置"
    settingsScreenshot.lifetime = .keepAlways
    add(settingsScreenshot)
  }

  func testMobileLibraryExposesAllFifteenSections() {
    let app = XCUIApplication()
    app.launchEnvironment["MAGPIE_UI_TEST"] = "1"
    app.launchEnvironment["MAGPIE_UI_APPEARANCE"] = "dark"
    app.launch()
    let web = app.webViews.firstMatch
    let reload = app.buttons["magpie.web.refresh"].firstMatch
    XCTAssertTrue(app.wait(for: .runningForeground, timeout: 60))
    let instance: XCUIElement = app.buttons["magpie.web.instanceMenu"].firstMatch
    XCTAssertTrue(instance.wait(for: \.isHittable, toEqual: true, timeout: 90))
    XCTAssertTrue(reload.wait(for: \.isEnabled, toEqual: true, timeout: 90))
    XCTAssertTrue(web.waitForExistence(timeout: 60))
    openPageMenu(app)
    expandMenu(app, "切换页面", "magpie.web.pages")
    let library: XCUIElement = app.buttons.matching(NSPredicate(format: "identifier == %@ OR label == %@", "magpie.web.library", "资源库")).firstMatch
    XCTAssertTrue(library.waitForExistence(timeout: 10))
    library.tap()
    assertPage("资源库", in: app)
    let menu: XCUIElement = web.descendants(matching: .any).matching(NSPredicate(format: "label BEGINSWITH %@ OR label BEGINSWITH %@", "资源库:", "Library:")).firstMatch
    XCTAssertTrue(menu.waitForExistence(timeout: 20))
    menu.tap()
    let sections: [String] = ["指令", "记忆", "MCP 服务", "技能", "钩子", "环境变量", "子智能体", "斜杠命令", "规则", "Claude 插件", "RTK", "billion-context", "context-mode", "Pi 包", "omp 插件"]
    for section: String in sections {
      let item: XCUIElement = web.descendants(matching: .any).matching(NSPredicate(format: "label BEGINSWITH %@", section)).firstMatch
      XCTAssertTrue(item.waitForExistence(timeout: 10), "缺少资源库分区：\(section)")
    }
    capture(app, "Magpie-Mobile-Library-15-Sections")
    let environment: XCUIElement = web.menuItems.matching(NSPredicate(format: "label BEGINSWITH %@", "环境变量")).firstMatch
    let notice: XCUIElement = web.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "仅可复制或导出变量名")).firstMatch
    XCTAssertTrue(environment.wait(for: \.isHittable, toEqual: true, timeout: 10))
    for attempt: Int in 0..<3 {
      if notice.exists || !environment.exists { break }
      if attempt == 0 {
        environment.tap()
      } else {
        let box: CGRect = environment.frame.intersection(app.frame)
        XCTAssertFalse(box.isEmpty)
        app.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: box.midX, dy: box.midY)).tap()
      }
      if environment.waitForNonExistence(timeout: 3) { break }
    }
    XCTAssertTrue(notice.waitForExistence(timeout: 15))
    capture(app, "Magpie-Mobile-Library-Environment")
  }
}

extension NativeSmokeTests {
  func testWorkbenchUsageBreakdown() {
    let app = launchWorkbench()
    let dashboardEntry = openWorkbenchPage("usage", in: app)
    let prefix = "magpie.native.usage.breakdown."
    let usage = app.navigationBars["用量"]
    XCTAssertTrue(usage.waitForExistence(timeout: 15))
    let scroll = app.scrollViews["magpie.native.page.usage"].firstMatch
    let title = app.staticTexts["magpie.native.usage.period-title"].firstMatch
    XCTAssertTrue(title.waitForExistence(timeout: 35))
    XCTAssertEqual(title.label, "近 30 日")
    func reveal(_ element: XCUIElement, in view: XCUIElement, line: UInt = #line) {
      for _ in 0..<4 {
        if element.wait(for: \.isHittable, toEqual: true, timeout: 2) { return }
        view.swipeUp(velocity: .slow)
      }
      XCTAssertTrue(element.wait(for: \.isHittable, toEqual: true, timeout: 8), line: line)
    }
    let entry = app.buttons[prefix + "open"].firstMatch
    reveal(entry, in: scroll)
    entry.tap()
    XCTAssertTrue(app.navigationBars["分时明细"].waitForExistence(timeout: 12))
    let scope = app.staticTexts[prefix + "scope"].firstMatch
    XCTAssertTrue(scope.wait(for: \.label, toEqual: "近 30 日 · 每日 · 30 个时段", timeout: 10))
    let list = app.scrollViews[prefix + "list"].firstMatch
    let row = app.buttons[prefix + "row.0"].firstMatch
    reveal(row, in: list)
    XCTAssertTrue(row.label.contains("调用 0 · 错误 0，Token 0"))
    row.tap()
    let detail = app.staticTexts[prefix + "details.0"].firstMatch
    reveal(detail, in: list)
    XCTAssertTrue(detail.label.contains("缓存写入 0"))
    let filter = app.switches[prefix + "errors"].firstMatch
    for _ in 0..<4 {
      if filter.isHittable { break }
      list.swipeDown(velocity: .slow)
    }
    XCTAssertTrue(filter.wait(for: \.isHittable, toEqual: true, timeout: 10))
    let toggleX = 1 - min(0.5, 22 / max(1, filter.frame.width))
    filter.coordinate(withNormalizedOffset: CGVector(dx: toggleX, dy: 0.5)).tap()
    let empty = app.staticTexts[prefix + "empty"].firstMatch
    reveal(empty, in: list)
    XCTAssertEqual(empty.label, "当前周期没有发生错误的时段")
    XCTAssertTrue(row.waitForNonExistence(timeout: 8))
    let clear = app.buttons[prefix + "clear"].firstMatch
    reveal(clear, in: list)
    clear.tap()
    XCTAssertTrue(empty.waitForNonExistence(timeout: 8))
    reveal(row, in: list)
    let done = app.buttons[prefix + "done"].firstMatch
    XCTAssertTrue(done.wait(for: \.isHittable, toEqual: true, timeout: 8))
    done.tap()
    XCTAssertTrue(app.navigationBars["分时明细"].waitForNonExistence(timeout: 10))
    XCTAssertTrue(usage.waitForExistence(timeout: 10))
    XCTAssertTrue(entry.wait(for: \.isHittable, toEqual: true, timeout: 10))
    XCTAssertTrue(app.buttons["magpie.native.usage.legacy"].waitForExistence(timeout: 10))
    let edge = app.coordinate(withNormalizedOffset: CGVector(dx: 0.01, dy: 0.5))
    edge.press(forDuration: 0.05, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.76, dy: 0.5)))
    XCTAssertTrue(dashboardEntry.wait(for: \.isHittable, toEqual: true, timeout: 12))
  }
}

extension NativeSmokeTests {
  func testUsageSpeedBoardComparesOnlyTheSelectedModel() {
    let app = XCUIApplication()
    app.launchEnvironment["MAGPIE_UI_TEST"] = "1"
    app.launchEnvironment["MAGPIE_UI_FORCE_DASHBOARD"] = "1"
    app.launchEnvironment["MAGPIE_UI_SPEED_BOARD_FIXTURE"] = "1"
    app.launch()
    let open = app.buttons["magpie.test.speed-board"].firstMatch
    XCTAssertTrue(open.wait(for: \.isHittable, toEqual: true, timeout: 20))
    open.tap()
    let p = "magpie.native.speed."
    let all = app.descendants(matching: .any)
    let mode = app.segmentedControls[p + "mode"].firstMatch
    let direction = app.buttons[p + "direction"].firstMatch
    let compare = app.buttons[p + "compare.1"].firstMatch
    XCTAssertTrue(compare.wait(for: \.isHittable, toEqual: true, timeout: 12))
    XCTAssertTrue(mode.buttons["按模型"].isSelected)
    compare.tap()
    let reset = app.buttons[p + "reset"].firstMatch
    XCTAssertTrue(reset.wait(for: \.isHittable, toEqual: true, timeout: 8))
    XCTAssertTrue(mode.buttons["按供应商"].isSelected)
    XCTAssertTrue(all[p + "entry.1001"].firstMatch.waitForExistence(timeout: 8))
    XCTAssertFalse(all[p + "entry.2001"].firstMatch.exists)
    direction.tap()
    XCTAssertTrue(direction.wait(for: \.label, toEqual: "升序", timeout: 8))
    XCTAssertTrue(all[p + "entry.1002"].firstMatch.waitForExistence(timeout: 8))
    reset.tap()
    XCTAssertTrue(reset.waitForNonExistence(timeout: 8))
    mode.buttons["按模型"].tap()
    XCTAssertTrue(mode.buttons["按模型"].wait(for: \.isSelected, toEqual: true, timeout: 8))
    XCTAssertTrue(all[p + "entry.2000"].firstMatch.waitForExistence(timeout: 8))
    app.navigationBars["模型测速榜"].buttons.firstMatch.tap()
    XCTAssertTrue(open.wait(for: \.isHittable, toEqual: true, timeout: 10))
  }

  func testUsageRankingTimingFixtureUsesEachDimensionsSamples() {
    let app = XCUIApplication()
    app.launchEnvironment["MAGPIE_UI_TEST"] = "1"
    app.launchEnvironment["MAGPIE_UI_FORCE_DASHBOARD"] = "1"
    app.launchEnvironment["MAGPIE_UI_RANK_TIMING_FIXTURE"] = "1"
    app.launch()
    let open = app.buttons["magpie.test.usage-ranking"].firstMatch
    XCTAssertTrue(open.wait(for: \.isHittable, toEqual: true, timeout: 20))
    open.tap()
    let p = "magpie.native.usage.ranking."
    let row = app.buttons[p + "row.0"].firstMatch
    let ttft = app.descendants(matching: .any)[p + "ttft.0"].firstMatch
    let speed = app.descendants(matching: .any)[p + "speed.0"].firstMatch
    let floor = app.descendants(matching: .any)[p + "floor.0"].firstMatch
    XCTAssertTrue(row.wait(for: \.isHittable, toEqual: true, timeout: 12))
    XCTAssertFalse(ttft.exists)
    row.tap()
    XCTAssertTrue(floor.waitForExistence(timeout: 8))
    XCTAssertTrue(ttft.label.contains("251 ms"))
    XCTAssertTrue(speed.label.contains("125 tok/s"))
    XCTAssertTrue(floor.label.contains("≥25 tok/s"))
    let model = app.segmentedControls[p + "dimension"].buttons["模型"]
    model.tap()
    XCTAssertTrue(model.wait(for: \.isSelected, toEqual: true, timeout: 8))
    XCTAssertTrue(speed.waitForNonExistence(timeout: 8))
    XCTAssertTrue(row.wait(for: \.isHittable, toEqual: true, timeout: 8))
    row.tap()
    XCTAssertTrue(speed.waitForExistence(timeout: 8))
    XCTAssertTrue(ttft.label.contains("200 ms"))
    XCTAssertTrue(speed.label.contains("85 tok/s"))
    XCTAssertTrue(speed.label.contains("中位数"))
    XCTAssertFalse(floor.exists)
    app.buttons[p + "done"].firstMatch.tap()
    XCTAssertTrue(open.wait(for: \.isHittable, toEqual: true, timeout: 10))
  }

  func testWorkbenchUsageRanking() {
    let app = launchWorkbench()
    _ = openWorkbenchPage("usage", in: app)
    let p = "magpie.native.usage.ranking."
    let title = app.staticTexts["magpie.native.usage.period-title"].firstMatch
    XCTAssertTrue(title.wait(for: \.label, toEqual: "近 30 日", timeout: 35))
    let open = app.buttons[p + "open"].firstMatch
    let page = app.scrollViews["magpie.native.page.usage"].firstMatch
    for _ in 0..<4 {
      if open.isHittable { break }
      page.swipeUp(velocity: .slow)
    }
    XCTAssertTrue(open.wait(for: \.isHittable, toEqual: true, timeout: 8))
    open.tap()
    let bar = app.navigationBars["用量排行"]
    XCTAssertTrue(bar.waitForExistence(timeout: 12))
    let dim = app.segmentedControls[p + "dimension"].firstMatch
    let sort = app.segmentedControls[p + "sort"].firstMatch
    let empty = app.descendants(matching: .any)[p + "empty"].firstMatch
    XCTAssertTrue(empty.waitForExistence(timeout: 10))
    XCTAssertTrue(dim.buttons["供应商"].isSelected)
    XCTAssertTrue(sort.buttons["Token 用量"].isSelected)
    dim.buttons["模型"].tap()
    XCTAssertTrue(dim.buttons["模型"].wait(for: \.isSelected, toEqual: true, timeout: 8))
    sort.buttons["调用次数"].tap()
    XCTAssertTrue(sort.buttons["调用次数"].wait(for: \.isSelected, toEqual: true, timeout: 8))
    XCTAssertTrue(empty.waitForExistence(timeout: 8))
    for kind in ["ttft", "speed", "floor"] {
      XCTAssertFalse(app.descendants(matching: .any)[p + kind + ".0"].exists)
    }
    app.buttons[p + "done"].firstMatch.tap()
    XCTAssertTrue(bar.waitForNonExistence(timeout: 10))
    XCTAssertTrue(app.navigationBars["用量"].waitForExistence(timeout: 10))
    XCTAssertTrue(open.wait(for: \.isHittable, toEqual: true, timeout: 10))
  }
}

extension NativeSmokeTests {
  func testWorkbenchUsageRecapOnDemandAndReturn() {
    let app = launchWorkbench()
    _ = openWorkbenchPage("usage", in: app)
    let title = app.staticTexts["magpie.native.usage.period-title"].firstMatch
    XCTAssertTrue(title.wait(for: \.label, toEqual: "近 30 日", timeout: 35))
    let prefix = "magpie.native.usage.recap."
    let open = app.buttons[prefix + "open"].firstMatch
    let list = app.scrollViews["magpie.native.page.usage"].firstMatch
    for _ in 0..<4 where !open.isHittable { list.swipeUp(velocity: .slow) }
    XCTAssertTrue(open.wait(for: \.isHittable, toEqual: true, timeout: 10))
    let heading = app.navigationBars["年度用量回顾"].firstMatch
    XCTAssertFalse(heading.exists)
    open.tap()
    XCTAssertTrue(heading.waitForExistence(timeout: 12))
    let empty = app.staticTexts[prefix + "empty"].firstMatch
    XCTAssertTrue(empty.waitForExistence(timeout: 55))
    XCTAssertTrue(empty.label.hasSuffix("年暂无调用记录"))
    XCTAssertFalse(app.buttons[prefix + "retry"].exists)
    XCTAssertFalse(app.descendants(matching: .any)[prefix + "peak"].exists)
    XCTAssertFalse(app.buttons[prefix + "requests"].exists)
    XCTAssertFalse(app.navigationBars["逐请求明细"].exists)
    app.buttons[prefix + "done"].firstMatch.tap()
    XCTAssertTrue(heading.waitForNonExistence(timeout: 10))
    XCTAssertTrue(open.wait(for: \.isHittable, toEqual: true, timeout: 10))
    XCTAssertEqual(title.label, "近 30 日")
  }

  func testWorkbenchUsageHeatmapOnDemandAndReturn() {
    let app = launchWorkbench()
    _ = openWorkbenchPage("usage", in: app)
    let title = app.staticTexts["magpie.native.usage.period-title"].firstMatch
    XCTAssertTrue(title.wait(for: \.label, toEqual: "近 30 日", timeout: 35))
    let prefix = "magpie.native.usage.heatmap."
    let open = app.buttons[prefix + "open"].firstMatch
    let list = app.scrollViews["magpie.native.page.usage"].firstMatch
    for _ in 0..<4 where !open.isHittable { list.swipeUp(velocity: .slow) }
    XCTAssertTrue(open.wait(for: \.isHittable, toEqual: true, timeout: 10))
    XCTAssertFalse(app.navigationBars["用量热力图"].exists)
    open.tap()
    XCTAssertTrue(app.navigationBars["用量热力图"].waitForExistence(timeout: 10))
    let picker = app.segmentedControls[prefix + "metric"].firstMatch
    XCTAssertTrue(picker.waitForExistence(timeout: 35))
    let calls = picker.buttons["调用"].firstMatch
    XCTAssertTrue(calls.wait(for: \.isHittable, toEqual: true, timeout: 10))
    calls.tap()
    XCTAssertTrue(calls.wait(for: \.isSelected, toEqual: true, timeout: 5))
    let detail = app.staticTexts[prefix + "date"].firstMatch
    XCTAssertTrue(detail.waitForExistence(timeout: 5))
    let latest = detail.label
    app.buttons[prefix + "previous"].firstMatch.tap()
    let selected = detail.label
    XCTAssertNotEqual(selected, latest)
    let requests = app.buttons[prefix + "requests"].firstMatch
    XCTAssertTrue(requests.wait(for: \.isHittable, toEqual: true, timeout: 10))
    requests.tap()
    let scope = app.staticTexts["magpie.native.usage.requests.scope"].firstMatch
    XCTAssertTrue(scope.wait(for: \.label, toEqual: "上游请求账本 · " + String(selected.prefix(10)), timeout: 15))
    let empty = app.staticTexts["magpie.native.usage.requests.empty"].firstMatch
    XCTAssertTrue(empty.wait(for: \.label, toEqual: "当日暂无请求记录", timeout: 35))
    app.buttons["magpie.native.usage.requests.done"].firstMatch.tap()
    XCTAssertTrue(requests.wait(for: \.isHittable, toEqual: true, timeout: 10))
    XCTAssertEqual(detail.label, selected)
    XCTAssertTrue(calls.isSelected)
    app.buttons[prefix + "latest"].firstMatch.tap()
    XCTAssertTrue(detail.wait(for: \.label, toEqual: latest, timeout: 5))
    capture(app, "Magpie-Native-Usage-Heatmap")
    app.buttons[prefix + "done"].firstMatch.tap()
    XCTAssertTrue(open.wait(for: \.isHittable, toEqual: true, timeout: 10))
    XCTAssertEqual(title.label, "近 30 日")
  }

  func testWorkbenchUsageRequestsOnDemandEmptySnapshotAndReturn() {
    let app = launchWorkbench()
    let dashboardEntry = openWorkbenchPage("usage", in: app)
    let title = app.staticTexts["magpie.native.usage.period-title"].firstMatch
    XCTAssertTrue(title.wait(for: \.label, toEqual: "近 30 日", timeout: 35))
    let list = app.scrollViews["magpie.native.page.usage"].firstMatch
    let open = app.buttons["magpie.native.usage.requests.open"].firstMatch
    for _ in 0..<5 {
      if open.isHittable { break }
      list.swipeUp(velocity: .slow)
    }
    XCTAssertTrue(open.wait(for: \.isHittable, toEqual: true, timeout: 8))
    XCTAssertFalse(app.navigationBars["逐请求明细"].exists)
    open.tap()

    let heading = app.navigationBars["逐请求明细"]
    XCTAssertTrue(heading.waitForExistence(timeout: 12))
    let scope = app.staticTexts["magpie.native.usage.requests.scope"].firstMatch
    XCTAssertTrue(scope.wait(for: \.label, toEqual: "上游请求账本 · 近 30 日", timeout: 20))
    let empty = app.staticTexts["magpie.native.usage.requests.empty"].firstMatch
    XCTAssertTrue(empty.waitForExistence(timeout: 35))
    XCTAssertEqual(empty.label, "此周期暂无请求记录")
    let loaded = app.staticTexts["magpie.native.usage.requests.loaded-count"].firstMatch
    XCTAssertTrue(loaded.waitForExistence(timeout: 10))
    XCTAssertEqual(loaded.label, "已加载 0 / 0 条")
    let volume = app.descendants(matching: .any)["magpie.native.usage.requests.volume"].firstMatch
    XCTAssertFalse(volume.exists)
    XCTAssertFalse(app.buttons["magpie.native.speed.open"].exists)
    let traffic = app.switches["magpie.native.usage.traffic.enabled"].firstMatch
    let reading = app.staticTexts["magpie.native.usage.traffic.reading"].firstMatch
    XCTAssertTrue(traffic.wait(for: \.isHittable, toEqual: true, timeout: 10))
    XCTAssertFalse(reading.exists)
    // A labeled SwiftUI Toggle can cover the whole row. Tap the switch, not the label.
    func tapTrafficSwitch() {
      let x = 1 - min(0.5, 22 / max(1, traffic.frame.width))
      traffic.coordinate(withNormalizedOffset: CGVector(dx: x, dy: 0.5)).tap()
    }
    XCTAssertEqual(traffic.value as? String, "0")
    tapTrafficSwitch()
    XCTAssertTrue(reading.waitForExistence(timeout: 12))
    XCTAssertEqual(traffic.value as? String, "1")
    tapTrafficSwitch()
    XCTAssertTrue(reading.waitForNonExistence(timeout: 10))
    XCTAssertEqual(traffic.value as? String, "0")
    XCTAssertEqual(loaded.label, "已加载 0 / 0 条")
    let status = app.segmentedControls["magpie.native.usage.requests.status"].firstMatch
    XCTAssertTrue(status.waitForExistence(timeout: 8))
    XCTAssertTrue(status.buttons["全部"].isSelected)
    for (label, expected) in [("有过失败", "所选时段没有失败尝试"), ("重试成功", "所选时段没有重试成功的请求"), ("全部", "此周期暂无请求记录")] {
      let choice = status.buttons[label].firstMatch
      XCTAssertTrue(choice.wait(for: \.isHittable, toEqual: true, timeout: 10))
      choice.tap()
      XCTAssertTrue(choice.wait(for: \.isSelected, toEqual: true, timeout: 8))
      XCTAssertTrue(empty.wait(for: \.label, toEqual: expected, timeout: 35))
      XCTAssertEqual(loaded.label, "已加载 0 / 0 条")
      XCTAssertFalse(volume.exists)
    }
    let filter = app.switches["magpie.native.usage.requests.errors"].firstMatch
    XCTAssertTrue(filter.waitForExistence(timeout: 8))
    XCTAssertFalse(filter.isEnabled)
    XCTAssertFalse(app.buttons["magpie.native.usage.requests.more"].exists)
    XCTAssertFalse(app.buttons["magpie.native.usage.requests.retry"].exists)
    XCTAssertFalse(app.descendants(matching: .any)["magpie.native.page.error"].exists)

    let done = app.buttons["magpie.native.usage.requests.done"].firstMatch
    XCTAssertTrue(done.wait(for: \.isHittable, toEqual: true, timeout: 8))
    done.tap()
    XCTAssertTrue(heading.waitForNonExistence(timeout: 10))
    XCTAssertTrue(app.navigationBars["用量"].waitForExistence(timeout: 10))
    XCTAssertTrue(open.wait(for: \.isHittable, toEqual: true, timeout: 10))
    XCTAssertTrue(app.buttons["magpie.native.usage.legacy"].waitForExistence(timeout: 10))
    let edge = app.coordinate(withNormalizedOffset: CGVector(dx: 0.01, dy: 0.5))
    edge.press(forDuration: 0.05, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.76, dy: 0.5)))
    XCTAssertTrue(dashboardEntry.wait(for: \.isHittable, toEqual: true, timeout: 12))
  }
}
