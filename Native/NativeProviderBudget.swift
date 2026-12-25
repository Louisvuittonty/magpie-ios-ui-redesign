import CoreFoundation
import Foundation

// One /api/providers reading. Provider budgets cover all its keys and models;
// they are NOT per-key spend caps or editable provider configuration.
struct NativeProviderBudget: Equatable {
  enum Period: String, CaseIterable {
    case day, week, month
    var title: String {
      switch self {
      case .day: return "日预算"
      case .week: return "周预算"
      case .month: return "月预算"
      }
    }
  }

  enum Status: Equatable {
    case used(Int), belowOnePercent, exhausted, unreadable

    var title: String {
      switch self {
      case .used(let percent): return "已用 \(percent)%"
      case .belowOnePercent: return "已用不足 1%"
      case .exhausted: return "预算已用尽"
      case .unreadable: return "用量记录不可读"
      }
    }
    var progress: Double? {
      switch self {
      case .used(let percent): return Double(percent) / 100
      case .belowOnePercent, .unreadable: return nil
      case .exhausted: return 1
      }
    }
  }

  struct Window: Identifiable, Equatable {
    let period: Period
    let status: Status
    var id: Period { period }
  }

  let windows: [Window]
  let incomplete: Bool
  var isEmpty: Bool { windows.isEmpty && !incomplete }
  var exhaustedCount: Int { windows.filter { $0.status == .exhausted }.count }
  var unreadableCount: Int { windows.filter { $0.status == .unreadable }.count }
  var held: Bool { exhaustedCount > 0 || unreadableCount > 0 }

  init(_ provider: [String: Any]) {
    guard let raw = provider["budgets"], !(raw is NSNull) else { windows = []; incomplete = false; return }
    // Upstream normalizes to at most one entry per calendar period. A
    // subscription uses its own quota windows and cannot have a provider budget.
    guard let rows = raw as? [Any], rows.count <= Period.allCases.count,
          rows.isEmpty || provider["account"] == nil || provider["account"] is NSNull else {
      windows = []; incomplete = true; return
    }
    var seen = Set<Period>()
    var valid = [Period: Status]()
    for item in rows {
      guard let row = item as? [String: Any], let name = row["period"] as? String,
            let period = Period(rawValue: name) else { continue }
      // Neither of two conflicting rows can speak for the period. Keep peers.
      if !seen.insert(period).inserted { valid[period] = nil; continue }
      valid[period] = Self.status(row)
    }
    windows = Period.allCases.compactMap { period in
      valid[period].map { Window(period: period, status: $0) }
    }
    incomplete = windows.count != rows.count
  }

  private static func status(_ row: [String: Any]) -> Status? {
    func number(_ value: Any?) -> Double? {
      guard let n = value as? NSNumber, CFGetTypeID(n) != CFBooleanGetTypeID(),
            n.doubleValue.isFinite, n.doubleValue >= 0 else { return nil }
      return n.doubleValue
    }
    guard let held = NativeAdminPageModel.safeUsageBoolean(row["held"] ?? false),
          let unknown = NativeAdminPageModel.safeUsageBoolean(row["unknown"] ?? false),
          let limit = number(row["usd"]), limit > 0, limit <= 1_000_000 else { return nil }
    // Unknown is a deliberate hold, not zero spending or an exhausted budget.
    if unknown { return held ? .unreadable : nil }
    // Compare unrounded figures only to validate the server's held flag.
    // Both are USD even for a budget entered in yuan. Do not keep either.
    guard let spent = number(row["spent"]), held == (spent >= limit) else { return nil }
    if held { return .exhausted }
    let percent = spent / limit * 100
    if spent > 0 && percent < 1 { return .belowOnePercent }
    return .used(min(99, Int(percent.rounded())))
  }
}
