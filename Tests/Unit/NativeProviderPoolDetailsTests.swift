import Foundation
import XCTest
@testable import Magpie

final class NativeProviderPoolDetailsTests: XCTestCase {
  private typealias Pool = NativeProviderPoolDetails
  private typealias Input = [String: Any]
  private let snapshot = Date(timeIntervalSince1970: 1_767_225_600) // 2026-01-01 00:00:00 UTC

  @MainActor func testPoolLoginRestrictionsUseOneAnonymousSnapshotAndFilterByScope() throws {
    let future = "2026-01-01T08:00:01+08:00"
    let logins: [Input] = [
      ["user": "Private-First", "on": false, "active": true, "paused": true],
      ["user": "PRIVATE-SECOND", "on": true, "active": false],
      ["user": "private-third", "on": true, "active": false],
      ["user": "private-other", "on": true, "active": false, "rest": ["until": future]]
    ]
    let limits: [String: [Input]] = [
      "private-first": [["until": future, "key": "private-key", "error": "private-detail"],
                        ["model": "private-m1", "notice": true, "until": "0001-01-01T00:00:00Z"]],
      "private-second": [["until": "1970-01-01T00:00:00Z", "notice": true]],
      "private-third": [["model": "private-m2", "until": future], ["model": "private-m3", "until": future],
                        ["model": "private-m4", "notice": true, "until": future]],
      "private-absent": [["until": future]]
    ]
    let row: Input = ["id": "relay", "account": ["logins": logins], "accountRests": limits]
    let encoded = try JSONSerialization.data(withJSONObject: ["providers": [row]])
    let response = try JSONSerialization.jsonObject(with: encoded)
    let inventory = NativeProviderInventory(response, asOf: snapshot)
    let pool = try XCTUnwrap(inventory.pool(for: "relay"))
    XCTAssertEqual(pool.attentionCount, 3)
    XCTAssertTrue(pool.rows(.incomplete).isEmpty)
    XCTAssertEqual(pool.rows(.rest).map(\.id), ["login.1"])
    XCTAssertEqual(pool.rows(.notice).map(\.id), ["login.2"])
    XCTAssertEqual(pool.rows(.model).map(\.id), ["login.1", "login.3"])
    XCTAssertEqual(pool.rows(.off).map(\.id), ["login.1"])
    XCTAssertTrue(pool.members[0].flags.contains("登录休息中"))
    XCTAssertTrue(pool.members[1].flags.contains("登录限制提醒"))
    XCTAssertEqual(pool.members[2].flags, ["模型休息 2 条", "模型限制提醒 1 条"])
    let safe = try XCTUnwrap(NativeAdminPageModel.sanitizedProviderResponse(response, inventory: inventory) as? Input)
    let values = try XCTUnwrap((safe["providers"] as? [Input])?.first)
    let record = NativeAdminRecord.provider(id: "p", title: "Relay", values: values)
    let summary = try XCTUnwrap(record.providerPool)
    XCTAssertFalse(summary.incomplete)
    XCTAssertEqual(summary.loginRestCount, 1)
    XCTAssertEqual(summary.loginNoticeCount, 1)
    XCTAssertEqual(summary.loginModelNoticeCount, 2)
    XCTAssertEqual(summary.keyModelNoticeCount, 0)
    XCTAssertTrue(summary.badges.map(\.title).contains("模型限制涉及 2 条登录"))
    XCTAssertFalse(NativeProviderPoolFilter.restingKeys.includes(summary))
    XCTAssertFalse(NativeProviderPoolFilter.keyNotices.includes(summary))
    for filter in [NativeProviderPoolFilter.restingLogins, .loginNotices, .modelNotices] {
      XCTAssertEqual(NativeAdminRecord.matching([record], query: "rel", pool: filter).map(\.id), ["p"])
      XCTAssertTrue(NativeAdminRecord.matching([record], query: "private", pool: filter).isEmpty)
    }
    let text = String(reflecting: pool) + String(reflecting: record)
    for field in ["private-", "accountRests", "2026-01", "1970-01", "0001-01"] {
      XCTAssertFalse(text.lowercased().contains(field.lowercased()))
    }
    let refreshed = Pool(row, asOf: snapshot.addingTimeInterval(1))
    XCTAssertTrue(refreshed.rows(.rest).isEmpty)
    XCTAssertEqual(refreshed.rows(.model).map(\.id), ["login.1"])
    XCTAssertEqual(refreshed.rows(.notice).map(\.id), ["login.2"])
  }

  @MainActor func testVendorDisabledLoginDoesNotMasqueradeAsTemporaryRestOrPoolSwitch() throws {
    let later = "2026-01-01T00:01:00Z"
    let disabled: Input = ["by": "disabled", "until": later, "vendor": "private-vendor", "error": "private-detail"]
    let notice: Input = ["by": "disabled", "until": later, "notice": true]
    let model: Input = ["by": "disabled", "until": later, "model": "private-model"]
    let login: Input = ["on": true, "active": true, "user": "A"]
    let other: Input = ["on": true, "active": false, "user": "B"]
    let row: Input = ["account": ["logins": [login, other]], "accountRests": ["a": [disabled], "b": [notice, model]]]
    let pool = Pool(row, asOf: snapshot)
    XCTAssertEqual(pool.rows(.vendorDisabled).map(\.id), ["login.1"])
    XCTAssertTrue(pool.rows(.rest).isEmpty)
    XCTAssertTrue(pool.rows(.off).isEmpty)
    XCTAssertEqual(pool.rows(.notice).map(\.id), ["login.2"])
    XCTAssertEqual(pool.rows(.model).map(\.id), ["login.2"])
    XCTAssertEqual(pool.rows(.active).map(\.id), ["login.1"])
    XCTAssertEqual(pool.attentionCount, 2)
    XCTAssertTrue(pool.members[0].flags.joined().contains("厂商已停用"))
    var safe = NativeAdminPageModel.sanitizedProviderPoolSummary(row, pool: pool)
    let summary = try XCTUnwrap(NativeProviderPoolSummary(object: safe))
    XCTAssertFalse(summary.incomplete)
    XCTAssertTrue(NativeProviderPoolFilter.vendorDisabledLogins.includes(summary))
    XCTAssertFalse(NativeProviderPoolFilter.restingLogins.includes(summary))
    XCTAssertEqual(summary.loginVendorDisabledCount, 1)
    XCTAssertFalse((String(reflecting: pool) + String(reflecting: safe)).contains("private-"))
    safe["loginRestCount"] = 1
    XCTAssertNil(NativeProviderPoolSummary(object: safe))
    XCTAssertEqual(Pool(row, asOf: snapshot.addingTimeInterval(60)).attentionCount, 0)
  }

