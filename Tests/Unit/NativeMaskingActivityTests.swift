import Foundation
import XCTest
@testable import Magpie

final class NativeMaskingActivityTests: XCTestCase {
  private func week() -> [String: Any] {
    let dates = ["2024-02-26", "2024-02-27", "2024-02-28", "2024-02-29", "2024-03-01", "2024-03-02", "2024-03-03"]
    let days: [[String: Any]] = dates.map {
      ["day": $0, "requests": 1, "n": 4, "distinct": 2, "text": "private-data"]
    }
    return ["requests": 7, "n": 28, "distinct": 3, "blocked": 1, "warned": 9,
            "putBack": 4, "notPutBack": 1, "days": days, "values": [["p": "private-data"]],
            "hours": ["private-data"], "agents": [["name": "private-data"]]]
  }

  @MainActor
  func testMaskingDaysKeepOnlyCountsAndDoNotSumDailyDistinct() {
    let activity = NativeMaskingActivity(response: week(), period: .sevenDays)
    XCTAssertEqual(NativeMaskingPeriod.sevenDays.endpoint, "/api/masking/summary?days=7")
    XCTAssertEqual(NativeMaskingPeriod.thirtyDays.endpoint, "/api/masking/summary?days=30")
    XCTAssertEqual(activity?.days.count, 7)
    XCTAssertEqual(activity?.days.first?.date, "2024-02-26")
    XCTAssertEqual(activity?.days.last?.date, "2024-03-03")
    XCTAssertEqual(activity?.summary.distinct, 3)
    XCTAssertEqual(activity?.summary.warned, 9)
    XCTAssertEqual(activity?.summary.unread, 0)
    XCTAssertEqual(activity?.days.map(NativeMaskingActivity.Metric.distinct.count).reduce(0, +), 14)
    XCTAssertEqual(activity?.days.map(NativeMaskingActivity.Metric.requests.count).reduce(0, +), 7)
    XCTAssertEqual(activity?.days.map(NativeMaskingActivity.Metric.values.count).reduce(0, +), 28)
    XCTAssertFalse(String(reflecting: activity).contains("private-data"))
    XCTAssertNil(NativeMaskingActivity(response: week(), period: .thirtyDays))
  }

  @MainActor
  func testMaskingDaysRejectInvalidDatesTypesAndInconsistentTotals() {
    let badDayFields: [(String, Any)] = [
      ("day", "2024-02-28"), ("day", "2024-03-01"), ("day", "2024-02-30"),
      ("day", "2024-2-29"), ("day", "2025-02-28"), ("day", "2024-02-29\n"),
      ("requests", true), ("requests", 0), ("n", 4.5), ("n", "4"), ("n", -1),
      ("n", 3), ("n", 5), ("n", 9_007_199_254_740_992), ("distinct", 4), ("distinct", NSNull())
    ]
    for (key, value) in badDayFields {
      var raw = week()
      var days = raw["days"] as! [[String: Any]]
      days[3][key] = value
      raw["days"] = days
      XCTAssertNil(NativeMaskingActivity(response: raw, period: .sevenDays))
    }
    let badSummary: [(String, Any)] = [("days", NSNull()), ("blocked", 8), ("distinct", 1),
                                       ("distinct", 15), ("requests", 8), ("n", 27), ("warned", false)]
    for (key, value) in badSummary {
      var raw = week()
      raw[key] = value
      XCTAssertNil(NativeMaskingActivity(response: raw, period: .sevenDays))
    }
  }

  @MainActor
  func testMaskingThirtyDayEmptyWindowHasValidZeroBuckets() {
    let days: [[String: Any]] = (1...30).map {
      ["day": String(format: "2026-11-%02d", $0), "requests": 0, "n": 0, "distinct": 0]
    }
    let raw: [String: Any] = ["days": days, "requests": 0, "n": 0, "distinct": 0, "putBack": 0, "notPutBack": 0]
    let activity = NativeMaskingActivity(response: raw, period: .thirtyDays)
    XCTAssertEqual(activity?.days.count, 30)
    XCTAssertEqual(activity?.summary.requests, 0)
    XCTAssertNil(NativeMaskingActivity(response: raw, period: .sevenDays))
  }
}
