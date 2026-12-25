import CoreFoundation
import Foundation

// Presence of keyList[].capHeld is the server's hold decision. usageCap
// only means this key supports usage windows. No per-model names or times
// survive projection; a partial legacy reading can still convey the hold.
struct NativeProviderKeyUsage: Equatable {
  let exemptions: Bool
  let incomplete: Bool
  let window: Window?

  var title: String { exemptions ? "已达用量上限，部分模型豁免" : "已达用量上限" }

  struct Window: Equatable {
    private let used: Int // tenths of one percentage point
    private let limit: Int
    private let boundary: Boundary?
    private enum Boundary { case below, above }

    fileprivate init(used: Double, limit: Int) {
      self.limit = limit
      self.used = Int((used * 10).rounded())
      if used > 0 && used < 0.1 { boundary = .below }
      else if used > 99.9 && used < 100 { boundary = .above }
      else { boundary = nil }
    }

    private func percent(_ tenths: Int) -> String {
      tenths % 10 == 0 ? "\(tenths / 10)%" : "\(tenths / 10).\(tenths % 10)%"
    }
    var description: String {
      let amount: String
      switch boundary {
      case .below: amount = "不足 0.1%"
      case .above: amount = "超过 99.9%"
      case nil: amount = percent(used)
      }
      return "窗口已用 \(amount) · 上限 \(percent(limit))"
    }
  }

  init(_ held: [String: Any]) {
    var invalid = false
    if let raw = held["free"] {
      if let free = raw as? [String], free.count <= 8192,
         free.allSatisfy({ NativeProviderPoolDetails.hasText($0, limit: 512) == true }) {
        exemptions = !free.isEmpty
      } else { invalid = true; exemptions = false }
    } else { exemptions = false }

    func reading(_ value: Any?) -> Double? {
      guard let value else { return nil }
      guard let n = value as? NSNumber, CFGetTypeID(n) != CFBooleanGetTypeID(),
            n.doubleValue.isFinite, (0...100).contains(n.doubleValue) else {
        invalid = true; return nil
      }
      return n.doubleValue
    }
    let used = reading(held["used"]), cap = reading(held["cap"])
    // For fixed-amount caps the server checks the count, then rounds the
    // equivalent share UP. Never infer release by comparing the percentages.
    if let cap, cap < 0.1 || abs(cap * 10 - (cap * 10).rounded()) >= 1e-6 {
      invalid = true; window = nil
    } else if let used, let cap {
      window = Window(used: used, limit: Int((cap * 10).rounded()))
    } else { window = nil }
    incomplete = invalid
  }
}