  func testPoolNeverGuessesWhichLoginOwnsALimit() {
    let limit: Input = ["until": "2026-01-02T00:00:00Z"]
    func login(_ user: String) -> Input { ["user": user, "on": true, "active": false] }
    let logins = [login("Test"), login("test"), login("other"), login(""), login("name\n"), login("wrong"), login("tést")]
    let map: Input = ["test": [limit], "other": [limit], "name": [limit], "wrong": 3, "te\u{301}st": [limit]]
    let pool = Pool(["account": ["logins": logins], "accountRests": map], asOf: snapshot)
    XCTAssertEqual(pool.rows(.rest).map(\.id), ["login.3"])
    XCTAssertEqual(pool.rows(.incomplete).map(\.position), [1, 2, 4, 5, 6, 7])
    XCTAssertTrue(pool.rows(.model).isEmpty)
    XCTAssertTrue(pool.rows(.notice).isEmpty)
    let keys: [Input] = [["on": true, "active": true, "rest": limit]]
    let broken = Pool(["account": ["logins": logins], "accountRests": 2, "keyList": keys], asOf: snapshot)
    XCTAssertEqual(broken.rows(.incomplete).count, logins.count)
    XCTAssertEqual(broken.rows(.rest).map(\.id), ["key.1"])
    let absent = Pool(["account": ["logins": logins]], asOf: snapshot)
    XCTAssertEqual(absent.attentionCount, 0)
  }

  func testPoolTailOnlyDisambiguatesVisibleLoginsAndNeverAddsTheirRestrictions() {
    var rows: [Input] = (1...513).map { ["user": "row-\($0)", "on": true, "active": false] }
    let entry: Input = ["until": "2026-01-02T00:00:00Z"]
    let map = ["row-1": [entry], "row-512": [entry], "row-513": [entry]]
    func pool() -> Pool { Pool(["account": ["logins": rows], "accountRests": map], asOf: snapshot) }
    XCTAssertEqual(pool().rows(.rest).map(\.position), [1, 512])
    rows.append(["user": "ROW-1", "on": false, "active": false])
    let duplicate = pool()
    XCTAssertEqual(duplicate.rows(.rest).map(\.position), [512])
    XCTAssertEqual(duplicate.rows(.incomplete).map(\.position), [1])
    XCTAssertEqual(duplicate.truncatedTotals[.login], 514)
    rows += Array(repeating: rows[1], count: 8_193 - rows.count)
    XCTAssertTrue(pool().rows(.rest).isEmpty)
    XCTAssertEqual(pool().rows(.incomplete).map(\.position), [1, 512])
  }

  func testPoolLoginModelAndDateErrorsCannotAssertWholeLoginRest() {
    let login: Input = ["on": true, "active": false, "user": "owner"]
    func projected(_ entries: [Any]) -> Pool {
      Pool(["account": ["logins": [login]], "accountRests": ["owner": entries]], asOf: snapshot)
    }
    let future = "2026-01-01T05:30:00.001000001+05:30"
    let model: Input = ["until": future, "model": "model"]
    let invalid: [Any] = [2, ["notice": 1, "until": future] as Input, ["until": "invalid"], ["notice": false],
                          ["model": 1, "until": future] as Input, ["model": "  ", "until": future],
                          ["model": NSNull(), "until": future] as Input, ["until": future, "notice": NSNull()] as Input]
    for entry in invalid {
      let pool = projected([entry, model])
      XCTAssertEqual(pool.rows(.incomplete).count, 1)
      XCTAssertEqual(pool.members[0].modelRests, 1)
      XCTAssertTrue(pool.rows(.rest).isEmpty)
      XCTAssertTrue(pool.rows(.notice).isEmpty)
    }
    let before = projected([["until": "2026-01-01T00:00:00.000999999Z"], ["until": "2025-12-31T19:00:00-05:00"]])
    XCTAssertEqual(before.attentionCount, 0)
    let rest: Input = ["until": future], notice: Input = ["notice": true, "until": future]
    for both in [[notice, rest], [rest, notice]] {
      let pool = projected(both)
      XCTAssertEqual(pool.rows(.rest).count, 1)
      XCTAssertTrue(pool.rows(.notice).isEmpty)
      XCTAssertEqual(pool.rows(.incomplete).count, 1)
    }
    XCTAssertEqual(projected(Array(repeating: model, count: 8193)).rows(.incomplete).count, 1)
  }

  @MainActor func testLoginSummaryRejectsContradictionsAndAcceptsOlderSnapshots() throws {
    let row: Input = ["account": ["logins": [["active": true, "on": true]]]]
    var safe = NativeAdminPageModel.sanitizedProviderPoolSummary(row)
    for field in ["loginVendorDisabledCount", "loginRestCount", "loginNoticeCount", "loginModelNoticeCount"] {
      for invalid: Any in [-1, 2, 0.5, true, "1", NSNull()] as [Any] {
        safe[field] = invalid
        XCTAssertNil(NativeProviderPoolSummary(object: safe))
      }
      safe[field] = nil
    }
    let older = try XCTUnwrap(NativeProviderPoolSummary(object: safe))
    XCTAssertFalse(NativeProviderPoolFilter.restingLogins.includes(older))
    XCTAssertFalse(NativeProviderPoolFilter.loginNotices.includes(older))
    safe["loginRestCount"] = 1
    safe["loginModelNoticeCount"] = 1
    XCTAssertNotNil(NativeProviderPoolSummary(object: safe))
    safe["loginNoticeCount"] = 1
    XCTAssertNil(NativeProviderPoolSummary(object: safe))
    safe["loginNoticeCount"] = 0
    safe["accountConfigured"] = false
    XCTAssertNil(NativeProviderPoolSummary(object: safe))
  }

  func testKeySpendUsesTheServerPeriodAndUSDThreshold() throws {
    typealias Spend = NativeProviderKeySpend
    let monthly: Input = ["day": 31, "hour": 5, "minute": 45, "zone": "Asia/Shanghai"]
    let cases: [(Input, Spend)] = [
      (["period": "day", "usd": 8, "spent": 3], .estimated(.day, .used(38))),
      (["period": "day", "usd": 8, "spent": 8, "held": true], .estimated(.day, .held)),
      (["period": "month", "usd": 20, "spent": 0], .estimated(.month, .used(0))),
      (["period": "month", "usd": 20, "cny": 144, "rate": 7.2, "spent": 5, "monthly": monthly], .estimated(.customMonth, .used(25))),
      (["period": "month", "usd": 20, "spent": 20, "monthly": monthly, "held": true], .estimated(.customMonth, .held)),
      (["period": "total", "usd": 1_000_000, "spent": 1, "held": false], .estimated(.total, .belowOnePercent)),
      (["period": "total", "usd": 2, "spent": 8, "held": true], .estimated(.total, .held))
    ]
    for (row, expected) in cases {
      let wire = try JSONSerialization.jsonObject(with: JSONSerialization.data(withJSONObject: row))
      XCTAssertEqual(Spend(wire), expected)
    }
    XCTAssertNil(Spend.Period.customMonth.renewalNote)
    XCTAssertEqual(Spend.Period.total.renewalNote, "不自动重置")
    XCTAssertNil(Spend.Progress.belowOnePercent.fraction)
  }

