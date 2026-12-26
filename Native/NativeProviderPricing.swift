import Foundation
import CoreFoundation

// Anonymous price policy from one provider GET. Keep numbers and counts only;
// never retain model IDs, day schedules, or the window map.
struct NativeProviderPricing: Equatable {
  let listFactor: Double?
  let currentFactor: Double?
  let windowCount: Int?
  let scopedWindowCount: Int?
  let incomplete: Bool

  static func number(_ raw: Any?, range: ClosedRange<Double>, decimals: Int) -> Double? {
    guard let n = raw as? NSNumber, CFGetTypeID(n) != CFBooleanGetTypeID() else { return nil }
    let value = n.doubleValue
    guard value.isFinite, range.contains(value) else { return nil }
    let scaled = value * pow(10.0, Double(decimals))
    guard scaled.isFinite else { return nil }
    let nearest = scaled.rounded()
    guard value == 0 || nearest != 0 else { return nil }
    // JSON round-trips of three-decimal products land up to six ulps off the
    // scaled grid; keep a bounded ulp window so those stay valid at 512.002×1000
    // and below 0.001×0.001 (0.000001) without accepting over-precise values.
    guard abs(scaled - nearest) <= min(0.001, max(1e-6, 8 * scaled.ulp)) else { return nil }
    return value
  }

  static func minute(_ raw: Any?, end: Bool) -> Int? {
    guard let text = raw as? String else { return nil }
    let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
    let parts = trimmed.split(separator: ":", omittingEmptySubsequences: false)
    guard parts.count == 2, (1...2).contains(parts[0].utf8.count), parts[1].utf8.count == 2,
          parts[0].utf8.allSatisfy({ (48...57).contains($0) }),
          parts[1].utf8.allSatisfy({ (48...57).contains($0) }),
          let hour = Int(parts[0]), let minute = Int(parts[1]), minute < 60 else { return nil }
    if hour == 24 { return end && minute == 0 ? 1440 : nil }
    guard hour < 24 else { return nil }
    return hour * 60 + minute
  }

  private static func day(_ raw: Any) -> Int? {
    guard let number = raw as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID() else { return nil }
    let value = number.doubleValue
    guard value.isFinite, value.rounded() == value, (0...6).contains(value) else { return nil }
    return Int(value)
  }

  static func windows(_ raw: Any?) -> (count: Int?, scoped: Int?) {
    guard let raw else { return (0, 0) }
    if raw is NSNull { return (0, 0) }
    guard let rows = raw as? [Any], rows.count <= 8 else { return (nil, nil) }
    var scoped = 0
    for rawWindow in rows {
      guard let window = rawWindow as? [String: Any],
            let start = minute(window["start"], end: false), let end = minute(window["end"], end: true),
            start != end,
            let rate = number(window["rate"], range: Double.leastNonzeroMagnitude...1000, decimals: 3), rate > 0 else { return (nil, nil) }
      if let rawDays = window["days"], !(rawDays is NSNull) {
        guard let days = rawDays as? [Any], days.allSatisfy({ day($0) != nil }) else { return (nil, nil) }
      }
      if let rawModels = window["models"], !(rawModels is NSNull) {
        guard let models = rawModels as? [Any], models.allSatisfy({
          guard let model = $0 as? String else { return false }
          return !model.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }) else { return (nil, nil) }
        if !models.isEmpty { scoped += 1 }
      }
    }
    return (rows.count, scoped)
  }

  init?(_ fields: [String: Any]) {
    let keys = ["priceRate", "rateWindows", "rateNow"]
    guard keys.contains(where: { fields[$0] != nil }) else { return nil }
    var invalid = false
    if let raw = fields["priceRate"] {
      if raw is NSNull {
        listFactor = nil
        invalid = true
      } else {
        listFactor = Self.number(raw, range: 0...1000, decimals: 3).map { $0 == 0 ? 1 : $0 }
        if listFactor == nil { invalid = true }
      }
    } else {
      // A missing or zero PriceRate is the upstream default of 1×.
      listFactor = 1
    }

    let windows = Self.windows(fields["rateWindows"])
    windowCount = windows.count
    scopedWindowCount = windows.scoped
    if windowCount == nil { invalid = true }

    let suppliedNow: Double?
    if let raw = fields["rateNow"] {
      suppliedNow = Self.number(raw, range: 0...1_000_000, decimals: 6)
      if suppliedNow == nil { invalid = true }
    } else {
      suppliedNow = nil
    }
    if let suppliedNow, suppliedNow > 0 {
      // Keep a valid server snapshot even if another independent field is bad.
      currentFactor = suppliedNow
    } else if fields["rateNow"] != nil && suppliedNow == nil {
      // Explicit malformed/null data is not the server's omitted 1× sentinel.
      currentFactor = nil
    } else if let windowCount {
      // rateNow is omitted for an effective 1×. With no windows, use the
      // provider's base rate; never infer a time from the device clock.
      currentFactor = windowCount > 0 ? 1 : listFactor
    } else {
      currentFactor = nil
    }
    incomplete = invalid
  }

