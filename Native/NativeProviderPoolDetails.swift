import Foundation

// Anonymous, display-only facts from one /api/providers snapshot. Ordinals are assigned
// before filtering, never carried across reloads, and are not selectors for mutations.
struct NativeProviderPoolDetails: Equatable {
  enum Kind: String, CaseIterable { case login = "登录记录", key = "Key" }
  enum Role { case active, standby, off, unknown }
  enum Restriction { case resting, notice, vendorDisabled }
  enum Filter: String, CaseIterable {
    case all = "全部状态", attention = "需关注", active = "当前登录或首选", standby = "待命", off = "池内已停用"
    case lapsed = "登录失效", paused = "暂停或定时停用", vendorDisabled = "厂商已停用"
    case rest = "休息中", notice = "限制提醒"
    case model = "模型级限制", held = "达到上限", incomplete = "状态不完整"
    case spendConfigured = "已设消费上限", spendHeld = "已达消费上限"

    case usageHeld = "已达用量上限", usageExemptions = "达限但部分模型豁免"
    case balanceSet = "已设手填余额", balanceLow = "余额为零或负数", balanceUnknown = "余额未知"

    case running = "占用并发名额", queued = "有请求排队", full = "并发已满", individual = "单独设置并发"

    case weighted = "权重大于 1"
    enum Group: String, CaseIterable {
      case general = "通用状态", role = "池内状态", concurrency = "并发与排队"
      case spend = "Key 消费上限", usage = "Key 用量上限", balance = "Key 手填余额"
    }
    var group: Group {
      switch self {
      case .weighted: return .role
      case .running, .queued, .full, .individual: return .concurrency
      case .active, .standby, .off, .paused: return .role
      case .usageHeld, .usageExemptions: return .usage
      case .spendConfigured, .spendHeld: return .spend
      case .balanceSet, .balanceLow, .balanceUnknown: return .balance
      case .all, .attention, .lapsed, .vendorDisabled, .rest, .notice, .model, .held, .incomplete: return .general
      }
    }

    // The type picker is independent of the status picker. Never leave a
    // Key-only condition applied when switching to logins, or vice versa.
    func allows(_ kind: Kind?) -> Bool {
      switch kind {
      case .login: return group != .usage && group != .spend && group != .balance && self != .held
      case .key: return self != .lapsed && self != .vendorDisabled
      case nil: return true
      }
    }
  }

  struct Member: Identifiable, Equatable {
    let kind: Kind
    let position: Int
    var role: Role = .unknown
    var disabledLogin = false
    var lapsed = false
    var paused = false
    var timed = false
    var returning = false
    var restriction: Restriction?
    var modelRests = 0
    var modelWarnings = 0
    var modelNotices: Int { modelRests + modelWarnings }
    var usage: NativeProviderKeyUsage?
    var usageHeld: Bool { usage != nil }
    var usageExemptions: Bool { usage?.exemptions == true }
    var lane: NativeProviderLane?
    var weight: NativeProviderWeight?
    var balance: NativeProviderKeyBalance?
    var spend: NativeProviderKeySpend = .absent
    var spendHeld: Bool { spend.held }
    var placeholder = false
    var invalidSummary = false
    var incomplete: Bool { invalidSummary || role == .unknown || lane?.incomplete == true }