  func testKeySpendRoundingNeverReportsFalseZeroOrFull() {
    typealias Spend = NativeProviderKeySpend
    for tick in 0...1001 {
      let spend = Spend(["period": "day", "usd": 1000, "spent": tick, "held": tick >= 1000] as Input)
      XCTAssertEqual(spend.held, tick >= 1000)
      guard case .estimated(.day, let progress) = spend else { XCTFail("missing daily estimate"); return }
      switch tick {
      case 0: XCTAssertEqual(progress, .used(0))
      case 1...9: XCTAssertEqual(progress, .belowOnePercent)
      case 1000...: XCTAssertEqual(progress, .held)
      default:
        guard case .used(let percent) = progress else { XCTFail("missing percentage"); return }
        XCTAssertTrue((1...99).contains(percent))
      }
    }
  }

  func testKeySpendDoesNotGuessFromBrokenOrLegacyReadings() {
    typealias Spend = NativeProviderKeySpend
    let day: Input = ["period": "day", "usd": 20, "spent": 5]
    let invalid: [Input] = [
      ["period": "week"], ["period": NSNull()], ["usd": -1], ["usd": 0], ["usd": 1_000_001], ["usd": true],
      ["spent": "1"], ["spent": true], ["spent": -1], ["spent": Double.infinity], ["spent": Double.nan],
      ["spent": 20], ["held": true], ["held": 0], ["held": NSNull()],
      ["monthly": ["day": 1, "hour": 0, "minute": 0]], ["period": "month", "monthly": []],
      ["period": "month", "monthly": ["day": 32, "hour": 0, "minute": 0]],
      ["period": "month", "monthly": ["day": 1, "hour": 24, "minute": 0]],
      ["period": "month", "monthly": ["day": 1, "hour": 0, "minute": true]]
    ]
    for patch in invalid {
      let state = Spend(day.merging(patch) { _, value in value })
      XCTAssertEqual(state, .invalid)
      XCTAssertFalse(state.configured)
      XCTAssertFalse(state.held)
    }
    XCTAssertEqual(Spend(nil), .absent)
    XCTAssertEqual(Spend(NSNull()), .absent)
    XCTAssertEqual(Spend(["held": false]), .absent)
    XCTAssertEqual(Spend(["held": true]), .legacyHeld)
    XCTAssertEqual(Spend(["usd": 20]), .invalid)
    XCTAssertEqual(Spend(["spent": 20, "held": true]), .invalid)
    XCTAssertEqual(Spend([] as [Any]), .invalid)
  }

  @MainActor func testKeySpendFiltersOnlyTheAffectedKeyAndStaysOutOfSearch() throws {
    let estimate: Input = ["period": "month", "usd": 8307, "spent": 7881, "cny": 59810.4, "rate": 7.2,
                           "reset": "2027-04-30T05:45:00+08:00", "since": "2025-03-31T05:45:00+08:00",
                           "monthly": ["day": 31, "hour": 5, "minute": 45, "zone": "Asia/Shanghai"]]
    let exhausted: Input = ["period": "total", "usd": 501, "spent": 501, "held": true]
    let keys: [Input] = [
      ["active": true, "on": true, "spend": estimate, "name": "private-owner"],
      ["active": false, "on": true, "spend": exhausted, "capHeld": ["free": ["private-model"]]],
      ["active": false, "on": true, "capHeld": ["used": 100]],
      ["active": false, "on": true, "spend": ["held": 1], "rest": ["notice": true]]
    ]
    let raw: Input = ["id": "relay", "keyList": keys]
    let pool = Pool(raw, asOf: snapshot)
    XCTAssertEqual(pool.rows(.spendConfigured).map(\.id), ["key.1", "key.2"])
    XCTAssertEqual(pool.rows(.spendHeld).map(\.id), ["key.2"])
    XCTAssertEqual(pool.rows(.held).map(\.id), ["key.2", "key.3"])
    XCTAssertEqual(pool.rows(.incomplete).map(\.id), ["key.4"])
    XCTAssertEqual(pool.rows(.notice).map(\.id), ["key.4"])
    XCTAssertTrue(pool.rows(.off).isEmpty)
    XCTAssertFalse(pool.members[0].needsAttention)
    XCTAssertTrue(pool.members[1].usageExemptions)
    let safe = NativeAdminPageModel.sanitizedProviderRecord(raw, pool: pool)
    let record = NativeAdminRecord.provider(id: "r", title: "Relay", values: safe)
    let summary = try XCTUnwrap(record.providerPool)
    XCTAssertEqual(summary.keyHeldCount, 2)
    XCTAssertEqual(summary.keyOnCount, 4)
    XCTAssertEqual(summary.budgetCount, 0)
    XCTAssertTrue(summary.incomplete)
    XCTAssertNil(safe["keyList"])
    for token in ["8307", "7881", "59810.4", "2027-04-30", "2025-03-31", "Asia/Shanghai", "private-"] {
      XCTAssertFalse(String(reflecting: pool).contains(token))
      XCTAssertFalse(String(reflecting: record).contains(token))
      XCTAssertTrue(NativeAdminRecord.matching([record], query: token, pool: .all).isEmpty)
    }
  }

