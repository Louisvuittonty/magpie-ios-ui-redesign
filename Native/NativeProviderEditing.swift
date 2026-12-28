import Foundation

struct NativeProviderChoice: Identifiable, Equatable {
  let id: String
  let name: String
  var on = false
  var free = false

  static func valid(_ text: String) -> Bool {
    !text.isEmpty && text.utf8.count <= 512 && text == text.trimmingCharacters(in: .whitespacesAndNewlines) &&
      text.rangeOfCharacter(from: .controlCharacters) == nil
  }

  func matches(_ query: String) -> Bool {
    let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
    return term.isEmpty || id.localizedCaseInsensitiveContains(term) || name.localizedCaseInsensitiveContains(term)
  }

  static let routing = [
    Self(id: "", name: "智能"), Self(id: "order", name: "顺序"), Self(id: "drain", name: "耗尽后切换"),
    Self(id: "pace-drain", name: "按额度节奏耗尽"), Self(id: "rotate", name: "轮换"),
    Self(id: "usage", name: "低用量优先"), Self(id: "pace", name: "额度节奏"),
    Self(id: "weight", name: "按权重"), Self(id: "free", name: "免费优先"), Self(id: "fast", name: "速度优先")
  ]
  static let affinity = [Self(id: "", name: "自动保持"), Self(id: "session", name: "整个会话"),
                         Self(id: "turn", name: "单轮保持"), Self(id: "off", name: "不保持"), Self(id: "strict", name: "严格保持")]
}

// Empty IDs have several distinct meanings on the wire. In particular, deleting the
// last pick must never silently change a restricted provider into an automatic one.
struct NativeProviderPicks: Equatable {
  enum Mode: String, CaseIterable {
    case automatic = "跟随默认规则", explicit = "指定模型", none = "不提供模型", family = "每系列最新", free = "仅免费"
  }
  var mode: Mode
  var ids: [String]
  var match: String {
    didSet { if Self.lines(oldValue) != Self.lines(match) { preview = nil } }
  }
  var preview: NativeProviderPatternPreview?

  // Looking at the results does not itself dirty the form.
  static func == (lhs: Self, rhs: Self) -> Bool {
    lhs.mode == rhs.mode && lhs.ids == rhs.ids && lhs.match == rhs.match
  }
  func needsPreview(comparedTo saved: [String]) -> Bool { !patterns.isEmpty && patterns != saved }

  init(_ source: [String: Any]) {
    ids = source["chosen"] as? [String] ?? []
    match = (source["match"] as? [String] ?? []).joined(separator: "\n")
    if !ids.isEmpty || !match.isEmpty { mode = .explicit }
    else if source["noModels"] as? Bool == true { mode = .none }
    else if source["bestInFamily"] as? Bool == true { mode = .family }
    else if source["freeOnly"] as? Bool == true { mode = .free }
    else { mode = .automatic }
  }

  var models: [String] { mode == .explicit ? ids : [] }
  var patterns: [String] { mode == .explicit ? Self.lines(match) : [] }
  var valid: Bool {
    (mode != .explicit || !models.isEmpty || !patterns.isEmpty) && Self.validList(models) && Self.validList(patterns)
  }
  var title: String {
    mode == .explicit ? "已选 \(ids.count) · 规则 \(patterns.count)" : mode.rawValue
  }

  // Stage only a complete copy. The inventory independently checks the proof's
  // provider and snapshot before it will construct a write request.
  func stagedSelection(savedRules: [String], unadded: String, checking: Bool,
                       verified: NativeProviderPatternPreview?) -> Self? {
    guard valid, !checking, unadded.isEmpty else { return nil }
    let rules = patterns
    let proof = !rules.isEmpty && verified?.rules == rules ? verified : nil
    guard !needsPreview(comparedTo: savedRules) || proof != nil else { return nil }
    var staged = self
    staged.ids = models
    staged.match = rules.joined(separator: "\n")
    staged.preview = proof
    return staged
  }

  static func validList(_ list: [String]) -> Bool {
    list.count <= 8192 && list.allSatisfy(NativeProviderChoice.valid) && Set(list).count == list.count
  }
  static func lines(_ text: String) -> [String] {
    text.split(whereSeparator: { $0.isNewline }).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
  }
  mutating func select(_ items: [String]) {
    var seen = Set(ids)
    for id in items where NativeProviderChoice.valid(id) && seen.insert(id).inserted { ids.append(id) }
  }
  mutating func deselect(_ items: [String]) {
    let removed = Set(items)
    ids.removeAll { removed.contains($0) }
  }
  func rows(in catalog: [NativeProviderChoice], query: String, selectedOnly: Bool) -> [NativeProviderChoice] {
    let chosen = Set(ids), listed = Set(catalog.map(\.id))
    let extra = ids.filter { !listed.contains($0) }.map { NativeProviderChoice(id: $0, name: "手动指定") }
    return (extra + catalog).filter { (!selectedOnly || chosen.contains($0.id)) && $0.matches(query) }
  }
}

