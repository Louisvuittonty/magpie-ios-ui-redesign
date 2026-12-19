import SwiftUI
import UIKit
import WebKit
import XCTest
@testable import Magpie

final class NativeAppearanceTests: XCTestCase {
  @MainActor
  func testProviderHeaderMovesWithRows() async throws {
    let web: WKWebView = WKWebView(frame: CGRect(x: 0, y: 0, width: 390, height: 780))
    let page: String = """
    <meta name="viewport" content="width=device-width,initial-scale=1">
    <style>body{margin:0}main{height:620px;overflow:auto}#pvHead{position:sticky;top:0}.row{height:86px}</style>
    <body class="web window"><main id="view-providers" class="view"><div id="pvHead" class="pv-head"><button id="addProvider">添加供应商</button><input class="pv-q"></div>
    \(String(repeating: "<div class='row provider'>供应商</div>", count: 48))</main></body>
    """
    try await web.loadLayoutFixture(page, verifying: "document.querySelectorAll('.row').length === 48")
    _ = try await web.evaluateJavaScript(NativePageControls.shellScript)
    let check: String = """
    (() => {
      const view = document.querySelector('main'), add = document.querySelector('#addProvider'), first = document.querySelector('.row')
      const y = el => el.getBoundingClientRect().top
      const buttonY = y(add), rowY = y(first)
      if (add.getBoundingClientRect().bottom > rowY) return false
      for (const offset of [52, 420, 0]) {
        view.scrollTop = offset
        const delta = rowY - y(first)
        if (Math.abs(delta - offset) > 1 || Math.abs(buttonY - y(add) - delta) > 2) return false
      }
      return true
    })()
    """
    let matched: Any? = try await web.evaluateJavaScript(check)
    XCTAssertEqual(matched as? Bool, true)
  }

