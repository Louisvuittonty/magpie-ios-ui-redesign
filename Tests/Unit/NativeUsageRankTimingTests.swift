import Foundation
import XCTest
@testable import Magpie

final class NativeUsageRankTimingTests: XCTestCase {
  private func row(_ fields: [String: Any], providers: Bool = false) throws -> NativeUsageRankRow {
    var group: [String: Any] = ["id": "fixture-id", "name": "fixture-name", "calls": 10,
      "errors": 1, "canceled": 1, "input": 20, "output": 30_000, "cache_read": 12, "cache_write": 3]
    group.merge(fields) { _, new in new }
    let payload: [String: Any] = ["period": "today", providers ? "providers" : "models": [group]]
    let ranking = try XCTUnwrap(NativeUsageRanking(response: payload, expectedPeriod: "today"))
    return try XCTUnwrap((providers ? ranking.providers : ranking.models)?.first)
  }

  func testWaitAndSingleUseDifferentSampleCounts() throws {
    for providers in [false, true] {
      let entry = try row(["timed": 4, "ttft_ms": 1002, "decode_n": 1, "decode_out": 125,
                           "decode_ms": 1000, "rates": ["s": ["643": 1]]], providers: providers)
      let timing = try XCTUnwrap(entry.timing)
      XCTAssertEqual(timing.firstToken?.milliseconds, 251)
      XCTAssertEqual(timing.firstToken?.samples, 4)
      XCTAssertEqual(timing.rates.count, 1)
      XCTAssertEqual(timing.rates.first?.samples, 1)
      XCTAssertEqual(timing.rates.first?.tokensPerSecond, 125)
      XCTAssertEqual(timing.rates.first?.basis, .single)
      XCTAssertEqual(timing.rates.first?.isFloor, false)
      XCTAssertEqual(entry.tokensIncludingCache, 30_035)
      XCTAssertFalse(String(describing: entry).contains("fixture-"))
    }
  }

  func testWeightedMediansAndSamplePriority() throws {
    // Two middle buckets for measured rates (53 and 117); the floor median
    // is in a repeated bin. Neither is the ratio of the aggregate counts.
    var values: [String: Any] = ["timed": 4, "ttft_ms": 880, "decode_n": 2, "decode_out": 287, "decode_ms": 3000,
      "floor_n": 3, "floor_out": 3000, "floor_ms": 63000,
      "rates": ["s": ["640": 1, "600": 1], "f": ["650": 1, "580": 2]]]
    let ordered = try XCTUnwrap(row(values).timing)
    XCTAssertEqual(ordered.rates.map(\.basis), [.median, .median])
    XCTAssertEqual(ordered.rates.map(\.isFloor), [true, false])
    XCTAssertEqual(ordered.rates.map(\.tokensPerSecond), [36, 85])
    values["floor_n"] = 2
    values["rates"] = ["s": ["640": 1, "600": 1], "f": ["590": 2]]
    let tied = try XCTUnwrap(row(values).timing)
    XCTAssertEqual(tied.rates.map(\.isFloor), [false, true])
    XCTAssertEqual(tied.rates.map(\.tokensPerSecond), [85, 43])
  }

  func testLegacyRatioWithoutInventingASampleCount() throws {
    let legacy = try XCTUnwrap(row(["decode_out": 120, "decode_ms": 2000]).timing)
    XCTAssertNil(legacy.firstToken)
    XCTAssertNil(legacy.rates.first?.samples)
    XCTAssertEqual(legacy.rates.first?.basis, .aggregate)
    XCTAssertEqual(legacy.rates.first?.tokensPerSecond, 60)
    let two = try XCTUnwrap(row(["decode_out": 120, "decode_ms": 2000, "decode_n": 2,
                                 "timed": 2, "ttft_ms": 600]).timing)
    XCTAssertEqual(two.rates.first?.basis, .aggregate)
    XCTAssertEqual(two.rates.first?.samples, 2)
    XCTAssertNil(try row([:]).timing)
  }

  func testInvalidTimingDoesNotHideAValidRankingOrOtherTiming() throws {
    let malformed: [Any] = [true, NSNull(), "bad", [:] as [String: Int], ["s": []],
      ["s": ["600": false]], ["s": ["600": 2.5]], ["s": ["600": 1]],
      ["s": ["600": 2, "610": 1]], ["s": ["600": 2, "610": 0]],
      ["s": ["0600": 2]], ["s": ["866": 2]], ["s": ["-1": 2]], ["s": ["private-name": 2]]]
    for rates in malformed {
      let entry = try row(["timed": 2, "ttft_ms": 70, "decode_out": 120, "decode_ms": 2000,
                           "decode_n": 2, "rates": rates, "floor_n": 1, "floor_out": 1000, "floor_ms": 5000])
      let timing = try XCTUnwrap(entry.timing)
      XCTAssertEqual(entry.calls, 10)
      XCTAssertEqual(timing.firstToken?.milliseconds, 35)
      XCTAssertEqual(timing.rates.map(\.isFloor), [true])
      XCTAssertFalse(String(describing: entry).contains("private-name"))
    }
    for bad in [true, -1, 0.1, "12", NSNull(), NSDecimalNumber(string: "2.000000000000000001"),
                9_007_199_254_740_992] as [Any] {
      XCTAssertNil(try row(["timed": 2, "ttft_ms": bad]).timing)
      XCTAssertNil(try row(["decode_n": bad, "decode_ms": 1000, "decode_out": 250]).timing)
    }
  }

  func testRejectsContradictoryCountsAndFastBursts() throws {
    let rejected: [[String: Any]] = [
      ["timed": 9, "ttft_ms": 1200], ["timed": 0, "ttft_ms": 1], ["timed": 5, "ttft_ms": 3],
      ["decode_n": 1, "decode_ms": 99, "decode_out": 1],
      ["decode_n": 1, "decode_ms": 1000, "decode_out": 10001],
      ["decode_n": 1, "decode_ms": 5000, "decode_out": 30001],
      ["decode_n": 9, "decode_ms": 1000, "decode_out": 100],
      ["decode_n": 6, "decode_ms": 3200, "decode_out": 150, "floor_n": 3, "floor_ms": 60000, "floor_out": 4200]
    ]
    for fields in rejected { XCTAssertNil(try row(fields).timing) }
    let valid = try row(["timed": 1, "ttft_ms": 110, "decode_n": 2, "decode_out": 400, "decode_ms": 2000])
    XCTAssertEqual(valid.timing?.firstToken?.milliseconds, 110)
    XCTAssertEqual(valid.timing?.rates, [])
  }

  func testLargeCountIsNotExpandedIntoIndividualSamples() throws {
    let n = 1_000_000_000
    let entry = try row(["calls": n + 2, "output": n, "timed": n, "ttft_ms": 2 * n, "decode_n": n,
                         "decode_ms": 1000 * n, "decode_out": n, "rates": ["s": ["400": n]]])
    XCTAssertEqual(entry.timing?.rates.first?.tokensPerSecond, 1)
    XCTAssertEqual(entry.timing?.rates.first?.samples, n)
  }
}