struct NativeProviderChain: Equatable {
  private(set) var ids: [String]
  static func valid(_ id: String) -> Bool {
    NativeProviderChoice.valid(id) && !id.hasPrefix("/") && !id.hasSuffix("/") && id.contains("/")
  }
  mutating func add(_ id: String) {
    guard Self.valid(id), !ids.contains(id), ids.count < 512 else { return }
    ids.append(id)
  }
  mutating func move(_ id: String, up: Bool) {
    guard let index = ids.firstIndex(of: id) else { return }
    let next = up ? index - 1 : index + 1
    if ids.indices.contains(next) { ids.swapAt(index, next) }
  }
  mutating func remove(_ id: String) { ids.removeAll { $0 == id } }
}

struct NativeProviderDraft {
  // These fields lack server-side patch semantics. Do not copy summary flags,
  // time-varying stats or optional settings which the server retains on omission.
  static let carried: Set<String> = [
    "icon", "iconFrom", "chat", "responses", "anthropic", "gemini", "decide", "catalog", "website", "keysUrl",
    "baseAPI", "searches", "pinUpstream", "unredacted", "countFree", "billing", "balanceURL", "balancePath",
    "balanceMethod", "modelsURL", "fallback", "unlisted"
  ]
  static let config = carried.union(["id", "name", "preset", "chosen", "match", "noModels", "freeOnly", "bestInFamily",
                                     "routing", "affinity", "off", "offUntil"])
  let id: String
  let originalOff: Bool
  let keyWasSet: Bool
  let proxyWasSet: Bool
  let headersWereSet: Bool
  private let original: [String: Any]
  // A recycled list destination must not pair an old draft with a newer inventory for the same ID.
  var originalConfiguration: Data? {
    guard JSONSerialization.isValidJSONObject(original) else { return nil }
    return try? JSONSerialization.data(withJSONObject: original, options: .sortedKeys)
  }
  let initialPicks: NativeProviderPicks
  let initialChain: NativeProviderChain
  let originalRouting: String
  let originalAffinity: String
  var name: String
  var chat: String
  var responses: String
  var anthropic: String
  var gemini: String
  var apiKey = ""
  var proxy = ""
  var picks: NativeProviderPicks
  var chain: NativeProviderChain
  var routing: String
  var affinity: String
  var searches: Bool
  var countFree: Bool
  var unredacted: Bool

  init(record: NativeAdminRecord) {
    let values = record.values
    original = values.filter { Self.config.contains($0.key) }
    func text(_ key: String) -> String { values[key] as? String ?? "" }
    func flag(_ key: String) -> Bool { values[key] as? Bool ?? false }
    id = text("id")
    name = text("name")
    originalOff = flag("off")
    keyWasSet = (values["key"] as? [String: Any])?["set"] as? Bool == true
    proxyWasSet = flag("proxyConfigured")
    headersWereSet = flag("headersConfigured")
    chat = text("chat")
    responses = text("responses")
    anthropic = text("anthropic")
    gemini = text("gemini")
    initialPicks = NativeProviderPicks(values)
    picks = initialPicks
    initialChain = NativeProviderChain(ids: values["fallback"] as? [String] ?? [])
    chain = initialChain
    originalRouting = text("routing")
    routing = originalRouting
    originalAffinity = text("affinity")
    affinity = originalAffinity
    searches = flag("searches")
    countFree = flag("countFree")
    unredacted = flag("unredacted")
  }

  var models: String {
    get { picks.models.joined(separator: "\n") }
    set { picks.mode = .explicit; picks.ids = NativeProviderPicks.lines(newValue) }
  }
  var keyStatus: String { keyWasSet ? "已配置密钥" : "未配置密钥" }
  var changesKey: Bool { !apiKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
  var changesProxy: Bool { !proxy.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
  var changesConfiguration: Bool {
    func text(_ key: String) -> String { original[key] as? String ?? "" }
    func flag(_ key: String) -> Bool { original[key] as? Bool ?? false }
    return name != text("name") || chat != text("chat") || responses != text("responses") ||
      anthropic != text("anthropic") || gemini != text("gemini") || picks != initialPicks || chain != initialChain ||
      searches != flag("searches") || countFree != flag("countFree") || unredacted != flag("unredacted") ||
      changesKey || changesProxy
  }
  var hasChanges: Bool { changesConfiguration || routing != originalRouting || affinity != originalAffinity }
  var hasEndpoint: Bool {
    [chat, responses, anthropic, gemini].contains { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
  }

  func requestBody() -> [String: Any] {
    var body = original.filter { Self.carried.contains($0.key) }
    body["id"] = id
    body["from"] = id
    body["preset"] = original["preset"]
    body["name"] = name
    body["chat"] = chat
    body["responses"] = responses
    body["anthropic"] = anthropic
    body["gemini"] = gemini
    body["models"] = picks.models
    if picks != initialPicks {
      if picks.patterns != initialPicks.patterns { body["match"] = picks.patterns }
      body["noModels"] = picks.mode == .none
      body["freeOnly"] = picks.mode == .free
      body["bestInFamily"] = picks.mode == .family
    }
    body["fallback"] = chain.ids
    body["searches"] = searches
    body["countFree"] = countFree
    body["unredacted"] = unredacted
    if changesKey { body["key"] = apiKey }
    if changesProxy { body["proxy"] = proxy }
    if routing != originalRouting { body["routing"] = routing }
    if affinity != originalAffinity { body["affinity"] = affinity }
    return body
  }
}
