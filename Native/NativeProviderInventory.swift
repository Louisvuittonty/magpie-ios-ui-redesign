import Foundation

// Kept privately by the page model, never in list records or search. Model metadata
// is reduced to exactly what the two pickers use. No Fetch Models side effects.
struct NativeProviderInventory {
  struct Entry: Equatable {
    let id: String
    let name: String
    let ready: Bool
    let off: Bool
    let catalog: [NativeProviderChoice]
    let canEditConfig: Bool
    let canEnterKey: Bool
    fileprivate let signature: Data
    fileprivate let hasProxy: Bool
    fileprivate let keySet: Bool
    fileprivate let keyMasked: String
    fileprivate let keyCount: Int
    fileprivate let hasAccount: Bool

    init?(_ row: [String: Any]) {
      func flag(_ key: String) -> Bool? { NativeAdminPageModel.safeUsageBoolean(row[key]) }
      guard let id = row["id"] as? String, NativeProviderChoice.valid(id),
            let name = row["name"] as? String, NativeProviderChoice.valid(name),
            let preset = row["preset"] as? String, let ready = flag("ready"), let off = flag("off"),
            let raw = row["models"] as? [[String: Any]], raw.count <= 8192,
            let selected = row["chosen"] as? [String], NativeProviderPicks.validList(selected),
            let backups = row["fallback"] as? [String], NativeProviderPicks.validList(backups), backups.count <= 512,
            let keys = row["keyList"] as? [[String: Any]], keys.count <= 512,
            let key = row["key"] as? [String: Any], let set = NativeAdminPageModel.safeUsageBoolean(key["set"]),
            let masked = key["masked"] as? String, masked.utf8.count <= 512,
            ["chat", "anthropic", "responses", "catalog", "routing", "affinity"].allSatisfy({ row[$0] is String }),
            ["noModels", "freeOnly", "bestInFamily", "unlisted", "searches", "pinUpstream", "unredacted"]
              .allSatisfy({ flag($0) != nil }),
            row["headers"] == nil || row["headers"] is [String: String],
            let proxy = row["proxy"] as? String, set == !masked.isEmpty else { return nil }
      let flags: Set<String> = ["noModels", "freeOnly", "bestInFamily", "unlisted", "searches", "pinUpstream", "unredacted", "countFree", "off"]
      let config = row.filter { NativeProviderDraft.config.contains($0.key) }
      for (field, value) in config {
        if flags.contains(field) { guard flag(field) != nil else { return nil } }
        else if ["chosen", "match", "fallback"].contains(field) {
          guard let list = value as? [String], NativeProviderPicks.validList(list) else { return nil }
        } else if !(value is String) { return nil }
      }
      let modes = ["noModels", "freeOnly", "bestInFamily"].filter { flag($0) == true }
      guard modes.count <= 1, modes.isEmpty || NativeProviderPicks(row).mode != .explicit else { return nil }
      var catalog: [NativeProviderChoice] = [], seen = Set<String>()
      for item in raw {
        guard let model = item["id"] as? String, NativeProviderChoice.valid(model), seen.insert(model).inserted,
              let on = NativeAdminPageModel.safeUsageBoolean(item["on"]) else { return nil }
        let label = item["name"] as? String ?? ""
        let free = item["free"].map { NativeAdminPageModel.safeUsageBoolean($0) } ?? false
        guard let free else { return nil }
        catalog.append(.init(id: model, name: NativeProviderChoice.valid(label) ? label : model, on: on, free: free))
      }
      self.id = id
      self.name = name
      self.ready = ready
      self.off = off
      self.catalog = catalog
      hasAccount = row["account"] != nil
      let ordinary = !hasAccount && row["vertex"] == nil && preset != "google-vertex" &&
        preset != "remote-magpie" && flag("takesListOff") == true
      canEditConfig = ordinary && ["chat", "responses", "anthropic", "gemini"].contains { !(row[$0] as? String ?? "").isEmpty }
      canEnterKey = canEditConfig && keys.isEmpty && !set
      hasProxy = !proxy.isEmpty
      keyCount = keys.count
      keySet = set
      keyMasked = masked
      guard let data = try? JSONSerialization.data(withJSONObject: config, options: .sortedKeys) else { return nil }
      signature = data
    }
  }