  private static func decimal(_ value: Double, places: Int) -> String {
    let scale = Int(pow(10.0, Double(places)))
    let scaled = Int((value * Double(scale)).rounded(.toNearestOrAwayFromZero))
    let whole = scaled / scale
    let remainder = scaled % scale
    guard remainder != 0 else { return String(whole) }
    let digits = String(remainder)
    let padded = String(repeating: "0", count: max(0, places - digits.count)) + digits
    let fraction = padded.replacingOccurrences(of: "0+$", with: "", options: .regularExpression)
    return "\(whole).\(fraction)"
  }

  static func factor(_ value: Double) -> String { decimal(value, places: 3) + "×" }

  static func current(_ value: Double) -> String { decimal(value, places: 6) + "×" }
}


// What the provider endpoint says about billing, separate from price factors.
// The kind is a fixed upstream enum; never retain or echo an unknown value.
struct NativeProviderBilling: Equatable {
  enum Kind: String { case plan, payg, mixed
    var title: String {
      switch self {
      case .plan: return "套餐"
      case .payg: return "按量付费"
      case .mixed: return "套餐 + 按量付费"
      }
    }
  }
  enum Source: String { case user = "用户指定", upstream = "上游判定" }
  let kind: Kind?
  let source: Source?
  let incomplete: Bool

  init?(_ fields: [String: Any]) {
    guard fields["billing"] != nil || fields["billingKind"] != nil else { return nil }
    var invalid = false
    let rawBilling: String?
    if let value = fields["billing"] {
      if let text = value as? String { rawBilling = text }
      else { rawBilling = nil; invalid = true }
    } else { rawBilling = nil }
    let explicit: Kind?
    if let rawBilling, !rawBilling.isEmpty {
      if rawBilling == "plan" { explicit = .plan }
      else if rawBilling == "payg" { explicit = .payg }
      else { explicit = nil; invalid = true }
    } else { explicit = nil }

    let rawKind: String?
    if let value = fields["billingKind"] {
      if let text = value as? String { rawKind = text }
      else { rawKind = nil; invalid = true }
    } else { rawKind = nil }
    let serverKind = rawKind.flatMap(Kind.init(rawValue:))
    if let rawKind, !rawKind.isEmpty, serverKind == nil { invalid = true }

    if invalid {
      kind = nil
      source = nil
      incomplete = true
    } else if let explicit {
      if let serverKind, serverKind != explicit {
        kind = nil
        source = nil
        incomplete = true
      } else {
        kind = explicit
        source = .user
        incomplete = false
      }
    } else if let serverKind {
      kind = serverKind
      source = .upstream
      incomplete = false
    } else {
      // Empty or absent billingKind means upstream cannot reliably classify it.
      kind = nil
      source = nil
      incomplete = false
    }
  }
}


// A provider may set an explicit price multiplier per key. Only retain the
// count of valid overrides; key IDs and individual rates remain private.
struct NativeProviderKeyPriceSummary: Equatable {
  let overrideCount: Int?
  let incomplete: Bool

  init?(_ fields: [String: Any]) {
    guard let raw = fields["keyPriceRates"] else { return nil }
    if raw is NSNull {
      overrideCount = 0
      incomplete = false
      return
    }
    guard let rates = raw as? [String: Any], rates.count <= 512 else {
      overrideCount = nil
      incomplete = true
      return
    }
    var seen = Set<String>()
    for (key, rawRate) in rates {
      let normalized = key.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
      guard !normalized.isEmpty, key.utf8.count <= 512, seen.insert(normalized).inserted,
            let rate = NativeProviderPricing.number(rawRate, range: Double.leastNonzeroMagnitude...1000, decimals: 3), rate > 0 else {
        overrideCount = nil
        incomplete = true
        return
      }
    }
    overrideCount = rates.count
    incomplete = false
  }
}


// Endpoint-specific provider multipliers use a fixed protocol allowlist.
// Expose only how many saved endpoints have overrides, never their rates.
struct NativeProviderEndpointPriceSummary: Equatable {
  static let endpoints: Set<String> = ["chat", "responses", "anthropic", "gemini"]
  let overrideCount: Int?
  let incomplete: Bool

