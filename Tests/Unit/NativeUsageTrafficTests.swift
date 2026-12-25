import Foundation
import XCTest
@testable import Magpie

final class NativeUsageTrafficTests: XCTestCase {
  typealias Traffic = NativeUsageTraffic

  func testStrictSampleAndNoGateway() {
    let valid = ["up": 0, "down": 50, "requests": 0, "sampled_ms": 1] as [String: Any]
    XCTAssertEqual(Traffic(projection: valid), .counters(up: 0, down: 50, requests: 0, sampledMS: 1))
    XCTAssertEqual(Traffic(projection: [String: Any]()), .noGateway)
    XCTAssertNil(Traffic(projection: []))
    XCTAssertNil(Traffic(projection: valid.merging(["private": 1]) { _, new in new }))
    XCTAssertNil(Traffic(projection: valid.merging(["sampled_ms": 0]) { _, new in new }))
    for key in valid.keys {
      var row = valid
      row[key] = nil
      XCTAssertNil(Traffic(projection: row))
      for invalid in [true, "4", NSNull(), -1, 1.5, 9_007_199_254_740_992] as [Any] {
        row[key] = invalid
        XCTAssertNil(Traffic(projection: row))
      }
    }
  }

  func testRateUsesGatewayTimeAndThreeSecondWindow() {
    var w = Traffic.Window()
    XCTAssertEqual(w.record(.counters(up: 100, down: 1, requests: 1, sampledMS: 500)), .waiting)
    XCTAssertEqual(w.record(.counters(up: 300, down: 41, requests: 2, sampledMS: 1000)), .live(up: 400, down: 80, requests: 2))
    XCTAssertEqual(w.record(.counters(up: 400, down: 61, requests: 0, sampledMS: 3500)), .live(up: 100, down: 20, requests: 0))
    XCTAssertEqual(w.record(.counters(up: 600, down: 71, requests: 0, sampledMS: 4000)), .live(up: 100, down: 10, requests: 0))
    XCTAssertEqual(w.record(.counters(up: 600, down: 71, requests: 0, sampledMS: 7000)), .idle)
    XCTAssertEqual(w.record(.counters(up: 600, down: 71, requests: 3, sampledMS: 8000)), .live(up: 0, down: 0, requests: 3))
  }

  func testClockAndCounterResetsNeverInventRates() {
    var w = Traffic.Window()
    let a = Traffic.counters(up: 5, down: 6, requests: 0, sampledMS: 20)
    XCTAssertEqual(w.record(a), .waiting)
    XCTAssertEqual(w.record(a), .waiting)
    XCTAssertEqual(w.record(.counters(up: 4, down: 6, requests: 0, sampledMS: 21)), .waiting)
    XCTAssertEqual(w.record(.counters(up: 9, down: 5, requests: 0, sampledMS: 22)), .waiting)
    XCTAssertEqual(w.record(.counters(up: 9, down: 7, requests: 0, sampledMS: 1)), .waiting)
    XCTAssertEqual(w.record(.noGateway), .notServed)
    XCTAssertEqual(w.record(a), .waiting)
    XCTAssertEqual(w.record(nil), .unavailable)
    XCTAssertEqual(w.record(a), .waiting)
    XCTAssertTrue(Traffic.rate(1_250_000).hasSuffix(" MB/s"))
    XCTAssertTrue(Traffic.rate(999.9).hasSuffix(" KB/s"))
    XCTAssertTrue(Traffic.rate(999).hasSuffix(" B/s"))
  }
}
