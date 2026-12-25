import Foundation
import XCTest
@testable import Magpie

final class NativeUsageSpeedBoardTests: XCTestCase {
  private func item(_ group: Int, requests: Int = 2, rate: Double = 12.5, first: Int = 99,
                    duration: Int = 4500) -> [String: Any] {
    ["group": group, "product": 0, "requests": requests, "rate": rate,
     "measured": rate == 0 ? 0 : 1, "first": first, "duration": duration]
  }

  private func provider(_ group: Int, _ vendor: Int, _ tries: Int, _ failed: Int) -> [String: Any] {
    var row = item(group)
    row["vendor"] = vendor
    row["attempts"] = tries
    row["failures"] = failed
    row["switched"] = 0
    return row
  }

  func testMissingMeasurementsAndStableUnroundedSort() throws {
    let rows = [item(1, requests: 4, rate: 0, first: 0, duration: 0), item(2, rate: 12.52),
                item(3, requests: 3, rate: 12.51), item(4, requests: 4, rate: 12.51)]
    let board = try XCTUnwrap(NativeUsageSpeedBoard(projection: ["combined": rows], total: 13))
    XCTAssertEqual(board.sorted(split: false, metric: .rate, ascending: false).map(\.group), [2, 4, 3, 1])
    XCTAssertEqual(board.sorted(split: false, metric: .rate, ascending: true).map(\.group), [4, 3, 2, 1])
    for key in [NativeUsageSpeedBoard.Metric.first, .duration] {
      for asc in [false, true] {
        XCTAssertEqual(board.sorted(split: false, metric: key, ascending: asc).map(\.group), [4, 3, 2, 1])
      }
    }
    XCTAssertEqual(board.sorted(split: false, metric: .count, ascending: false).map(\.group), [1, 4, 3, 2])
  }

  func testCompareWithinModelAndKeepFailureOnlyProviders() throws {
    var failed = provider(1, 3, 4, 4)
    failed.merge(item(1, requests: 0, rate: 0, first: 0, duration: 0)) { _, new in new }
    let split = [provider(2, 1, 10, 1), provider(1, 2, 4, 1), provider(1, 1, 3, 0), failed]
    let board = try XCTUnwrap(NativeUsageSpeedBoard(projection: ["separate": split], total: 21))
    XCTAssertEqual(board.sorted(split: true, metric: .failures, ascending: false).map(\.id), [1003, 1002, 2001, 1001])
    XCTAssertEqual(board.sorted(split: true, metric: .rate, ascending: true, group: 1).map(\.id), [1002, 1001, 1003])
    XCTAssertEqual(board.providers.last?.attempts?.failureRate, 1)
    XCTAssertNil(board.providers.last?.value(.rate))
  }

  func testRejectsInvalidCountsAndUnknownDataIndependently() throws {
    let good = item(1)
    let invalid: [(String, Any)] = [("group", 0), ("group", 513), ("rate", true), ("rate", Double.infinity),
      ("rate", 0), ("rate", 11000), ("measured", 3), ("first", -1), ("duration", 2.5), ("requests", 0),
      ("product", 5), ("identity", "fixture"), ("first", NSNull())]
    for (key, value) in invalid {
      var bad = good
      bad[key] = value
      let payload = ["combined": [bad], "separate": [provider(1, 1, 3, 1)]]
      let board = try XCTUnwrap(NativeUsageSpeedBoard(projection: payload, total: 3))
      XCTAssertTrue(board.models.isEmpty)
      XCTAssertEqual(board.providers.count, 1)
    }
    for rejected in [[good, good], [good, item(2)], [provider(1, 1, 1, 1)], Array(repeating: good, count: 513)] {
      XCTAssertNil(NativeUsageSpeedBoard(projection: ["combined": rejected], total: 3))
    }
  }

  func testSpeedSnapshotNeverAccumulatesPagesOrCrossesFilters() throws {
    let owner = NativeUsageRequestOwner(document: UUID(), generation: UUID(), period: "today")
    var state = NativeUsageRequestPagination()
    func page(_ offset: Int, _ rate: Double) throws -> NativeUsageRequestPage {
      let row: [String: Any] = ["t": "2026-12-20T00:00:00Z", "result": "completed", "status": 200,
                                "in": 23, "out": 200, "cache_read": 0, "cache_write": 1]
      let raw: [String: Any] = ["period": "today", "total": 3, "offset": offset, "rows": [row],
                                "board": ["combined": [item(1, rate: rate)]]]
      return try XCTUnwrap(NativeUsageRequestPage(projection: raw, expectedPeriod: "today", expectedOffset: offset, limit: 1))
    }
    let first = try XCTUnwrap(state.begin(.first, owner: owner))
    state.finish(first, with: try page(0, 105))
    XCTAssertEqual(state.board?.models.first?.requests, 2)
    let second = try XCTUnwrap(state.begin(.more, owner: owner))
    state.finish(second, with: try page(1, 105))
    XCTAssertEqual(state.board?.models.first?.requests, 2)
    let final = try XCTUnwrap(state.begin(.more, owner: owner))
    state.finish(final, with: try page(2, 104))
    XCTAssertNil(state.board)
    XCTAssertEqual(state.rows.count, 3)
    let refresh = try XCTUnwrap(state.begin(.refresh, owner: owner))
    state.finish(refresh, with: try page(0, 104))
    XCTAssertEqual(state.board?.models.first?.rate, 104)
    let late = try XCTUnwrap(state.begin(.more, owner: owner))
    let filtered = NativeUsageRequestOwner(document: owner.document, generation: owner.generation,
                                           period: owner.period, filter: .failed)
    _ = try XCTUnwrap(state.begin(.first, owner: filtered))
    state.finish(late, with: try page(1, 104))
    XCTAssertNil(state.board)
    XCTAssertTrue(state.rows.isEmpty)
  }
}
