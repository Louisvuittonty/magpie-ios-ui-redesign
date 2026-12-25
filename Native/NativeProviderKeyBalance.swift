import CoreFoundation
import Foundation

// The provider editor's Key row only shows a manual estimate while no
// vendor lookup supersedes it. A saved estimate can outlive that switch.
struct NativeProviderKeyBalance: Equatable {
  enum State: String {
    case positive = "有剩余"
    case zero = "余额为零"
    case negative = "余额为负"
    case syncMissing = "余额未知，同步用量不完整"
    case rateMissing = "余额未知，缺少汇率"
    case incomplete = "余额未知，数据不完整"

    var nonPositive: Bool { self == .zero || self == .negative }
    var unknown: Bool { !nonPositive && self != .positive }
  }

  enum Refill: String {
    case day = "每日补充", week = "每周补充", month = "每月补充"
  }

  let state: State
  let refill: Refill?
  let hasExpiringCredit: Bool
  var description: String {
    [state.rawValue, refill?.rawValue, hasExpiringCredit ? "含限时额度" : nil]
      .compactMap { $0 }.joined(separator: " · ")
  }

  private typealias Row = [String: Any]
  static func isVisible(for provider: [String: Any]) -> Bool {
    NativeAdminPageModel.safeUsageBoolean(provider["takesOwnBalance"]) == true &&
      (provider["balanceFound"] == nil || provider["balanceFound"] as? String == "") &&
      (provider["balanceURL"] == nil || provider["balanceURL"] as? String == "")
  }

  init?(_ value: Any?) {
    guard let value, !(value is NSNull) else { return nil }
    let row = value as? Row ?? [:]
    state = Self.reading(row)
    if let fields = row["refill"] as? Row, let every = fields["every"] as? String,
       let next = row["next"] as? String, !next.isEmpty {
      switch every {
      case "day": refill = .day
      case "week": refill = .week
      case "month": refill = .month
      default: refill = nil
      }
    } else { refill = nil }
    // Server left already includes all live grants. Never add them again.
    if !state.unknown, let grants = row["expiring"] as? [Any], grants.count <= 512 {
      hasExpiringCredit = grants.contains { (Self.number(($0 as? Row)?["left"]) ?? 0) > 0 }
    } else { hasExpiringCredit = false }
  }

  private static func reading(_ row: Row) -> State {
    guard let syncMissing = NativeAdminPageModel.safeUsageBoolean(row["spentUnknown"] ?? false),
          let left = row["left"] else { return .incomplete }
    if syncMissing { return left is NSNull ? .syncMissing : .incomplete }
    if left is NSNull {
      return row["currency"] as? String == "cny" && row["rate"] == nil ? .rateMissing : .incomplete
    }
    guard let amount = number(left) else { return .incomplete }
    if amount == 0 { return .zero }
    return amount > 0 ? .positive : .negative
  }

  private static func number(_ raw: Any?) -> Double? {
    guard let n = raw as? NSNumber, CFGetTypeID(n) != CFBooleanGetTypeID(), n.doubleValue.isFinite else { return nil }
    return n.doubleValue
  }
}
