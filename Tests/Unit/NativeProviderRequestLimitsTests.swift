import Foundation
import XCTest
@testable import Magpie

final class NativeProviderRequestLimitsTests: XCTestCase {
  private typealias Policy = NativeProviderRequestLimits
  private typealias LimitsPool = NativeProviderPoolDetails
  private typealias Fields = [String: Any]

  func testLimitsRespectNullExplicitZeroAndPluginDefaults() throws {
    XCTAssertNil(Policy(["rateNow": 2, "rateWindows": [["rate": 3]]]))
    let base = try XCTUnwrap(Policy(["maxConcurrency": NSNull(), "maxAccounts": NSNull()]))
    XCTAssertEqual(base.requests?.description, "不限")
    XCTAssertEqual(base.accounts?.source, .standard)
    XCTAssertEqual(base.perMinute, 0)
    XCTAssertEqual(base.sessions, 0)
    XCTAssertEqual(base.firstToken, 0)
    XCTAssertEqual(base.queue, .enabled(size: 0, wait: 0))
    XCTAssertFalse(base.incomplete)
    var fields: Fields = ["maxConcurrency": NSNull(), "maxAccounts": NSNull(), "pluginConcurrency": 4, "pluginAccounts": 2]
    XCTAssertEqual(Policy(fields)?.requests, .init(count: 4, source: .plugin))
    XCTAssertEqual(Policy(fields)?.accounts, .init(count: 2, source: .plugin))
    fields["maxConcurrency"] = 0; fields["maxAccounts"] = 0
    XCTAssertEqual(Policy(fields)?.requests?.description, "不限 · 供应商设置")
    XCTAssertEqual(Policy(fields)?.accounts, .init(count: 0, source: .provider))
    fields["maxConcurrency"] = false; fields["maxAccounts"] = 1001
    let broken = try XCTUnwrap(Policy(fields))
    XCTAssertNil(broken.requests)
    XCTAssertNil(broken.accounts)
    XCTAssertTrue(broken.incomplete)
    XCTAssertNil(Policy(["maxRPM": 10])?.requests)
  }

  func testQueueAndRateWaitAreIndependentEvenWithNoQueue() throws {
    for disabled in [true, false] {
      for (wait, rateWait) in [(0, 120), (1, 1), (119, 119), (120, 120), (121, 120), (3600, 120)] {
        let limits = try XCTUnwrap(Policy(["queueLimit": 50, "queueWait": wait, "noQueue": disabled,
                                            "maxRPM": 90, "maxSessions": 5, "firstToken": 15]))
        XCTAssertEqual(limits.rateWait, rateWait)
        XCTAssertEqual(limits.sessions, 5)
        XCTAssertEqual(limits.perMinute, 90)
        XCTAssertEqual(limits.firstToken, 15)
        XCTAssertEqual(limits.queue, disabled ? .disabled : .enabled(size: 50, wait: wait))
        XCTAssertFalse(limits.incomplete)
      }
    }
    XCTAssertNil(Policy(["maxRPM": 0, "queueWait": 20])?.rateWait)
    XCTAssertEqual(Policy(["noQueue": 1])?.queue, .unknown)
    XCTAssertNil(Policy(["noQueue": true, "queueWait": -1, "maxRPM": 4])?.rateWait)
    XCTAssertEqual(Policy(["queueLimit": true, "queueWait": 1])?.queue, .enabled(size: nil, wait: 1))
  }

  func testRequestLimitBoundariesRejectBadNumbersAndKeepOtherFacts() throws {
    let bounds = ["queueLimit": 10_000, "queueWait": 3600, "firstToken": 600, "maxRPM": 10_000,
                  "maxSessions": 1000, "maxAccounts": 1000, "maxConcurrency": 1000]
    for (name, maxValue) in bounds {
      for value in [0, maxValue] {
        let policy = try XCTUnwrap(Policy([name: value]))
        XCTAssertFalse(policy.incomplete)
        switch name {
        case "maxConcurrency": XCTAssertEqual(policy.requests?.count, value)
        case "maxAccounts": XCTAssertEqual(policy.accounts?.count, value)
        case "firstToken": XCTAssertEqual(policy.firstToken, value)
        case "maxRPM": XCTAssertEqual(policy.perMinute, value)
        case "maxSessions": XCTAssertEqual(policy.sessions, value)
        case "queueWait": XCTAssertEqual(policy.queue, .enabled(size: 0, wait: value))
        default: XCTAssertEqual(policy.queue, .enabled(size: value, wait: 0))
        }
      }
      let invalid: [Any] = [maxValue + 1, -1, 3.5, "0", true, Double.infinity, Double.nan]
      for bad in invalid {
        let policy = try XCTUnwrap(Policy([name: bad]))
        XCTAssertTrue(policy.incomplete)
        if name != "maxRPM" { XCTAssertEqual(policy.perMinute, 0) }
      }
    }
  }

