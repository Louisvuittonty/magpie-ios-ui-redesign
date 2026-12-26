import Foundation

// Display-only policy. Null inherits the plugin; an explicit zero does not.
// Rate windows are price multipliers, not request-rate limits.
struct NativeProviderRequestLimits: Equatable {
  enum Source: String { case provider = "供应商设置", plugin = "插件默认", member = "单独设置", standard = "默认" }
  struct Bound: Equatable {
    let count: Int
    let source: Source
    var description: String {
      let text = count == 0 ? "不限" : String(count)
      return source == .standard ? text : "\(text) · \(source.rawValue)"
    }
  }
  enum Queue: Equatable {
    case disabled, enabled(size: Int?, wait: Int?), unknown
  }
  // Configured image policy from the same response only: never the ids or the
  // map itself, and none of the caps the gateway learns from a refusal.
  // Both fields are omitempty, so an absent one means unset, not an error.
  struct Images: Equatable {
    let general: Int?    // "*" in maxImages: every model of the provider
    let overrides: Int?  // how many models set their own positive cap
    let side: Int?       // imageSide long edge, 0 for as they came
    var incomplete: Bool { general == nil || overrides == nil || side == nil }

    // nil for a response with neither field, so older data gains no image UI.
    static func read(_ fields: [String: Any]) -> Images? {
      guard fields["maxImages"] != nil || fields["imageSide"] != nil else { return nil }
      // omitempty on an int: absent is 0, as it came. A saved size is 256...8192.
      let side = NativeProviderRequestLimits.count(fields["imageSide"] ?? 0, max: 8192).flatMap {
        $0 == 0 || $0 >= 256 ? $0 : nil
      }
      // omitempty on a map: absent means no cap was configured for any model.
      guard let raw = fields["maxImages"] else { return Images(general: 0, overrides: 0, side: side) }
      guard let caps = raw as? [String: Any] else { return Images(general: nil, overrides: nil, side: side) }
      // "*" is the provider's own cap for a model with none, as in ImageCapOf.
      let general = NativeProviderRequestLimits.count(caps["*"] ?? 0, max: 1000)
      guard caps.count <= 8192 else { return Images(general: general, overrides: nil, side: side) }
      var total = 0
      for (id, value) in caps where id != "*" {
        // A saved cap is a whole number 1...1000 under a model id; 0 is none
        // set, as normalMaxImages drops it, so it is not an override.
        guard NativeProviderChoice.valid(id), let n = NativeProviderRequestLimits.count(value, max: 1000) else {
          return Images(general: general, overrides: nil, side: side)
        }
        if n > 0 { total += 1 }
      }
      return Images(general: general, overrides: total, side: side)
    }
  }
  let images: Images?
  // Whether this response carried any of the concurrency fields below.
  let hasOtherLimits: Bool
  let requests: Bound?
  let accounts: Bound?
  let perMinute: Int?
  let rateWait: Int?
  let sessions: Int?
  let firstToken: Int?
  let queue: Queue
  let unassigned: NativeProviderLane.Load?
  let incomplete: Bool

  static func count(_ value: Any?, max: Int) -> Int? {
    guard let value = NativeAdminPageModel.safeUsageCount(value), value <= max else { return nil }
    return value
  }

  init?(_ fields: [String: Any], lanes: [String: Any]? = nil) {
    let names = ["maxConcurrency", "pluginConcurrency", "maxAccounts", "pluginAccounts", "maxRPM",
                 "maxSessions", "queueLimit", "queueWait", "noQueue", "firstToken"]
    images = Images.read(fields)
    hasOtherLimits = names.contains(where: { fields[$0] != nil })
    guard hasOtherLimits || images != nil else { return nil }
    var invalid = false
    func read(_ name: String, _ maximum: Int) -> Int? {
      guard let raw = fields[name] else { return 0 } // omitempty on non-pointer fields
      guard let n = Self.count(raw, max: maximum) else { invalid = true; return nil }
      return n
    }
    func resolve(_ name: String, plugin: String) -> Bound? {
      if let value = fields[name], !(value is NSNull) {
        return read(name, 1000).map { Bound(count: $0, source: .provider) }
      }
      // Both pointer fields are present (possibly null) in the current API.
      // Do not promise an unlimited default on older, partial responses.
      guard fields[name] != nil || fields[plugin] != nil else { return nil }
      guard let n = read(plugin, 1000) else { return nil }
      return Bound(count: n, source: n == 0 ? .standard : .plugin)
    }
    requests = resolve("maxConcurrency", plugin: "pluginConcurrency")
    accounts = resolve("maxAccounts", plugin: "pluginAccounts")
    perMinute = read("maxRPM", 10_000)
    sessions = read("maxSessions", 1000)
    firstToken = read("firstToken", 600)
    // NoQueue bypasses the concurrency queue only. Rate limiting still
    // uses a shorter, positive queueWait even on those providers.
    let wait = read("queueWait", 3600)
    rateWait = (perMinute ?? 0) > 0 ? wait.map { $0 > 0 ? min($0, 120) : 120 } : nil
    switch NativeAdminPageModel.safeUsageBoolean(fields["noQueue"] ?? false) {
    case true: queue = .disabled
    case false: queue = .enabled(size: read("queueLimit", 10_000), wait: wait)
    case nil: queue = .unknown; invalid = true
    }
    if let id = fields["id"] as? String, NativeProviderLane.validProvider(id), let lanes {
      unassigned = NativeProviderLane.read(id, in: lanes, invalid: &invalid)
    } else { unassigned = nil }
    incomplete = invalid || images?.incomplete == true
  }
}

