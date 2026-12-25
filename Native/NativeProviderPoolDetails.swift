import Foundation

// Anonymous, display-only facts from one /api/providers snapshot. Ordinals are assigned
// before filtering, never carried across reloads, and are not selectors for mutations.
struct NativeProviderPoolDetails: Equatable {
  enum Kind: String, CaseIterable { case login = "登录记录", key = "Key" }
  enum Role { case active, standby, off, unknown }
  enum Restriction { case resting, notice }
  enum Filter: String, CaseIterable {
    case all = "全部状态", attention = "需关注", active = "当前登录或首选", standby = "待命", off = "已停用"
    case lapsed = "登录失效", paused = "暂停或定时停用", rest = "休息中 Key", notice = "Key 限制提醒"
    case model = "模型级提醒", held = "达到上限", incomplete = "状态不完整"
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
    var usageHeld = false
    var usageExemptions = false
    var spendHeld = false
    var placeholder = false
    var invalidSummary = false
    var incomplete: Bool { invalidSummary || role == .unknown }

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
      if restriction == .resting { labels.append("Key 休息中") }
      if restriction == .notice { labels.append("Key 限制提醒") }
      if modelRests > 0 { labels.append("模型休息 \(modelRests) 条") }
      if modelWarnings > 0 { labels.append("模型限制提醒 \(modelWarnings) 条") }
      if usageHeld { labels.append(usageExemptions ? "已达用量上限，部分模型豁免" : "已达用量上限") }
      if spendHeld { labels.append("已达支出上限") }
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
      case .rest: return restriction == .resting
      case .notice: return restriction == .notice
      case .model: return modelNotices > 0
      case .held: return usageHeld || spendHeld
      case .incomplete: return incomplete
      }
    }
  }

  static let limit = 512
  let members: [Member]
  let malformedList: Bool
  // Only the original count survives for a truncated list, never its tail.
  let truncatedTotals: [Kind: Int]
  var truncated: Bool { !truncatedTotals.isEmpty }
  var isEmpty: Bool { members.isEmpty && !malformedList }
  var attentionCount: Int { members.filter(\.needsAttention).count }
  func rows(_ filter: Filter, kind: Kind? = nil) -> [Member] {
    members.filter { (kind == nil || kind == $0.kind) && $0.matches(filter) }
  }

  typealias Row = [String: Any]
  init(_ provider: Row, asOf: Date = Date()) {
    var invalid = false, result: [Member] = []
    var totals = [Kind: Int]()
    func read(_ raw: Any?, kind: Kind) {
      guard let raw else { return }
      guard let list = raw as? [Any] else { invalid = true; return }
      if list.count > Self.limit { totals[kind] = list.count }
      for (index, value) in list.prefix(Self.limit).enumerated() {
        guard let row = value as? Row else {
          result.append(Member(kind: kind, position: index + 1, placeholder: true, invalidSummary: true))
          continue
        }
        result.append(Self.project(row, kind: kind, position: index + 1, asOf: asOf))
      }
    }
    if let account = provider["account"], !(account is NSNull) {
      if let fields = account as? Row { read(fields["logins"], kind: .login) }
      else { invalid = true }
    }
    read(provider["keyList"], kind: .key)
    members = result
    malformedList = invalid
    truncatedTotals = totals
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
    return try? Date.ISO8601FormatStyle(includingFractionalSeconds: text.contains(".")).parse(text)
  }

  private static func project(_ row: Row, kind: Kind, position: Int, asOf: Date) -> Member {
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
        guard until > asOf else { return nil }
      }
      return notice ? .notice : .resting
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
    } else {
      if let rest = object(row["rest"]) { item.restriction = restriction(rest) }
      if let notices = row["rests"] {
        if let list = notices as? [Any], list.count <= 8192 {
          for value in list {
            guard let fields = value as? Row else { invalid = true; continue }
            switch restriction(fields) {
            case .resting: item.modelRests += 1
            case .notice: item.modelWarnings += 1
            case nil: break
            }
          }
        } else { invalid = true }
      }
      if let held = object(row["capHeld"]) {
        item.usageHeld = true
        if let raw = held["free"] {
          if let free = raw as? [String], free.count <= 8192, free.allSatisfy({ hasText($0, limit: 512) == true }) {
            item.usageExemptions = !free.isEmpty
          } else { invalid = true }
        }
      }
      item.spendHeld = flag(object(row["spend"])?["held"])
    }
    let missingLegacyRole = kind == .login && row["on"] == nil && row["active"] == nil
    item.invalidSummary = invalid || (item.role == .unknown && !missingLegacyRole)
    return item
  }
}
