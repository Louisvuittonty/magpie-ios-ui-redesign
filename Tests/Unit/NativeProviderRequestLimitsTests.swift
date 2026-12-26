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

  func testPricingMissingZeroAndMalformedValuesStayDistinct() throws {
    XCTAssertNil(NativeProviderPricing([:]))
    XCTAssertNil(NativeProviderPricing(["id": "provider-only"]))

    let base = try XCTUnwrap(NativeProviderPricing(["priceRate": 0.8]))
    XCTAssertEqual(base.listFactor, 0.8)
    XCTAssertEqual(base.currentFactor, 0.8)
    XCTAssertEqual(base.windowCount, 0)
    XCTAssertEqual(base.scopedWindowCount, 0)
    XCTAssertFalse(base.incomplete)
    let explicitZero = try XCTUnwrap(NativeProviderPricing(["priceRate": 0.8, "rateNow": 0]))
    XCTAssertEqual(explicitZero.currentFactor, 0.8)
    let defaultBase = try XCTUnwrap(NativeProviderPricing(["priceRate": 0, "rateNow": 0]))
    XCTAssertEqual(defaultBase.listFactor, 1)
    XCTAssertEqual(defaultBase.currentFactor, 1)
    let omittedNowWithWindow = try XCTUnwrap(NativeProviderPricing(["rateWindows": [[
      "start": "09:00", "end": "10:00", "rate": 2
    ]]]))
    XCTAssertEqual(omittedNowWithWindow.currentFactor, 1)
    XCTAssertEqual(omittedNowWithWindow.windowCount, 1)

    let malformedNow = try XCTUnwrap(NativeProviderPricing(["priceRate": 0.75, "rateNow": "0.5"]))
    XCTAssertEqual(malformedNow.listFactor, 0.75)
    XCTAssertNil(malformedNow.currentFactor)
    XCTAssertTrue(malformedNow.incomplete)
    let nullNow = try XCTUnwrap(NativeProviderPricing(["priceRate": 0.75, "rateNow": NSNull()]))
    XCTAssertNil(nullNow.currentFactor)
    XCTAssertTrue(nullNow.incomplete)
    let malformedBase = try XCTUnwrap(NativeProviderPricing(["priceRate": true, "rateNow": 0]))
    XCTAssertNil(malformedBase.listFactor)
    XCTAssertNil(malformedBase.currentFactor)
    XCTAssertTrue(malformedBase.incomplete)
    let nullBase = try XCTUnwrap(NativeProviderPricing(["priceRate": NSNull()]))
    XCTAssertNil(nullBase.listFactor)
    XCTAssertNil(nullBase.currentFactor)
    XCTAssertTrue(nullBase.incomplete)
    let overPrecise = try XCTUnwrap(NativeProviderPricing(["rateNow": 0.0000001]))
    XCTAssertNil(overPrecise.currentFactor)
    XCTAssertTrue(overPrecise.incomplete)
    for bad in [true, "0.5", NSNull(), -1, 1_000_000.1, Double.infinity, Double.nan, 0.0000001] as [Any] {
      let parsed = try XCTUnwrap(NativeProviderPricing(["priceRate": 0.8, "rateNow": bad]))
      XCTAssertNil(parsed.currentFactor, "\(bad)")
      XCTAssertEqual(parsed.listFactor, 0.8)
      XCTAssertTrue(parsed.incomplete, "\(bad)")
    }
    for bad in [true, NSNull(), -1, 1000.001, 0.0001, Double.infinity, Double.nan] as [Any] {
      let parsed = try XCTUnwrap(NativeProviderPricing(["priceRate": bad, "rateNow": 0]))
      XCTAssertNil(parsed.listFactor, "\(bad)")
      XCTAssertNil(parsed.currentFactor, "\(bad)")
      XCTAssertTrue(parsed.incomplete, "\(bad)")
    }
  }

  func testPricingWindowValidationAndSafePrecisionMatchUpstream() throws {
    let allDays: Fields = ["start": " \n9:00\t", "end": " 24:00 ", "rate": 1.25,
                           "days": [0, 1, 2, 3, 4, 5, 6, 0, 0], "models": [" scoped-model "]]
    let overnight: Fields = ["start": "22:00", "end": "02:00", "rate": 0.125, "days": [6]]
    let windows = try XCTUnwrap(NativeProviderPricing(["rateWindows": [allDays, overnight]]))
    XCTAssertEqual(windows.windowCount, 2)
    XCTAssertEqual(windows.scopedWindowCount, 1)
    XCTAssertFalse(windows.incomplete)
    XCTAssertEqual(NativeProviderPricing.factor(0.125), "0.125×")
    XCTAssertEqual(NativeProviderPricing.current(0.000001), "0.000001×")
    XCTAssertEqual(NativeProviderPricing.current(0.01), "0.01×")

    for invalid in [
      ["start": "24:00", "end": "24:00", "rate": 1],
      ["start": "09:00", "end": "09:00", "rate": 1],
      ["start": "09:00", "end": "24:01", "rate": 1],
      ["start": "25:00", "end": "26:00", "rate": 1],
      ["start": "９:00", "end": "10:00", "rate": 1],
      ["start": "09:00", "end": "10:00", "rate": 0],
      ["start": "09:00", "end": "10:00", "rate": 0.0001],
      ["start": "09:00", "end": "10:00", "rate": 1000.001],
      ["start": "09:00", "end": "10:00", "rate": 1, "days": [7]],
      ["start": "09:00", "end": "10:00", "rate": 1, "days": [true]],
      ["start": "09:00", "end": "10:00", "rate": 1, "models": [" \n "]]
    ] as [Fields] {
      let parsed = NativeProviderPricing(["rateWindows": [invalid]])
      XCTAssertNil(parsed?.windowCount, "\(invalid)")
      XCTAssertTrue(parsed?.incomplete == true, "\(invalid)")
    }
    let tooMany = (0..<9).map { _ in ["start": "09:00", "end": "10:00", "rate": 1] as Fields }
    XCTAssertNil(NativeProviderPricing.windows(tooMany).count)

    let independent = try XCTUnwrap(NativeProviderPricing([
      "priceRate": true,
      "rateWindows": [["start": "bad", "end": "10:00", "rate": 1]],
      "rateNow": 0.000001
    ]))
    XCTAssertNil(independent.listFactor)
    XCTAssertNil(independent.windowCount)
    XCTAssertEqual(independent.currentFactor, 0.000001)
    XCTAssertEqual(NativeProviderPricing.current(independent.currentFactor!), "0.000001×")
    XCTAssertTrue(independent.incomplete)
    let cannotInfer = try XCTUnwrap(NativeProviderPricing([
      "rateWindows": [["start": "bad", "end": "10:00", "rate": 1]], "rateNow": 0
    ]))
    XCTAssertNil(cannotInfer.currentFactor)
  }

  func testRelayReadIntervalRequiresConversionAndIsIndependentOfFactors() throws {
    typealias Relay = NativeProviderKeyRateFactorSummary
    XCTAssertNil(Relay(["rateReadHours": 12]))
    XCTAssertNil(Relay(["keyRateFactors": ["k": 2], "rateReadHours": 0])?.readInterval)
    for top in [0, "bad", NSNull(), false, -1] as [Any] {
      XCTAssertNil(Relay(["topUpRate": top, "rateReadHours": 12])?.readInterval)
      XCTAssertNil(Relay(["topUpRate": top])?.readInterval)
    }
    XCTAssertEqual(Relay(["topUpRate": 1])?.readInterval, .standard)
    XCTAssertEqual(Relay(["topUpRate": 1, "rateReadHours": 0])?.readInterval, .standard)
    XCTAssertEqual(Relay(["topUpRate": 1])?.readInterval?.displayText, "6 小时（默认）")
    XCTAssertEqual(Relay(["topUpRate": 1, "rateReadHours": 6])?.readInterval?.displayText, "6 小时（已设置）")
    let readCount = try XCTUnwrap(Relay([
      "topUpRate": 1, "keyGroupRates": ["key-a": 0, "key-b": 2.5],
      "keyRateFactors": ["key-a": 1.25]
    ]))
    XCTAssertEqual(readCount.readKeyCount, 2)
    XCTAssertEqual(readCount.factorCount, 1)
    XCTAssertFalse(readCount.incomplete)
    let badGroupSnapshot = try XCTUnwrap(Relay([
      "topUpRate": 1, "keyGroupRates": NSNull(), "keyRateFactors": ["key-a": 1.25]
    ]))
    XCTAssertNil(badGroupSnapshot.readKeyCount)
    XCTAssertEqual(badGroupSnapshot.factorCount, 1)
    XCTAssertTrue(badGroupSnapshot.incomplete)
    XCTAssertEqual(Relay(["topUpRate": 1, "rateReadHours": NSNull()])?.readInterval?.displayText, "无法读取")
    for hours in 1...168 {
      let summary = try XCTUnwrap(Relay(["topUpRate": 1, "rateReadHours": hours, "keyRateFactors": "bad"]))
      XCTAssertTrue(summary.incomplete)
      XCTAssertEqual(summary.readInterval, .configured(hours))
    }
    for raw in [true, false, 0.5, 6.0000001, "6", "", NSNull(), -1, 169, UInt64.max,
                Double.nan, Double.infinity, -Double.infinity, [6]] as [Any] {
      let summary = try XCTUnwrap(Relay(["topUpRate": 0.0001, "rateReadHours": raw,
                                         "keyRateFactors": ["private": 1.2345]]))
      XCTAssertEqual(summary.readInterval, .unreadable)
      XCTAssertEqual(summary.factorCount, 1)
      XCTAssertFalse(summary.incomplete)
    }
  }

  func testRelayKeyRateFactorSummaryCountsOnlyValidFactorsWhenTopUpIsSet() throws {
    XCTAssertNil(NativeProviderKeyRateFactorSummary([:]))
    let summary = try XCTUnwrap(NativeProviderKeyRateFactorSummary([
      "topUpRate": 0.0714,
      "keyRateFactors": ["private-key-a": 1.25, "private-key-b": 0.8]
    ]))
    XCTAssertEqual(summary.conversionConfigured, true)
    XCTAssertEqual(summary.factorCount, 2)
    XCTAssertFalse(summary.incomplete)
    let fourDecimals = try XCTUnwrap(NativeProviderKeyRateFactorSummary([
      "topUpRate": 0.0001, "keyRateFactors": ["four-decimals": 1.2345, "neutral": 1]
    ]))
    XCTAssertEqual(fourDecimals.factorCount, 1)
    XCTAssertFalse(fourDecimals.incomplete)
    XCTAssertFalse(String(reflecting: summary).contains("private-key"))
    let noFactors = try XCTUnwrap(NativeProviderKeyRateFactorSummary(["topUpRate": 0.07]))
    XCTAssertEqual(noFactors.conversionConfigured, true)
    XCTAssertEqual(noFactors.factorCount, 0)
    let disabled = try XCTUnwrap(NativeProviderKeyRateFactorSummary([
      "topUpRate": 0, "keyRateFactors": ["key": 1.25]
    ]))
    XCTAssertEqual(disabled.conversionConfigured, false)
    XCTAssertNil(disabled.factorCount)
    XCTAssertNil(disabled.readKeyCount)
    XCTAssertNil(disabled.readInterval)
    XCTAssertFalse(disabled.incomplete)
    for bad in [Double.nan, Double.infinity, -1, 1000.0001, 0.00001, true, "0.07", NSNull()] as [Any] {
      let invalid = try XCTUnwrap(NativeProviderKeyRateFactorSummary(["topUpRate": bad]))
      XCTAssertNil(invalid.conversionConfigured, "\(bad)")
      XCTAssertNil(invalid.factorCount, "\(bad)")
      XCTAssertTrue(invalid.incomplete, "\(bad)")
    }
    let mixed = try XCTUnwrap(NativeProviderKeyRateFactorSummary([
      "topUpRate": 0.07, "keyRateFactors": ["valid": 1.25, "one": 1, "bad": "1.25", "out": 1000.0001]
    ]))
    XCTAssertEqual(mixed.factorCount, 1)
    XCTAssertTrue(mixed.incomplete)
    for factors: Fields in [
      ["key": 0], ["key": -1], ["key": 1000.0001],
      ["key": 0.00001], ["key": true], ["key": "1.25"],
      [" Key ": 1.25, "key": 0.8]
    ] {
      let invalid = try XCTUnwrap(NativeProviderKeyRateFactorSummary(["topUpRate": 0.07, "keyRateFactors": factors]))
      XCTAssertTrue(invalid.incomplete, "\(factors)")
      XCTAssertFalse(String(reflecting: invalid).contains("private-key"))
      if factors.count == 1 { XCTAssertEqual(invalid.factorCount, 0) }
      else { XCTAssertNil(invalid.factorCount) }
    }
    let unknownConversion = try XCTUnwrap(NativeProviderKeyRateFactorSummary(["topUpRate": "bad", "keyRateFactors": ["key": 1.25]]))
    XCTAssertNil(unknownConversion.conversionConfigured)
    XCTAssertNil(unknownConversion.factorCount)
    XCTAssertTrue(unknownConversion.incomplete)
    let tooMany = Dictionary(uniqueKeysWithValues: (0..<513).map { ("key-\($0)", 1.25) })
    let truncated = try XCTUnwrap(NativeProviderKeyRateFactorSummary(["topUpRate": 0.07, "keyRateFactors": tooMany]))
    XCTAssertNil(truncated.factorCount)
    XCTAssertTrue(truncated.incomplete)
  }

  func testEndpointPriceOverrideSummaryUsesOnlyFourProviderAPIs() throws {
    XCTAssertNil(NativeProviderEndpointPriceSummary([:]))
    let valid = try XCTUnwrap(NativeProviderEndpointPriceSummary([
      "endpointPriceRates": ["chat": 0.5, "gemini": 2.25]
    ]))
    XCTAssertEqual(valid.overrideCount, 2)
    XCTAssertFalse(valid.incomplete)
    let empty = try XCTUnwrap(NativeProviderEndpointPriceSummary(["endpointPriceRates": NSNull()]))
    XCTAssertEqual(empty.overrideCount, 0)
    XCTAssertFalse(empty.incomplete)
    for bad: Fields in [
      ["chat": 0], ["responses": -1], ["anthropic": 1000.001],
      ["gemini": 0.0001], ["chat": true], ["chat": "0.5"],
      ["embedding": 2], ["Chat": 2], ["chat": 1.0001, "responses": 2]
    ] {
      let invalid = try XCTUnwrap(NativeProviderEndpointPriceSummary(["endpointPriceRates": bad]))
      XCTAssertNil(invalid.overrideCount, "\(bad)")
      XCTAssertTrue(invalid.incomplete, "\(bad)")
    }
  }

  func testKeyPriceOverrideSummaryCountsOnlyValidAnonymousExplicitRates() throws {
    XCTAssertNil(NativeProviderKeyPriceSummary([:]))
    let summary = try XCTUnwrap(NativeProviderKeyPriceSummary([
      "keyPriceRates": ["private-key-A": 0.75, "private-key-B": 1000.0]
    ]))
    XCTAssertEqual(summary.overrideCount, 2)
    XCTAssertFalse(summary.incomplete)
    XCTAssertFalse(String(reflecting: summary).contains("private-key"))
    let empty = try XCTUnwrap(NativeProviderKeyPriceSummary(["keyPriceRates": NSNull()]))
    XCTAssertEqual(empty.overrideCount, 0)
    XCTAssertFalse(empty.incomplete)
    for bad: Fields in [
      ["private-key": 0], ["private-key": -1], ["private-key": 1000.001],
      ["private-key": 0.0001], ["private-key": true], ["private-key": "0.5"],
      [" Key ": 1, "key": 2]
    ] {
      let invalid = try XCTUnwrap(NativeProviderKeyPriceSummary(["keyPriceRates": bad]))
      XCTAssertNil(invalid.overrideCount)
      XCTAssertTrue(invalid.incomplete)
      XCTAssertFalse(String(reflecting: invalid).contains("private-key"))
    }
    let tooMany = Dictionary(uniqueKeysWithValues: (0..<513).map { ("key-\($0)", 1.25) })
    let truncated = try XCTUnwrap(NativeProviderKeyPriceSummary(["keyPriceRates": tooMany]))
    XCTAssertNil(truncated.overrideCount)
    XCTAssertTrue(truncated.incomplete)
  }

  func testBillingCategoryUsesOnlyCanonicalServerEnumAndExactExplicitChoice() throws {
    XCTAssertNil(NativeProviderBilling([:]))
    let plan = try XCTUnwrap(NativeProviderBilling(["billing": "plan", "billingKind": "plan"]))
    XCTAssertEqual(plan.kind, .plan)
    XCTAssertEqual(plan.source, .user)
    XCTAssertFalse(plan.incomplete)
    let explicitWithoutSnapshot = try XCTUnwrap(NativeProviderBilling(["billing": "payg"]))
    XCTAssertEqual(explicitWithoutSnapshot.kind, .payg)
    XCTAssertEqual(explicitWithoutSnapshot.source, .user)
    let inferred = try XCTUnwrap(NativeProviderBilling(["billingKind": "payg"]))
    XCTAssertEqual(inferred.kind, .payg)
    XCTAssertEqual(inferred.source, .upstream)
    let mixed = try XCTUnwrap(NativeProviderBilling(["billing": "", "billingKind": "mixed"]))
    XCTAssertEqual(mixed.kind, .mixed)
    XCTAssertEqual(mixed.source, .upstream)
    let unknown = try XCTUnwrap(NativeProviderBilling(["billing": "", "billingKind": ""]))
    XCTAssertNil(unknown.kind)
    XCTAssertFalse(unknown.incomplete)

    for bad: Fields in [
      ["billingKind": "private-unknown-kind"], ["billingKind": 9], ["billingKind": NSNull()],
      ["billing": "private-unknown-kind"], ["billing": "mixed", "billingKind": "mixed"],
      ["billing": "plan", "billingKind": "payg"], ["billing": NSNull()],
      ["billing": true, "billingKind": "plan"]
    ] {
      let result = try XCTUnwrap(NativeProviderBilling(bad))
      XCTAssertNil(result.kind, "\(bad)")
      XCTAssertNil(result.source, "\(bad)")
      XCTAssertTrue(result.incomplete, "\(bad)")
      XCTAssertFalse(String(reflecting: result).contains("private-unknown-kind"))
    }
  }

  @MainActor func testPricingInventoryIsAnonymousAndOutsideSearchOrSave() throws {
    let privateModel = "private-pricing-window-model"
    var row: Fields = [
      "id": "relay", "name": "Relay", "preset": "", "chat": "https://example.invalid/chat",
      "responses": "", "anthropic": "", "gemini": "", "catalog": "", "proxy": "",
      "takesListOff": true, "routing": "rotate", "affinity": "session", "ready": true, "off": false,
      "unlisted": false, "searches": false, "pinUpstream": true, "unredacted": false,
      "noModels": false, "freeOnly": false, "bestInFamily": false, "countFree": false,
      "fallback": [], "keyList": [], "key": ["set": false, "masked": ""], "headers": [String: String](),
      "chosen": ["selected-model"], "match": [],
      "models": [["id": "selected-model", "name": "Selected", "on": true, "free": false]],
      "priceRate": 0.75, "rateNow": 0.5, "billing": "", "billingKind": "mixed",
      "keyPriceRates": ["private-key-only": 0.75],
      "endpointPriceRates": ["chat": 0.8, "gemini": 1.25],
      "rateReadHours": 167, "keyGroupRates": ["private-group": 7.6543],
      "topUpRate": 0.0714, "keyRateFactors": ["private-relay-factor-key": 1.25],
      "rateWindows": [["start": "09:00", "end": "10:00", "rate": 1.5, "models": [privateModel]]]
    ]
    let response: Fields = ["providers": [row]]
    let inventory = NativeProviderInventory(response)
    let pricing = try XCTUnwrap(inventory.priceSnapshot(for: "relay"))
    let billing = try XCTUnwrap(inventory.billing(for: "relay"))
    XCTAssertEqual(billing.kind, .mixed)
    XCTAssertEqual(billing.source, .upstream)
    XCTAssertFalse(billing.incomplete)
    let keyRateSummary = try XCTUnwrap(inventory.keyPriceSummary(for: "relay"))
    XCTAssertEqual(keyRateSummary.overrideCount, 1)
    XCTAssertFalse(String(reflecting: keyRateSummary).contains("private-key-only"))
    let endpointSummary = try XCTUnwrap(inventory.endpointPriceSummary(for: "relay"))
    XCTAssertEqual(endpointSummary.overrideCount, 2)
    XCTAssertFalse(endpointSummary.incomplete)
    XCTAssertNil(NativeProviderInventory(response, includePools: false).endpointPriceSummary(for: "relay"))
    XCTAssertNil(NativeProviderInventory(["providers": [row, row]]).endpointPriceSummary(for: "relay"))
    XCTAssertNil(NativeProviderInventory(response, includePools: false).keyPriceSummary(for: "relay"))
    XCTAssertNil(NativeProviderInventory(["providers": [row, row]]).keyPriceSummary(for: "relay"))
    let factorSummary = try XCTUnwrap(inventory.keyRateFactorSummary(for: "relay"))
    XCTAssertEqual(factorSummary.conversionConfigured, true)
    XCTAssertEqual(factorSummary.factorCount, 1)
    XCTAssertFalse(String(reflecting: factorSummary).contains("private-relay-factor-key"))
    XCTAssertNil(NativeProviderInventory(response, includePools: false).keyRateFactorSummary(for: "relay"))
    XCTAssertNil(NativeProviderInventory(["providers": [row, row]]).keyRateFactorSummary(for: "relay"))
    XCTAssertNil(NativeProviderInventory(response, includePools: false).billing(for: "relay"))
    XCTAssertNil(NativeProviderInventory(["providers": [row, row]]).billing(for: "relay"))
    XCTAssertEqual(pricing.listFactor, 0.75)
    XCTAssertEqual(pricing.currentFactor, 0.5)
    XCTAssertEqual(pricing.windowCount, 1)
    XCTAssertEqual(pricing.scopedWindowCount, 1)
    XCTAssertFalse(String(reflecting: pricing).contains(privateModel))
    XCTAssertNil(NativeProviderInventory(response, includePools: false).priceSnapshot(for: "relay"))
    XCTAssertNil(NativeProviderInventory(["providers": [row, row]]).priceSnapshot(for: "relay"))

    let sanitized = NativeAdminPageModel.sanitizedProviderResponse(response, inventory: inventory)
    let visible = String(decoding: try JSONSerialization.data(withJSONObject: sanitized), as: UTF8.self)
    for field in ["priceRate", "rateNow", "rateWindows", "billingKind", "keyPriceRates", "endpointPriceRates", "topUpRate", "keyRateFactors", "rateReadHours", "keyGroupRates", "private-group", privateModel, "private-key-only", "private-relay-factor-key"] { XCTAssertFalse(visible.contains(field), field) }
    let safeRows = (sanitized as? Fields)?["providers"] as? [Fields] ?? []
    let record = NativeAdminRecord.provider(id: "relay-0", title: "Relay", values: try XCTUnwrap(safeRows.first))
    XCTAssertTrue(NativeAdminRecord.matching([record], query: privateModel).isEmpty)

    var edit = NativeProviderDraft(record: record)
    edit.name = "Renamed"
    XCTAssertEqual(factorSummary.readInterval, .configured(167))
    XCTAssertTrue(NativeAdminRecord.matching([record], query: "167").isEmpty)
    for text in ["private-", "7.6543", "0.0714", "1.25"] {
      XCTAssertFalse(String(reflecting: factorSummary).contains(text))
    }
    row["rateReadHours"] = 6
    let changed: Fields = ["providers": [row]]
    XCTAssertEqual(NativeProviderInventory(changed).keyRateFactorSummary(for: "relay")?.readInterval, .configured(6))
    let projected = NativeAdminPageModel.sanitizedProviderResponse(changed, inventory: NativeProviderInventory(changed))
    let originalJSON = try JSONSerialization.data(withJSONObject: sanitized, options: .sortedKeys)
    let changedJSON = try JSONSerialization.data(withJSONObject: projected, options: .sortedKeys)
    XCTAssertEqual(originalJSON, changedJSON)
    let hoursOnly = NativeProviderInventory(changed, includePools: false)
    let rename = try XCTUnwrap(inventory.plan(edit, operation: .save, refreshed: hoursOnly))
    XCTAssertEqual(rename.body["name"] as? String, "Renamed")
    for field in ["rateReadHours", "keyGroupRates", "keyRateFactors", "topUpRate"] {
      XCTAssertNil(rename.body[field], field)
    }
    row["priceRate"] = 0.25
    row["rateNow"] = 0.75
    row["rateWindows"] = [["start": "22:00", "end": "02:00", "rate": 2, "models": ["another-private-model"]]]
    let reread = NativeProviderInventory(["providers": [row]], includePools: false)
    let save = try XCTUnwrap(inventory.plan(edit, operation: .save, refreshed: reread))
    for field in ["priceRate", "rateNow", "rateWindows", "billingKind", "keyPriceRates", "endpointPriceRates", "topUpRate", "keyRateFactors", "rateReadHours", "keyGroupRates", "private-group", privateModel, "private-key-only", "private-relay-factor-key", "another-private-model"] {
      XCTAssertNil(save.body[field], field)
    }
    row["name"] = "Renamed"
    XCTAssertTrue(NativeProviderInventory.acknowledges(save, response: ["providers": [row]]))
  }

  func testPricingThreeDecimalProductsSurviveJSONAtSixDecimalPrecision() throws {
    func gridText(_ scaled: Int64, places: Int) -> String {
      let scale: Int64 = places == 6 ? 1_000_000 : 1_000
      let whole = scaled / scale
      let remainder = scaled % scale
      guard remainder != 0 else { return "\(whole)×" }
      var digits = String(remainder)
      if digits.count < places {
        digits = String(repeating: "0", count: places - digits.count) + digits
      }
      while digits.hasSuffix("0") { digits.removeLast() }
      return "\(whole).\(digits)×"
    }
    func roundTrip(_ fields: Fields) throws -> Fields {
      let data = try JSONSerialization.data(withJSONObject: fields)
      return try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? Fields)
    }

    let bases: [Int64] = [1, 7, 333, 1000, 512_002, 999_999, 1_000_000]
    var windows: [Int64] = [1, 7, 333, 667, 1000, 53_839, 512_002, 999_999, 1_000_000]
    for m in stride(from: Int64(1_007), through: 1_000_000, by: 49_993) { windows.append(m) }
    var rows: [Fields] = []
    var pairs: [(Int64, Int64)] = []
    for base in bases {
      for window in windows {
        let baseFactor = Double(base) / 1000
        let windowFactor = Double(window) / 1000
        rows.append([
          "priceRate": baseFactor,
          "rateWindows": [["start": "09:00", "end": "10:00", "rate": windowFactor]],
          "rateNow": baseFactor * windowFactor
        ])
        pairs.append((base, window))
      }
    }
    let decoded = try roundTrip(["rows": rows])
    let decodedRows = try XCTUnwrap(decoded["rows"] as? [Fields])
    XCTAssertEqual(decodedRows.count, pairs.count)
    for (pair, row) in zip(pairs, decodedRows) {
      let parsed = try XCTUnwrap(NativeProviderPricing(row), "\(pair)")
      XCTAssertFalse(parsed.incomplete, "\(pair)")
      XCTAssertEqual(parsed.windowCount, 1, "\(pair)")
      XCTAssertEqual(parsed.listFactor.map(NativeProviderPricing.factor), gridText(pair.0, places: 3), "\(pair)")
      XCTAssertEqual(parsed.currentFactor.map(NativeProviderPricing.current), gridText(pair.0 * pair.1, places: 6), "\(pair)")
    }

    let namedBase = Double(512_002) / 1000
    let namedRow = try roundTrip([
      "priceRate": namedBase,
      "rateWindows": [["start": "09:00", "end": "10:00", "rate": 1000]],
      "rateNow": namedBase * 1000
    ])
    let named = try XCTUnwrap(NativeProviderPricing(namedRow))
    XCTAssertFalse(named.incomplete)
    XCTAssertEqual(named.listFactor.map(NativeProviderPricing.factor), "512.002×")
    XCTAssertEqual(named.currentFactor.map(NativeProviderPricing.current), "512002×")

    let minimumRow = try roundTrip([
      "priceRate": 0.001,
      "rateWindows": [["start": "09:00", "end": "10:00", "rate": 0.001]],
      "rateNow": 0.001 * 0.001
    ])
    let minimum = try XCTUnwrap(NativeProviderPricing(minimumRow))
    XCTAssertFalse(minimum.incomplete)
    XCTAssertEqual(minimum.currentFactor.map(NativeProviderPricing.current), "0.000001×")

    let maximumRow = try roundTrip([
      "priceRate": 1000,
      "rateWindows": [["start": "09:00", "end": "10:00", "rate": 1000]],
      "rateNow": 1_000_000
    ])
    let maximum = try XCTUnwrap(NativeProviderPricing(maximumRow))
    XCTAssertFalse(maximum.incomplete)
    XCTAssertEqual(maximum.listFactor.map(NativeProviderPricing.factor), "1000×")
    XCTAssertEqual(maximum.currentFactor.map(NativeProviderPricing.current), gridText(Int64(1_000_000) * 1_000_000, places: 6))

    let tinyBaseRow = try roundTrip(["priceRate": 1e-14, "rateNow": 0])
    let tinyBase = try XCTUnwrap(NativeProviderPricing(tinyBaseRow))
    XCTAssertNil(tinyBase.listFactor)
    XCTAssertNil(tinyBase.currentFactor)
    XCTAssertTrue(tinyBase.incomplete)
    let tinyWindowRow = try roundTrip([
      "priceRate": 0.8,
      "rateWindows": [["start": "09:00", "end": "10:00", "rate": 1e-14]],
      "rateNow": 0.5
    ])
    let tinyWindow = try XCTUnwrap(NativeProviderPricing(tinyWindowRow))
    XCTAssertNil(tinyWindow.windowCount)
    XCTAssertEqual(tinyWindow.currentFactor, 0.5)
    XCTAssertTrue(tinyWindow.incomplete)
    let tinyNowRow = try roundTrip([
      "priceRate": 0.8,
      "rateWindows": [["start": "09:00", "end": "10:00", "rate": 1]],
      "rateNow": 1e-14
    ])
    let tinyNow = try XCTUnwrap(NativeProviderPricing(tinyNowRow))
    XCTAssertEqual(tinyNow.listFactor, 0.8)
    XCTAssertNil(tinyNow.currentFactor)
    XCTAssertTrue(tinyNow.incomplete)
    XCTAssertNil(NativeProviderPricing.number(1e-14, range: 0...1_000_000, decimals: 6))

    for invalidBase in [0.0001, 1000.001] {
      let parsed = try XCTUnwrap(NativeProviderPricing(try roundTrip(["priceRate": invalidBase, "rateNow": 0])), "\(invalidBase)")
      XCTAssertNil(parsed.listFactor, "\(invalidBase)")
      XCTAssertNil(parsed.currentFactor, "\(invalidBase)")
      XCTAssertTrue(parsed.incomplete, "\(invalidBase)")
    }
    for invalidWindow in [0.0001, 1000.001] {
      let parsed = try XCTUnwrap(NativeProviderPricing(try roundTrip([
        "priceRate": 0.8,
        "rateWindows": [["start": "09:00", "end": "10:00", "rate": invalidWindow]],
        "rateNow": 0.5
      ])), "\(invalidWindow)")
      XCTAssertNil(parsed.windowCount, "\(invalidWindow)")
      XCTAssertEqual(parsed.currentFactor, 0.5, "\(invalidWindow)")
      XCTAssertTrue(parsed.incomplete, "\(invalidWindow)")
    }
    for invalidNow in [0.0000001, 1.0000001, 1_000_000.001] {
      let parsed = try XCTUnwrap(NativeProviderPricing(try roundTrip([
        "priceRate": 0.8,
        "rateWindows": [["start": "09:00", "end": "10:00", "rate": 1]],
        "rateNow": invalidNow
      ])), "\(invalidNow)")
      XCTAssertEqual(parsed.listFactor, 0.8, "\(invalidNow)")
      XCTAssertNil(parsed.currentFactor, "\(invalidNow)")
      XCTAssertTrue(parsed.incomplete, "\(invalidNow)")
    }
    XCTAssertNil(NativeProviderPricing.number(0.0000001, range: 0...1_000_000, decimals: 6))

    let zero = try XCTUnwrap(NativeProviderPricing(try roundTrip(["priceRate": 0, "rateNow": 0])))
    XCTAssertEqual(zero.listFactor, 1)
    XCTAssertEqual(zero.currentFactor, 1)
    XCTAssertFalse(zero.incomplete)
    let omittedNow = try XCTUnwrap(NativeProviderPricing(try roundTrip([
      "rateWindows": [["start": "09:00", "end": "10:00", "rate": 1]]
    ])))
    XCTAssertEqual(omittedNow.currentFactor, 1)
    XCTAssertFalse(omittedNow.incomplete)
  }
}