    var id: String { "\(kind == .login ? "login" : "key").\(position)" }
    var title: String { "\(kind.rawValue) \(position)" }
    var roleLabel: String {
      switch role {
      case .active: return kind == .login ? "当前登录" : "首选"
      case .standby: return "待命"
      case .off: return "已停用"
      case .unknown: return "未报告状态"
      }
    }
    var flags: [String] {
      var labels: [String] = []
      if disabledLogin { labels.append("在账户池中已停用") }
      if lapsed { labels.append("登录失效，需重新登录") }
      if paused { labels.append("已暂停") }
      if timed { labels.append("定时停用") }
      if returning { labels.append("等待自动切回") }
      if restriction == .vendorDisabled { labels.append("厂商已停用此登录，请在原版页面核查") }
      if restriction == .resting { labels.append(kind == .login ? "登录休息中" : "Key 休息中") }
      if restriction == .notice { labels.append(kind == .login ? "登录限制提醒" : "Key 限制提醒") }
      if modelRests > 0 { labels.append("模型休息 \(modelRests) 条") }
      if modelWarnings > 0 { labels.append("模型限制提醒 \(modelWarnings) 条") }
      if let usage, usage.window == nil { labels.append(usage.title) }
      if spend == .legacyHeld { labels.append("已达消费上限") }
      if incomplete { labels.append("状态不完整") }
      return labels
    }
    var needsAttention: Bool {
      disabledLogin || lapsed || paused || timed || returning || restriction != nil || modelNotices > 0 || usageHeld || spendHeld || incomplete
    }
    func matches(_ filter: Filter) -> Bool {
      switch filter {
      case .all: return true
      case .attention: return needsAttention
      case .active: return role == .active
      case .standby: return role == .standby
      case .off: return role == .off || disabledLogin
      case .lapsed: return lapsed
      case .paused: return paused || timed
      case .vendorDisabled: return restriction == .vendorDisabled
      case .rest: return restriction == .resting
      case .notice: return restriction == .notice
      case .model: return modelNotices > 0
      case .held: return usageHeld || spendHeld
      case .usageHeld: return usageHeld
      case .usageExemptions: return usageHeld && usageExemptions
      case .balanceSet: return balance != nil
      case .balanceLow: return balance?.state.nonPositive == true
      case .balanceUnknown: return balance?.state.unknown == true
      case .spendConfigured: return spend.configured
      case .spendHeld: return spendHeld
      case .weighted: return (weight?.value ?? 1) > 1
      case .running: return lane?.busy == true
      case .queued: return lane?.queued == true
      case .full: return lane?.full == true
      case .individual: return lane?.individual == true
      case .incomplete: return incomplete
      }
    }
  }

  static let limit = 512
  let members: [Member]
  private(set) var unavailableWeights = Set<Kind>()
  let malformedList: Bool
  // Only the original count survives for a truncated list, never its tail.
  let truncatedTotals: [Kind: Int]
  var truncated: Bool { !truncatedTotals.isEmpty }
  var isEmpty: Bool { members.isEmpty && !malformedList }
  var attentionCount: Int { members.filter(\.needsAttention).count }
  func rows(_ filter: Filter, kind: Kind? = nil) -> [Member] {
    members.filter { (kind == nil || kind == $0.kind) && $0.matches(filter) }
  }

  struct FilterSection: Identifiable {
    struct Choice: Identifiable {
      let filter: Filter
      let count: Int
      var id: Filter { filter }
    }
    let group: Filter.Group
    let choices: [Choice]
    var id: Filter.Group { group }
  }

  // Offer only options supported by the selected type and this loaded snapshot.
  // A single-kind pool has no type picker, but obeys the same constraints.
  func availableFilters(kind: Kind?) -> [Filter] {
    let scoped = rows(.all, kind: kind)
    guard let first = scoped.first else { return [] }
    let scope = scoped.allSatisfy { $0.kind == first.kind } ? first.kind : nil
    let weighted = scoped.contains { $0.weight != nil }
    let lanes = scoped.contains { $0.lane != nil }
    let balances = scoped.contains { $0.balance != nil }
    let usage = scoped.contains { $0.usageHeld }
    return Filter.allCases.filter { option in
      guard option.allows(scope) else { return false }
      if option == .weighted { return weighted }
      switch option.group {
      case .concurrency: return lanes
      case .balance: return balances
      case .usage: return usage
      case .general, .role, .spend: return true
      }
    }
  }

  // Only fixed labels and anonymous counts cross into the picker. A query never
  // searches a member or recomputes all statuses on each keystroke.
  struct FilterPreview {
    let scope: Kind?
    let count: Int
    let truncated: Bool
    let sections: [FilterSection]

    func matching(_ query: String) -> [FilterSection] {
      let text = query.trimmingCharacters(in: .whitespacesAndNewlines)
      guard !text.isEmpty else { return sections }
      return sections.compactMap { section in
        if section.group.rawValue.localizedCaseInsensitiveContains(text) { return section }
        let matches = section.choices.filter { $0.filter.rawValue.localizedCaseInsensitiveContains(text) }
        return matches.isEmpty ? nil : FilterSection(group: section.group, choices: matches)
      }
    }
  }

  func filterPreview(kind: Kind?) -> FilterPreview {
    let scoped = rows(.all, kind: kind)
    let scope = scoped.first.flatMap { first in scoped.allSatisfy { $0.kind == first.kind } ? first.kind : nil }
    let options = availableFilters(kind: kind)
    let sections = Filter.Group.allCases.compactMap { group -> FilterSection? in
      let choices = options.filter { $0.group == group }.map { option in
        FilterSection.Choice(filter: option, count: scoped.lazy.filter { $0.matches(option) }.count)
      }
      return choices.isEmpty ? nil : FilterSection(group: group, choices: choices)
    }
    let limited = scope.map { truncatedTotals[$0] != nil } ?? truncated
    return FilterPreview(scope: scope, count: scoped.count, truncated: limited, sections: sections)
  }

