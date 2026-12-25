import CoreFoundation
import Foundation

// Read-only, anonymous projection of one keyList[].spend. This monetary cap
// is separate from capHeld (usage windows) and the provider-wide budgets.
enum NativeProviderKeySpend: Equatable {
  enum Period: Equatable {
    case day, month, customMonth, total

    var title: String {
      switch self {
      case .day: return "每日消费上限"
      case .month: return "每月消费上限"
      case .customMonth: return "每月消费上限 · 自定义重置"
      case .total: return "累计消费上限"
      }
    }

    var renewalNote: String? { self == .total ? "不自动重置" : nil }
  }

  enum Progress: Equatable {
    case used(Int), belowOnePercent, held

    var title: String {
      switch self {
      case .used(let percent): return "已用 \(percent)%"
      case .belowOnePercent: return "已用不足 1%"
      case .held: return "已达消费上限"
      }
    }

    var fraction: Double? {
      switch self {
      case .used(let percent): return Double(percent) / 100
      case .belowOnePercent: return nil
      case .held: return 1
      }
    }
  }

  case absent, invalid, legacyHeld
  case estimated(Period, Progress)

  var configured: Bool {
    switch self {
    case .estimated, .legacyHeld: return true
    case .absent, .invalid: return false
    }
  }
  var held: Bool {
    switch self {
    case .legacyHeld, .estimated(_, .held): return true
    default: return false
    }
  }

  init(_ raw: Any?) {
    guard let raw, !(raw is NSNull) else { self = .absent; return }
    guard let row = raw as? [String: Any],
          let held = NativeAdminPageModel.safeUsageBoolean(row["held"] ?? false) else {
      self = .invalid; return
    }
    // Preserve an earlier status-only reading without inventing a period or percentage.
    if row.count == 1 && row["held"] != nil { self = held ? .legacyHeld : .absent; return }
    guard let period = Self.period(row), let limit = Self.amount(row["usd"]),
          limit > 0, limit <= 1_000_000, let spent = Self.amount(row["spent"]),
          held == (spent >= limit) else { self = .invalid; return }
    if held { self = .estimated(period, .held); return }
    // Routing compares USD with USD, including for a cap entered in yuan.
    // Do not keep amounts, currency, exchange rates, schedules or dates.
    let percent = spent / limit * 100
    let progress: Progress = spent > 0 && percent < 1 ? .belowOnePercent : .used(min(99, Int(percent.rounded())))
    self = .estimated(period, progress)
  }

  private static func period(_ row: [String: Any]) -> Period? {
    let monthly = row["monthly"]
    let hasSchedule = monthly != nil && !(monthly is NSNull)
    switch row["period"] as? String {
    case "day" where !hasSchedule: return .day
    case "total" where !hasSchedule: return .total
    case "month":
      guard hasSchedule else { return .month }
      guard let schedule = monthly as? [String: Any],
            let day = NativeAdminPageModel.safeUsageCount(schedule["day"]), (1...31).contains(day),
            let hour = NativeAdminPageModel.safeUsageCount(schedule["hour"]), hour < 24,
            let minute = NativeAdminPageModel.safeUsageCount(schedule["minute"]), minute < 60 else { return nil }
      return .customMonth
    default: return nil
    }
  }

  private static func amount(_ raw: Any?) -> Double? {
    guard let n = raw as? NSNumber, CFGetTypeID(n) != CFBooleanGetTypeID(),
          n.doubleValue.isFinite, n.doubleValue >= 0 else { return nil }
    return n.doubleValue
  }
}