  let previewScope = UUID()
  private var entries: [String: Entry] = [:]
  private var ordered: [String] = []
  private var groups: [NativeProviderChoice] = []
  private var headers: [String: [String: String]] = [:]
  // Operational notices can change while a draft is open. Never send or compare them as configuration.
  private var pools: [String: NativeProviderPoolDetails] = [:]
  private var requestLimits: [String: NativeProviderRequestLimits] = [:]
  func limits(for id: String) -> NativeProviderRequestLimits? { requestLimits[id] }
  private var priceSnapshots: [String: NativeProviderPricing] = [:]
  func priceSnapshot(for id: String) -> NativeProviderPricing? { priceSnapshots[id] }
  private var billings: [String: NativeProviderBilling] = [:]
  func billing(for id: String) -> NativeProviderBilling? { billings[id] }
  private var keyPriceSummaries: [String: NativeProviderKeyPriceSummary] = [:]
  func keyPriceSummary(for id: String) -> NativeProviderKeyPriceSummary? { keyPriceSummaries[id] }
  private var endpointPriceSummaries: [String: NativeProviderEndpointPriceSummary] = [:]
  func endpointPriceSummary(for id: String) -> NativeProviderEndpointPriceSummary? { endpointPriceSummaries[id] }
  private var keyRateFactorSummaries: [String: NativeProviderKeyRateFactorSummary] = [:]
  func keyRateFactorSummary(for id: String) -> NativeProviderKeyRateFactorSummary? { keyRateFactorSummaries[id] }
  private var budgets: [String: NativeProviderBudget] = [:]
  func pool(for id: String) -> NativeProviderPoolDetails? { pools[id] }
  func budget(for id: String) -> NativeProviderBudget? { budgets[id] }

  @MainActor init(_ response: Any, asOf: Date = Date(), includePools: Bool = true) {
    guard let root = response as? [String: Any], let rows = root["providers"] as? [[String: Any]], rows.count <= 4096 else { return }
    let gateway = root["gateway"] as? [String: Any]
    let lanes = includePools ? gateway?["lanes"] as? [String: Any] : nil
    var seen = Set<String>()
    for row in rows {
      guard let id = row["id"] as? String, NativeProviderChoice.valid(id) else { continue }
      guard seen.insert(id).inserted else {
        entries[id] = nil; pools[id] = nil; budgets[id] = nil; requestLimits[id] = nil; priceSnapshots[id] = nil; billings[id] = nil; keyPriceSummaries[id] = nil; endpointPriceSummaries[id] = nil; keyRateFactorSummaries[id] = nil
        continue
      }
      if includePools {
        priceSnapshots[id] = NativeProviderPricing(row)
        billings[id] = NativeProviderBilling(row)
        keyPriceSummaries[id] = NativeProviderKeyPriceSummary(row)
        endpointPriceSummaries[id] = NativeProviderEndpointPriceSummary(row)
        keyRateFactorSummaries[id] = NativeProviderKeyRateFactorSummary(row)
        requestLimits[id] = NativeProviderRequestLimits(row, lanes: lanes)
        let budget = NativeProviderBudget(row)
        if !budget.isEmpty { budgets[id] = budget }
        let pool = NativeProviderPoolDetails(row, asOf: asOf, lanes: lanes)
        if !pool.isEmpty { pools[id] = pool }
      }
      if let entry = Entry(row) { entries[id] = entry; ordered.append(id) }
    }
    headers = NativeAdminPageModel.providerHeaderSnapshots(response)
    var names = Set<String>()
    for group in (gateway?["groups"] as? [[String: Any]] ?? []).prefix(4096) {
      guard let id = group["id"] as? String, id.hasPrefix("group/"), NativeProviderChain.valid(id),
            names.insert(id).inserted, let name = group["name"] as? String, NativeProviderChoice.valid(name) else { continue }
      groups.append(.init(id: id, name: "路由组 · \(name)"))
    }
  }

  subscript(id: String) -> Entry? { entries[id] }

  func options(for id: String) -> [NativeProviderChoice] {
    var result = groups, seen = Set(groups.map(\.id))
    for other in ordered {
      guard let entry = entries[other], entry.ready, !entry.off else { continue }
      let active = entry.catalog.filter(\.on)
      if other == id && active.count < 2 { continue }
      for model in active {
        let target = other + "/" + model.id
        guard NativeProviderChain.valid(target), seen.insert(target).inserted else { continue }
        result.append(.init(id: target, name: entry.name + " · " + model.name))
      }
    }
    return result
  }

  enum Operation { case save, switchAvailability }
  struct Mutation {
    let path: String
    let body: [String: Any]
    let success: String
    // The server preserves some settings on omission. Check them in the reply, but never send them unnecessarily.
    fileprivate var expected: [String: Any] = [:]
  }