  typealias Row = [String: Any]
  init(_ provider: Row, asOf: Date = Date(), lanes: Row? = nil) {
    let base = NativeProviderRequestLimits(provider)?.requests
    var invalid = false, result: [Member] = []
    var totals = [Kind: Int]()
    var excluded = Set<Kind>()
    func read(_ raw: Any?, kind: Kind) {
      guard let raw else { return }
      guard let list = raw as? [Any] else { invalid = true; return }
      if list.count > Self.limit { totals[kind] = list.count }
      let limits = kind == .login ? Self.loginLimits(provider["accountRests"], logins: list) : [:]
      let loads = NativeProviderLane.project(list, kind: kind, provider: provider, base: base, lanes: lanes)
      let weights = NativeProviderWeight.project(list, kind: kind, provider: provider)
      if weights == nil { excluded.insert(kind) }
      let showBalance = kind == .key && NativeProviderKeyBalance.isVisible(for: provider)
      for (index, value) in list.prefix(Self.limit).enumerated() {
        guard let row = value as? Row else {
          result.append(Member(kind: kind, position: index + 1, placeholder: true, invalidSummary: true))
          continue
        }
        var member = Self.project(row, kind: kind, position: index + 1, limits: limits[index], asOf: asOf)
        member.lane = loads[index]
        member.weight = weights?[index]
        if showBalance { member.balance = NativeProviderKeyBalance(row["balance"]) }
        result.append(member)
      }
    }
    if let account = provider["account"], !(account is NSNull) {
      if let fields = account as? Row { read(fields["logins"], kind: .login) }
      else { invalid = true }
    }
    read(provider["keyList"], kind: .key)
    members = result
    unavailableWeights = excluded
    malformedList = invalid
    truncatedTotals = totals
  }

  // This join is local to one provider and one projection. Only the first 512
  // positions get entries. Check later identifiers solely to reject collisions.
  private enum LoginLimits { case unknown, entries([Any]) }
  private static func loginLimits(_ raw: Any?, logins: [Any]) -> [Int: LoginLimits] {
    guard let raw, !(raw is NSNull) else { return [:] }
    let visible = logins.prefix(limit)
    guard let map = raw as? Row else {
      return Dictionary(uniqueKeysWithValues: visible.indices.map { ($0, .unknown) })
    }
    guard !map.isEmpty else { return [:] }
    var matches: [Int: LoginLimits] = [:]
    var owners: [String: Int] = [:]
    let lookupLimit = 8192
    // A larger list cannot be checked for uniqueness within this budget.
    let checked = logins.count <= lookupLimit ? logins[...] : visible
    for (index, value) in checked.enumerated() {
      guard let user = (value as? Row)?["user"] as? String, hasText(user, limit: 512) == true else {
        if index < limit { matches[index] = .unknown }
        continue
      }
      let name = user.lowercased()
      if let other = owners[name] {
        matches[other] = .unknown
        if index < limit { matches[index] = .unknown }
        continue
      }
      guard index < limit, let slot = map.index(forKey: name) else { continue }
      // Swift String equality is canonically equivalent; JS object keys are exact.
      guard logins.count <= lookupLimit, map[slot].key.utf8.elementsEqual(name.utf8),
            let rows = map[slot].value as? [Any], rows.count <= 8192 else {
        matches[index] = .unknown; continue
      }
      guard !rows.isEmpty else { continue }
      owners[name] = index
      matches[index] = .entries(rows)
    }
    return matches
  }

  // agy-cli can update its actual sign-in independently of pool enablement.
  // Only a Key must be both enabled and first to be active.
  private static func role(_ row: Row, kind: Kind, position: Int) -> Role {
    guard let on = NativeAdminPageModel.safeUsageBoolean(row["on"]),
          let active = NativeAdminPageModel.safeUsageBoolean(row["active"]),
          kind == .login || !active || (on && position == 1) else { return .unknown }
    return active ? .active : on ? .standby : .off
  }

  static func hasText(_ value: Any?, limit: Int) -> Bool? {
    guard let value else { return false }
    guard let text = value as? String, text.utf8.count <= limit,
          text.rangeOfCharacter(from: .controlCharacters) == nil else { return nil }
    return !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
  }

