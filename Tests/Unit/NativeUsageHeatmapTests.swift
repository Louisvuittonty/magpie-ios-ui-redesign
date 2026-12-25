import Foundation
import XCTest
@testable import Magpie

final class NativeUsageHeatmapTests: XCTestCase {
  private func make(_ days: [Any], from: String = "2024-01-01", to: String = "2025-01-05") -> NativeUsageHeatmap? {
    NativeUsageHeatmap(projection: ["from": from, "to": to, "days": days, "provider": "hidden-marker"])
  }

  func testHeatmapRestoresSparseLeapDaysAndPreservesHandedOnTokens() throws {
    let result = try XCTUnwrap(make([
      ["date": "2024-01-01", "calls": 2, "tokens": 0, "cost": "hidden-marker"],
      ["date": "2024-02-29", "calls": 0, "tokens": 2],
      ["date": "2025-01-05", "calls": 3, "tokens": 8, "name": "hidden-marker"]
    ]))
    XCTAssertEqual(result.days.count, 371)
    XCTAssertEqual(result.days[59].date, "2024-02-29")
    XCTAssertEqual(result.days[60].date, "2024-03-01")
    XCTAssertEqual(result.days[60].calls, 0)
    XCTAssertEqual(result.requestDays, 2)
    XCTAssertEqual(result.tokens, 10)
    XCTAssertEqual(result.calls, 5)
    XCTAssertEqual(result.levels(.calls)[59], 0)
    XCTAssertEqual(result.levels(.tokens)[59], 1)
    XCTAssertEqual(result.days.last?.week, 52)
    XCTAssertEqual(result.monthStarts.count, 13)
    XCTAssertFalse(String(reflecting: result).contains("hidden-marker"))
  }

  func testHeatmapRequiresMondayAndCompletePriorWeeksButNotFutureDays() throws {
    let empty = try XCTUnwrap(make([], to: "2024-12-30"))
    XCTAssertEqual(empty.days.count, 365)
    XCTAssertEqual(empty.days.last?.date, "2024-12-30")
    XCTAssertEqual(empty.requestDays, 0)
    XCTAssertTrue(empty.levels(.tokens).allSatisfy { $0 == 0 })
    XCTAssertNil(make([], to: "2024-12-29"))
    XCTAssertNil(make([], to: "2025-01-06"))
    XCTAssertNil(make([], from: "2024-01-02"))
    XCTAssertNil(make([], from: "2024-01-01T00:00:00Z"))
    XCTAssertNil(make([], to: "2024-13-01"))
    XCTAssertNil(make([], from: "2023-02-29"))
    XCTAssertNil(make([false]))
    XCTAssertNil(NativeUsageHeatmap(projection: ["from": "2024-01-01", "to": "2025-01-05"]))
  }

  func testHeatmapRejectsMalformedUnsortedRepeatedDatesAndUnsafeCounts() {
    func row(_ date: String, _ calls: Any = 1, _ tokens: Any = 1) -> [String: Any] {
      ["date": date, "calls": calls, "tokens": tokens]
    }
    let first = "2024-01-01", second = "2024-01-02"
    for date in ["2023-12-31", "2024-02-30", "2024-2-01", "2025-01-06", "2024-01-01\n"] {
      XCTAssertNil(make([row(date)]))
    }
    XCTAssertNil(make([row(first), row(first)]))
    XCTAssertNil(make([row(second), row(first)]))
    XCTAssertNil(make(Array(repeating: row(first), count: 372)))
    for bad: Any in [true, NSNull(), -1, 0.5, "3", 9_007_199_254_740_992] as [Any] {
      XCTAssertNil(make([row(first, bad)]))
      XCTAssertNil(make([row(first, 1, bad)]))
    }
    let max = 9_007_199_254_740_991
    XCTAssertNil(make([row(first, 1, max), row(second)]))
    XCTAssertNil(make([row(first, max), row(second)]))
  }

  func testHeatmapLevelsExcludeZerosUseQuartilesAndRespectTies() {
    XCTAssertEqual(NativeUsageHeatmap.shades([0, 1, 2, 3, 4]), [0, 1, 2, 3, 4])
    XCTAssertEqual(NativeUsageHeatmap.shades([0, 1, 2, 3, 4, 5, 6, 7, 8]), [0, 1, 1, 1, 2, 2, 3, 3, 4])
    XCTAssertEqual(NativeUsageHeatmap.shades([0] + Array(repeating: 1, count: 8)), [0] + Array(repeating: 4, count: 8))
    XCTAssertEqual(NativeUsageHeatmap.shades([0, 1, 9_007_199_254_740_991]), [0, 1, 4])
  }
}