  func testPoolMaintainsRolesAndFiltersWithOriginalOrdinals() throws {
    let logins: [Input] = [["active": false, "on": false, "lapsed": "private-reason"],
                           ["active": true, "on": true, "paused": true, "offUntil": "2027-01-01T08:00:00Z"],
                           ["active": false, "on": true, "returns": true]]
    let keys: [Input] = [["active": true, "on": true, "rests": [["model": "private-model"], ["model": "private-id"]]],
                         ["active": false, "on": true, "rest": ["error": "private-reason"],
                          "spend": ["held": true], "capHeld": ["free": ["private-list"]]],
                         ["active": false, "on": false], ["active": false, "on": true, "usageCap": true]]
    let original: Input = ["account": ["logins": logins], "keyList": keys]
    let encoded = try JSONSerialization.data(withJSONObject: original)
    let pool = Pool(try XCTUnwrap(try JSONSerialization.jsonObject(with: encoded) as? Input), asOf: snapshot)
    XCTAssertFalse(pool.malformedList)
    XCTAssertEqual(pool.members.count, 7)
    XCTAssertEqual(pool.attentionCount, 5)
    XCTAssertEqual(pool.rows(.lapsed).map(\.id), ["login.1"])
    XCTAssertEqual(pool.rows(.active).map(\.id), ["login.2", "key.1"])
    XCTAssertEqual(pool.rows(.paused).map(\.id), ["login.2"])
    XCTAssertEqual(pool.rows(.standby, kind: .login).map(\.id), ["login.3"])
    XCTAssertEqual(pool.rows(.standby, kind: .key).map(\.id), ["key.2", "key.4"])
    XCTAssertEqual(pool.rows(.off).map(\.id), ["login.1", "key.3"])
    XCTAssertEqual(pool.rows(.model).map(\.id), ["key.1"])
    XCTAssertEqual(pool.rows(.model).first?.modelNotices, 2)
    XCTAssertEqual(pool.rows(.rest).map(\.id), ["key.2"])
    XCTAssertEqual(pool.rows(.held).map(\.id), ["key.2"])
    XCTAssertTrue(pool.rows(.held, kind: .login).isEmpty)
    XCTAssertEqual(pool.rows(.attention).count, pool.attentionCount)
    XCTAssertTrue(pool.rows(.incomplete).isEmpty)
  }

  func testPoolProjectionNeverRetainsAccountNamesKeysErrorsOrAmounts() {
    let record: Input = ["active": true, "on": true, "id": "private-fingerprint", "name": "private-label",
                         "user": "private-user", "masked": "private-value", "plan": "private-plan",
                         "lapsed": "private-problem", "until": "private-date", "spend": ["spent": 397865, "held": true],
                         "rest": ["vendor": "private-vendor", "error": "private-error"],
                         "rests": [["model": "private-model"]], "capHeld": ["free": ["private-model"]]]
    let pool = Pool(["account": ["logins": [record]], "keyList": [record]])
    let snapshot = String(reflecting: pool) + pool.members.flatMap { [$0.title, $0.id, $0.roleLabel] + $0.flags }.joined()
    XCTAssertFalse(snapshot.contains("private-"))
    XCTAssertFalse(snapshot.contains("397865"))
    XCTAssertEqual(pool.members.map(\.title), ["登录记录 1", "Key 1"])
  }

  func testPoolRejectsBadFieldsIndependentlyAndDoesNotRenumberRows() {
    let login: Input = ["active": true, "on": true, "lapsed": 1, "paused": false, "returns": 1]
    let keys: [Any] = [NSNull(), ["active": true, "on": true], ["active": false, "on": 1],
      ["active": false, "on": true, "rest": "wrong", "rests": [false], "spend": ["held": 1]] as Input,
      ["active": false, "on": false, "offUntil": "2026-12-31T00:00:00Z"] as Input]
    let pool = Pool(["account": ["logins": [login]], "keyList": keys], asOf: snapshot)
    XCTAssertEqual(pool.rows(.incomplete).map(\.id), ["login.1", "key.1", "key.2", "key.3", "key.4"])
    XCTAssertEqual(pool.rows(.active).map(\.id), ["login.1"])
    XCTAssertEqual(pool.rows(.paused).map(\.id), ["key.5"])
    XCTAssertTrue(pool.rows(.rest).isEmpty)
    XCTAssertTrue(pool.rows(.held).isEmpty)
    XCTAssertTrue(pool.rows(.model).isEmpty)
    XCTAssertTrue(pool.rows(.lapsed).isEmpty)
    XCTAssertEqual(pool.rows(.off).first?.position, 5)
  }

  @MainActor func testPoolLimitsDuplicateOwnersAndLegacyReadOnlyEntries() throws {
    let key: Input = ["active": false, "on": true]
    let row: Input = ["id": "relay", "keyList": Array(repeating: key, count: 512),
                      "account": ["logins": Array(repeating: key, count: 513)]]
    let inventory = NativeProviderInventory(["providers": [row]])
    let pool = try XCTUnwrap(inventory.pool(for: "relay"))
    XCTAssertNil(inventory["relay"])
    XCTAssertFalse(pool.malformedList)
    XCTAssertEqual(pool.truncatedTotals, [.login: 513])
    XCTAssertEqual(pool.rows(.standby, kind: .key).count, 512)
    XCTAssertEqual(pool.rows(.standby, kind: .login).count, 512)
    XCTAssertEqual(pool.members.last?.id, "key.512")
    XCTAssertNil(NativeProviderInventory(["providers": [row, row]]).pool(for: "relay"))
    XCTAssertNil(NativeProviderInventory(["providers": [["id": "no-pool"]]]).pool(for: "no-pool"))
    let tooMany = Pool(["keyList": Array(repeating: key, count: 513), "account": ["logins": [key]]])
    XCTAssertFalse(tooMany.malformedList)
    XCTAssertEqual(tooMany.truncatedTotals, [.key: 513])
    XCTAssertEqual(tooMany.members.count, 513)
    XCTAssertEqual(tooMany.members.first?.id, "login.1")
    XCTAssertEqual(tooMany.members.last?.id, "key.512")
  }

  @MainActor func testPoolPreviewIsBoundedAndCannotCountOrSearchTailRecords() throws {
    let standby: Input = ["active": false, "on": true]
    var records = Array(repeating: standby, count: 2_000)
    records[511]["rest"] = ["notice": true]
    records[512]["rest"] = ["notice": false]
    records[513]["capHeld"] = ["free": ["private-model"]]
    records[513]["lapsed"] = "private-reason"
    let row: Input = ["keyList": records, "account": ["logins": records]]
    let pool = Pool(row)
    XCTAssertEqual(pool.truncatedTotals, [.login: 2_000, .key: 2_000])
    XCTAssertEqual(pool.members.count, 1_024)
    XCTAssertEqual(pool.rows(.notice).map(\.id), ["key.512"])
    XCTAssertEqual(pool.attentionCount, 1)
    XCTAssertTrue(pool.rows(.held).isEmpty)
    XCTAssertTrue(pool.rows(.rest).isEmpty)
    XCTAssertTrue(pool.rows(.lapsed).isEmpty)
    var safe = NativeAdminPageModel.sanitizedProviderRecord(row, pool: pool)
    let summary = try XCTUnwrap(NativeProviderPoolSummary(object: safe))
    XCTAssertTrue(summary.incomplete)
    XCTAssertTrue(summary.keysTruncated && summary.loginsTruncated)
    XCTAssertEqual(summary.keyCount, 512)
    XCTAssertEqual(summary.savedLoginCount, 512)
    XCTAssertFalse(NativeProviderPoolFilter.heldKeys.includes(summary))
    XCTAssertTrue(NativeProviderPoolFilter.keyNotices.includes(summary))
    XCTAssertFalse(NativeProviderPoolFilter.lapsedLogins.includes(summary))
    XCTAssertTrue(summary.badges.map(\.title).contains("Key 仅统计前 512 条"))
    XCTAssertTrue(summary.badges.map(\.title).contains("登录仅统计前 512 条"))
    let record = NativeAdminRecord.provider(id: "p", title: "Relay", values: safe)
    XCTAssertTrue(NativeAdminRecord.matching([record], query: "private", pool: .incomplete).isEmpty)
    safe["poolSummaryIncomplete"] = false
    XCTAssertNil(NativeProviderPoolSummary(object: safe))
    safe["poolSummaryIncomplete"] = true
    safe["keysTruncated"] = 1
    XCTAssertNil(NativeProviderPoolSummary(object: safe))
    let broken = Pool(["keyList": records, "account": ["logins": 1]])
    XCTAssertTrue(broken.malformedList)
    XCTAssertEqual(broken.truncatedTotals, [.key: 2_000])
    XCTAssertEqual(broken.members.count, 512)
  }

