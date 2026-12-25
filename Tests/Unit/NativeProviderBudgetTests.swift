import Foundation
import XCTest
@testable import Magpie

final class NativeProviderBudgetTests: XCTestCase {
  private typealias Budget = NativeProviderBudget
  private typealias BudgetRow = [String: Any]

  func testBudgetFilterGroupDoesNotSwallowKeyOrLoginFilters() {
    let all = NativeProviderPoolFilter.allCases
    XCTAssertEqual(all.filter { $0.group == .budget }, [.budgeted, .budgetExhausted, .budgetUnreadable])
    XCTAssertEqual(NativeProviderPoolFilter.heldKeys.group, .keys)
    XCTAssertEqual(NativeProviderPoolFilter.restingLogins.group, .logins)
    XCTAssertNil(NativeProviderPoolFilter.multipleKeys.group)
    XCTAssertNil(NativeProviderPoolFilter.all.group)
    XCTAssertEqual(Set(all.map(\.title)).count, all.count)
  }

  func testBudgetDistinguishesUnavailableUsageAndExhaustionAcrossCurrencies() throws {
    let month: BudgetRow = ["period": "month", "usd": 8, "spent": 0, "unknown": true, "held": true]
    let week: BudgetRow = ["period": "week", "usd": 5, "spent": 5, "held": true]
    let day: BudgetRow = ["period": "day", "usd": 10, "cny": 72, "rate": 7.2, "spent": 3.7]
    let raw = ["budgets": [month, week, day]]
    let json = try JSONSerialization.data(withJSONObject: raw)
    let budget = Budget(try XCTUnwrap(try JSONSerialization.jsonObject(with: json) as? BudgetRow))
    XCTAssertFalse(budget.incomplete)
    XCTAssertEqual(budget.windows.map(\.period), [.day, .week, .month])
    XCTAssertEqual(budget.windows.map(\.status), [.used(37), .exhausted, .unreadable])
    XCTAssertEqual(budget.windows.map(\.status.progress), [0.37, 1, nil])
    XCTAssertTrue(budget.held)
    XCTAssertEqual(budget.exhaustedCount, 1)
    XCTAssertEqual(budget.unreadableCount, 1)
    let unreadable = Budget(["budgets": [month]])
    XCTAssertTrue(unreadable.held)
    XCTAssertEqual(unreadable.exhaustedCount, 0)
    XCTAssertNil(unreadable.windows[0].status.progress)
  }

  func testBudgetRoundingCannotReportZeroOrExhaustionForAPartiallyUsedWindow() {
    for tick in 0...1001 {
      let row: BudgetRow = ["period": "day", "spent": tick, "usd": 1000, "held": tick >= 1000]
      let budget = Budget(["budgets": [row]])
      XCTAssertFalse(budget.incomplete)
      XCTAssertEqual(budget.held, tick >= 1000)
      let status = budget.windows.first?.status
      if tick == 0 { XCTAssertEqual(status, .used(0)) }
      else if tick < 10 { XCTAssertEqual(status, .belowOnePercent) }
      else if tick < 1000 {
        guard case .used(let pct) = status else { XCTFail("missing percentage"); return }
        XCTAssertTrue((1...99).contains(pct))
      } else { XCTAssertEqual(status, .exhausted) }
    }
  }

  func testBudgetMalformedWindowsAreNotClaimsAboutProviderAvailability() {
    let day: BudgetRow = ["period": "day", "spent": 0, "usd": 10]
    let week: BudgetRow = ["period": "week", "spent": 11, "usd": 10, "held": true]
    let invalid: [BudgetRow] = [
      ["period": "daily"], ["period": ""], ["period": false], ["usd": 0], ["usd": -1],
      ["usd": false], ["usd": 1_000_001], ["usd": Double.infinity], ["spent": true], ["spent": "1"], ["spent": -1],
      ["spent": Double.nan], ["spent": 10], ["held": true], ["held": 0], ["held": NSNull()],
      ["unknown": 1], ["unknown": true], ["unknown": NSNull()]
    ]
    for patch in invalid {
      let bad = day.merging(patch) { _, value in value }
      let status = Budget(["budgets": [bad, week]])
      XCTAssertTrue(status.incomplete)
      XCTAssertEqual(status.windows.map(\.period), [.week])
      XCTAssertEqual(status.exhaustedCount, 1)
      XCTAssertEqual(status.unreadableCount, 0)
    }
    let repeated = Budget(["budgets": [day, day, week]])
    XCTAssertTrue(repeated.incomplete)
    XCTAssertEqual(repeated.windows.map(\.period), [.week])
    for raw in [42, [day, day, week, week], [NSNull()]] as [Any] {
      let malformed = Budget(["budgets": raw])
      XCTAssertTrue(malformed.incomplete)
      XCTAssertFalse(malformed.held)
    }
    let account = Budget(["account": ["logins": []], "budgets": [week]])
    XCTAssertTrue(account.incomplete)
    XCTAssertTrue(account.windows.isEmpty)
    XCTAssertTrue(Budget([:]).isEmpty)
    XCTAssertTrue(Budget(["budgets": []]).isEmpty)
  }

