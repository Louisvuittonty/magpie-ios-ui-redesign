import Foundation
import XCTest
@testable import Magpie

final class NativeMemoryActivityTests: XCTestCase {
  private func report(_ days: Int = 7, recorded: Bool = true, active: Int = 2,
                      candidates: Int = 1, first: [String: Any] = [:]) -> [String: Any] {
    var rows: [[String: Any]] = (1...days).map {
      ["day": String(format: "2026-11-%02d", $0), "recorded": recorded]
    }
    rows[0].merge(first) { _, new in new }
    return ["days": rows, "active": active, "candidates": candidates, "used": 0]
  }

  func testMemoryRatesCountSearchesNotReturnedMemoriesAndCleanupIncludesDepartures() throws {
    let raw = report(first: ["searches": 10, "found": 3, "recalled": 22, "cleaned": ["you": 9]])
    let stats = try XCTUnwrap(NativeMemoryStats(object: raw, expectedDays: 7))
    XCTAssertEqual(stats.hitRate, 0.3)
    XCTAssertEqual(stats.cleanupRate, 0.75)
    XCTAssertEqual(stats.recordedDays, 7)
    XCTAssertEqual(stats.backfilledDays, 0)
    let en = Locale(identifier: "en_US")
    XCTAssertEqual(NativeMemoryStats.rateLabel(stats.hitRate, locale: en), "30%")
    XCTAssertEqual(NativeMemoryStats.rateLabel(1.0 / 3, locale: en), "33.3%")
    XCTAssertEqual(NativeMemoryStats.rateLabel(0.000001, locale: en), "<0.1%")
    XCTAssertEqual(NativeMemoryStats.rateLabel(0.999999, locale: en), ">99.9%")
  }

  func testMemoryRatesDistinguishNoObservationsFromRecordedZero() throws {
    let noPopulation = try XCTUnwrap(NativeMemoryStats(object: report(active: 0, candidates: 0)))
    XCTAssertNil(noPopulation.hitRate)
    XCTAssertNil(noPopulation.cleanupRate)
    XCTAssertEqual(NativeMemoryStats.rateLabel(nil), "—")
    let noneFound = try XCTUnwrap(NativeMemoryStats(object: report(first: ["searches": 2])))
    XCTAssertEqual(noneFound.hitRate, 0)
    XCTAssertEqual(noneFound.cleanupRate, 0)
    let noData = try XCTUnwrap(NativeMemoryStats(object: report(recorded: false)))
    XCTAssertNil(noData.cleanupRate)
    XCTAssertEqual(noData.recordedDays, 0)
    let allLeft = report(active: 0, candidates: 0, first: ["cleaned": ["expiry": 1]])
    XCTAssertEqual(NativeMemoryStats(object: allLeft)?.cleanupRate, 1)
  }

  func testMemoryPartialWindowHasOnlyCoverageCountsAndNoDates() throws {
    var raw = report(first: ["recorded": false, "backfilled": true, "created": ["imported": 4], "secret": "private-data"])
    raw["since"] = "2026-11-02"
    let stats = try XCTUnwrap(NativeMemoryStats(object: raw, expectedDays: 7))
    XCTAssertEqual(stats.recordedDays, 6)
    XCTAssertEqual(stats.backfilledDays, 1)
    XCTAssertEqual(stats.createdTotal, 4)
    XCTAssertFalse(String(reflecting: stats).contains("2026-11"))
    XCTAssertFalse(String(reflecting: stats).contains("private-data"))
    raw["since"] = "2026-11-04"
    XCTAssertNil(NativeMemoryStats(object: raw))
    var gap = report()
    var rows = try XCTUnwrap(gap["days"] as? [[String: Any]])
    rows[6]["day"] = "2026-11-09"
    gap["days"] = rows
    XCTAssertNil(NativeMemoryStats(object: gap))
    rows[6]["day"] = "2026-11-07"
    rows[3]["recorded"] = false
    gap["days"] = rows
    XCTAssertNil(NativeMemoryStats(object: gap))
  }

  func testMemoryPeriodRetryAndStaleResponses() throws {
    var activity = NativeMemoryActivity()
    let document = UUID()
    let month = try XCTUnwrap(NativeMemoryStats(object: report(30)))
    let week = try XCTUnwrap(NativeMemoryStats(object: report()))
    XCTAssertNil(activity.select(.sevenDays, document: document))
    let first = activity.open(document: document)
    XCTAssertEqual(first.period.endpoint, "/api/memory/stats?days=30")
    XCTAssertNil(activity.select(.sevenDays, document: document))
    activity.finish(first, document: document, stats: month)
    XCTAssertEqual(activity.stats, month)
    XCTAssertNil(activity.select(.thirtyDays, document: document))
    XCTAssertNil(activity.select(nil, document: document))
    XCTAssertNil(activity.select(.sevenDays, document: UUID()))
    let next = try XCTUnwrap(activity.select(.sevenDays, document: document))
    XCTAssertEqual(next.period.endpoint, "/api/memory/stats?days=7")
    XCTAssertNil(activity.stats)
    activity.finish(next, document: document, stats: month)
    XCTAssertNil(activity.stats)
    let retry = try XCTUnwrap(activity.select(nil, document: document))
    activity.finish(next, document: document, stats: week)
    XCTAssertEqual(activity.pending, retry)
    XCTAssertNil(activity.stats)
    activity.finish(retry, document: document, stats: week)
    XCTAssertEqual(activity.stats, week)
    let old = activity.open(document: document)
    activity.invalidate()
    let current = activity.open(document: document)
    activity.finish(old, document: document, stats: week)
    XCTAssertNil(activity.stats)
    XCTAssertEqual(activity.pending, current)
    XCTAssertEqual(activity.isBound, true)
    activity.finish(current, document: UUID(), stats: week)
    XCTAssertEqual(activity.isBound, false)
    XCTAssertNil(activity.pending)
    XCTAssertNil(activity.stats)
    XCTAssertNil(activity.select(nil, document: document))
  }
}
