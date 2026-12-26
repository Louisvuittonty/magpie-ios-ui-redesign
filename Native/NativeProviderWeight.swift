import Foundation

// Configured proportions for a saved weighted route, not observed traffic.
// The two member kinds have separate denominators. No user or map survives.
struct NativeProviderWeight: Equatable {
  typealias Pool = NativeProviderPoolDetails
  let value: Int
  let percent: Int?
  var description: String {
    let title = "路由权重 \(value)"
    guard let percent else { return title }
    return title + " · 配置占比 \(percent)%"
  }

  // nil means this kind cannot be calculated safely. Unlike an omitted
  // weight (default 1), an unreadable participant changes every share.
  static func project(_ rows: [Any], kind: Pool.Kind, provider: Pool.Row) -> [Int: Self]? {
    guard provider["routing"] as? String == "weight", rows.count > 1 else { return [:] }
    guard rows.count <= Pool.limit else { return nil }
    let login = kind == .login
    let account = provider["account"] as? Pool.Row
    let claude = account?["agent"] as? String == "claude"
    let map = provider["accountWeights"] as? Pool.Row
    if login && provider["accountWeights"] != nil && map == nil { return nil }
    // The web editor also excludes Claude logins reported expired by a
    // separate usage request. Do not fetch it or guess that denominator.
    let needsQuota = login && claude && NativeAdminPageModel.safeUsageBoolean(account?["noUsage"]) != true
    var owners = Set<String>()
    var candidates = 0, total = 0
    var weights: [Int: Int] = [:]
    for (i, raw) in rows.enumerated() {
      guard let row = raw as? Pool.Row, let on = NativeAdminPageModel.safeUsageBoolean(row["on"]) else { return nil }
      let rawWeight: Any?
      if login {
        guard let active = NativeAdminPageModel.safeUsageBoolean(row["active"]),
              let paused = NativeAdminPageModel.safeUsageBoolean(row["paused"] ?? false),
              let user = row["user"] as? String, NativeProviderChoice.valid(user) else { return nil }
        let ref = user.lowercased()
        guard owners.insert(ref).inserted else { return nil }
        if claude, let lapsed = row["lapsed"] {
          guard let text = lapsed as? String else { return nil }
          if !text.isEmpty { continue }
        }
        // renderAccounts counts `several` separately from its isOn set.
        if (active && !paused) || on { candidates += 1 }
        guard !paused && (active || on) else { continue }
        if let map, let slot = map.index(forKey: ref) {
          guard map[slot].key.utf8.elementsEqual(ref.utf8) else { return nil }
          rawWeight = map[slot].value
        } else { rawWeight = nil }
      } else {
        guard on else { continue }
        candidates += 1
        rawWeight = row["weight"]
      }
      guard let n = NativeAdminPageModel.safeUsageCount(rawWeight ?? 1), n <= 1000 else { return nil }
      weights[i] = max(n, 1)
      total += max(n, 1)
    }
    guard candidates > 1, total > 0 else { return [:] }
    // Nearest whole percent, halves up, like keyWeight in app.js.
    return weights.mapValues { value in
      Self(value: value, percent: needsQuota ? nil : (100 * value + total / 2) / total)
    }
  }
}
