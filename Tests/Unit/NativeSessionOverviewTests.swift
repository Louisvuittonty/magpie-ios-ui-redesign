import Foundation
import XCTest
@testable import Magpie

final class NativeSessionOverviewTests: XCTestCase {
  private typealias Report = NativeSessionOverview

  private func sample() -> [String: Any] {
    ["count": 3, "median": 40, "p90": 161,
     "days": [2, 3, 1, 1, 0, 1, 3], "messages": [3, 5, 2, 2, 0, 1, 8],
     "output": [12, 18, 5, 4, 0, 0, 104],
     "shape": ["messages": ["edges": [1, 6, 16, 31, 61, 121], "total": 3, "counts": [2, 1, 0, 0, 0, 0]],
               "autonomy": ["edges": [0, 1, 3, 6, 11, 21], "total": 2, "counts": [1, 0, 1, 0, 0, 0]]],
     "top": ["tokens": [["title": "private-marker", "cwd": "/private-marker", "key": "private-marker"]]],
     "tools": ["name": "private-marker"], "skills": ["top": ["private-marker"]]]
  }

  func testSessionOverviewDoesNotAddDailySessionsOrKeepRankings() throws {
    let report = try XCTUnwrap(Report(projection: sample(), period: .week))
    XCTAssertEqual(report.count, 3)
    XCTAssertEqual(report.series(.sessions).reduce(0,+), 11)
    XCTAssertEqual(report.messages, 21)
    XCTAssertEqual(report.output, 143)
    XCTAssertEqual(report.median, 40)
    XCTAssertEqual(report.p90, 161)
    XCTAssertEqual(report.distributions[.autonomy]?.samples, 2)
    XCTAssertEqual(Report.Dimension.autonomy.label(at: 0), "0")
    XCTAssertEqual(Report.Dimension.minutes.label(at: 5), "121+")
    XCTAssertEqual(Report.dayLabel(6), "6 天前")
    XCTAssertFalse(String(reflecting: report).contains("private-marker"))
  }

  func testSessionOverviewEmptyWindowsAndAllowedPeriods() {
    XCTAssertEqual(Report.Period.allCases.map(\.rawValue), [1, 7, 30, 90])
    for period in Report.Period.allCases {
      let n = period.rawValue
      XCTAssertEqual(period.endpoint, "/api/sessions/overview?days=\(n)")
      let zeros = Array(repeating: 0, count: n)
      var raw: [String: Any] = ["count": 0, "median": 0, "p90": 0, "days": zeros, "messages": zeros, "output": zeros]
      XCTAssertEqual(Report(projection: raw, period: period)?.count, 0)
      for other in Report.Period.allCases where other != period {
        XCTAssertNil(Report(projection: raw, period: other))
      }
      raw["p90"] = 1
      XCTAssertNil(Report(projection: raw, period: period))
    }
  }

  func testSessionOverviewRejectsWrongTypesImpossibleCountsAndOverflow() {
    let invalid: [(String, Any)] = [
      ("count", false), ("count", 2), ("median", 162), ("median", -1), ("p90", "99"),
      ("days", [2, 0, 0, true, 0, 0, 2] as [Any]), ("days", [0, 0, 0, 0, 1, 1, 1.5]),
      ("messages", [0, 0, 9_007_199_254_740_991, 1, 0, 0, 0]), ("output", NSNull()),
      ("output", [0, 0, 0, 0, 0, 0, 9_007_199_254_740_992]), ("messages", [0])
    ]
    for (field, value) in invalid {
      var raw = sample()
      raw[field] = value
      XCTAssertNil(Report(projection: raw, period: .week))
    }
  }

  func testSessionOverviewInvalidDistributionsDoNotHideValidTotals() throws {
    let valid = [1, 6, 16, 31, 61, 121]
    for (edges, counts, total) in [([0, 1, 3, 6, 11, 21], [1, 0, 0, 0, 0, 0], 1),
                                    (valid, [1], 1), (valid, [2, 0, 0, 0, 0, 0], 1),
                                    (valid, [4, 0, 0, 0, 0, 0], 4)] {
      var raw = sample()
      raw["shape"] = ["messages": ["edges": edges, "counts": counts, "total": total] as [String: Any]]
      let report = try XCTUnwrap(Report(projection: raw, period: .week))
      XCTAssertNil(report.distributions[.messages])
      XCTAssertEqual(report.count, 3)
    }
  }
}
