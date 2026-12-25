import Foundation
import WebKit
import XCTest
@testable import Magpie

final class NativeUsageRequestsTests: XCTestCase {
  private let normalProjection = #"""
  {"period":"30d","offset":0,"total":2,"rows":[
    {"t":"2026-12-24T03:04:05.123Z","status":502,"result":"failed","in":13,"out":5,"cache_read":7,"cache_write":11},
    {"t":"2026-12-24T11:04:06+08:00","status":499,"result":"canceled","in":0,"out":0,"cache_read":0,"cache_write":0}]}
  """#

  func testSafeProjectedPageKeepsOnlyOutcomeTimeAndIndependentCacheCounts() throws {
    let page = try XCTUnwrap(NativeUsageRequestPage(
      projection: JSONSerialization.jsonObject(with: Data(normalProjection.utf8)),
      expectedPeriod: "30d", expectedOffset: 0, limit: 100))
    XCTAssertEqual(page.total, 2)
    XCTAssertEqual(page.rows.map(\.ordinal), [0, 1])
    XCTAssertEqual(page.rows[0].timeText, "2026-12-24T03:04:05.123Z")
    XCTAssertEqual(page.rows[0].result, .failed)
    XCTAssertEqual(page.rows[0].status, 502)
    XCTAssertEqual([page.rows[0].input, page.rows[0].output,
                    page.rows[0].cacheRead, page.rows[0].cacheWrite], [13, 5, 7, 11])
    XCTAssertTrue(page.rows[1].result == .canceled)
    XCTAssertFalse(page.rows[1].isFailed)
  }

  func testEmptyPageAndStrictProjectionTypes() throws {
    let empty: String = #"{"period":"today","offset":0,"total":0,"rows":[]}"#
    let decoded = try XCTUnwrap(NativeUsageRequestPage(
      projection: JSONSerialization.jsonObject(with: Data(empty.utf8)),
      expectedPeriod: "today", expectedOffset: 0, limit: 100))
    XCTAssertTrue(decoded.rows.isEmpty)
    XCTAssertEqual(decoded.total, 0)

    let invalid = [
      normalProjection.replacingOccurrences(of: "\"in\":13", with: "\"in\":true"),
      normalProjection.replacingOccurrences(of: "\"in\":13", with: "\"in\":-1"),
      normalProjection.replacingOccurrences(of: "\"in\":13", with: "\"in\":1.5"),
      normalProjection.replacingOccurrences(of: "\"in\":13", with: "\"in\":9007199254740992"),
      normalProjection.replacingOccurrences(of: "\"status\":502", with: "\"status\":true"),
      normalProjection.replacingOccurrences(of: "\"out\":5", with: "\"out\":\"5\""),
      normalProjection.replacingOccurrences(of: "2026-12-24T03:04:05.123Z", with: "2026-12-24 03:04:05"),
      normalProjection.replacingOccurrences(of: "\"result\":\"failed\"", with: "\"result\":\"server message\""),
      normalProjection.replacingOccurrences(of: "\"status\":502", with: "\"status\":502,\"session\":\"private\"")
    ]
    for json in invalid {
      let object = try JSONSerialization.jsonObject(with: Data(json.utf8))
      XCTAssertNil(NativeUsageRequestPage(projection: object, expectedPeriod: "30d", expectedOffset: 0, limit: 100))
    }
    let wrongPeriod = try JSONSerialization.jsonObject(with: Data(normalProjection.utf8))
    XCTAssertNil(NativeUsageRequestPage(projection: wrongPeriod, expectedPeriod: "7d", expectedOffset: 0, limit: 100))
    XCTAssertNil(NativeUsageRequestPage(projection: wrongPeriod, expectedPeriod: "30d", expectedOffset: 2, limit: 100))
  }

  func testOffsetPagesAppendOnlyContiguousSameScopeRows() throws {
    let firstJSON: String = #"{"period":"30d","offset":0,"total":3,"rows":[{"t":"2026-12-24T03:04:05.123Z","status":502,"result":"failed","in":13,"out":5,"cache_read":7,"cache_write":11},{"t":"2026-12-24T11:04:06+08:00","status":499,"result":"canceled","in":0,"out":0,"cache_read":0,"cache_write":0}]}"#
    let first = try XCTUnwrap(NativeUsageRequestPage(
      projection: JSONSerialization.jsonObject(with: Data(firstJSON.utf8)),
      expectedPeriod: "30d", expectedOffset: 0, limit: 2))
    let secondJSON: String = #"{"period":"30d","offset":2,"total":3,"rows":[{"t":"2026-12-24T11:04:07Z","status":200,"result":"completed","in":2,"out":3,"cache_read":0,"cache_write":0}]}"#
    let second = try XCTUnwrap(NativeUsageRequestPage(
      projection: JSONSerialization.jsonObject(with: Data(secondJSON.utf8)),
      expectedPeriod: "30d", expectedOffset: 2, limit: 1))
    let combined = try XCTUnwrap(NativeUsageRequestPage.appending(
      currentRows: first.rows, currentPeriod: "30d", currentTotal: 3, next: second))
    XCTAssertEqual(combined.map(\.ordinal), [0, 1, 2])
    XCTAssertNil(NativeUsageRequestPage.appending(
      currentRows: first.rows, currentPeriod: "7d", currentTotal: 2, next: second))
    XCTAssertNil(NativeUsageRequestPage.appending(
      currentRows: first.rows, currentPeriod: "30d", currentTotal: 4, next: second))

    let duplicateOffset: String = #"{"period":"30d","offset":1,"total":3,"rows":[{"t":"2026-12-24T11:04:07Z","status":200,"result":"completed","in":2,"out":3,"cache_read":0,"cache_write":0}]}"#
    let noncontiguous = try XCTUnwrap(NativeUsageRequestPage(
      projection: JSONSerialization.jsonObject(with: Data(duplicateOffset.utf8)),
      expectedPeriod: "30d", expectedOffset: 1, limit: 1))
    XCTAssertNil(NativeUsageRequestPage.appending(
      currentRows: first.rows, currentPeriod: "30d", currentTotal: 2, next: noncontiguous))
  }

  func testSingleDayRangeOnlyAcceptsOneRealWholeDateAndMatchingResponse() throws {
    let leap = "2024-02-29..2024-02-29"
    func page(_ period: String, expecting: String) -> NativeUsageRequestPage? {
      NativeUsageRequestPage(projection: ["period": period, "offset": 0, "total": 0, "rows": []] as [String: Any],
                             expectedPeriod: expecting, expectedOffset: 0, limit: 100)
    }
    XCTAssertEqual(try XCTUnwrap(page(leap, expecting: leap)).period, leap)
    for preset in ["today", "7d", "30d", "all"] {
      XCTAssertTrue(NativeUsageRequestPage.supports(preset))
      XCTAssertNil(page(preset, expecting: leap))
      XCTAssertNil(page(leap, expecting: preset))
    }
    for invalid in ["2024-02-29", "2024-02-29..2024-03-01", "2023-02-29..2023-02-29", "0000-01-01..0000-01-01",
                    "2024-01-01T00:00..2024-01-01T23:59", leap + "&limit=200", leap + "\n"] {
      XCTAssertFalse(NativeUsageRequestPage.supports(invalid))
      XCTAssertNil(page(invalid, expecting: invalid))
    }
    let other = "2024-03-01..2024-03-01"
    XCTAssertNil(page(other, expecting: leap))
    let id = UUID(), revision = UUID()
    var list = NativeUsageRequestPagination()
    let old = try XCTUnwrap(list.begin(.first, owner: .init(document: id, generation: revision, period: leap)))
    let current = try XCTUnwrap(list.begin(.first, owner: .init(document: id, generation: revision, period: other)))
    list.finish(old, with: page(leap, expecting: leap))
    XCTAssertTrue(list.isLoading)
    XCTAssertNil(list.total)
    list.finish(current, with: page(other, expecting: other))
    XCTAssertEqual(list.total, 0)
  }

  func testRequestFiltersMatchAttemptOutcomesAndRejectCrossScopeRows() throws {
    let failed = NativeUsageRequestFilter.failed, retry = NativeUsageRequestFilter.retried
    let results: [NativeUsageRequestResult] = [.completed, .canceled, .failed, .handedOn, .retried]
    XCTAssertEqual(results.filter(failed.accepts), [.failed, .handedOn, .retried])
    XCTAssertEqual(results.filter(retry.accepts), [.retried])
    XCTAssertEqual(results.filter(NativeUsageRequestFilter.all.accepts), results)
    func page(_ outcome: String, _ code: Int, _ filter: NativeUsageRequestFilter) -> NativeUsageRequestPage? {
      let row: [String: Any] = ["t":"2024-02-29T04:00:00Z", "status":code, "result":outcome,
                               "in":0, "out":1, "cache_read":0, "cache_write":0]
      return NativeUsageRequestPage(projection: ["period":"7d", "offset":0, "total":1, "rows":[row]] as [String: Any],
                                    expectedPeriod: "7d", expectedOffset: 0, limit: 100, filter: filter)
    }
    XCTAssertNil(page("retried", 500, .all))
    XCTAssertNil(page("failed", 500, retry))
    XCTAssertNil(page("canceled", 499, failed))
    XCTAssertNil(page("completed", 200, failed))
    let intermediate = try XCTUnwrap(page("handedOn", 429, failed))
    XCTAssertTrue(intermediate.rows[0].isFailed)
    let recovered = try XCTUnwrap(page("retried", 200, retry))
    XCTAssertFalse(recovered.rows[0].isFailed)
    let doc = UUID(), generation = UUID()
    var state = NativeUsageRequestPagination()
    let first = try XCTUnwrap(state.begin(.first, owner: .init(document: doc, generation: generation, period: "7d", filter: failed)))
    let target = NativeUsageRequestOwner(document: doc, generation: generation, period: "7d", filter: retry)
    let second = try XCTUnwrap(state.begin(.first, owner: target))
    state.finish(first, with: intermediate)
    XCTAssertTrue(state.isLoading)
    state.finish(second, with: intermediate)
    XCTAssertEqual(state.failure, .unavailable)
    XCTAssertEqual(state.filter, retry)
    let next = try XCTUnwrap(state.begin(.first, owner: target))
    state.finish(next, with: recovered)
    XCTAssertEqual(state.rows.map(\.result), [.retried])
    XCTAssertNil(state.begin(.first, owner: target))
  }

  func testOwnerBindsDocumentGenerationAndPeriod() {
    let document = UUID()
    let generation = UUID()
    let owner = NativeUsageRequestOwner(document: document, generation: generation, period: "30d")
    XCTAssertEqual(owner, NativeUsageRequestOwner(document: document, generation: generation, period: "30d"))
    XCTAssertNotEqual(owner, NativeUsageRequestOwner(document: UUID(), generation: generation, period: "30d"))
    XCTAssertNotEqual(owner, NativeUsageRequestOwner(document: document, generation: UUID(), period: "30d"))
    XCTAssertNotEqual(owner, NativeUsageRequestOwner(document: document, generation: generation, period: "7d"))
  }
  func testInvalidTimeAndOutcomeCannotBecomeSuccess() throws {
    for (from, to) in [(".123Z", ".123Zprivate"), (".123Z", ".123Z\n"), ("12-24", "02-30"),
                       ("502", "600"), ("502", "99"), ("failed", "completed"), ("499", "200")] {
      let invalid = normalProjection.replacingOccurrences(of: from, with: to)
      let source = try? JSONSerialization.jsonObject(with: Data(invalid.utf8))
      XCTAssertNil(NativeUsageRequestPage(projection: source as Any, expectedPeriod: "30d", expectedOffset: 0, limit: 100))
    }
  }

  private func fixture(total: Int, offset: Int, volume: [String: Int]? = nil) throws -> NativeUsageRequestPage {
    let raw = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(normalProjection.utf8)) as? [String: Any])
    let records = try XCTUnwrap(raw["rows"] as? [Any])
    var body: [String: Any] = ["period": "30d", "total": total, "offset": min(total, offset),
                               "rows": Array(records.prefix(min(2, max(0, total - offset))))]
    if let volume { body["volume"] = volume }
    return try XCTUnwrap(NativeUsageRequestPage(projection: body, expectedPeriod: "30d", expectedOffset: offset, limit: 2))
  }

  func testVolumeCoversWholeLedgerWithoutCountingPagesTwice() throws {
    let counts = ["up": 1_250_000, "down": 23_456, "saved": 900]
    let owner = NativeUsageRequestOwner(document: UUID(), generation: UUID(), period: "30d")
    var state = NativeUsageRequestPagination()
    let initial = try XCTUnwrap(state.begin(.first, owner: owner))
    state.finish(initial, with: try fixture(total: 3, offset: 0, volume: counts))
    let first = try XCTUnwrap(state.volume)
    XCTAssertEqual([first.up, first.down, first.saved], [1_250_000, 23_456, 900])
    XCTAssertTrue(NativeUsageTraffic.byteCount(Double(first.up)).hasSuffix(" MB"))
    XCTAssertEqual(NativeUsageTraffic.rate(900), NativeUsageTraffic.byteCount(900) + "/s")
    let more = try XCTUnwrap(state.begin(.more, owner: owner))
    state.finish(more, with: try fixture(total: 3, offset: 2, volume: counts))
    XCTAssertEqual(state.rows.count, 3)
    XCTAssertEqual(state.volume, first)
    let refresh = try XCTUnwrap(state.begin(.refresh, owner: owner))
    XCTAssertNil(state.volume)
    state.finish(refresh, with: try fixture(total: 3, offset: 0, volume: counts))
    let next = try XCTUnwrap(state.begin(.more, owner: owner))
    state.finish(next, with: try fixture(total: 3, offset: 2, volume: ["up": 99, "down": 0, "saved": 0]))
    XCTAssertNil(state.volume)
    XCTAssertEqual(state.rows.count, 3)
    XCTAssertNil(state.failure)
  }

  func testVolumeRejectsUnsafeAndAmbiguousCounts() throws {
    let onlyDown = ["up": 0, "down": 1, "saved": 0]
    XCTAssertEqual(NativeUsageRequestVolume(projection: onlyDown)?.down, 1)
    XCTAssertNil(NativeUsageRequestVolume(projection: ["up": 0, "down": 0, "saved": 42]))
    XCTAssertNil(NativeUsageRequestVolume(projection: ["up": 3, "down": 4]))
    XCTAssertNil(NativeUsageRequestVolume(projection: ["up": 3, "down": 4, "saved": 0, "id": 1]))
    for key in onlyDown.keys {
      for bad in [true, -1, 2.3, "50", NSNull(), 9_007_199_254_740_992] as [Any] {
        var sample = onlyDown as [String: Any]
        sample[key] = bad
        XCTAssertNil(NativeUsageRequestVolume(projection: sample))
      }
    }
    let legacy = try fixture(total: 2, offset: 0)
    XCTAssertNil(legacy.volume)
    XCTAssertEqual(legacy.rows.count, 2)
  }

  func testRetryRefreshAndLatePageAreIndependent() throws {
    let owner = NativeUsageRequestOwner(document: UUID(), generation: UUID(), period: "30d")
    var state = NativeUsageRequestPagination()
    let first = try XCTUnwrap(state.begin(.first, owner: owner))
    XCTAssertNil(state.begin(.first, owner: owner))
    state.finish(first, with: nil)
    XCTAssertNil(state.total)
    XCTAssertEqual(state.failure, .unavailable)
    let retry = try XCTUnwrap(state.begin(.first, owner: owner))
    state.finish(first, with: try fixture(total: 0, offset: 0))
    XCTAssertTrue(state.isLoading)
    state.finish(retry, with: try fixture(total: 3, offset: 0))
    XCTAssertEqual(state.rows.filter(\.isFailed).map(\.ordinal), [0])
    let more = try XCTUnwrap(state.begin(.more, owner: owner))
    XCTAssertEqual(more.offset, 2)
    XCTAssertNil(state.begin(.more, owner: owner))
    state.finish(more, with: nil)
    XCTAssertEqual(state.rows.count, 2)
    XCTAssertEqual(state.failure, .unavailable)
    let next = try XCTUnwrap(state.begin(.more, owner: owner))
    XCTAssertEqual(next.offset, 2)
    let refresh = try XCTUnwrap(state.begin(.refresh, owner: owner))
    XCTAssertNil(state.total)
    XCTAssertTrue(state.rows.isEmpty)
    state.finish(next, with: try fixture(total: 3, offset: 2))
    XCTAssertTrue(state.isLoading)
    state.finish(refresh, with: try fixture(total: 0, offset: 0))
    XCTAssertEqual(state.total, 0)
    XCTAssertNil(state.failure)
    XCTAssertFalse(state.hasMore)
  }

  func testGrowingShrinkingAndClampedPagesResetScope() throws {
    let owner = NativeUsageRequestOwner(document: UUID(), generation: UUID(), period: "30d")
    for changed in [0, 1, 2, 4] {
      var state = NativeUsageRequestPagination()
      let first = try XCTUnwrap(state.begin(.first, owner: owner))
      state.finish(first, with: try fixture(total: 3, offset: 0))
      let more = try XCTUnwrap(state.begin(.more, owner: owner))
      state.finish(more, with: try fixture(total: changed, offset: 2))
      XCTAssertEqual(state.failure, .rangeChanged)
      XCTAssertNil(state.total)
      XCTAssertTrue(state.rows.isEmpty)
      let retry = try XCTUnwrap(state.begin(.first, owner: owner))
      XCTAssertEqual(retry.offset, 0)
      state.finish(retry, with: try fixture(total: 3, offset: 0))
      let pending = try XCTUnwrap(state.begin(.more, owner: owner))
      let other = NativeUsageRequestOwner(document: UUID(), generation: owner.generation, period: owner.period)
      let replacement = try XCTUnwrap(state.begin(.first, owner: other))
      state.finish(pending, with: try fixture(total: 3, offset: 2))
      XCTAssertTrue(state.rows.isEmpty)
      XCTAssertTrue(state.isLoading)
      state.finish(replacement, with: try fixture(total: 1, offset: 0))
      XCTAssertEqual(state.rows.count, 1)
      XCTAssertNil(state.failure)
    }
  }
}

extension NativeUsageRequestsTests {
  @MainActor
  private func makeWeb() async -> WKWebView {
    let configuration = WKWebViewConfiguration()
    configuration.websiteDataStore = .nonPersistent()
    let web = WKWebView(frame: .zero, configuration: configuration)
    let ready = expectation(description: "isolated usage page ready")
    let observer = UsageRequestsPageObserver(ready)
    web.navigationDelegate = observer
    web.loadHTMLString("<body class='web window'></body>", baseURL: URL(string: "http://127.0.0.1:8080/demo/"))
    await fulfillment(of: [ready], timeout: 45)
    withExtendedLifetime(observer) {}
    return web
  }

  @MainActor
  func testSameOriginRequestProjectionDropsPrivateUpstreamFieldsBeforeBridge() async throws {
    let web = await makeWeb()
    let source: String = #"{"period":"30d","offset":0,"total":2,"rows":[{"t":"2026-12-24T03:04:05.123Z","status":200,"err":"original-error-marker","err_type":"sensitive-error-marker","in":13,"out":5,"cache_read":7,"cache_write":11,"reasoning":3,"cache_write_1h":7,"model":"model-marker","provider":"provider-marker","providerAccount":"account-marker","callerKeyId":"key-marker","session":"session-marker","route_id":44,"cost":1.2,"content":"body-marker"},{"t":"2026-12-24T11:04:06+08:00","status":499,"err_type":"agent_canceled","canceled":true,"in":0,"out":0,"cache_read":0,"cache_write":0,"request_id":"request-marker"}]}"#
    let script = """
    const fetch = async (url, options) => {
      if (url !== 'http://127.0.0.1:8080/demo/api/usage/requests?period=30d&offset=0&limit=100' ||
          options.method !== 'GET' || options.mode !== 'same-origin' ||
          options.credentials !== 'same-origin' || options.redirect !== 'error' ||
          options.cache !== 'no-store' || options.referrerPolicy !== 'no-referrer') throw new Error('contract')
      return {url, status: 200, redirected: false,
        headers: new Headers({'Content-Type':'application/json'}), text: async () => fixtureText}
    }
    \(NativeAdminAPI.usageRequestsProjectionScript)
    """
    let raw = try await web.magpieScript(script, arguments: [
      "base": "http://127.0.0.1:8080/demo", "period": "30d", "offset": 0,
      "limit": 100, "fixtureText": source
    ])
    let projectedText = try XCTUnwrap(raw as? String)
    for marker in ["original-error-marker", "sensitive-error-marker", "model-marker", "provider-marker",
                   "account-marker", "key-marker", "session-marker", "request-marker", "reasoning", "route_id", "cost", "body-marker", "cache_write_1h"] {
      XCTAssertFalse(projectedText.contains(marker), marker)
    }
    let envelope = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(projectedText.utf8)) as? [String: Any])
    XCTAssertEqual(NativeAdminPageModel.safeUsageBoolean(envelope["json"]), true)
    let page = try XCTUnwrap(NativeUsageRequestPage(
      projection: envelope["body"] as Any, expectedPeriod: "30d", expectedOffset: 0, limit: 100))
    XCTAssertEqual(page.rows.map(\.result), [.failed, .canceled])
    XCTAssertEqual([page.rows[0].input, page.rows[0].output,
                    page.rows[0].cacheRead, page.rows[0].cacheWrite], [13, 5, 7, 11])
    let invalid = source.replacingOccurrences(of: ".123Z", with: ".123Zbody-marker")
    let rejected = try await web.magpieScript(script, arguments: [
      "base": "http://127.0.0.1:8080/demo", "period": "30d", "offset": 0,
      "limit": 100, "fixtureText": invalid
    ])
    XCTAssertTrue(rejected == nil || rejected is NSNull)
  }

  @MainActor
  func testSingleDayRequestBridgeNeverFallsBackToMonthOrFetchesInvalidRanges() async throws {
    let web = await makeWeb()
    let script = """
    const fetch = async (url, options) => {
      if (period !== '2024-02-29..2024-02-29' || options.method !== 'GET' || options.redirect !== 'error' ||
          url !== 'http://127.0.0.1:8080/demo/api/usage/requests?period=2024-02-29..2024-02-29&offset=0&limit=100') throw new Error('range')
      return {url, status:200, redirected:false, headers:new Headers({'Content-Type':'application/json'}),
              text:async () => JSON.stringify({period:reply,offset:0,total:0,rows:[],provider:'private-marker'})}
    }
    \(NativeAdminAPI.usageRequestsProjectionScript)
    """
    let day = "2024-02-29..2024-02-29"
    for (period, reply) in [(day, day), (day, "30d"), ("2023-02-29..2023-02-29", day), ("2024-02-29..2024-03-01", day)] {
      let raw = try await web.magpieScript(script, arguments: ["base":"http://127.0.0.1:8080/demo",
        "period":period, "offset":0, "limit":100, "reply":reply])
      if period != day || reply != day {
        XCTAssertTrue(raw == nil || raw is NSNull)
        continue
      }
      let text = try XCTUnwrap(raw as? String)
      XCTAssertFalse(text.contains("private-marker"))
      let json = try XCTUnwrap(try JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any])
      let page = try XCTUnwrap(NativeUsageRequestPage(projection: json["body"] as Any, expectedPeriod: day, expectedOffset: 0, limit: 100))
      XCTAssertEqual(page.total, 0)
    }
  }

  @MainActor
  func testRequestStatusBridgeChecksScopeAndDropsAttemptMetadata() async throws {
    let web = await makeWeb()
    let script = """
    const fetch = async (url, options) => {
      const expected = 'http://127.0.0.1:8080/demo/api/usage/requests?period=30d&offset=0&limit=100&' + ledgerStatus + '=1'
      if (url !== expected || options.method !== 'GET') throw new Error('status')
      const baseRow = {t:'2026-12-24T01:02:03Z',status:200,in:0,out:1,cache_read:0,cache_write:0,route_id:33,model:'private-marker'}
      const rows = ledgerStatus === 'failed' ? [{...baseRow, status:429, handed_on:true}, {...baseRow,tries:2}] :
        [{...baseRow,tries:2,handed_on:intermediate}]
      return {url,status:200,redirected:false,headers:new Headers({'Content-Type':'application/json'}),
        text:async () => JSON.stringify({period:'30d',offset:0,total:rows.length,rows,
          up_bytes:8050,image_files_saved:700,through:{up_bytes:123,owner:'private-marker'}})}
    }
    \(NativeAdminAPI.usageRequestsProjectionScript)
    """
    for (filter, invalid) in [(NativeUsageRequestFilter.failed, false), (.retried, false), (.retried, true)] {
      let raw = try await web.magpieScript(script, arguments: ["base":"http://127.0.0.1:8080/demo",
        "period":"30d", "offset":0, "limit":100, "ledgerStatus":filter.rawValue, "intermediate":invalid])
      if invalid {
        XCTAssertTrue(raw == nil || raw is NSNull)
        continue
      }
      let text = try XCTUnwrap(raw as? String)
      for key in ["private-marker", "route_id", "tries", "handed_on"] { XCTAssertFalse(text.contains(key)) }
      let envelope = try XCTUnwrap(try JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any])
      let page = try XCTUnwrap(NativeUsageRequestPage(projection: envelope["body"] as Any, expectedPeriod: "30d",
                                                     expectedOffset: 0, limit: 100, filter: filter))
      XCTAssertEqual(page.rows.map(\.result), filter == .failed ? [.handedOn, .retried] : [.retried])
      let volume = try XCTUnwrap(page.volume)
      XCTAssertEqual([volume.up, volume.down, volume.saved], [8050, 0, 700])
      XCTAssertFalse(text.contains("through"))
    }
  }

  @MainActor
  func testLedgerSpeedBoardOnlyBridgesNumericGroups() async throws {
    let web = await makeWeb()
    let script = """
    const fetch = async url => {
      const row = {t:'2026-12-25T01:02:03Z',status:200,in:0,out:333,cache_read:0,cache_write:0}
      const speed = {model:'private-marker',asked:'private-router',name:'private-title',requests:2,
        ttft_ms:250,ms:3000,tps_n:1,tps:110.25}
      return {url,status:200,redirected:false,headers:new Headers({'Content-Type':'application/json'}),
        text:async () => JSON.stringify({period,offset,total:12,rows:[row],speed_min:100,speeds:[speed],
          provider_speeds:[{...speed,provider:'private-provider',provider_name:'private-vendor',tries:5,failed:2,swapped:1}]})}
    }
    \(NativeAdminAPI.usageRequestsProjectionScript)
    """
    let raw = try await web.magpieScript(script, arguments: ["base":"http://127.0.0.1:8080/demo",
      "period":"today", "offset":0, "limit":1, "ledgerStatus":"all"])
    let text = try XCTUnwrap(raw as? String)
    XCTAssertFalse(text.contains("private-"))
    let envelope = try XCTUnwrap(try JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any])
    let page = try XCTUnwrap(NativeUsageRequestPage(projection: envelope["body"] as Any, expectedPeriod: "today",
                                                    expectedOffset: 0, limit: 1))
    let board = try XCTUnwrap(page.board)
    XCTAssertEqual(board.models.first?.modelTitle, "模型 1")
    XCTAssertEqual(board.providers.first?.group, 1)
    XCTAssertEqual(board.providers.first?.attempts?.failed, 2)
    XCTAssertEqual(board.models.first?.rate, 110.25)
    XCTAssertEqual(board.models.first?.measured, 1)
  }

  @MainActor
  func testUsageTrafficOnlyBridgesValidatedGatewayCounters() async throws {
    let web = await makeWeb()
    let script = """
    const fetch = async (url, options) => {
      if (url !== 'http://127.0.0.1:8080/demo/api/usage/traffic' || options.method !== 'GET' ||
          options.credentials !== 'same-origin' || options.redirect !== 'error') throw new Error('traffic')
      return {url,status:200,redirected:false,headers:new Headers({'Content-Type':'application/json'}),
        text:async () => JSON.stringify({up:4,down:7,requests:2,sampled_ms:stamp,identity:'private-marker'})}
    }
    \(NativeAdminAPI.sameOriginScript)
    """
    var arguments: [String: Any] = ["base":"http://127.0.0.1:8080/demo", "path":"/api/usage/traffic",
                                    "query":"", "method":"GET", "body":NSNull(), "stamp":500]
    let raw = try await web.magpieScript(script, arguments: arguments)
    let text = try XCTUnwrap(raw as? String)
    XCTAssertFalse(text.contains("private-marker"))
    let envelope = try XCTUnwrap(try JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any])
    let safe = try XCTUnwrap(envelope["body"] as? String)
    let sample = try JSONSerialization.jsonObject(with: Data(safe.utf8))
    XCTAssertEqual(NativeUsageTraffic(projection: sample), .counters(up: 4, down: 7, requests: 2, sampledMS: 500))
    for invalid in [0, -1, false, "500", 1.5, NSNull()] as [Any] {
      arguments["stamp"] = invalid
      let bad = try await web.magpieScript(script, arguments: arguments)
      XCTAssertTrue(bad == nil || bad is NSNull)
    }
  }

  @MainActor
  func testYearRecapBridgeDropsRankingsAndChecksRequestedYear() async throws {
    let web = await makeWeb()
    let script = """
    const fetch = async (url, options) => {
      if (url !== 'http://127.0.0.1:8080/demo/api/usage/recap?year=2024' ||
          options.method !== 'GET' || options.credentials !== 'same-origin' || options.cache !== 'no-store') throw new Error('request')
      return {url, status:200, redirected:false, headers:new Headers({'Content-Type':'application/json'}),
        text:async () => JSON.stringify({year:replyYear,years:[2025,2024],from:'2024-02-29',to:'2024-12-31',
          calls:10,days:1,input:12,output:9,cache_read:7,cache_write:3,reasoning:4,cost:0.1,
          models:[{id:'private-marker'}],agents:['private-marker'],providers:[{name:'private-marker'}],
          busiest:{date:'2024-02-29',calls:10,cost:0.1,tokens:120,private:'private-marker'}})}
    }
    \(NativeAdminAPI.sameOriginScript)
    """
    var arguments: [String: Any] = ["base":"http://127.0.0.1:8080/demo", "path":"/api/usage/recap",
                                    "query":"year=2024", "method":"GET", "body":NSNull(), "replyYear":2024]
    let raw = try await web.magpieScript(script, arguments: arguments)
    let text = try XCTUnwrap(raw as? String)
    for key in ["models", "agents", "providers", "private-marker", "reasoning", "cost", "tokens"] {
      XCTAssertFalse(text.contains(key))
    }
    let envelope = try XCTUnwrap(try JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any])
    let safe = try XCTUnwrap(envelope["body"] as? String)
    let obj = try JSONSerialization.jsonObject(with: Data(safe.utf8))
    let report = try XCTUnwrap(NativeUsageRecap(projection: obj, expectedYear: 2024))
    XCTAssertEqual(report.tokenTotal(includingCache: true), 31)
    XCTAssertEqual(report.busiest?.calls, 10)
    arguments["replyYear"] = 2025
    let stale = try await web.magpieScript(script, arguments: arguments)
    XCTAssertTrue(stale == nil || stale is NSNull)
  }

  @MainActor
  func testErrorResponseBodyIsNotReadOrBridged() async throws {
    let web = await makeWeb()
    let script = """
    globalThis.readCount = 0
    const fetch = async url => ({url, status: 403, redirected: false,
      headers: new Headers({'Content-Type':'application/json'}),
      text: async () => { globalThis.readCount += 1; return '{\"error\":\"private-error-marker\"}' }})
    \(NativeAdminAPI.usageRequestsProjectionScript)
    """
    let raw = try await web.magpieScript(script, arguments: [
      "base": "http://127.0.0.1:8080/demo", "period": "30d", "offset": 0, "limit": 100
    ])
    let text = try XCTUnwrap(raw as? String)
    XCTAssertFalse(text.contains("private-error-marker"))
    let envelope = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any])
    XCTAssertEqual(NativeAdminPageModel.safeUsageCount(envelope["status"]), 403)
    XCTAssertEqual(NativeAdminPageModel.safeUsageBoolean(envelope["json"]), false)
    let reads = try await web.magpieScript("return globalThis.readCount")
    XCTAssertEqual(NativeAdminPageModel.safeUsageCount(reads), 0)
  }
}

@MainActor
private final class UsageRequestsPageObserver: NSObject, WKNavigationDelegate {
  private let ready: XCTestExpectation
  init(_ ready: XCTestExpectation) { self.ready = ready; super.init() }
  func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) { ready.fulfill() }
}
