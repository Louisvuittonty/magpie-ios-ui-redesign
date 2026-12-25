import Foundation

/// One parent sheet at a time. The date ledger belongs to this exact opening.
struct NativeUsageCalendarOwner: Equatable, Identifiable {
  enum Kind { case heatmap, recap }
  let id = UUID()
  let document: UUID
  let generation: UUID
  let kind: Kind
}

/// A fresh identity for every presentation, even when reopening the same day.
struct NativeUsageDayRequest: Identifiable, Equatable {
  let id = UUID()
  let calendar: NativeUsageCalendarOwner
  let date: String
  var period: String { date + ".." + date }
}

struct NativeUsageHeatmap {
  enum Metric: String, CaseIterable { case tokens = "Token", calls = "调用" }

  struct Day: Identifiable {
    let id: Int
    let date: String
    let calls: Int
    let tokens: Int
    var week: Int { id / 7 }
    var month: String { String(date.prefix(7)) }
    var number: String { String(date.suffix(2)) }
  }

  static let endpoint = "/api/usage/heatmap"
  static let weekCount = 53
  let from: String
  let to: String
  let days: [Day]
  let calls: Int
  let tokens: Int
  let requestDays: Int
  let monthStarts: [Day]
  private let tokenLevels: [Int]
  private let callLevels: [Int]

  func levels(_ metric: Metric) -> [Int] {
    metric == .tokens ? tokenLevels : callLevels
  }

  // Match the web calendar: scale sparse windows by max, otherwise by nonzero quartiles.
  static func shades(_ values: [Int]) -> [Int] {
    let positive = values.filter { $0 > 0 }.sorted()
    guard let top = positive.last else { return Array(repeating: 0, count: values.count) }
    if positive.count < 8 {
      return values.map { value in
        guard value > 0 else { return 0 }
        let scaled = 4 * Double(value) / Double(top) - 1e-9
        return min(4, max(1, Int(scaled.rounded(.up))))
      }
    }
    let n = positive.count
    let a = positive[n / 4], b = positive[n / 2], c = positive[3 * n / 4]
    return values.map { value in
      if value <= 0 { return 0 }
      if value == top { return 4 }
      return value <= a ? 1 : value <= b ? 2 : value <= c ? 3 : 4
    }
  }

  init?(projection: Any) {
    guard let root = projection as? [String: Any],
          let from = root["from"] as? String, let to = root["to"] as? String,
          NativeMemoryStats.validDate(from), NativeMemoryStats.validDate(to),
          let rows = root["days"] as? [[String: Any]], rows.count <= Self.weekCount * 7 else { return nil }
    // Civil dates from the instance. Never reinterpret them in the phone's time zone.
    var calendar = Calendar(identifier: .iso8601)
    calendar.timeZone = TimeZone(secondsFromGMT: 0)!
    let components = from.split(separator: "-").compactMap { Int($0) }
    guard components.count == 3,
          let start = calendar.date(from: DateComponents(year: components[0], month: components[1], day: components[2])),
          calendar.component(.weekday, from: start) == 2 else { return nil }
    var cursor = 0
    var calendarDays: [Day] = []
    for offset in 0..<(Self.weekCount * 7) {
      guard let date = calendar.date(byAdding: .day, value: offset, to: start) else { return nil }
      let parts = calendar.dateComponents([.year, .month, .day], from: date)
      guard let year = parts.year, let month = parts.month, let day = parts.day else { return nil }
      let label = String(format: "%04d-%02d-%02d", year, month, day)
      if offset == 0 && label != from { return nil }
      var calls = 0, tokens = 0
      if cursor < rows.count {
        let row = rows[cursor]
        guard let key = row["date"] as? String, key >= label else { return nil }
        if key == label {
          guard let c = NativeAdminPageModel.safeUsageCount(row["calls"]),
                let t = NativeAdminPageModel.safeUsageCount(row["tokens"]) else { return nil }
          // Handed-on rows may account for tokens without another call that day.
          calls = c
          tokens = t
          cursor += 1
        }
      }
      calendarDays.append(Day(id: offset, date: label, calls: calls, tokens: tokens))
      if label == to { break }
    }
    guard cursor == rows.count, calendarDays.last?.date == to,
          calendarDays.last?.week == Self.weekCount - 1,
          let calls = NativeMemoryStats.safeTotal(calendarDays.map(\.calls)),
          let tokens = NativeMemoryStats.safeTotal(calendarDays.map(\.tokens)) else { return nil }
    self.from = from
    self.to = to
    self.calls = calls
    self.tokens = tokens
    days = calendarDays
    requestDays = calendarDays.filter { $0.calls > 0 }.count
    monthStarts = calendarDays.filter { $0.id == 0 || $0.number == "01" }
    callLevels = Self.shades(calendarDays.map(\.calls))
    tokenLevels = Self.shades(calendarDays.map(\.tokens))
  }
}
