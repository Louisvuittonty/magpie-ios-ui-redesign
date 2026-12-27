import Foundation

struct NativeGroupPatternPreview {
  enum Outcome: Equatable {
    case checked([Int])
    case refused(String)
    case unavailable
    case stale
  }

  @MainActor static func check(expectedRuleCount: Int, current: () -> Bool,
                               send: () async throws -> Any) async -> Outcome {
    guard current(), !Task.isCancelled else { return .stale }
    guard (1...64).contains(expectedRuleCount) else {
      return .refused("此组规则超出原生预览范围，请在完整原版页面检查。")
    }
    let response: Any
    do { response = try await send() }
    catch { return current() && !Task.isCancelled ? .unavailable : .stale }
    guard current(), !Task.isCancelled else { return .stale }
    guard let root = response as? [String: Any], Set(root.keys) == Set(["results"]),
          let rows = root["results"] as? [[String: Any]], rows.count == expectedRuleCount else { return .unavailable }
    var counts: [Int] = []
    for (index, row) in rows.enumerated() {
      guard let state = row["state"] as? String,
            NativeAdminPageModel.safeUsageCount(row["index"]) == index else { return .unavailable }
      switch state {
      case "matched":
        guard Set(row.keys) == Set(["index", "state", "count"]),
              let count = NativeAdminPageModel.safeUsageCount(row["count"]) else { return .unavailable }
        counts.append(count)
      case "id":
        guard Set(row.keys) == Set(["index", "state"]) else { return .unavailable }
        return .refused("第 \(index + 1) 条不是匹配规则，请在原版页面检查。")
      case "regexp":
        guard Set(row.keys) == Set(["index", "state"]) else { return .unavailable }
        return .refused("第 \(index + 1) 条规则无法解析，请在原版页面检查。")
      default: return .unavailable
      }
    }
    return .checked(counts)
  }
}

enum NativeGroupPatternPreviewState: Equatable {
  case loading
  case ready([Int])
  case refused(String)
  case unavailable
  case stale
}
