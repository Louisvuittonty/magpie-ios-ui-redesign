import Foundation
import CoreFoundation

/// Whole-filter medians from usage.ModelSpeed, not the overview's mean TTFT
/// and not a local estimate from the requests on screen. The bridge only
/// accepts the pinned server's 100-output-token contract.
struct NativeUsageSpeedBoard: Equatable {
  enum Metric: String, CaseIterable {
    case rate = "输出速率", first = "首 Token 延迟", duration = "请求耗时", count = "样本数"
    case failures = "失败率", switched = "其他模型答复"

    var ascending: Bool { self == .first || self == .duration }
    var providerOnly: Bool { self == .failures || self == .switched }
  }

  struct Attempts: Equatable {
    let vendor: Int
    let count: Int
    let failed: Int
    let switched: Int
    var failureRate: Double { Double(failed) / Double(count) }
  }

  struct Entry: Identifiable, Equatable {
    let group: Int
    let product: Int
    let requests: Int
    let measured: Int
    let rate: Double
    let first: Int
    let duration: Int
    let attempts: Attempts?

    var id: Int { group * 1000 + (attempts?.vendor ?? 0) }
    var modelTitle: String {
      let names = ["", "GPT-4o", "GPT-4.1", "Claude Sonnet 4", "Gemini 2.5 Pro"]
      return "模型 \(group)" + (product == 0 ? "" : " · " + names[product])
    }

    func value(_ metric: Metric) -> Double? {
      switch metric {
      case .rate: return rate > 0 ? rate : nil
      case .first: return first > 0 ? Double(first) : nil
      case .duration: return duration > 0 ? Double(duration) : nil
      case .count: return Double(attempts?.count ?? requests)
      case .failures: return attempts?.failureRate
      case .switched: return attempts.map { Double($0.switched) }
      }
    }

    fileprivate init?(projected: [String: Any], split: Bool) {
      let count = NativeAdminPageModel.safeUsageCount
      guard projected.count == (split ? 11 : 7),
            let group = count(projected["group"]), (1...(split ? 1024 : 512)).contains(group),
            let product = count(projected["product"]), product <= 4,
            let requests = count(projected["requests"]),
            let measured = count(projected["measured"]), measured <= requests,
            let speed = projected["rate"] as? NSNumber, CFGetTypeID(speed) != CFBooleanGetTypeID(),
            speed.doubleValue.isFinite, (0...10_100).contains(speed.doubleValue),
            (speed.doubleValue > 0) == (measured > 0),
            let first = count(projected["first"]), let duration = count(projected["duration"]),
            requests > 0 || (split && first == 0 && duration == 0) else { return nil }
      if split {
        guard let vendor = count(projected["vendor"]), (1...512).contains(vendor),
              let tries = count(projected["attempts"]), tries > 0,
              let failed = count(projected["failures"]), failed <= tries, requests <= tries - failed,
              let other = count(projected["switched"]), other <= tries - failed else { return nil }
        attempts = Attempts(vendor: vendor, count: tries, failed: failed, switched: other)
      } else { attempts = nil }
      self.group = group
      self.product = product
      self.requests = requests
      self.measured = measured
      rate = speed.doubleValue
      self.first = first
      self.duration = duration
    }
  }

  let models: [Entry]
  let providers: [Entry]

  init?(projection: Any, total: Int) {
    guard total > 0, let root = projection as? [String: Any],
          Set(root.keys).isSubset(of: ["combined", "separate"]) else { return nil }
    models = Self.entries(root["combined"], split: false, total: total)
    providers = Self.entries(root["separate"], split: true, total: total)
    guard !models.isEmpty || !providers.isEmpty else { return nil }
  }

  private static func entries(_ raw: Any?, split: Bool, total: Int) -> [Entry] {
    guard let rows = raw as? [[String: Any]], rows.count <= 512 else { return [] }
    var seen = Set<Int>(), entries: [Entry] = []
    var remaining = total
    for row in rows {
      guard let entry = Entry(projected: row, split: split), seen.insert(entry.id).inserted else { return [] }
      remaining -= entry.attempts?.count ?? entry.requests
      guard remaining >= 0 else { return [] }
      entries.append(entry)
    }
    return entries
  }

  /// Match ledSpeedOrder for numeric keys. Missing timings come last even
  /// when reversed; anonymous ties keep the server order instead of names.
  func sorted(split: Bool, metric: Metric, ascending: Bool, group: Int? = nil) -> [Entry] {
    let source = split ? providers : models
    let rows = split && group != nil ? source.filter { $0.group == group } : source
    return rows.sorted { left, right in
      let a = left.value(metric), b = right.value(metric)
      if let a, let b, a != b { return ascending ? a < b : a > b }
      if (a == nil) != (b == nil) { return a != nil }
      return left.requests > right.requests
    }
  }
}
