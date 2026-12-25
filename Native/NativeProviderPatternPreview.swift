import Foundation

// This POST only parses the supplied snapshot (internal/gui/group_draft.go).
// Use the instance's Go matcher, not a second implementation of its regexp dialect.
struct NativeProviderPatternPreview: Equatable {
  enum Outcome: Equatable {
    case checked(NativeProviderPatternPreview)
    case refused(String)
    case unavailable, stale
  }

  private let scope: UUID
  private let provider: String
  let rules: [String]
  let counts: [Int]
  let matched: Set<String>

  func applies(to id: String, rules current: [String], in inventory: NativeProviderInventory) -> Bool {
    scope == inventory.previewScope && provider == id && rules == current
  }

  @MainActor static func check(provider: String, rules: [String], in inventory: NativeProviderInventory,
                               current: () -> Bool, send: ([String: Any]) async throws -> Any) async -> Outcome {
    guard current(), !Task.isCancelled, let entry = inventory[provider], entry.canEditConfig else { return .stale }
    guard !rules.isEmpty, rules.count <= 64, NativeProviderPicks.validList(rules) else {
      return .refused("请填写 1 至 64 条不同的规则，每条不超过 512 字节。")
    }
    let catalog = entry.catalog
    guard rules.count * catalog.count <= 65_536 else { return .refused("目录较大，请减少规则数量或使用原版页面。") }
    let models: [[String: Any]] = catalog.map { ["id": $0.id, "free": $0.free] }
    let body: [String: Any] = ["patterns": rules, "provider": provider, "models": models]
    guard let encoded = try? JSONSerialization.data(withJSONObject: body), encoded.count <= 1_048_576 else {
      return .refused("模型目录过大，请使用原版页面校验。")
    }
    let response: Any
    do { response = try await send(body) }
    catch { return current() && !Task.isCancelled ? .unavailable : .stale }
    guard current(), !Task.isCancelled else { return .stale }
    guard let object = response as? [String: Any], let rows = object["patterns"] as? [[String: Any]],
          rows.count == rules.count else { return .unavailable }
    let positions = Dictionary(uniqueKeysWithValues: catalog.enumerated().map { ($1.id, $0) })
    var counts: [Int] = [], matched = Set<String>()
    for (index, row) in rows.enumerated() {
      let rule = rules[index]
      guard row["pattern"] as? String == rule else { return .unavailable }
      let prefix = "第 \(index + 1) 条："
      if let refusal = row["refused"] as? String {
        switch refusal {
        case "id": return .refused(prefix + "这是模型 ID，请改用手动添加。")
        case "regexp": return .refused(prefix + "规则语法有误，请检查表达式。")
        default: return .unavailable
        }
      }
      guard row["refused"] == nil, row["error"] == nil,
            let hits = row["models"] as? [String], hits.count <= catalog.count else { return .unavailable }
      // Never silently replace a rule with its normalization or the server's 'meant' suggestion.
      guard let clean = row["clean"] as? String, clean == rule else {
        return .refused(prefix + "规则为空或格式有变化，请去掉 magpie/ 前缀和 free: 后的空格再校验。")
      }
      guard rule.contains("*") || rule.hasPrefix("re:") || rule.hasPrefix("free:") else { return .unavailable }
      var last = -1
      for id in hits {
        guard let position = positions[id], position > last,
              !rule.hasPrefix("free:") || catalog[position].free else { return .unavailable }
        matched.insert(id)
        last = position
      }
      counts.append(hits.count)
    }
    return .checked(Self(scope: inventory.previewScope, provider: provider, rules: rules, counts: counts, matched: matched))
  }
}