  @MainActor func testBudgetSummaryIsSearchSafeAndNotCountedAsKeyHolding() throws {
    let day: BudgetRow = ["period": "day", "usd": 391718, "spent": 391719, "held": true,
                          "reset": "private-time", "error": "private-message", "cny": 982341]
    let week: BudgetRow = ["period": "week", "usd": 7, "spent": 0, "held": true, "unknown": true]
    let row: BudgetRow = ["id": "relay", "budgets": [day, week], "keyList": [["on": true, "active": true]]]
    let response = ["providers": [row]]
    let inventory = NativeProviderInventory(response)
    let budget = try XCTUnwrap(inventory.budget(for: "relay"))
    let safe = try XCTUnwrap(NativeAdminPageModel.sanitizedProviderResponse(response, inventory: inventory) as? BudgetRow)
    let values = try XCTUnwrap((safe["providers"] as? [BudgetRow])?.first)
    let record = NativeAdminRecord.provider(id: "relay-0", title: "Relay", values: values)
    let summary = try XCTUnwrap(record.providerPool)
    XCTAssertEqual(summary.budgetCount, 2)
    XCTAssertEqual(summary.budgetExhaustedCount, 1)
    XCTAssertEqual(summary.budgetUnreadableCount, 1)
    XCTAssertFalse(summary.incomplete)
    XCTAssertTrue(summary.badges.map(\.title).contains("预算已用尽 · 1 个周期"))
    XCTAssertTrue(summary.badges.map(\.title).contains("用量不可读 · 1 个周期"))
    XCTAssertNil(values["budgets"])
    XCTAssertFalse(NativeProviderPoolFilter.heldKeys.includes(summary))
    XCTAssertFalse(NativeProviderPoolFilter.disabledKeys.includes(summary))
    for filter in [NativeProviderPoolFilter.budgeted, .budgetExhausted, .budgetUnreadable] {
      XCTAssertEqual(NativeAdminRecord.matching([record], query: " relay ", pool: filter).count, 1)
      XCTAssertTrue(NativeAdminRecord.matching([record], query: "private", pool: filter).isEmpty)
    }
    let text = String(reflecting: budget) + String(reflecting: record)
    for value in ["private-", "391718", "391719", "982341"] { XCTAssertFalse(text.contains(value)) }
    XCTAssertNil(NativeProviderInventory(["providers": [row, row]]).budget(for: "relay"))
    let keyOnly: BudgetRow = ["keyList": [["on": true, "active": true, "spend": ["held": true]] as BudgetRow]]
    let key = try XCTUnwrap(NativeProviderPoolSummary(object: NativeAdminPageModel.sanitizedProviderRecord(keyOnly)))
    XCTAssertTrue(NativeProviderPoolFilter.heldKeys.includes(key))
    XCTAssertFalse(NativeProviderPoolFilter.budgeted.includes(key))
    XCTAssertFalse(NativeProviderPoolFilter.budgetExhausted.includes(key))
  }

  @MainActor func testBudgetSummaryRejectsInvalidTotalsAndKeepsLegacyAndMalformedKeyPoolsIndependent() throws {
    var values = NativeAdminPageModel.sanitizedProviderPoolSummary(["budgets": "invalid", "keyList": [["active": true, "on": true]]])
    let partial = try XCTUnwrap(NativeProviderPoolSummary(object: values))
    XCTAssertTrue(partial.incomplete)
    XCTAssertEqual(partial.keyActiveCount, 1)
    XCTAssertFalse(NativeProviderPoolFilter.budgeted.includes(partial))
    for field in ["budgetCount", "budgetExhaustedCount", "budgetUnreadableCount"] {
      for bad in [false, -1, 4, 1.5, "1", NSNull()] as [Any] {
        values[field] = bad
        XCTAssertNil(NativeProviderPoolSummary(object: values))
      }
      values[field] = nil
    }
    XCTAssertEqual(NativeProviderPoolSummary(object: values)?.budgetCount, 0)
    values["budgetCount"] = 1
    values["budgetUnreadableCount"] = 1
    values["budgetExhaustedCount"] = 1
    XCTAssertNil(NativeProviderPoolSummary(object: values))
    values["budgetExhaustedCount"] = 0
    XCTAssertNotNil(NativeProviderPoolSummary(object: values))
    values["accountConfigured"] = true
    XCTAssertNil(NativeProviderPoolSummary(object: values))
  }
}
