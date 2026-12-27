import XCTest
@testable import Magpie

final class NativeGroupPatternPreviewTests: XCTestCase {
  @MainActor func testPreviewReturnsAnonymousCounts() async {
    let outcome = await NativeGroupPatternPreview.check(expectedRuleCount: 2, current: { true }) {
      ["results": [
        ["index": 0, "state": "matched", "count": 3],
        ["index": 1, "state": "matched", "count": 0]
      ]]
    }
    XCTAssertEqual(outcome, .checked([3, 0]))
  }

  @MainActor func testPreviewRejectsMalformedOrOutOfOrderCounts() async {
    let malformed: [[String: Any]] = [
      ["invalid": true],
      ["unexpected": "private"],
      ["results": [["index": 1, "state": "matched", "count": 2]]],
      ["results": [["index": 0, "state": "matched", "count": -1]]],
      ["results": [["index": 0, "state": "matched", "count": true]]],
      ["results": [["index": 0, "state": "matched", "count": 2, "models": ["private-id"]]]]
    ]
    for response in malformed {
      let outcome = await NativeGroupPatternPreview.check(expectedRuleCount: 1, current: { true }) { response }
      XCTAssertEqual(outcome, .unavailable)
    }
  }

  @MainActor func testPreviewRefusalDropsUpstreamErrorText() async {
    let outcome = await NativeGroupPatternPreview.check(expectedRuleCount: 1, current: { true }) {
      ["results": [["index": 0, "state": "regexp"]]]
    }
    guard case .refused(let message) = outcome else { return XCTFail("语法拒绝应转成固定提示") }
    XCTAssertFalse(message.contains("private rule text"))
    for row: [String: Any] in [
      ["index": 0, "state": "regexp", "error": "private"],
      ["index": 0, "state": "id", "models": ["private-id"]]
    ] {
      let malformed = await NativeGroupPatternPreview.check(expectedRuleCount: 1, current: { true }) {
        ["results": [row]]
      }
      XCTAssertEqual(malformed, .unavailable)
    }
  }

  @MainActor func testPreviewBoundsAndStaleStatePreventRequest() async {
    var sends = 0
    for count in [0, 65] {
      let bounded = await NativeGroupPatternPreview.check(expectedRuleCount: count, current: { true }) {
        sends += 1
        return ["results": []]
      }
      if case .checked = bounded { XCTFail("超出安全范围的规则数不能通过") }
    }
    let stale = await NativeGroupPatternPreview.check(expectedRuleCount: 1, current: { false }) {
      sends += 1
      return ["results": [["index": 0, "state": "matched", "count": 1]]]
    }
    XCTAssertEqual(stale, .stale)
    XCTAssertEqual(sends, 0)
  }
}
