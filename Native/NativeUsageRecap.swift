import Foundation

// RecapOf reads the full calendar year, including days outside the heatmap.
// Only civil dates and anonymous counts may cross the WebKit bridge.
struct NativeUsageRecap: Equatable, NativeUsageTokenCounts {
  struct Peak: Equatable {
    let date: String
    let calls: Int
  }

  let year: Int
  let years: [Int]
  let from: String
  let to: String
  let calls: Int
  let days: Int
  let busiest: Peak?
  let input: Int
  let output: Int
  let cacheRead: Int
  let cacheWrite: Int

  static func initialYear(at date: Date = Date(), zone: TimeZone = .current) -> Int {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = zone
    let year = calendar.component(.year, from: date)
    return calendar.component(.month, from: date) == 1 ? year - 1 : year
  }

  func dayRequest(for owner: NativeUsageCalendarOwner) -> NativeUsageDayRequest? {
    guard owner.kind == .recap, let busiest else { return nil }
    return NativeUsageDayRequest(calendar: owner, date: busiest.date)
  }

  static func endpoint(year: Int) -> String? {
    guard (1000...9999).contains(year) else { return nil }
    return "/api/usage/recap?year=\(year)"
  }

  private static func ordinal(_ value: String, year: Int) -> Int? {
    guard NativeMemoryStats.validDate(value), value.hasPrefix("\(year)-"),
          let month = Int(value.dropFirst(5).prefix(2)), let day = Int(value.suffix(2)) else { return nil }
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = TimeZone(secondsFromGMT: 0)!
    guard let date = calendar.date(from: DateComponents(year: year, month: month, day: day)) else { return nil }
    return calendar.ordinality(of: .day, in: .year, for: date)
  }

  init?(projection: Any, expectedYear: Int) {
    let count = NativeAdminPageModel.safeUsageCount
    guard let root = projection as? [String: Any],
          let year = count(root["year"]), year == expectedYear, Self.endpoint(year: year) != nil,
          let offered = root["years"] as? [Any], (1...2).contains(offered.count),
          let latest = count(offered.first), Self.endpoint(year: latest) != nil,
          let from = root["from"] as? String, let to = root["to"] as? String,
          let last = Self.ordinal(to, year: year), year == latest || to == "\(year)-12-31",
          let calls = count(root["calls"]), let days = count(root["days"]),
          let input = count(root["input"]), let output = count(root["output"]),
          let read = count(root["cache_read"]), let write = count(root["cache_write"]),
          root.count == (calls == 0 ? 10 : 11) else { return nil }
    let years = offered.compactMap { count($0) }
    guard years.count == offered.count, years.contains(year),
          years == [latest] || (latest > 1000 && years == [latest, latest - 1]) else { return nil }
    if calls == 0 {
      // A handed-on attempt may have tokens even when there was no counted call.
      guard from.isEmpty, days == 0, root["busiest"] == nil else { return nil }
      busiest = nil
    } else {
      guard let first = Self.ordinal(from, year: year), first <= last,
            days > 0, days <= last - first + 1, days <= calls,
            let peak = root["busiest"] as? [String: Any], peak.count == 2,
            let date = peak["date"] as? String, let index = Self.ordinal(date, year: year),
            (first...last).contains(index), days > 1 || index == first,
            let best = count(peak["calls"]), best > 0,
            best <= calls - (days - 1), best >= (calls - 1) / days + 1 else { return nil }
      busiest = Peak(date: date, calls: best)
    }
    self.year = year
    self.years = years
    self.from = from
    self.to = to
    self.calls = calls
    self.days = days
    self.input = input
    self.output = output
    cacheRead = read
    cacheWrite = write
  }
}

struct NativeUsageRecapSelection {
  struct Request: Equatable {
    let year: Int
    let automatic: Bool
    private let id = UUID()
  }

  private(set) var request: Request
  private(set) var years: [Int] = []
  private(set) var result: NativeUsageRecap?
  private(set) var failed = false

  init(initialYear: Int = NativeUsageRecap.initialYear()) {
    request = Request(year: initialYear, automatic: true)
  }

  mutating func select(_ year: Int) {
    guard years.contains(year), year != request.year else { return }
    request = Request(year: year, automatic: false)
    result = nil
    failed = false
  }

  mutating func retry() {
    guard failed else { return }
    request = Request(year: request.year, automatic: request.automatic)
    failed = false
  }

  mutating func finish(_ pending: Request, with report: NativeUsageRecap?) {
    guard pending == request, result == nil, !failed else { return }
    guard let report, report.year == pending.year else { failed = true; return }
    years = report.years
    // Match the web recap: only the initial January look-back may fall
    // forward once. Explicitly selecting an empty year stays on that year.
    if pending.automatic, report.calls == 0, let latest = years.first, latest > report.year {
      select(latest)
    } else {
      result = report
    }
  }
}