  func testImageLimitsDistinguishMissingUnsetAndMalformedFields() throws {
    // Older responses carry neither field: no image rows and no new warning.
    let legacy = try XCTUnwrap(Policy(["maxConcurrency": 2, "maxRPM": 30]))
    XCTAssertNil(legacy.images)
    XCTAssertTrue(legacy.hasOtherLimits)
    XCTAssertFalse(legacy.incomplete)
    XCTAssertEqual(legacy.perMinute, 30)
    XCTAssertNil(Policy(["id": "relay", "rateNow": 2]))

    // A response with only image fields has a policy, but no concurrency rows
    // to invent a limit, a source or an unlimited default for.
    let imagesOnly = try XCTUnwrap(Policy(["maxImages": ["*": 8]]))
    XCTAssertFalse(imagesOnly.hasOtherLimits)
    XCTAssertEqual(imagesOnly.images, .init(general: 8, overrides: 0, side: 0))
    XCTAssertNil(imagesOnly.requests)
    XCTAssertNil(imagesOnly.accounts)
    XCTAssertFalse(imagesOnly.incomplete)
    let sideOnly = try XCTUnwrap(Policy(["imageSide": 1024]))
    XCTAssertFalse(sideOnly.hasOtherLimits)
    XCTAssertEqual(sideOnly.images, .init(general: 0, overrides: 0, side: 1024))
    XCTAssertNil(sideOnly.requests)
    XCTAssertFalse(sideOnly.incomplete)

    // "*" is every model of the provider; 0 or an absent map is none set.
    for (raw, general, overrides) in [([:] as Fields, 0, 0), (["*": 0] as Fields, 0, 0),
                                      (["*": 1] as Fields, 1, 0), (["*": 1000] as Fields, 1000, 0),
                                      (["*": 8, "other": 12] as Fields, 8, 1),
                                      (["other": 12] as Fields, 0, 1)] {
      let policy = try XCTUnwrap(Policy(["maxImages": raw]))
      XCTAssertEqual(policy.images?.general, general, "\(raw)")
      XCTAssertEqual(policy.images?.overrides, overrides, "\(raw)")
      XCTAssertFalse(policy.incomplete, "\(raw)")
      XCTAssertFalse(policy.hasOtherLimits, "\(raw)")
    }
    XCTAssertEqual(Policy(["maxImages": ["*": 8, "a": 12, "b": 1, "c": 1000]])?.images?.overrides, 3)
    // A cap of 0 is dropped when saved, so it is not a model's own cap.
    XCTAssertEqual(Policy(["maxImages": ["*": 8, "a": 0, "b": 2]])?.images?.overrides, 1)

    // imageSide 0 sends images as they came; a saved size is 256...8192.
    for good in [0, 256, 1024, 8192] {
      let policy = try XCTUnwrap(Policy(["imageSide": good, "maxSessions": 3]))
      XCTAssertEqual(policy.images?.side, good)
      XCTAssertEqual(policy.images?.general, 0)
      XCTAssertEqual(policy.images?.overrides, 0)
      XCTAssertFalse(policy.incomplete)
      XCTAssertEqual(policy.sessions, 3)
    }
    // A malformed size never hides an independent field or a good cap.
    for bad in [255, 8193, -1, 1.5, "1024", true, NSNull(), 100_000, 9_007_199_254_740_992.0] as [Any] {
      let policy = try XCTUnwrap(Policy(["imageSide": bad, "maxImages": ["*": 8, "a": 2], "maxRPM": 5]))
      XCTAssertNil(policy.images?.side, "\(bad)")
      XCTAssertEqual(policy.images?.general, 8, "\(bad)")
      XCTAssertEqual(policy.images?.overrides, 1, "\(bad)")
      XCTAssertTrue(policy.incomplete, "\(bad)")
      XCTAssertEqual(policy.perMinute, 5, "\(bad)")
    }
    // A malformed general cap leaves the other field readable.
    for caps in [["*": 1001], ["*": -1], ["*": 1.5], ["*": "8"], ["*": true], ["*": NSNull()]] as [Fields] {
      let policy = try XCTUnwrap(Policy(["maxImages": caps, "imageSide": 768, "maxRPM": 7]))
      XCTAssertNil(policy.images?.general, "\(caps)")
      XCTAssertEqual(policy.images?.overrides, 0, "\(caps)")
      XCTAssertEqual(policy.images?.side, 768, "\(caps)")
      XCTAssertTrue(policy.incomplete, "\(caps)")
      XCTAssertEqual(policy.perMinute, 7, "\(caps)")
    }
    // maxImages that is not a map at all cannot be read either way.
    for raw in ["8", 8, NSNull(), true, ["*"]] as [Any] {
      let policy = try XCTUnwrap(Policy(["maxImages": raw, "imageSide": 512]))
      XCTAssertNil(policy.images?.general, "\(raw)")
      XCTAssertNil(policy.images?.overrides, "\(raw)")
      XCTAssertEqual(policy.images?.side, 512, "\(raw)")
      XCTAssertTrue(policy.incomplete, "\(raw)")
    }
    // A model id or value that could not have been saved makes every override
    // count untrustworthy, but the general cap and the size stay.
    for caps in [["a": 1001], ["a": -1], ["a": 1.5], ["a": "8"], ["a": true], ["a": NSNull()],
                 ["*": 8, "a": 1001], ["\u{0007}": 8], [" padded": 8], ["": 8],
                 [String(repeating: "m", count: 513): 8]] as [Fields] {
      let policy = try XCTUnwrap(Policy(["maxImages": caps, "imageSide": 768]))
      XCTAssertNil(policy.images?.overrides, "\(caps)")
      XCTAssertEqual(policy.images?.side, 768, "\(caps)")
      XCTAssertTrue(policy.incomplete, "\(caps)")
    }
    XCTAssertEqual(Policy(["maxImages": ["*": 8, "a": 1001]])?.images?.general, 8)
    // Past 8,192 entries the map is not walked: no count is claimed.
    var wide: Fields = [:]
    for i in 0..<8193 { wide["m\(i)"] = 1 }
    let capped = try XCTUnwrap(Policy(["maxImages": wide, "imageSide": 900]))
    XCTAssertEqual(capped.images?.general, 0)
    XCTAssertNil(capped.images?.overrides)
    XCTAssertEqual(capped.images?.side, 900)
    XCTAssertTrue(capped.incomplete)
    wide["m8192"] = nil
    wide["m8191"] = nil
    wide["*"] = 7
    let fitted = try XCTUnwrap(Policy(["maxImages": wide]))
    XCTAssertEqual(fitted.images?.general, 7)
    XCTAssertEqual(fitted.images?.overrides, 8191)
    XCTAssertFalse(fitted.incomplete)
  }

