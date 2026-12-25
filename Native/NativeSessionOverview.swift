import Foundation
import SwiftUI

struct NativeSessionOverviewOwner: Identifiable, Equatable {
  let id = UUID()
  let document: UUID
  let generation: UUID
}

struct NativeSessionOverview {
  enum Period: Int, CaseIterable {
    case today = 1, week = 7, month = 30, quarter = 90
    var title: String { self == .today ? "今天" : "近 \(rawValue) 日" }
    var endpoint: String { "/api/sessions/overview?days=\(rawValue)" }
  }

  enum Metric: String, CaseIterable {
    case sessions = "活跃会话", messages = "消息", output = "输出 Token"
  }

  enum Dimension: String, CaseIterable {
    case messages, minutes, autonomy
    var title: String {
      switch self {
      case .messages: return "消息数"
      case .minutes: return "活跃分钟"
      case .autonomy: return "工具调用"
      }
    }
    var edges: [Int] { self == .autonomy ? [0, 1, 3, 6, 11, 21] : [1, 6, 16, 31, 61, 121] }
    func label(at index: Int) -> String {
      let bounds = edges
      guard bounds.indices.contains(index) else { return "—" }
      let lower = bounds[index]
      guard index + 1 < bounds.count else { return "\(lower)+" }
      let upper = bounds[index + 1] - 1
      return lower == upper ? "\(lower)" : "\(lower)–\(upper)"
    }
  }

  struct Distribution {
    let counts: [Int]
    let samples: Int
  }

  let period: Period
  let count: Int
  let median: Int
  let p90: Int
  let messages: Int
  let output: Int
  let distributions: [Dimension: Distribution]
  private let activeDays: [Int]
  private let dailyMessages: [Int]
  private let dailyOutput: [Int]

  func series(_ metric: Metric) -> [Int] {
    switch metric {
    case .sessions: return activeDays
    case .messages: return dailyMessages
    case .output: return dailyOutput
    }
  }

  // Relative to the server's last day. The overview has no absolute timestamps.
  static func dayLabel(_ daysAgo: Int) -> String {
    daysAgo == 0 ? "今天" : (daysAgo == 1 ? "昨天" : "\(daysAgo) 天前")
  }

  private static func counters(_ raw: Any?, length: Int) -> [Int]? {
    guard let array = raw as? [Any], array.count == length else { return nil }
    let result = array.compactMap(NativeAdminPageModel.safeUsageCount)
    return result.count == length ? result : nil
  }

  init?(projection: Any, period: Period) {
    let n = period.rawValue
    guard let root = projection as? [String: Any],
          let count = NativeAdminPageModel.safeUsageCount(root["count"]),
          let median = NativeAdminPageModel.safeUsageCount(root["median"]),
          let p90 = NativeAdminPageModel.safeUsageCount(root["p90"]),
          median <= p90, count != 1 || median == p90,
          let days = Self.counters(root["days"], length: n), days.allSatisfy({ $0 <= count }),
          let messages = Self.counters(root["messages"], length: n),
          let output = Self.counters(root["output"], length: n),
          let messageTotal = NativeMemoryStats.safeTotal(messages),
          let outputTotal = NativeMemoryStats.safeTotal(output),
          count > 0 || (p90 == 0 && messageTotal == 0 && outputTotal == 0) else { return nil }
    self.period = period
    self.count = count // Conversations, not session-days or the size of the loaded list.
    self.median = median
    self.p90 = p90
    self.messages = messageTotal
    self.output = outputTotal
    self.activeDays = days
    self.dailyMessages = messages
    self.dailyOutput = output
    var distributions: [Dimension: Distribution] = [:]
    if let shape = root["shape"] as? [String: Any] {
      for dimension in Dimension.allCases {
        guard let row = shape[dimension.rawValue] as? [String: Any],
              Self.counters(row["edges"], length: 6) == dimension.edges,
              let counts = Self.counters(row["counts"], length: 6),
              let samples = NativeAdminPageModel.safeUsageCount(row["total"]),
              samples <= count, NativeMemoryStats.safeTotal(counts) == samples else { continue }
        distributions[dimension] = Distribution(counts: counts, samples: samples)
      }
    }
    self.distributions = distributions
  }
}

struct NativeSessionOverviewView: View {
  typealias Overview = NativeSessionOverview
  let load: @MainActor (Overview.Period) async -> Overview?
  @Environment(\.dismiss) private var dismiss
  @State private var period: Overview.Period = .month
  @State private var metric: Overview.Metric = .sessions
  @State private var dimension: Overview.Dimension = .messages
  @State private var report: Overview?
  @State private var failed = false
  @State private var requestID = UUID()

  var body: some View {
    NavigationStack {
      ScrollView {
        VStack(alignment: .leading, spacing: 14) {
          Picker("活动周期", selection: Binding(get: { period }, set: { selected in
            if selected != period { restart(selected) }
          })) {
            ForEach(Overview.Period.allCases, id: \.self) { Text($0.title).tag($0) }
          }
          .pickerStyle(.segmented)
          .disabled(report == nil && !failed)
          .accessibilityIdentifier("magpie.native.sessions.overview.period")
          if let report, report.period == period {
            overviewCard(report)
            trendCard(report)
            if report.count > 0 { distributionCard(report) }
          } else if failed {
            Label("暂时无法读取此周期的会话统计。", systemImage: "chart.bar.xaxis")
              .foregroundStyle(.secondary)
            Button("重新读取") { restart(period) }.buttonStyle(.bordered)
          } else {
            ProgressView("正在读取会话统计…")
              .frame(maxWidth: .infinity, minHeight: 120)
          }
          Text("按服务器日期统计全部会话，不受列表搜索或分页影响。概览不显示会话标题、路径和正文。")
            .font(.caption).foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
        }
        .padding(16)
      }
      .navigationTitle("会话活动")
      .navigationBarTitleDisplayMode(.inline)
      .toolbar {
        ToolbarItem(placement: .confirmationAction) {
          Button("完成") { dismiss() }.accessibilityIdentifier("magpie.native.sessions.overview.close")
        }
      }
      .task(id: requestID) {
        let id = requestID
        let selected = period
        let result = await load(selected)
        guard !Task.isCancelled, id == requestID, selected == period else { return }
        report = result
        failed = result == nil
      }
    }
  }