  init?(_ fields: [String: Any]) {
    guard let raw = fields["endpointPriceRates"] else { return nil }
    if raw is NSNull {
      overrideCount = 0
      incomplete = false
      return
    }
    guard let rates = raw as? [String: Any], rates.count <= Self.endpoints.count,
          rates.keys.allSatisfy(Self.endpoints.contains) else {
      overrideCount = nil
      incomplete = true
      return
    }
    for value in rates.values {
      guard let rate = NativeProviderPricing.number(value, range: Double.leastNonzeroMagnitude...1000, decimals: 3), rate > 0 else {
        overrideCount = nil
        incomplete = true
        return
      }
    }
    overrideCount = rates.count
    incomplete = false
  }
}


// A relay top-up conversion can combine with a per-key factor. Keep only
// the conversion state, configured interval and saved non-default factor count.
// Never retain the conversion amount, factor values, or key IDs.
struct NativeProviderKeyRateFactorSummary: Equatable {
  let conversionConfigured: Bool?
  let factorCount: Int?
  let readKeyCount: Int?
  let incomplete: Bool  // Conversion, interval, factor and group-rate diagnostics.

  // 1...168 integer hours; omitted/0 follows upstream's default six.
  // Explicit null and malformed values remain unreadable. This is a saved
  // setting, never a claim about actual refresh time or a rate-read result.
  enum ReadInterval: Equatable {
    case standard, configured(Int), unreadable

    init(_ raw: Any?) {
      // GET omits zero. An explicit null is not a missing field.
      guard let hours = NativeAdminPageModel.safeUsageCount(raw ?? 0), hours <= 168 else {
        self = .unreadable
        return
      }
      self = hours == 0 ? .standard : .configured(hours)
    }

    var displayText: String {
      switch self {
      case .standard: return "6 小时（默认）"
      case .configured(let hours): return "\(hours) 小时（已设置）"
      case .unreadable: return "无法读取"
      }
    }
  }

  // nil hides the row; an unreadable setting must not masquerade as the default.
  let readInterval: ReadInterval?

  init?(_ fields: [String: Any]) {
    guard fields["topUpRate"] != nil || fields["keyRateFactors"] != nil else { return nil }
    let rawTopUp = fields["topUpRate"] ?? 0
    guard let topUp = NativeProviderPricing.number(rawTopUp, range: 0...1000, decimals: 4) else {
      conversionConfigured = nil
      readInterval = nil
      factorCount = nil
      readKeyCount = nil
      incomplete = true
      return
    }
    let configured = topUp > 0
    conversionConfigured = configured
    readInterval = configured ? ReadInterval(fields["rateReadHours"]) : nil
    guard configured else {
      factorCount = nil
      readKeyCount = nil
      incomplete = false
      return
    }
    var malformed = false
    var groupCount: Int? = 0
    if let rawGroupRates = fields["keyGroupRates"] {
      if rawGroupRates is NSNull {
        groupCount = nil
        malformed = true
      } else if let groupRates = rawGroupRates as? [String: Any], groupRates.count <= 512 {
        var seenReadKeys = Set<String>()
        var groupRowsAreValid = true
        for (key, rawRate) in groupRates {
          let normalized = key.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
          guard !normalized.isEmpty, key.utf8.count <= 512, seenReadKeys.insert(normalized).inserted,
                let rate = rawRate as? NSNumber, CFGetTypeID(rate) != CFBooleanGetTypeID(),
                rate.doubleValue.isFinite, rate.doubleValue >= 0 else {
            groupRowsAreValid = false
            break
          }
        }
        groupCount = groupRowsAreValid ? groupRates.count : nil
        malformed = !groupRowsAreValid
      } else {
        groupCount = nil
        malformed = true
      }
    }
    readKeyCount = groupCount
    guard let rawFactors = fields["keyRateFactors"], !(rawFactors is NSNull) else {
      factorCount = 0
      incomplete = malformed
      return
    }
    guard let factors = rawFactors as? [String: Any], factors.count <= 512 else {
      factorCount = nil
      incomplete = true
      return
    }
    var seen = Set<String>()
    var validCount = 0
    var hadInvalidEntry = false
    for (key, rawFactor) in factors {
      let normalized = key.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
      guard !normalized.isEmpty, key.utf8.count <= 512,
            let factor = NativeProviderPricing.number(rawFactor, range: Double.leastNonzeroMagnitude...1000, decimals: 4),
            factor > 0 else {
        hadInvalidEntry = true
        continue
      }
      guard seen.insert(normalized).inserted else {
        factorCount = nil
        incomplete = true
        return
      }
      if factor != 1 { validCount += 1 }
    }
    factorCount = validCount
    incomplete = malformed || hadInvalidEntry
  }
}