  @MainActor func testPoolUsesOneSnapshotForExpiryModelAndWholeKeyLimits() throws {
    let ended = "2026-01-01T08:00:00+08:00", later = "2026-01-01T00:00:00.500Z"
    let noReset = "0001-01-01T00:00:00Z"
    let notices: [Input] = [["until": ended], ["until": later], ["until": noReset, "notice": true],
                            ["until": ended, "notice": true], ["until": later, "notice": true]]
    let keys: [Input] = [
      ["active": true, "on": true, "rest": ["until": ended], "rests": notices],
      ["active": false, "on": true, "rest": ["until": later], "capHeld": ["free": ["private-model"]]],
      ["active": false, "on": true, "rest": ["until": noReset, "notice": true]],
      ["active": false, "on": true, "rest": ["until": ended, "notice": true]],
      ["active": false, "on": true, "rest": ["until": noReset]]
    ]
    let row: Input = ["id": "relay", "keyList": keys]
    let response = ["providers": [row]]
    let inventory = NativeProviderInventory(response, asOf: snapshot)
    let pool = try XCTUnwrap(inventory.pool(for: "relay"))
    XCTAssertTrue(pool.rows(.incomplete).isEmpty)
    XCTAssertEqual(pool.rows(.rest).map(\.id), ["key.2"])
    XCTAssertEqual(pool.rows(.notice).map(\.id), ["key.3"])
    XCTAssertEqual(pool.rows(.model).map(\.id), ["key.1"])
    XCTAssertEqual(pool.members[0].modelRests, 1)
    XCTAssertEqual(pool.members[0].modelWarnings, 2)
    XCTAssertTrue(pool.members[1].flags.contains("已达用量上限，部分模型豁免"))
    XCTAssertFalse(String(reflecting: pool).contains("private-model"))
    XCTAssertFalse(String(reflecting: pool).contains("2026-"))
    let result = try XCTUnwrap(NativeAdminPageModel.sanitizedProviderResponse(response, inventory: inventory) as? Input)
    let record = try XCTUnwrap((result["providers"] as? [Input])?.first)
    let summary = try XCTUnwrap(NativeProviderPoolSummary(object: record))
    XCTAssertEqual(summary.keyRestCount, 1)
    XCTAssertEqual(summary.keyNoticeCount, 1)
    XCTAssertEqual(summary.keyModelNoticeCount, 1)
    XCTAssertEqual(summary.keyHeldCount, 1)
    let next = Pool(row, asOf: snapshot.addingTimeInterval(1))
    XCTAssertTrue(next.rows(.rest).isEmpty)
    XCTAssertEqual(next.members[0].modelNotices, 1)
    XCTAssertEqual(next.rows(.notice).map(\.id), ["key.3"])
  }

  @MainActor func testPoolSignInCanDifferFromEnabledAndDeadlineFieldsAreIndependent() throws {
    let logins: [Input] = [["active": true, "on": false], ["active": false, "on": false, "offUntil": "bad"],
                           ["active": false, "on": true, "offUntil": "2025-12-01T00:00:00Z"]]
    let restrictions: [Input] = [["until": "bad"], ["notice": "yes"], ["until": "2026-02-02T00:00:00Z"]]
    let keys: [Input] = [["active": false, "on": true, "rest": ["until": 1], "rests": restrictions],
                         ["active": true, "on": false]]
    let row: Input = ["account": ["logins": logins], "keyList": keys]
    let pool = Pool(row, asOf: snapshot)
    XCTAssertEqual(pool.rows(.active).map(\.id), ["login.1"])
    XCTAssertEqual(pool.rows(.off).map(\.id), ["login.1", "login.2"])
    XCTAssertTrue(pool.members[0].flags.contains("在账户池中已停用"))
    XCTAssertEqual(pool.rows(.incomplete).map(\.id), ["login.2", "key.1", "key.2"])
    XCTAssertTrue(pool.rows(.paused).isEmpty)
    XCTAssertTrue(pool.rows(.rest).isEmpty)
    XCTAssertEqual(pool.rows(.model).first?.modelNotices, 1)
    var values = NativeAdminPageModel.sanitizedProviderPoolSummary(row, pool: pool)
    let summary = try XCTUnwrap(NativeProviderPoolSummary(object: values))
    XCTAssertEqual(summary.loginPausedCount, 0)
    XCTAssertTrue(summary.incomplete)
    values["keyRestCount"] = 1
    values["keyNoticeCount"] = 1
    XCTAssertNil(NativeProviderPoolSummary(object: values))
  }

  @MainActor func testKeyBalanceUsesOnlySignedServerReadingAndLiveCredit() throws {
    for (left, state) in [(0.00001, NativeProviderKeyBalance.State.positive), (0, .zero), (-0.00001, .negative)] {
      for every in ["day", "week", "month"] {
        let estimate: Input = ["left": left, "set": 995537, "spent": 37, "at": "private-at", "rate": 7.393,
                               "next": "2027-01-01T00:00:00Z", "refill": ["every": every],
                               "expiring": [["left": 0], ["left": 6123]]]
        let key: Input = ["on": true, "active": true, "balance": estimate, "id": "hidden-owner"]
        let raw: Input = ["takesOwnBalance": true, "keyList": [key]]
        let data = try JSONSerialization.data(withJSONObject: raw)
        let pool = Pool(try XCTUnwrap(try JSONSerialization.jsonObject(with: data) as? Input))
        let reading = try XCTUnwrap(pool.members.first?.balance)
        XCTAssertEqual(reading.state, state)
        XCTAssertEqual(reading.refill, every == "day" ? .day : every == "month" ? .month : .week)
        XCTAssertTrue(reading.hasExpiringCredit)
        XCTAssertTrue(pool.rows(.held).isEmpty)
        XCTAssertEqual(pool.attentionCount, 0)
        XCTAssertEqual(pool.rows(.balanceLow).count, state == .positive ? 0 : 1)
        let safe = NativeAdminPageModel.sanitizedProviderRecord(raw)
        let record = NativeAdminRecord.provider(id: "r", title: "Sample", values: safe)
        for marker in ["995537", "7.393", "private-at", "2027-01-01", "6123", "hidden-owner", "手填余额"] {
          XCTAssertFalse(String(describing: pool).contains(marker))
          XCTAssertFalse(String(describing: safe).contains(marker))
          XCTAssertTrue(NativeAdminRecord.matching([record], query: marker, pool: .all).isEmpty)
        }
      }
    }
  }