  private func restart(_ selected: Overview.Period) {
    report = nil
    failed = false
    period = selected
    requestID = UUID()
  }

  private func overviewCard(_ report: Overview) -> some View {
    VStack(alignment: .leading, spacing: 9) {
      Text("\(report.period.title)概览").font(.headline)
      HStack(alignment: .firstTextBaseline) {
        Text(report.count.formatted()).font(.largeTitle.bold())
        Text("个会话").foregroundStyle(.secondary)
      }
      LabeledContent("消息", value: report.messages.formatted())
      LabeledContent("输出 Token", value: report.output.formatted())
      if report.count > 0 {
        Divider()
        LabeledContent("单会话 Token 中位数", value: report.median.formatted())
        LabeledContent("单会话 Token P90", value: report.p90.formatted())
        Text("按输入与输出之和计算，不含缓存。子会话按服务端规则归入主会话。")
          .font(.caption).foregroundStyle(.secondary)
      }
    }
    .font(.subheadline.monospacedDigit())
    .padding(14)
    .magpieGlassSurface(in: RoundedRectangle(cornerRadius: 19, style: .continuous))
  }

  private func trendCard(_ report: Overview) -> some View {
    let values = report.series(metric)
    let peak = values.max() ?? 0
    return VStack(alignment: .leading, spacing: 10) {
      Picker("每日指标", selection: $metric) {
        ForEach(Overview.Metric.allCases, id: \.self) { Text($0.rawValue).tag($0) }
      }
      .pickerStyle(.segmented)
      .accessibilityIdentifier("magpie.native.sessions.overview.metric")
      if values.count == 1 {
        LabeledContent("今天的\(metric.rawValue)", value: peak.formatted())
      } else if peak == 0 {
        Text(report.count == 0 ? "此周期内没有会话。" : "此指标每天均为 0。")
          .frame(maxWidth: .infinity, minHeight: 60)
          .foregroundStyle(.secondary)
      } else {
        LabeledContent("单日峰值", value: peak.formatted())
        HStack(alignment: .bottom, spacing: values.count > 30 ? 1 : 3) {
          ForEach(values.indices, id: \.self) { index in
            RoundedRectangle(cornerRadius: 2, style: .continuous)
              .fill(Color.accentColor)
              .frame(height: values[index] == 0 ? 0 : max(2, 94 * CGFloat(values[index]) / CGFloat(peak)))
              .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
          }
        }
        .frame(height: 94)
        .overlay(alignment: .bottom) { Divider() }
        .accessibilityHidden(true)
        HStack {
          Text(Overview.dayLabel(values.count - 1))
          Spacer()
          Text("今天")
        }.font(.caption).foregroundStyle(.secondary)
        if metric == .sessions {
          Text("同一会话可能在多天活跃，每日数量不能相加作为会话总数。")
            .font(.caption).foregroundStyle(.secondary)
        }
        DisclosureGroup("查看每日\(metric.rawValue)") {
          ForEach(values.indices.reversed(), id: \.self) { index in
            LabeledContent(Overview.dayLabel(values.count - 1 - index), value: values[index].formatted())
              .padding(.vertical, 4)
          }
        }
      }
    }
    .font(.subheadline.monospacedDigit())
    .padding(14)
    .magpieGlassSurface(in: RoundedRectangle(cornerRadius: 19, style: .continuous))
  }

  private func distributionCard(_ report: Overview) -> some View {
    VStack(alignment: .leading, spacing: 10) {
      Text("会话分布").font(.headline)
      Picker("分布指标", selection: $dimension) {
        ForEach(Overview.Dimension.allCases, id: \.self) { Text($0.title).tag($0) }
      }
      .pickerStyle(.segmented)
      .accessibilityIdentifier("magpie.native.sessions.overview.dimension")
      if let series = report.distributions[dimension] {
        Text("有统计的会话：\(series.samples) / \(report.count)")
          .font(.caption).foregroundStyle(.secondary)
        if series.samples > 0 {
          ForEach(series.counts.indices, id: \.self) { index in
            HStack {
              Text(dimension.label(at: index)).frame(minWidth: 56, alignment: .leading)
              ProgressView(value: Double(series.counts[index]), total: Double(series.samples))
                .accessibilityHidden(true)
              Text(series.counts[index].formatted())
            }
            .accessibilityElement(children: .combine)
          }
        }
        if dimension == .autonomy {
          Text("每条提示的工具调用次数取整数；没有提示时按 1 条计算。")
            .font(.caption).foregroundStyle(.secondary)
        }
      } else {
        Text("此项分布暂不可用。")
          .font(.caption).foregroundStyle(.secondary)
      }
    }
    .font(.subheadline.monospacedDigit())
    .padding(14)
    .magpieGlassSurface(in: RoundedRectangle(cornerRadius: 19, style: .continuous))
  }
}
