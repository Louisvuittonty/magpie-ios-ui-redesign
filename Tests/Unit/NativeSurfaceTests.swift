import UIKit
import WebKit
import XCTest
@testable import Magpie

final class NativeSurfaceTests: XCTestCase {
  func testWebViewportPreservesGlassAndAvoidsLegacyTabBar() {
    for height: CGFloat in [0, 34, 49, 83, 92] {
      XCTAssertEqual(NativeWebViewport.underlap(height, immersive: true), height)
      if #available(iOS 26.0, *) {
        XCTAssertEqual(NativeWebViewport.underlap(height, immersive: false), height)
      } else {
        XCTAssertEqual(NativeWebViewport.underlap(height, immersive: false), 0)
      }
    }
  }

  @MainActor
  func testReadableStatusAndOverlays() async throws {
    let web: WKWebView = WKWebView(frame: CGRect(x: 0, y: 0, width: 375, height: 650))
    let html: String = """
    <meta name="viewport" content="width=device-width,initial-scale=1">
    <style>
      body{margin:0}footer.foot{position:fixed;left:0;bottom:0;width:0;height:0}
      #status{position:fixed;left:50%;bottom:18px;white-space:nowrap;background:transparent;color:red}
      .signlink{position:fixed;bottom:88px;left:10px;width:350px}
      #modal .dialog,.lib-savebar,.lib-pickbar,.cc-tip,.set-hint,.pop,.view-ends{background:transparent}
    </style>
    <body class="web window"><div class="signlink"><code>Test</code><button>Copy</button></div>
    <footer class="foot"><span class="status" id="status"></span></footer>
    <div id="modal"><div class="dialog"></div></div>
    <div class="lib-savebar"></div><div class="lib-pickbar"></div><div class="cc-tip"></div>
    <div class="set-hint"></div><div class="pop"></div><div class="view-ends"></div></body>
    """
    try await web.loadLayoutFixture(html, verifying: "!!document.getElementById('status') && !!document.querySelector('.signlink')")
    _ = try await web.evaluateJavaScript(NativePageControls.shellScript)
    let script: String = """
    (() => {
      const message = document.getElementById('status'), root = document.documentElement
      for (const [bg, fg] of [['rgb(255, 255, 255)','rgb(28, 28, 33)'],['rgb(35, 35, 39)','rgb(237, 237, 241)']]) {
        root.style.setProperty('--card',bg)
        root.style.setProperty('--fg',fg)
        for (const el of document.querySelectorAll('.dialog,.lib-savebar,.lib-pickbar,.cc-tip,.set-hint,.pop,.view-ends')) {
          if (getComputedStyle(el).backgroundColor !== bg) return false
        }
        for (const kind of ['err lift','warn','ok','']) {
          message.className='status '+kind
          message.textContent=kind ? 'Message'.repeat(350) : 'Done'
          const style=getComputedStyle(message), rect=message.getBoundingClientRect()
          if (style.backgroundColor !== bg || style.color !== fg || rect.left < 0 || rect.right > innerWidth+1 || rect.width < 40) return false
          if (rect.top < 0 || rect.bottom >= document.querySelector('.signlink').getBoundingClientRect().top) return false
          if (kind && message.scrollHeight <= message.clientHeight) return false
        }
      }
      return true
    })()
    """
    let readable: Any? = try await web.evaluateJavaScript(script)
    XCTAssertEqual(readable as? Bool, true)
  }
}

private final class NativeLayoutNavigation: NSObject, WKNavigationDelegate {
  let ready: XCTestExpectation = XCTestExpectation(description: "Layout document loaded")
  var finished: Bool = false

  func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
    finished = true
    ready.fulfill()
  }
}

extension WKWebView {
  @MainActor
  func loadLayoutFixture(_ html: String, verifying condition: String) async throws {
    let observer: NativeLayoutNavigation = NativeLayoutNavigation()
    navigationDelegate = observer
    defer { navigationDelegate = nil }
    _ = try XCTUnwrap(loadHTMLString(html, baseURL: nil))
    let result: XCTWaiter.Result = await XCTWaiter.fulfillment(of: [observer.ready], timeout: 55)
    guard result == .completed, observer.finished else { throw URLError(.timedOut) }
    let ready: Any? = try await evaluateJavaScript("document.readyState === 'complete' && (" + condition + ")")
    guard ready as? Bool == true else { throw URLError(.cannotParseResponse) }
  }
}