// Only anonymous values from the same GET are retained. No polling or
// persistent join keys. The gateway's lane.limit can be stale: like the
// web editor, use the configured provider/member limits for comparisons.
struct NativeProviderLane: Equatable {
  typealias Bound = NativeProviderRequestLimits.Bound
  struct Load: Equatable {
    let busy: Int
    let waiting: Int
    var description: String { "并发占用 \(busy) · 排队 \(waiting)" }
  }
  static func validProvider(_ id: String) -> Bool {
    NativeProviderChoice.valid(id) && !id.contains("@") && !id.contains("#")
  }
  static func read(_ name: String, in lanes: Row, invalid: inout Bool) -> Load? {
    guard let slot = lanes.index(forKey: name) else { return nil }
    guard lanes[slot].key.utf8.elementsEqual(name.utf8), let lane = lanes[slot].value as? Row,
          let busy = NativeAdminPageModel.safeUsageCount(lane["busy"]),
          let waiting = NativeAdminPageModel.safeUsageCount(lane["waiting"]) else {
      invalid = true; return nil
    }
    return Load(busy: busy, waiting: waiting)
  }
  let limit: Bound?
  let load: Load?
  let incomplete: Bool
  var individual: Bool { limit?.source == .member }
  var busy: Bool { (load?.busy ?? 0) > 0 }
  var queued: Bool { (load?.waiting ?? 0) > 0 }
  var full: Bool {
    guard let limit, limit.count > 0, let load else { return false }
    return load.busy >= limit.count
  }
  var description: String {
    var parts: [String] = []
    if let load { parts.append(load.description) }
    if full { parts.append("并发已满") }
    if let limit { parts.append("并发上限：" + limit.description) }
    if incomplete { parts.append("部分并发信息不可用") }
    return parts.joined(separator: " · ")
  }
}

extension NativeProviderLane {
  typealias Row = [String: Any]

  // Reject non-unique references, including duplicates outside the preview.
  // For a large list, keep at most 512 names temporarily and never scan an
  // unbounded tail. Gateway and configuration maps use different separators.
  static func project(_ rows: [Any], kind: NativeProviderPoolDetails.Kind, provider: Row,
                      base: Bound?, lanes: Row?) -> [Int: Self] {
    let own = provider["accountConcurrency"] as? Row
    let invalidMap = provider["accountConcurrency"] != nil && own == nil
    let hasOverrides = invalidMap || own?.isEmpty == false
    let hasLanes = lanes?.isEmpty == false
    let visible = rows.prefix(NativeProviderPoolDetails.limit)
    let inherited = base.map { Self(limit: $0, load: nil, incomplete: false) }
    let unknown = Self(limit: nil, load: nil, incomplete: true)
    var result: [Int: Self] = [:]
    if !hasOverrides && !hasLanes {
      if let inherited, inherited.limit?.source != .standard {
        for index in visible.indices { result[index] = inherited }
      }
      return result
    }
    guard rows.count <= 8192 else {
      for index in visible.indices { result[index] = unknown }
      return result
    }
    let login = kind == .login
    let id = provider["id"] as? String ?? ""
    let canJoin = validProvider(id)
    var owners: [String: Int] = [:]
    for (i, value) in rows.enumerated() {
      guard let ref = (value as? Row)?[login ? "user" : "id"] as? String,
            NativeProviderChoice.valid(ref), login || (!ref.contains("#") && !ref.contains("@")) else {
        if i < visible.count && hasOverrides { result[i] = unknown }
        continue
      }
      let key = ref.lowercased()
      if let original = owners[key] {
        result[original] = unknown
        if i < visible.count { result[i] = unknown }
        continue
      }
      guard i < visible.count else { continue }
      owners[key] = i
      var bound = invalidMap ? nil : base
      var invalid = invalidMap
      if let own, let slot = own.index(forKey: key) {
        if own[slot].key.utf8.elementsEqual(key.utf8),
           let count = NativeProviderRequestLimits.count(own[slot].value, max: 1000) {
          bound = Bound(count: count, source: .member)
        } else { bound = nil; invalid = true }
      }
      var load: Load?
      if hasLanes && canJoin, let lanes {
        let name = id + (login ? "@" + key : "#" + ref)
        load = read(name, in: lanes, invalid: &invalid)
      }
      if invalid || load != nil || (bound != nil && bound?.source != .standard) {
        result[i] = Self(limit: bound, load: load, incomplete: invalid)
      }
    }
    return result
  }
}