  @MainActor func testImageLimitsNeverRetainModelIDsOrLearnedCaps() throws {
    let model = "private-image-model"
    let response: Fields = ["maxImages": ["*": 8, model: 12], "imageSide": 1500,
                            "gateway": ["imageCaps": [model: 4]], "imageCaps": [model: 4]]
    let policy = try XCTUnwrap(Policy(response))
    XCTAssertEqual(policy.images, .init(general: 8, overrides: 1, side: 1500))
    XCTAssertFalse(policy.incomplete)
    let safe = String(reflecting: policy)
    for text in [model, "gateway", "imageCaps", "maxImages", "12"] {
      XCTAssertFalse(safe.contains(text), text)
    }
    // The same anonymous values come through the inventory view.
    let inventory = NativeProviderInventory(["providers": [["id": "relay", "maxImages": ["*": 8, model: 12],
                                                            "imageSide": 1500] as Fields]])
    let limits = try XCTUnwrap(inventory.limits(for: "relay"))
    XCTAssertEqual(limits.images, .init(general: 8, overrides: 1, side: 1500))
    XCTAssertFalse(limits.hasOtherLimits)
    XCTAssertFalse(String(reflecting: limits).contains(model))
  }

  @MainActor func testLaneFiltersKeepMemberSourceLoadAndQueueSeparate() throws {
    let logins: [Fields] = [["user": "Fixture@Example", "on": true, "active": true]]
    let keys: [Fields] = [["id": "alpha", "on": true, "active": true], ["id": "beta", "on": true, "active": false],
                          ["id": "gamma", "on": true, "active": false]]
    let row: Fields = ["id": "relay", "pluginConcurrency": 4, "maxConcurrency": 2, "account": ["logins": logins],
                       "accountConcurrency": ["alpha": 0, "beta": 1], "keyList": keys]
    let lanes: Fields = ["relay@fixture@example": ["busy": 2, "waiting": 1, "limit": 19],
                         "relay#alpha": ["busy": 4, "waiting": 0, "limit": 1], "relay#beta": ["busy": 0, "waiting": 2],
                         "relay": ["busy": 8, "waiting": 9], "other#gamma": ["busy": 8, "waiting": 1],
                         "relay@gamma": ["busy": 10, "waiting": 3]]
    let result: Fields = ["providers": [row], "gateway": ["lanes": lanes]]
    let inventory = NativeProviderInventory(result)
    let policy = try XCTUnwrap(inventory.limits(for: "relay"))
    XCTAssertEqual(policy.unassigned, .init(busy: 8, waiting: 9))
    let pool = try XCTUnwrap(inventory.pool(for: "relay"))
    XCTAssertEqual(pool.rows(.full).map(\.id), ["login.1"])
    XCTAssertEqual(pool.rows(.running).map(\.id), ["login.1", "key.1"])
    XCTAssertEqual(pool.rows(.queued).map(\.id), ["login.1", "key.2"])
    XCTAssertEqual(pool.rows(.individual).map(\.id), ["key.1", "key.2"])
    XCTAssertEqual(pool.rows(.individual, kind: .login).count, 0)
    XCTAssertEqual(pool.rows(.queued, kind: .key).map(\.id), ["key.2"])
    XCTAssertTrue(pool.rows(.held).isEmpty)
    XCTAssertTrue(pool.rows(.rest).isEmpty)
    XCTAssertEqual(pool.attentionCount, 0)
    XCTAssertEqual(pool.members[1].lane?.limit, .init(count: 0, source: .member))
    XCTAssertEqual(pool.members[2].lane?.load, .init(busy: 0, waiting: 2))
    XCTAssertNil(pool.members[3].lane?.load)
    XCTAssertEqual(pool.members[3].lane?.description, "并发上限：2 · 供应商设置")
    let safe = String(reflecting: pool) + String(reflecting: policy)
    for name in ["fixture@", "alpha", "beta", "gamma", "relay#", "relay@"] {
      XCTAssertFalse(safe.lowercased().contains(name))
    }
    let duplicates = NativeProviderInventory(["providers": [row, row], "gateway": ["lanes": lanes]] as Fields)
    XCTAssertNil(duplicates.pool(for: "relay"))
    XCTAssertNil(duplicates.limits(for: "relay"))
  }