  @MainActor
  func testPluginPageCatalogValidatesNativeTargetsAndShellInsets() {
    let controls: NativePageControls = NativePageControls()
    controls.updatePluginPages(#"[{"key":"plugin-fingerprint","title":"Fingerprint"},{"key":"plugin-fingerprint","title":"Duplicate"},{"key":"../settings","title":"Invalid"},{"key":"providers","title":"Reserved"},{"key":"plugin-qoder","title":"Qoder"}]"#)
    XCTAssertEqual(controls.pluginPages.map(\.key), ["plugin-fingerprint", "plugin-qoder"])
    XCTAssertTrue(controls.containsPluginPage("plugin-fingerprint"))
    XCTAssertFalse(controls.containsPluginPage("../settings"))
    controls.reset()
    XCTAssertTrue(controls.pluginPages.isEmpty)
  }

  @MainActor
  func testCatalogFailurePreservesLabelsButNeverGrantsAccess() {
    let controls = NativePageControls()
    let valid = #"{"incomplete":false,"items":[{"key":"plugin-one","title":"示例"}]}"#
    controls.receiveCatalog(valid)
    XCTAssertTrue(controls.containsPluginPage("plugin-one"))
    controls.receiveCatalog(#"{"unavailable":true}"#)
    XCTAssertEqual(controls.catalogStatus, .unavailable)
    XCTAssertEqual(controls.pluginPages.first?.title, "示例")
    XCTAssertFalse(controls.containsPluginPage("plugin-one"))
    controls.receiveCatalog(#"{"incomplete":true,"items":[{"key":"plugin-two","title":"本地"}]}"#)
    XCTAssertEqual(controls.catalogStatus, .incomplete)
    XCTAssertTrue(controls.containsPluginPage("plugin-two"))
    XCTAssertFalse(controls.containsPluginPage("plugin-one"))
    controls.receiveCatalog(valid)
    XCTAssertTrue(controls.containsPluginPage("plugin-one"))
    controls.receiveCatalog(#"{"incomplete":false,"items":[]}"#)
    XCTAssertTrue(controls.pluginPages.isEmpty)
    XCTAssertEqual(controls.catalogStatus, .ready)
  }

  @MainActor
  func testModelSheetAndInstallRowInsideWebKit() async throws {
    let web: WKWebView = WKWebView(frame: CGRect(x: 0, y: 0, width: 390, height: 780))
    let html: String = """
    <meta name="viewport" content="width=device-width,initial-scale=1">
    <style>
    *{box-sizing:border-box} body{margin:0}main{height:620px;overflow:auto}.pm-manual{position:sticky;bottom:0;height:44px}
    .msheet{position:fixed;inset:0;display:flex;--msheet-pad:10px;padding:10px}.mnames{max-height:100%;overflow:auto}
    </style><body class="web window"><nav id="nav"><button data-plugin-page data-view="plugin-fixture" onclick="document.title='opened'">Fixture</button></nav>
    <main class="view" id="view-plugins"><div style="height:700px"></div><form class="pm-manual"><input></form><div style="height:200px"></div></main>
    <div id="modal"><div class="msheet"><div class="mnames"><div style="height:1200px"></div><button id="last">保存</button></div></div></div>
    """
    try await web.loadLayoutFixture(html, verifying: "!!document.querySelector('.mnames #last') && !!document.querySelector('form.pm-manual')")
    _ = try await web.evaluateJavaScript(NativePageControls.shellScript)
    let checks: String = """
    (()=>{
      const view=document.querySelector('main'),form=document.querySelector('form'),names=document.querySelector('.mnames'),last=document.getElementById('last')
      for(const inset of [92,48,0]){
        document.documentElement.style.setProperty('--magpie-tab-inset',inset+'px')
        names.scrollTop=names.scrollHeight
        if(last.getBoundingClientRect().bottom>innerHeight-inset || last.getBoundingClientRect().top<0) return false
      }
      const y=form.getBoundingClientRect().top
      view.scrollTop=140
      return Math.abs(y-form.getBoundingClientRect().top-140)<2
    })()
    """
    let passed: Any? = try await web.evaluateJavaScript(checks)
    XCTAssertEqual(passed as? Bool, true)
    let clicked: Any? = try await web.magpieScript(NativePageControls.pluginClickScript,arguments:["key":"plugin-fixture"])
    XCTAssertEqual(clicked as? Bool, true)
    let title: Any? = try await web.evaluateJavaScript("document.title")
    XCTAssertEqual(title as? String, "opened")
  }

  @MainActor
  func testServiceColorsMatchLightAndDarkPalette() throws {
    for (mode, rgb) in [(UIUserInterfaceStyle.light, [244, 244, 246]), (.dark, [26, 26, 30])] {
      let traits: UITraitCollection = UITraitCollection(userInterfaceStyle: mode)
      let color: UIColor = NativePalette.uiBackground.resolvedColor(with: traits)
      var red: CGFloat = 0
      var green: CGFloat = 0
      var blue: CGFloat = 0
      var alpha: CGFloat = 0
      XCTAssertTrue(color.getRed(&red, green: &green, blue: &blue, alpha: &alpha))
      XCTAssertEqual([red, green, blue].map { Int(($0 * 255).rounded()) }, rgb)
      XCTAssertEqual(alpha, 1)
    }
    XCTAssertNil(NativePageTheme.system.scheme)
    XCTAssertEqual(NativePageTheme.dark.scheme, .dark)
    XCTAssertEqual(NativePageTheme.light.scheme, .light)
  }

  @MainActor
  func testFirstFrameCoverSurvivesStaleRevealAndThenClears() async throws {
    let web: WKWebView = WKWebView(frame: CGRect(x: 0, y: 0, width: 390, height: 844))
    let frame: NativeFirstFrame = NativeFirstFrame()
    frame.attach(web)
    let cover: UIView = try XCTUnwrap(web.subviews.first { $0.accessibilityIdentifier == "magpie.web.preparing" })
    XCTAssertEqual(cover.frame, web.bounds)
    XCTAssertEqual(cover.backgroundColor, NativePalette.uiBackground)
    frame.revealWhenPainted()
    frame.beginNavigation()
    try await Task.sleep(nanoseconds: 1_400_000_000)
    XCTAssertFalse(frame.shown)
    frame.revealWhenPainted()
    for _ in 0..<60 where cover.superview != nil { try await Task.sleep(nanoseconds: 100_000_000) }
    XCTAssertTrue(frame.shown)
    XCTAssertNil(cover.superview)
    frame.protect()
    XCTAssertFalse(frame.shown)
    frame.detach()
    XCTAssertFalse(web.subviews.contains { $0.accessibilityIdentifier == "magpie.web.preparing" })
  }

  func testActiveConnectionIsPinnedOnlyInsideFilteredResults() {
    let one: NativeConnection = NativeConnection(name: "工作", endpoint: "https://one.example.org")
    let two: NativeConnection = NativeConnection(name: "居家", endpoint: "https://two.example.org")
    let source: [NativeConnection] = [one, two]
    XCTAssertEqual(NativeConnection.visible(source, activeID: two.id, filter: "").map(\.id), [two.id, one.id])
    XCTAssertEqual(NativeConnection.visible(source, activeID: two.id, filter: " ONE ").map(\.id), [one.id])
    XCTAssertEqual(NativeConnection.visible(source, activeID: nil, filter: "居家").map(\.id), [two.id])
    XCTAssertTrue(NativeConnection.visible(source, activeID: two.id, filter: "未知").isEmpty)
  }

  func testRequestProgressDoesNotExpandToLaterRequests() throws {
    XCTAssertNil(NativeGatewayProgress(count: 0))
    var batch: NativeGatewayProgress = try XCTUnwrap(NativeGatewayProgress(count: 3))
    batch.observe(2)
    batch.observe(4)
    XCTAssertEqual(batch.finished, 1)
    batch.observe(0)
    batch.observe(3)
    XCTAssertEqual(batch.finished, 3)
  }

  func testPageLoadingOnlyQualifiesForLocalForegroundHandoff() {
    for local: Bool in [true, false] {
      for loading: Bool in [true, false] {
        let eligible: Bool = NativeLifecyclePolicy.hasPendingLocalWork(localServiceIsRunning: true, pageIsLocal: local, pageIsLoading: loading, configurationWriteActive: false, pluginImportActive: false)
        XCTAssertEqual(eligible, local && loading)
      }
    }
  }
}
