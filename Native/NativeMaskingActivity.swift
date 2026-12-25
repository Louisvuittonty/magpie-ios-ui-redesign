import Foundation
import SwiftUI

enum NativeMaskingPeriod: Int, CaseIterable {
  case sevenDays = 7, thirtyDays = 30

  var endpoint: String { "/api/masking/summary?days=\(rawValue)" }
  var title: String { "近 \(rawValue) 日" }
}

struct NativeMaskingActivity {
  struct Day: Identifiable, Equatable {
    let date: String
    let requests: Int
    let values: Int
    let distinct: Int
    var id: String { date }
  }

  enum Metric: String, CaseIterable {
    case requests = "涉及请求", values = "替换次数", distinct = "不同值"

    func count(_ day: Day) -> Int {
      switch self {
      case .requests: return day.requests
      case .values: return day.values
      case .distinct: return day.distinct
      }
    }
  }

  let period: NativeMaskingPeriod
  let summary: NativeMaskingSummary
  let days: [Day]

  @MainActor
  init?(response: Any, period: NativeMaskingPeriod) {
    guard let root = response as? [String: Any], let rows = root["days"] as? [Any],
          rows.count == period.rawValue,
          let safe = NativeAdminPageModel.sanitizedMaskingResponse(root) as? [String: Any],
          let requests = safe["requests"] as? Int, let values = safe["n"] as? Int,
          let distinct = safe["distinct"] as? Int, let blocked = safe["blocked"] as? Int,
          let warned = safe["warned"] as? Int, let unread = safe["unread"] as? Int,
          let putBack = safe["putBack"] as? Int, let notPutBack = safe["notPutBack"] as? Int,
          blocked <= requests, distinct <= values else { return nil }

    // Server-local calendar labels, not instants in the phone's time zone.
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = TimeZone(secondsFromGMT: 0)!
    var previous: Date?
    var days: [Day] = []
    var remainingRequests = requests
    var remainingValues = values
    var dailyDistinct = 0
    for raw in rows {
      guard let row = raw as? [String: Any], let label = row["day"] as? String,
            label.utf8.count == 10, NativeMemoryStats.validDate(label),
            let n = NativeAdminPageModel.safeUsageCount(row["n"]), n <= remainingValues,
            let r = NativeAdminPageModel.safeUsageCount(row["requests"]), r <= remainingRequests,
            let d = NativeAdminPageModel.safeUsageCount(row["distinct"]), d <= min(distinct, n),
            r > 0 || n == 0 else { return nil }
      let parts = label.split(separator: "-").compactMap { Int($0) }
      guard parts.count == 3,
            let date = calendar.date(from: DateComponents(year: parts[0], month: parts[1], day: parts[2])) else { return nil }
      if let previous, calendar.date(byAdding: .day, value: 1, to: previous) != date { return nil }
      previous = date
      remainingRequests -= r
      remainingValues -= n
      dailyDistinct += d
      days.append(Day(date: label, requests: r, values: n, distinct: d))
    }
    // The same placeholder can occur on multiple days. Its union isn't the sum of the daily counts.
    guard remainingRequests == 0, remainingValues == 0, distinct <= dailyDistinct else { return nil }
    self.period = period
    self.days = days
    self.summary = NativeMaskingSummary(requests: requests, values: values, distinct: distinct,
      warned: warned, unread: unread, blocked: blocked, putBack: putBack, notPutBack: notPutBack)
  }
}

struct NativeMaskingTrendCard: View {
  let activity: NativeMaskingActivity
  @Binding var metric: NativeMaskingActivity.Metric

  var body: some View {
    let days = activity.days
    let peak = days.map(metric.count).max() ?? 0
    VStack(alignment: .leading, spacing: 10) {
      Picker("逐日指标", selection: $metric) {
        ForEach(NativeMaskingActivity.Metric.allCases, id: \.self) { item in
          Text(item.rawValue).tag(item)
        }
      }
      .pickerStyle(.segmented)
      .accessibilityIdentifier("magpie.native.masking.daily-metric")
      if peak == 0 {
        Text("所选周期内此项每天均为 0。")
          .font(.caption).foregroundStyle(.secondary)
          .frame(maxWidth: .infinity, minHeight: 54)
      } else {
        HStack {
          Text("每日\(metric.rawValue)")
          Spacer()
          Text("峰值 \(peak)").monospacedDigit()
        }
        .font(.caption).foregroundStyle(.secondary)
        HStack(alignment: .bottom, spacing: days.count == 7 ? 7 : 3) {
          ForEach(days) { day in
            let count = metric.count(day)
            RoundedRectangle(cornerRadius: 3, style: .continuous)
              .fill(Color.accentColor)
              .frame(height: count == 0 ? 0 : max(2, 88 * CGFloat(count) / CGFloat(peak)))
              .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
          }
        }
        .frame(height: 88)
        .overlay(alignment: .bottom) { Divider() }
        .accessibilityHidden(true)
      }
      if let start = days.first, let end = days.last {
        HStack {
          Text(start.date)
          Spacer()
          Text(end.date)
        }
        .font(.caption2.monospacedDigit()).foregroundStyle(.secondary)
      }
      if metric == .distinct {
        Text("同一值可能出现在多天。周期内的不同值由服务端跨日去重。")
          .font(.caption2).foregroundStyle(.secondary)
          .fixedSize(horizontal: false, vertical: true)
      }
      DisclosureGroup("查看每日\(metric.rawValue)") {
        ForEach(days.reversed()) { day in
          LabeledContent(day.date, value: metric.count(day).formatted())
            .font(.caption.monospacedDigit())
            .padding(.vertical, 4)
        }
      }
      .font(.subheadline)
    }
  }
}