  func testMissingOrInvalidLaneNeverBecomesIdleOrFull() throws {
    let key: Fields = ["id": "private", "on": true, "active": true]
    var row: Fields = ["id": "relay", "keyList": [key], "maxConcurrency": 2]
    let missing = try XCTUnwrap(LimitsPool(row).members.first?.lane)
    XCTAssertNil(missing.load)
    XCTAssertFalse(missing.incomplete)
    let readings: [Any] = [true, -1, "0", NSNull(), 1.5, ["busy": false, "waiting": 1] as Fields,
                          ["busy": 4, "waiting": -1], ["busy": 4], ["waiting": 0], ["busy": 2, "waiting": 0.5] as Fields]
    for raw in readings {
      let pool = LimitsPool(row, lanes: ["relay#private": raw])
      XCTAssertNil(pool.members.first?.lane?.load)
      XCTAssertEqual(pool.rows(.incomplete).map(\.id), ["key.1"])
      XCTAssertTrue(pool.rows(.full).isEmpty)
      XCTAssertTrue(pool.rows(.queued).isEmpty)
      XCTAssertTrue(pool.rows(.running).isEmpty)
      XCTAssertFalse(pool.members[0].invalidSummary)
    }
    let zero = LimitsPool(row, lanes: ["relay#private": ["busy": 0, "waiting": 0]])
    XCTAssertEqual(zero.members.first?.lane?.load, .init(busy: 0, waiting: 0))
    for value in [false, -1, NSNull(), 2.1, 1001, "8"] as [Any] {
      row["accountConcurrency"] = ["private": value]
      let pool = LimitsPool(row, lanes: ["relay#private": ["busy": 2, "waiting": 3]])
      XCTAssertNil(pool.members[0].lane?.limit)
      XCTAssertEqual(pool.rows(.incomplete).count, 1)
      XCTAssertEqual(pool.rows(.running).count, 1)
      XCTAssertEqual(pool.rows(.queued).count, 1)
      XCTAssertTrue(pool.rows(.full).isEmpty)
      XCTAssertTrue(pool.rows(.individual).isEmpty)
    }
  }