  @MainActor func testKeyBalanceDoesNotSurfaceStaleEstimatesOrVendorAuth() {
    let key: Input = ["on": true, "active": true, "balance": ["left": 0], "balanceAuth": ["set": true]]
    for controls in [[:], ["takesOwnBalance": false], ["takesOwnBalance": 1], ["takesOwnBalance": "true"],
                     ["takesOwnBalance": true, "balanceFound": "found"], ["takesOwnBalance": true, "balanceURL": "custom"],
                     ["takesOwnBalance": true, "balanceFound": false]] as [Input] {
      var provider = controls
      provider["keyList"] = [key]
      XCTAssertTrue(Pool(provider).rows(.balanceSet).isEmpty)
    }
    let auth: Input = ["active": false, "on": true, "balanceAuth": ["set": true]]
    let pool = Pool(["takesOwnBalance": true, "account": ["logins": [key]], "keyList": [key, auth]])
    XCTAssertEqual(pool.rows(.balanceSet).map(\.id), ["key.1"])
    XCTAssertEqual(pool.rows(.active).map(\.id), ["login.1", "key.1"])
  }

  func testPoolFilterPreviewSearchesOnlyLabelsAndCountsByType() {
    let logins: [Input] = [["user": "fixture-scope", "on": true, "active": true]]
    let spend: Input = ["period": "day", "usd": 8, "spent": 3]
    let keys: [Input] = [
      ["on": true, "active": true, "balance": ["left": -1], "spend": spend],
      ["on": true, "active": false, "usageCap": true,
       "capHeld": ["used": 82.5, "cap": 79.9, "free": ["example"]] as Input]
    ]
    let pool = Pool(["account": ["logins": logins], "takesOwnBalance": true, "keyList": keys], asOf: snapshot)
    let preview = pool.filterPreview(kind: nil)
    XCTAssertNil(preview.scope)
    XCTAssertEqual(preview.count, 3)
    XCTAssertEqual(preview.matching(" \n\t ").map(\.group), preview.sections.map(\.group))
    XCTAssertEqual(preview.matching("  key 手填余额\n").flatMap(\.choices).map(\.filter),
                   [.balanceSet, .balanceLow, .balanceUnknown])
    XCTAssertEqual(preview.matching("余额为零").flatMap(\.choices).map(\.count), [1])
    XCTAssertEqual(preview.matching("已达消费上限").flatMap(\.choices).map(\.count), [0])
    XCTAssertEqual(preview.matching("部分模型豁免").flatMap(\.choices).map(\.count), [1])
    XCTAssertTrue(preview.matching("fixture-scope").isEmpty)
    XCTAssertTrue(preview.matching("example").isEmpty)
    XCTAssertTrue(preview.matching("未定义选项").isEmpty)
    for kind in [nil, Pool.Kind.login, Pool.Kind.key] {
      let result = pool.filterPreview(kind: kind)
      let choices = result.sections.flatMap(\.choices)
      XCTAssertEqual(result.scope, kind)
      XCTAssertEqual(result.count, pool.rows(.all, kind: kind).count)
      XCTAssertEqual(Set(choices.map(\.filter)).count, choices.count)
      XCTAssertEqual(choices.first?.filter, .all)
      for choice in choices {
        XCTAssertTrue(choice.filter.allows(kind))
        XCTAssertEqual(choice.count, pool.rows(choice.filter, kind: kind).count)
      }
    }
    XCTAssertTrue(pool.filterPreview(kind: .login).matching("Key").isEmpty)
    XCTAssertTrue(pool.filterPreview(kind: .key).matching("登录失效").isEmpty)
  }

  func testPoolFilterPreviewLimitsSingleTypeToLoadedRows() {
    let keys = Array(repeating: ["on": true, "active": false] as Input, count: Pool.limit + 1)
    let pool = Pool(["keyList": keys], asOf: snapshot)
    let result = pool.filterPreview(kind: nil)
    XCTAssertEqual(result.scope, .key)
    XCTAssertTrue(result.truncated)
    XCTAssertEqual(result.count, Pool.limit)
    XCTAssertEqual(result.matching("全部状态").flatMap(\.choices).map(\.count), [Pool.limit])
    for label in ["登录失效", "厂商已停用", "手填余额", "Key 用量上限", "权重大于 1"] {
      XCTAssertTrue(result.matching(label).isEmpty)
    }
    XCTAssertTrue(Pool([:], asOf: snapshot).filterPreview(kind: nil).sections.isEmpty)
  }

  @MainActor func testKeyFiltersNeverLeaveIncompatibleConditionsAfterSwitchingKind() {
    let keyOnly: [Pool.Filter] = [.held, .spendHeld, .spendConfigured, .balanceLow, .balanceUnknown, .balanceSet, .usageHeld, .usageExemptions]
    let loginOnly: [Pool.Filter] = [.lapsed, .vendorDisabled]
    for option in Pool.Filter.allCases {
      XCTAssertTrue(option.allows(nil))
      XCTAssertEqual(option.allows(.key), !loginOnly.contains(option))
      XCTAssertEqual(option.allows(.login), !keyOnly.contains(option))
    }
  }