  func plan(_ draft: NativeProviderDraft, operation: Operation, refreshed: Self) -> Mutation? {
    let id = draft.id
    guard let entry = entries[id], entry == refreshed.entries[id], headers[id] == refreshed.headers[id],
          draft.originalConfiguration == entry.signature, draft.headersWereSet == (headers[id] != nil),
          draft.keyWasSet == entry.keySet, draft.proxyWasSet == entry.hasProxy, draft.originalOff == entry.off else { return nil }
    if operation == .switchAvailability {
      guard !draft.hasChanges else { return nil }
      return Mutation(path: entry.off ? "/api/provider/on" : "/api/provider/off", body: ["id": id],
                      success: entry.off ? "供应商已启用。" : "供应商已停用。")
    }
    let route = draft.routing != draft.originalRouting, stay = draft.affinity != draft.originalAffinity
    guard draft.hasChanges, !route || NativeProviderChoice.routing.contains(where: { $0.id == draft.routing }),
          !stay || NativeProviderChoice.affinity.contains(where: { $0.id == draft.affinity }) else { return nil }
    if !draft.changesConfiguration && route != stay {
      if route {
        return Mutation(path: "/api/provider/route", body: ["id": id, "routing": draft.routing], success: "路由模式已保存。")
      }
      return Mutation(path: "/api/provider/affinity", body: ["id": id, "affinity": draft.affinity], success: "会话保持策略已保存。")
    }
    guard entry.canEditConfig, !draft.changesKey || entry.canEnterKey, draft.hasEndpoint,
          NativeProviderChoice.valid(draft.name), draft.picks.valid, NativeProviderPicks.validList(draft.chain.ids),
          !draft.changesProxy || !draft.proxyWasSet else { return nil }
    if draft.picks.needsPreview(comparedTo: draft.initialPicks.patterns) {
      guard draft.picks.preview?.applies(to: id, rules: draft.picks.patterns, in: self) == true else { return nil }
    }
    if !draft.chain.ids.isEmpty {
      let targets = Set(draft.chain.ids)
      let before = options(for: id).filter { targets.contains($0.id) }.sorted { $0.id < $1.id }
      let now = refreshed.options(for: id).filter { targets.contains($0.id) }.sorted { $0.id < $1.id }
      // Unknown manual references remain possible. A known target disappearing, becoming
      // eligible or changing identity must not be silently saved as a manual reference.
      guard before == now, targets.subtracting(draft.initialChain.ids).allSatisfy(NativeProviderChain.valid) else { return nil }
    }
    var body = draft.requestBody()
    if let saved = headers[id] { body["headers"] = saved }
    let expected: [String: Any] = [
      "match": draft.picks.patterns, "noModels": draft.picks.mode == .none,
      "bestInFamily": draft.picks.mode == .family, "freeOnly": draft.picks.mode == .free,
      "routing": draft.routing, "affinity": draft.affinity, "off": entry.off,
      "hasProxy": entry.hasProxy || draft.changesProxy, "keySet": entry.keySet || draft.changesKey,
      "keyCount": entry.keyCount, "keyMasked": entry.keyMasked
    ]
    return Mutation(path: "/api/provider/save", body: body, success: "供应商设置已保存。", expected: expected)
  }

  // Validate the returned provider, not merely HTTP 200. Do not retry an ambiguous write.
  @MainActor static func acknowledges(_ request: Mutation, response: Any) -> Bool {
    guard let id = request.body["id"] as? String, let root = response as? [String: Any],
          let rows = root["providers"] as? [[String: Any]] else { return false }
    let hits = rows.filter { $0["id"] as? String == id }
    guard hits.count == 1, let row = hits.first, let entry = Entry(row) else { return false }
    if request.path == "/api/provider/on" { return !entry.off }
    if request.path == "/api/provider/off" { return entry.off }
    let expected = request.body.merging(request.expected) { _, explicit in explicit }
    for field in ["name", "chat", "responses", "anthropic", "gemini", "routing", "affinity"] {
      if let value = expected[field] as? String, (row[field] as? String ?? "") != value { return false }
    }
    for field in ["off", "unlisted", "noModels", "bestInFamily", "freeOnly", "countFree", "searches", "unredacted", "pinUpstream"] {
      if let value = expected[field] as? Bool, (row[field] as? Bool ?? false) != value { return false }
    }
    for field in ["models", "match", "fallback"] {
      if let value = expected[field] as? [String], (row[field == "models" ? "chosen" : field] as? [String] ?? []) != value { return false }
    }
    if request.path == "/api/provider/save" {
      guard (row["headers"] as? [String: String] ?? [:]) == (request.body["headers"] as? [String: String] ?? [:]),
            expected["hasProxy"] as? Bool == entry.hasProxy, expected["keySet"] as? Bool == entry.keySet else { return false }
      if let proxy = request.body["proxy"] as? String, row["proxy"] as? String != proxy { return false }
      if request.body["key"] == nil {
        guard expected["keyMasked"] as? String == entry.keyMasked, expected["keyCount"] as? Int == entry.keyCount else { return false }
      }
    }
    return true
  }
}

extension NativeProviderInventory {
  enum Result: Equatable {
    case confirmed(String), conflict, stale, readFailed, uncertain
  }

  @MainActor func commit(_ draft: NativeProviderDraft, operation: Operation,
                         current: () -> Bool, read: () async throws -> Any,
                         write: (Mutation) async throws -> Any) async -> Result {
    guard current(), !Task.isCancelled else { return .stale }
    let latest: Any
    do { latest = try await read() } catch { return .readFailed }
    guard current(), !Task.isCancelled else { return .stale }
    guard let mutation = plan(draft, operation: operation, refreshed: Self(latest, includePools: false)) else { return .conflict }
    guard current(), !Task.isCancelled else { return .stale }
    do {
      let response = try await write(mutation)
      guard current() else { return .stale }
      return Self.acknowledges(mutation, response: response) ? .confirmed(mutation.success) : .uncertain
    } catch { return .uncertain }
  }
}
