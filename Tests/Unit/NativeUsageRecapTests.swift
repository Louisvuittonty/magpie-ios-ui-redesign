import Foundation
import XCTest
@testable import Magpie

final class NativeUsageRecapTests: XCTestCase {
  private var valid: [String: Any] {
    ["year": 2024, "years": [2025, 2024], "from": "2024-02-29", "to": "2024-12-31",
     "calls": 6, "days": 3, "input": 4200, "output": 60, "cache_read": 200, "cache_write": 40,
     "busiest": ["date": "2024-07-10", "calls": 3] as [String: Any]]
  }

  private func empty(_ year: Int) -> NativeUsageRecap? {
    NativeUsageRecap(projection: ["year": year, "years": [2025, 2024], "from": "", "to": "\(year)-12-31",
      "calls": 0, "days": 0, "input": 1, "output": 0, "cache_read": 0, "cache_write": 0] as [String: Any], expectedYear: year)
  }

  func testRecapCountsLeapDayAndHonorsOverviewTokenModes() throws {
    let report = try XCTUnwrap(NativeUsageRecap(projection: valid, expectedYear: 2024))
    XCTAssertEqual(report.from, "2024-02-29")
    XCTAssertEqual(report.years, [2025, 2024])
    XCTAssertEqual(report.calls, 6)
    XCTAssertEqual(report.days, 3)
    XCTAssertEqual(report.busiest, .init(date: "2024-07-10", calls: 3))
    XCTAssertEqual(report.tokenTotal(includingCache: false), 4260)
    XCTAssertEqual(report.tokenTotal(includingCache: true), 4500)
    var huge = valid
    huge["cache_read"] = 9_007_199_254_740_991
    let overflow = try XCTUnwrap(NativeUsageRecap(projection: huge, expectedYear: 2024))
    XCTAssertNil(overflow.tokenTotal(includingCache: true))
    XCTAssertEqual(overflow.tokenTotal(includingCache: false), 4260)
    let noCalls = try XCTUnwrap(empty(2025))
    XCTAssertEqual(noCalls.calls, 0)
    XCTAssertNil(noCalls.busiest)
  }

  func testOnlyARecapWithACountedPeakCanOpenItsDay() throws {
    let calendar = NativeUsageCalendarOwner(document: UUID(), generation: UUID(), kind: .recap)
    let heatmap = NativeUsageCalendarOwner(document: calendar.document, generation: calendar.generation, kind: .heatmap)
    let report = try XCTUnwrap(NativeUsageRecap(projection: valid, expectedYear: 2024))
    let first = try XCTUnwrap(report.dayRequest(for: calendar))
    let next = try XCTUnwrap(report.dayRequest(for: calendar))
    XCTAssertNotEqual(first.id, next.id)
    XCTAssertEqual(first.calendar, calendar)
    XCTAssertEqual(first.period, "2024-07-10..2024-07-10")
    XCTAssertTrue(NativeUsageRequestPage.supports(first.period))
    XCTAssertNil(report.dayRequest(for: heatmap))
    XCTAssertNil(empty(2024)?.dayRequest(for: calendar))
  }

  func testRejectsInvalidMetadataBeforeDisplay() {
    func reject(_ key: String, _ value: Any) {
      var source = valid
      source[key] = value
      XCTAssertNil(NativeUsageRecap(projection: source, expectedYear: 2024))
    }
    XCTAssertNil(NativeUsageRecap(projection: valid, expectedYear: 2025))
    for key in ["calls", "days", "input", "output", "cache_read", "cache_write"] {
      for value in [true, "4", NSNull(), -1, 1.5, 9_007_199_254_740_992] as [Any] { reject(key, value) }
    }
    for years in [[], [2024, 2024], [2024, 2025], [2025], [2026, 2024], [2026, 2025, 2024]] {
      reject("years", years)
    }
    for from in ["", "2024-02-30", "2023-12-31", "2024-12-30", "2024-02-29Z"] { reject("from", from) }
    reject("to", "2024-11-30")
    reject("calls", 0)
    reject("days", 0)
    reject("days", 5)
    reject("models", [])
    for value in [0, 1, 5, 7] { reject("busiest", ["date": "2024-10-01", "calls": value] as [String: Any]) }
    reject("busiest", ["date": "2024-02-28", "calls": 3] as [String: Any])
    reject("busiest", ["date": "2024-07-10", "calls": 3, "cost": 8] as [String: Any])
    XCTAssertNil(NativeUsageRecap.endpoint(year: 999))
    XCTAssertNil(NativeUsageRecap.endpoint(year: 10_000))
    XCTAssertEqual(NativeUsageRecap.endpoint(year: 2024), "/api/usage/recap?year=2024")
  }

  func testJanuaryFallbackAndExplicitSelections() throws {
    let zone = try XCTUnwrap(TimeZone(secondsFromGMT: 0))
    let formatter = ISO8601DateFormatter()
    let jan = try XCTUnwrap(formatter.date(from: "2025-01-31T23:59:59Z"))
    XCTAssertEqual(NativeUsageRecap.initialYear(at: jan, zone: zone), 2024)
    XCTAssertEqual(NativeUsageRecap.initialYear(at: jan.addingTimeInterval(1), zone: zone), 2025)
    var model = NativeUsageRecapSelection(initialYear: 2024)
    let first = model.request
    model.finish(first, with: empty(2024))
    XCTAssertEqual(model.request.year, 2025)
    XCTAssertNil(model.result)
    let current = model.request
    model.finish(current, with: empty(2025))
    XCTAssertEqual(model.result?.year, 2025)
    model.select(2019)
    XCTAssertEqual(model.request, current)
    model.select(2024)
    XCTAssertNotEqual(model.request, first)
    model.finish(model.request, with: empty(2024))
    XCTAssertEqual(model.result?.year, 2024)
    XCTAssertFalse(model.failed)
  }

  func testLateYearSwitchAndRetryCannotReplaceNewReport() throws {
    var model = NativeUsageRecapSelection(initialYear: 2024)
    let report = try XCTUnwrap(NativeUsageRecap(projection: valid, expectedYear: 2024))
    model.finish(model.request, with: report)
    XCTAssertEqual(model.result, report)
    model.select(2025)
    let stale = model.request
    model.select(2024)
    model.select(2025)
    XCTAssertNotEqual(model.request, stale)
    model.finish(stale, with: empty(2025))
    XCTAssertNil(model.result)
    let failed = model.request
    model.finish(failed, with: report)
    XCTAssertTrue(model.failed)
    model.retry()
    XCTAssertFalse(model.failed)
    model.finish(failed, with: nil)
    XCTAssertFalse(model.failed)
    model.finish(model.request, with: empty(2025))
    XCTAssertEqual(model.result?.year, 2025)
  }
}
