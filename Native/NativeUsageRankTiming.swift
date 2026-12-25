import Foundation

/// Timing for one overview group, not the separate per-model speed leaderboard.
/// Keep only the derived figures; neither raw histograms nor group identity survive.
struct NativeUsageRankTiming: Equatable {
  struct Wait: Equatable {
    let milliseconds: Int
    let samples: Int
  }

  struct Rate: Equatable {
    enum Basis { case single, median, aggregate }
    let isFloor: Bool
    let basis: Basis
    let samples: Int?
    let tokensPerSecond: Int
  }

  let firstToken: Wait?
  let rates: [Rate]

  init?(group: [String: Any], answered: Int, output: Int) {
    guard answered > 0 else { return nil }
    let count = NativeUsageRanking.count
    let timed = count(group["timed"])
    if let timed, timed > 0, timed <= answered,
       let total = count(group["ttft_ms"]), total >= timed {
      firstToken = Wait(milliseconds: Int((Double(total) / Double(timed)).rounded()), samples: timed)
    } else {
      firstToken = nil
    }

    // These are two disjoint sets of replies. Floor samples are not measurements.
    let measured = Self.rate(group, floor: false, limit: min(timed ?? answered, answered), output: output)
    let floor = Self.rate(group, floor: true, limit: answered, output: output)
    if let measured, let floor, (measured.samples ?? 1) + (floor.samples ?? 1) > answered {
      rates = []
    } else if let measured, let floor, (floor.samples ?? 0) > (measured.samples ?? 0) {
      rates = [floor, measured]
    } else {
      rates = [measured, floor].compactMap { $0 }
    }
    guard firstToken != nil || !rates.isEmpty else { return nil }
  }

  private static func rate(_ group: [String: Any], floor: Bool, limit: Int, output: Int) -> Rate? {
    let count = NativeUsageRanking.count
    let prefix = floor ? "floor_" : "decode_"
    let rawN = group[prefix + "n"]
    let n = count(rawN)
    // Older versions without per-reply histograms may omit the sample count.
    if rawN != nil && n == nil { return nil }
    let minimum = n ?? 1
    guard minimum > 0, minimum <= limit,
          let tokens = count(group[prefix + "out"]), tokens >= minimum, tokens <= output,
          let ms = count(group[prefix + "ms"]), ms / 100 >= minimum,
          tokens <= ms * 10 else { return nil } // MaxDecodeSpeed = 10,000 tok/s

    let speed: Double
    let basis: Rate.Basis
    if n != 1, let raw = group["rates"] {
      // A present but invalid histogram is not a legacy response. A ratio of
      // totals could differ substantially from the median; never substitute it.
      guard let n, let histograms = raw as? [String: Any],
            let median = median(histograms[floor ? "f" : "s"], samples: n) else { return nil }
      speed = median
      basis = .median
    } else {
      speed = 1000 * Double(tokens) / Double(ms)
      basis = n == 1 ? .single : .aggregate
    }
    return Rate(isFloor: floor, basis: basis, samples: n, tokensPerSecond: Int(speed.rounded()))
  }

  /// usage/speed_rank.go and ledHistMedian: the midpoint of each 2% bin,
  /// averaging both middle observations for an even population. Do not expand
  /// a large bucket into an array of individual samples.
  private static func median(_ raw: Any?, samples: Int) -> Double? {
    // floor(log(10_000) / log(1.02)) + 400. This also bounds sorting work.
    let lastBin = 865
    guard let bins = raw as? [String: Any], !bins.isEmpty,
          bins.count <= min(samples, lastBin + 1) else { return nil }
    var weights: [(bin: Int, count: Int)] = []
    var total = 0
    for (key, value) in bins {
      guard key.utf8.count <= 3, let bin = Int(key), String(bin) == key, (0...lastBin).contains(bin),
            let weight = NativeUsageRanking.count(value), weight > 0, weight <= Int(UInt32.max),
            weight <= samples - total else { return nil }
      total += weight
      weights.append((bin, weight))
    }
    guard total == samples else { return nil }
    let lower = (samples - 1) / 2, upper = samples / 2
    var seen = 0, sum = 0.0
    for bucket in weights.sorted(by: { $0.bin < $1.bin }) {
      let next = seen + bucket.count
      for position in [lower, upper] where (seen..<next).contains(position) {
        sum += pow(1.02, Double(bucket.bin) - 399.5)
      }
      if next > upper { return sum / 2 }
      seen = next
    }
    return nil
  }
}