  func testAmbiguousMembersAndTruncatedTailNeverReceiveLoads() {
    let ref: Fields = ["user": "Sample", "active": true, "on": true]
    let duplicate: Fields = ["user": "SAMPLE", "active": false, "on": true]
    var logins: [Fields] = [ref]
    let lanes: Fields = ["relay@sample": ["busy": 4, "waiting": 1]]
    func make() -> LimitsPool {
      LimitsPool(["id": "relay", "account": ["logins": logins], "accountConcurrency": ["sample": 2]], lanes: lanes)
    }
    XCTAssertEqual(make().rows(.full).map(\.id), ["login.1"])
    logins.append(duplicate)
    let doubled = make()
    XCTAssertTrue(doubled.rows(.running).isEmpty)
    XCTAssertTrue(doubled.rows(.individual).isEmpty)
    XCTAssertEqual(doubled.rows(.incomplete).count, 2)
    logins = [ref] + (1...511).map { ["user": "distinct-\($0)", "active": false, "on": true] as Fields } + [duplicate]
    let truncated = make()
    XCTAssertEqual(truncated.members.count, 512)
    XCTAssertTrue(truncated.truncated)
    XCTAssertTrue(truncated.rows(.full).isEmpty)
    XCTAssertTrue(truncated.rows(.queued).isEmpty)
    XCTAssertEqual(truncated.rows(.incomplete).map(\.id), ["login.1"])
    logins = [ref] + Array(repeating: duplicate, count: 8192)
    XCTAssertTrue(make().rows(.running).isEmpty)
  }

  func testLaneMapUsesExactKeysNotCanonicalEquivalenceOrProviderSuffixes() {
    let login: Fields = ["user": "Caf\u{00e9}", "on": true, "active": true]
    let lanes: Fields = ["relay@cafe\u{0301}": ["busy": 3, "waiting": 1]]
    let account: Fields = ["logins": [login]]
    let row: Fields = ["id": "relay", "account": account, "maxConcurrency": 2, "accountConcurrency": ["cafe\u{0301}": 3]]
    let pool = LimitsPool(row, lanes: lanes)
    XCTAssertTrue(pool.rows(.running).isEmpty)
    XCTAssertTrue(pool.rows(.individual).isEmpty)
    XCTAssertEqual(pool.rows(.incomplete).count, 1)
    let key: Fields = ["id": "id", "on": true, "active": true]
    let malformed: Fields = ["id": "relay@other", "keyList": [key], "maxConcurrency": 2]
    let collision: Fields = ["relay@other#id": ["busy": 3, "waiting": 1], "relay@other": ["busy": 2, "waiting": 0]]
    XCTAssertNil(Policy(malformed, lanes: collision)?.unassigned)
    XCTAssertTrue(LimitsPool(malformed, lanes: collision).rows(.running).isEmpty)
  }
}
