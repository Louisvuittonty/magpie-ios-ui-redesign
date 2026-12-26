import Foundation
import XCTest
@testable import Magpie

final class NativeProviderWeightTests: XCTestCase {
  private typealias WeightPool = NativeProviderPoolDetails
  private typealias WeightRow = [String: Any]

  func testWeightSharesUseSavedRouteAndIndependentDenominators() {
    let logins: [WeightRow] = [["user": "Private-A", "active": true, "on": false],
                               ["user": "Private-B", "active": false, "on": true],
                               ["user": "Private-C", "active": false, "on": true, "paused": true]]
    let keys: [WeightRow] = [["active": true, "on": true, "weight": 0], ["active": false, "on": true, "weight": 7],
                             ["active": false, "on": false, "weight": 700]]
    var row: WeightRow = ["routing": "weight", "keyList": keys, "account": ["agent": "sample", "logins": logins] as WeightRow,
                          "accountWeights": ["private-a": 3, "private-c": 99]]
    let pool = WeightPool(row)
    XCTAssertEqual(pool.members.map { $0.weight?.value }, [3, 1, nil, 1, 7, nil])
    XCTAssertEqual(pool.members.map { $0.weight?.percent }, [75, 25, nil, 13, 88, nil])
    XCTAssertEqual(pool.rows(.weighted).map(\.id), ["login.1", "key.2"])
    XCTAssertEqual(pool.rows(.weighted, kind: .key).first?.weight?.percent, 88)
    XCTAssertTrue(pool.rows(.full).isEmpty)
    XCTAssertTrue(pool.rows(.held).isEmpty)
    XCTAssertFalse(String(reflecting: pool).lowercased().contains("private-"))
    row["routing"] = "rotate"
    XCTAssertTrue(WeightPool(row).members.allSatisfy { $0.weight == nil })
    row["routing"] = "weight"; row["keyList"] = [keys[0], keys[2]]
    XCTAssertNil(WeightPool(row).members[3].weight)
  }

  func testWeightsDoNotGuessClaudeQuotaOrRetainExpiredLoginText() {
    let logins: [WeightRow] = [["user": "A", "active": true, "on": true], ["user": "B", "active": false, "on": true],
                                ["user": "C", "active": false, "on": true, "lapsed": "private-note"]]
    func make(_ noUsage: Bool) -> WeightPool {
      let account: WeightRow = ["agent": "claude", "logins": logins, "noUsage": noUsage]
      return WeightPool(["routing": "weight", "account": account, "accountWeights": ["a": 9, "c": 21]])
    }
    let unknown = make(false)
    XCTAssertEqual(unknown.members.map { $0.weight?.value }, [9, 1, nil])
    XCTAssertTrue(unknown.members.allSatisfy { $0.weight?.percent == nil })
    XCTAssertEqual(unknown.members[0].weight?.description, "路由权重 9")
    XCTAssertFalse(String(reflecting: unknown).contains("private-note"))
    XCTAssertEqual(make(true).members.map { $0.weight?.percent }, [90, 10, nil])
  }

  func testWeightInvalidityAndTruncationAreLocalToOneKind() {
    let key: WeightRow = ["on": true, "active": false, "weight": 1000]
    let logins: [WeightRow] = [["user": "A", "on": true, "active": true], ["user": "a", "on": true, "active": false]]
    let row: WeightRow = ["routing": "weight", "keyList": [key, key], "account": ["logins": logins], "accountWeights": ["a": 2]]
    let pool = WeightPool(row)
    XCTAssertEqual(pool.unavailableWeights, [.login])
    XCTAssertEqual(pool.rows(.weighted).map(\.id), ["key.1", "key.2"])
    XCTAssertEqual(pool.members.last?.weight?.percent, 50)
    for raw in [true, -1, "1", 1001, 4.5, NSNull()] as [Any] {
      var bad = key
      bad["weight"] = raw
      let invalid = WeightPool(["routing": "weight", "keyList": [key, bad]])
      XCTAssertEqual(invalid.unavailableWeights, [.key])
      XCTAssertTrue(invalid.rows(.weighted).isEmpty)
      XCTAssertEqual(invalid.rows(.standby).count, 2)
    }
    let truncated = WeightPool(["routing": "weight", "keyList": Array(repeating: key, count: 513)])
    XCTAssertTrue(truncated.truncated)
    XCTAssertTrue(truncated.rows(.weighted).isEmpty)
    XCTAssertEqual(truncated.unavailableWeights, [.key])
  }
}