  @MainActor func testKeyUsageWindowPreservesTheServerDecisionAndFractionalCaps() throws {
    let readings: [(Double, Double, String)] = [
      (82.5, 79.9, "窗口已用 82.5% · 上限 79.9%"), (80.4, 81, "窗口已用 80.4% · 上限 81%"),
      (100, 100, "窗口已用 100% · 上限 100%"), (0.1, 0.1, "窗口已用 0.1% · 上限 0.1%"),
      (0.001, 1, "窗口已用 不足 0.1% · 上限 1%"), (99.999, 99.9, "窗口已用 超过 99.9% · 上限 99.9%")
    ]
    for (used, limit, expected) in readings {
      let hold: Input = ["used": used, "cap": limit, "free": ["hidden-model"], "back": "2028-01-21T03:15:50Z"]
      let key: Input = ["on": true, "active": true, "usageCap": true, "capHeld": hold]
      let other: Input = ["on": true, "active": false, "usageCap": true]
      let data = try JSONSerialization.data(withJSONObject: ["keyList": [key, other]])
      let row = try XCTUnwrap(try JSONSerialization.jsonObject(with: data) as? Input)
      let pool = Pool(row)
      let item = try XCTUnwrap(pool.rows(.usageHeld).first)
      XCTAssertEqual(item.usage?.window?.description, expected)
      XCTAssertEqual(item.usage?.title, "已达用量上限，部分模型豁免")
      XCTAssertEqual(pool.rows(.usageExemptions).map(\.id), ["key.1"])
      XCTAssertTrue(pool.rows(.incomplete).isEmpty)
      XCTAssertTrue(pool.rows(.spendHeld).isEmpty)
      XCTAssertEqual(pool.rows(.held).count, 1)
      XCTAssertEqual(pool.rows(.active).first?.id, "key.1")
      let safe = NativeAdminPageModel.sanitizedProviderRecord(row)
      XCTAssertEqual(safe["keyHeldCount"] as? Int, 1)
      for marker in ["hidden-model", "2028-01-21", "03:15:50"] {
        XCTAssertFalse(String(describing: pool).contains(marker))
        XCTAssertFalse(String(describing: safe).contains(marker))
      }
      XCTAssertFalse(String(describing: safe).contains("capHeld"))
    }
  }

  @MainActor func testKeyUsageWindowRejectsMalformedReadingsWithoutDroppingIndependentFacts() {
    for name in ["used", "cap"] {
      for bad in [NSNull(), false, true, "80", -1, 101, Double.infinity, Double.nan, Double.greatestFiniteMagnitude] as [Any] {
        var held: Input = ["free": ["private-model"], "used": 91, "cap": 80]
        held[name] = bad
        let key: Input = ["on": true, "active": true, "capHeld": held, "spend": ["held": true]]
        let pool = Pool(["keyList": [key]])
        XCTAssertEqual(pool.rows(.incomplete).count, 1)
        XCTAssertEqual(pool.rows(.held).count, 1)
        XCTAssertEqual(pool.rows(.usageExemptions).count, 1)
        XCTAssertEqual(pool.rows(.spendHeld).count, 1)
        XCTAssertNil(pool.members.first?.usage?.window)
      }
    }
    for cap in [0.0, 0.09, 55.55, 99.99] {
      let invalid = NativeProviderKeyUsage(["cap": cap, "used": 99])
      XCTAssertTrue(invalid.incomplete)
      XCTAssertNil(invalid.window)
    }
    for fields in [[:], ["cap": 42], ["used": 91], ["free": ["sample"]]] as [Input] {
      let legacy = NativeProviderKeyUsage(fields)
      XCTAssertNil(legacy.window)
      XCTAssertFalse(legacy.incomplete)
    }
    let malformed = NativeProviderKeyUsage(["cap": 42, "used": 91, "free": [false]])
    XCTAssertTrue(malformed.incomplete)
    XCTAssertFalse(malformed.exemptions)
    XCTAssertEqual(malformed.window?.description, "窗口已用 91% · 上限 42%")
  }

  @MainActor func testKeyUsageFiltersDoNotMixSpendHoldsAndMalformedExemptions() {
    let cases: [Input] = [["capHeld": ["cap": 10]], ["capHeld": ["free": ["example"]], "spend": ["held": true]],
                          ["spend": ["held": true]], ["capHeld": ["free": [false]]], ["capHeld": ["free": [String]()]]]
    let keys = cases.map { $0.merging(["on": true, "active": false]) { first, _ in first } }
    let pool = Pool(["keyList": keys])
    XCTAssertEqual(pool.rows(.usageHeld).map(\.id), ["key.1", "key.2", "key.4", "key.5"])
    XCTAssertEqual(pool.rows(.usageExemptions).map(\.id), ["key.2"])
    XCTAssertEqual(pool.rows(.spendHeld).map(\.id), ["key.2", "key.3"])
    XCTAssertEqual(pool.rows(.incomplete).map(\.id), ["key.4"])
    XCTAssertEqual(pool.rows(.held).count, 5)
  }

  @MainActor func testKeyBalanceKeepsUnknownDistinctFromZeroAndUsageCaps() throws {
    let balance: [Input] = [["left": NSNull(), "spentUnknown": true], ["left": 0], ["left": NSNull(), "currency": "cny"],
                            ["left": -1], ["left": NSNull()], ["left": true], ["left": 0, "spentUnknown": true]]
    var keys: [Input] = balance.map { ["balance": $0, "active": false, "on": true] }
    keys[0]["spend"] = ["held": true]
    keys[5]["capHeld"] = ["cap": 42, "free": ["hidden-model"]] as Input
    let raw: Input = ["takesOwnBalance": true, "keyList": keys]
    let pool = Pool(raw)
    XCTAssertEqual(pool.rows(.usageHeld).map(\.id), ["key.6"])
    XCTAssertEqual(pool.rows(.usageExemptions).map(\.id), ["key.6"])
    XCTAssertFalse(String(describing: pool).contains("hidden-model"))
    XCTAssertEqual(pool.members.compactMap { $0.balance?.state }, [.syncMissing, .zero, .rateMissing, .negative, .incomplete, .incomplete, .incomplete])
    XCTAssertEqual(pool.rows(.balanceLow).map(\.id), ["key.2", "key.4"])
    XCTAssertEqual(pool.rows(.balanceUnknown).map(\.id), ["key.1", "key.3", "key.5", "key.6", "key.7"])
    XCTAssertEqual(pool.rows(.held).map(\.id), ["key.1", "key.6"])
    XCTAssertEqual(pool.rows(.spendHeld).map(\.id), ["key.1"])
    XCTAssertEqual(NativeAdminPageModel.sanitizedProviderPoolSummary(raw)["keyHeldCount"] as? Int, 2)
    XCTAssertNil(NativeProviderKeyBalance(nil))
    XCTAssertNil(NativeProviderKeyBalance(NSNull()))
    for bad in [false, 1, "0", ["left": "0"], ["left": Double.nan], ["left": Double.infinity],
                ["spentUnknown": 1, "left": 0], ["set": 10, "spent": 10]] as [Any] {
      XCTAssertEqual(NativeProviderKeyBalance(bad)?.state, .incomplete)
    }
    let simple = try XCTUnwrap(NativeProviderKeyBalance(["left": 1, "expiring": [["left": 0]], "refill": ["every": "day"]]))
    XCTAssertEqual(simple.description, "有剩余")
  }

