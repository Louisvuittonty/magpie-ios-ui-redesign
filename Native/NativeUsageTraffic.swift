import Foundation

// Per-process gateway counters, unrelated to the historical request filter.
enum NativeUsageTraffic: Equatable {
  static let endpoint = "/api/usage/traffic"
  case noGateway
  case counters(up: Int, down: Int, requests: Int, sampledMS: Int)

  init?(projection: Any) {
    guard let row = projection as? [String: Any] else { return nil }
    if row.isEmpty { self = .noGateway; return }
    guard row.count == 4,
          let up = NativeAdminPageModel.safeUsageCount(row["up"]),
          let down = NativeAdminPageModel.safeUsageCount(row["down"]),
          let requests = NativeAdminPageModel.safeUsageCount(row["requests"]),
          let ms = NativeAdminPageModel.safeUsageCount(row["sampled_ms"]), ms > 0 else { return nil }
    self = .counters(up: up, down: down, requests: requests, sampledMS: ms)
  }

  enum Reading: Equatable {
    case waiting, idle, notServed, unavailable
    case live(up: Double, down: Double, requests: Int)
  }

  struct Window {
    private struct Sample {
      let up: Int
      let down: Int
      let ms: Int
    }
    private var samples: [Sample] = []

    mutating func record(_ traffic: NativeUsageTraffic?) -> Reading {
      guard case let .counters(up, down, requests, ms) = traffic else {
        samples.removeAll()
        return traffic == .noGateway ? .notServed : .unavailable
      }
      // The gateway timestamps counter reads on its own monotonic clock.
      if let last = samples.last, ms <= last.ms || up < last.up || down < last.down {
        samples.removeAll()
      }
      samples.append(Sample(up: up, down: down, ms: ms))
      // Keep one point at or before the three-second boundary, like ledFlowTick.
      // Bound storage even if a faulty clock advances by only a millisecond per read.
      while samples.count > 2 && (ms - samples[1].ms >= 3000 || samples.count > 12) {
        samples.removeFirst()
      }
      guard let first = samples.first, first.ms < ms else { return .waiting }
      let seconds = Double(ms - first.ms) / 1000
      guard requests > 0 || up > first.up || down > first.down else { return .idle }
      return .live(up: Double(up - first.up) / seconds, down: Double(down - first.down) / seconds,
                   requests: requests)
    }
  }

  static func rate(_ bytes: Double) -> String { byteCount(bytes) + "/s" }

  static func byteCount(_ bytes: Double) -> String {
    let units = ["B", "KB", "MB", "GB", "TB"]
    var value = bytes.rounded(), index = 0
    while value >= 1000 && index < units.count - 1 { value /= 1000; index += 1 }
    let digits = index > 0 && value < 10 ? 1 : 0
    let text = value.formatted(.number.grouping(.never).precision(.fractionLength(digits)).rounded(rule: .toNearestOrAwayFromZero))
    return "\(text) \(units[index])"
  }
}