  private static func deadline(_ raw: Any) -> Date? {
    guard let text = raw as? String, (20...35).contains(text.utf8.count),
          text.range(of: #"\A[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}(\.[0-9]{1,9})?(Z|[+-][0-9]{2}:[0-9]{2})\z"#,
                     options: .regularExpression) != nil else { return nil }
    // JavaScript Date.parse truncates fractions to milliseconds. Cut them
    // before parsing: converting nanoseconds to a Date can round into the next ms.
    guard let dot = text.firstIndex(of: ".") else { return try? Date.ISO8601FormatStyle().parse(text) }
    let fraction = text[text.index(after: dot)...].prefix(while: \.isNumber)
    let seconds = String(text[..<dot]) + text[fraction.endIndex...]
    guard let date = try? Date.ISO8601FormatStyle().parse(seconds),
          let ms = Int((String(fraction) + "00").prefix(3)) else { return nil }
    return Date(timeIntervalSince1970: date.timeIntervalSince1970 + Double(ms) / 1000)
  }

  private static func project(_ row: Row, kind: Kind, position: Int, limits: LoginLimits?, asOf: Date) -> Member {
    var item = Member(kind: kind, position: position)
    var invalid = false
    func flag(_ value: Any?) -> Bool {
      guard let value else { return false }
      guard let parsed = NativeAdminPageModel.safeUsageBoolean(value) else { invalid = true; return false }
      return parsed
    }
    func object(_ value: Any?) -> Row? {
      guard let value, !(value is NSNull) else { return nil }
      guard let fields = value as? Row else { invalid = true; return nil }
      return fields
    }
    // `notice` defaults to false. Only a notice may have no vendor reset
    // time (Go zero time). Older snapshots can omit `until` entirely.
    func restriction(_ fields: Row) -> Restriction? {
      guard !fields.isEmpty, let notice = NativeAdminPageModel.safeUsageBoolean(fields["notice"] ?? false) else {
        invalid = true; return nil
      }
      if let raw = fields["until"] {
        if raw as? String == "0001-01-01T00:00:00Z" { return notice ? .notice : nil }
        guard let until = deadline(raw) else { invalid = true; return nil }
        if notice && until.timeIntervalSince1970 <= 0 { return .notice }
        guard until > asOf else { return nil }
      } else if kind == .login && !notice {
        // An account rest needs a live deadline. Keep the legacy Key path above.
        invalid = true; return nil
      }
      return notice ? .notice : .resting
    }
    func modelsOrLogin(_ list: [Any]) {
      for value in list {
        guard let fields = value as? Row else { invalid = true; continue }
        guard let state = restriction(fields) else { continue }
        if kind == .login {
          // Unlike key.rests, accountRests[user] mixes both scopes. Never
          // promote an unreadable model identifier to a whole-login outage.
          if fields["model"] == nil || fields["model"] as? String == "" {
            if item.restriction != nil { invalid = true }
            // A disabled account needs user action. Notices, expired entries
            // and individual models must never set the whole-login flag.
            if state == .resting && fields["by"] as? String == "disabled" {
              item.restriction = .vendorDisabled
            } else if item.restriction == nil || item.restriction == .notice {
              item.restriction = state
            }
            continue
          }
          guard hasText(fields["model"], limit: 512) == true else { invalid = true; continue }
        }
        if state == .resting { item.modelRests += 1 }
        else { item.modelWarnings += 1 }
      }
    }
    item.role = role(row, kind: kind, position: position)
    if let raw = row["offUntil"], !(raw is NSNull) {
      if let until = deadline(raw) { item.timed = until > asOf }
      else { invalid = true }
    }
    if kind == .login {
      item.disabledLogin = item.role == .active && NativeAdminPageModel.safeUsageBoolean(row["on"]) == false
      if let lapsed = hasText(row["lapsed"], limit: 256) { item.lapsed = lapsed }
      else { invalid = true }
      item.paused = flag(row["paused"])
      item.returning = flag(row["returns"])
      switch limits {
      case .entries(let list): modelsOrLogin(list)
      case .unknown: invalid = true
      case nil: break
      }
    } else {
      if let rest = object(row["rest"]) { item.restriction = restriction(rest) }
      if let notices = row["rests"] {
        if let list = notices as? [Any], list.count <= 8192 { modelsOrLogin(list) }
        else { invalid = true }
      }
      if let held = object(row["capHeld"]) {
        let usage = NativeProviderKeyUsage(held)
        item.usage = usage
        if usage.incomplete { invalid = true }
      }
      item.spend = NativeProviderKeySpend(row["spend"])
      if item.spend == .invalid { invalid = true }
    }
    let missingLegacyRole = kind == .login && row["on"] == nil && row["active"] == nil
    item.invalidSummary = invalid || (item.role == .unknown && !missingLegacyRole)
    return item
  }
}