  @MainActor func testPoolNoticesDoNotImplyTheKeyIsStillResting() throws {
    for (value, rests, notices, incomplete) in [(true as Any, 0, 1, false), (false as Any, 1, 0, false),
                                                (1 as Any, 0, 0, true), (NSNull() as Any, 0, 0, true)] {
      let key: Input = ["on": true, "active": true, "rest": ["notice": value, "error": "private"]]
      let data = try JSONSerialization.data(withJSONObject: ["keyList": [key]])
      let row = try XCTUnwrap(try JSONSerialization.jsonObject(with: data) as? Input)
      let details = Pool(row)
      let summary = try XCTUnwrap(NativeProviderPoolSummary(object: NativeAdminPageModel.sanitizedProviderPoolSummary(row)))
      XCTAssertEqual(details.rows(.rest).count, rests)
      XCTAssertEqual(details.rows(.notice).count, notices)
      XCTAssertEqual(summary.keyRestCount, rests)
      XCTAssertEqual(summary.keyNoticeCount, notices)
      XCTAssertEqual(details.rows(.notice).first?.flags.contains("Key 限制提醒") ?? false, notices == 1)
      XCTAssertEqual(details.rows(.rest).first?.flags.contains("Key 休息中") ?? false, rests == 1)
      XCTAssertEqual(details.attentionCount, 1)
      XCTAssertEqual(summary.badges.map(\.title).contains("Key 限制提醒 1"), notices == 1)
      XCTAssertEqual(summary.badges.map(\.title).contains("休息中 Key 1"), rests == 1)
      XCTAssertEqual(summary.incomplete, incomplete)
      XCTAssertEqual(summary.keyOnCount, 1)
      XCTAssertEqual(NativeProviderPoolFilter.keyNotices.includes(summary), notices > 0)
      XCTAssertEqual(NativeProviderPoolFilter.restingKeys.includes(summary), rests > 0)
    }
  }

  @MainActor func testPoolSummaryFiltersCountAffectedKeysNotNoticesOrCapTypes() throws {
    let key: Input = ["on": true, "active": true, "capHeld": ["cap": 42], "spend": ["held": true],
                      "rests": [["model": "hidden-one"], ["model": "hidden-two"]]]
    let safe = NativeAdminPageModel.sanitizedProviderRecord(["keyList": [key]])
    let record = NativeAdminRecord.provider(id: "r", title: "Relay", values: safe)
    let summary = try XCTUnwrap(record.providerPool)
    XCTAssertEqual(summary.keyModelNoticeCount, 1)
    XCTAssertEqual(summary.keyHeldCount, 1)
    XCTAssertEqual(summary.keyRestCount, 0)
    XCTAssertFalse(NativeProviderPoolFilter.restingKeys.includes(summary))
    XCTAssertTrue(NativeProviderPoolFilter.modelNotices.includes(summary))
    XCTAssertTrue(NativeProviderPoolFilter.heldKeys.includes(summary))
    XCTAssertTrue(NativeAdminRecord.matching([record], query: "hidden", pool: .modelNotices).isEmpty)
    XCTAssertEqual(NativeAdminRecord.matching([record], query: "re", pool: .heldKeys).map(\.id), ["r"])
    for field in ["keyNoticeCount", "keyHeldCount", "keyModelNoticeCount"] {
      var invalid = safe
      invalid[field] = 2
      XCTAssertNil(NativeProviderPoolSummary(object: invalid))
      invalid[field] = false
      XCTAssertNil(NativeProviderPoolSummary(object: invalid))
    }
  }

  @MainActor func testPoolInvalidLoginDoesNotHideIndependentKeyFlagsOrNeighboringLogins() {
    let key: Input = ["active": true, "on": true, "capHeld": ["cap": 42], "rests": [["status": 429]]]
    let logins: [Any] = [NSNull(), ["active": false, "on": true, "lapsed": 1, "paused": true] as Input,
                         ["active": false, "on": false, "lapsed": "expired"] as Input]
    for account in [42, ["logins": logins]] as [Any] {
      let raw: Input = ["account": account, "keyList": [key]]
      let safe = NativeAdminPageModel.sanitizedProviderPoolSummary(raw)
      XCTAssertEqual(safe["keyHeldCount"] as? Int, 1)
      XCTAssertEqual(safe["keyModelNoticeCount"] as? Int, 1)
      XCTAssertEqual(safe["poolSummaryIncomplete"] as? Bool, true)
      if account is Input {
        XCTAssertEqual(safe["loginPausedCount"] as? Int, 1)
        XCTAssertEqual(safe["loginLapsedCount"] as? Int, 1)
        XCTAssertEqual(Pool(raw).rows(.lapsed).map(\.id), ["login.3"])
      }
    }
  }

  @MainActor func testPoolAndSummaryAgreeOnActiveAndRestFlagsAcrossCombinations() {
    var checked = 0
    for mask in 0..<512 {
      func bit(_ n: Int) -> Bool { mask & (1 << n) != 0 }
      var login: Input = ["on": true, "active": bit(0), "paused": bit(1)]
      if bit(2) { login["lapsed"] = "expired" }
      if bit(3) { login["offUntil"] = "2027-01-01T00:00:00Z" }
      var key: Input = ["on": bit(4), "active": bit(5)]
      if bit(6) { key["rest"] = ["notice": bit(8)] }
      if bit(7) { key["rests"] = [["status": 429]] }
      let raw: Input = ["account": ["logins": [login]], "keyList": [key]]
      let details = Pool(raw, asOf: snapshot)
      let summary = NativeAdminPageModel.sanitizedProviderPoolSummary(raw, pool: details)
      XCTAssertEqual(details.rows(.active, kind: .key).count, summary["keyActiveCount"] as? Int)
      XCTAssertEqual(details.rows(.off, kind: .key).count, summary["keyOffCount"] as? Int)
      XCTAssertEqual(details.rows(.lapsed).count, summary["loginLapsedCount"] as? Int)
      XCTAssertEqual(details.rows(.paused).count, summary["loginPausedCount"] as? Int)
      XCTAssertEqual(details.rows(.rest).count, bit(6) && !bit(8) ? 1 : 0)
      XCTAssertEqual(details.rows(.notice).count, bit(6) && bit(8) ? 1 : 0)
      XCTAssertEqual(details.rows(.model).count, bit(7) ? 1 : 0)
      if !bit(5) || bit(4) {
        XCTAssertEqual(details.rows(.rest).count, summary["keyRestCount"] as? Int)
        XCTAssertEqual(details.rows(.notice).count, summary["keyNoticeCount"] as? Int)
        XCTAssertEqual(details.rows(.model).count, summary["keyModelNoticeCount"] as? Int)
      } else { XCTAssertTrue(details.members[1].incomplete) }
      checked += 1
    }
    XCTAssertEqual(checked, 512)
  }
}
