import SwiftUI
import Combine

enum NativeUsageOrder: String, CaseIterable {
  case time = "时间顺序"
  case calls = "调用量降序"
  case errors = "错误数降序"
  case tokens = "Token 用量降序"
}

extension NativeUsageTrend {
  var bucketTitle: String {
    switch bucket {
    case "hour": return "每小时"
    case "week": return "每周"
    default: return "每日"
    }
  }

  // Keep the server's clock and calendar. Never infer the year, zone or end
  // of a partial week from the device date. Repeated labels have distinct IDs.
  func intervalTitle(_ point: NativeUsageTrendPoint) -> String {
    switch bucket {
    case "hour": return "\(point.label) 时"
    case "week": return "\(point.label) 起的一周"
    default: return point.label
    }
  }

  func breakdown(summary: NativeUsageAdminSummary, includingCache: Bool,
                 order: NativeUsageOrder = .time, errorsOnly: Bool = false) -> [NativeUsageTokenSeries.Bar]? {
    // Validate the whole series before filtering. An unsafe sum is not zero
    // and must not turn into an apparently empty error filter.
    guard period == summary.period, totalCalls == summary.calls, totalErrors == summary.errors,
          totalInput == summary.input, totalOutput == summary.output,
          totalCacheRead == summary.cacheRead, totalCacheWrite == summary.cacheWrite,
          totalCacheWrite1h == summary.cacheWrite1h,
          let total = summary.tokenTotal(includingCache: includingCache),
          let series = NativeUsageTokenSeries(trend: self, includingCache: includingCache,
                                              expectedTotal: total) else { return nil }
    let rows = errorsOnly ? series.bars.filter { $0.point.errors > 0 } : series.bars
    let metric: (NativeUsageTokenSeries.Bar) -> Int
    switch order {
    case .time: return rows
    case .calls: metric = { $0.point.calls }
    case .errors: metric = { $0.point.errors }
    case .tokens: metric = { $0.total }
    }
    return rows.sorted { lhs, rhs in
      let a = metric(lhs), b = metric(rhs)
      return a == b ? lhs.id < rhs.id : a > b
    }
  }
}

private final class BreakdownOptions: ObservableObject {
  @Published var order = NativeUsageOrder.time
  @Published var errorsOnly = false
}

struct NativeUsageBreakdown: View {
  let summary: NativeUsageAdminSummary
  let trend: NativeUsageTrend
  let periodTitle: String
  @Environment(\.dismiss) private var dismiss
  @StateObject private var options = BreakdownOptions()
  // Read the overview's existing preference; the sheet writes no defaults.
  @AppStorage("magpie.native.usageWithCache") private var includingCache = false

  var body: some View {
    NavigationStack {
      ScrollView {
        LazyVStack(alignment: .leading, spacing: 10) {
          if let rows = trend.breakdown(summary: summary, includingCache: includingCache,
                                        order: options.order, errorsOnly: options.errorsOnly) {
            controls(count: rows.count)
            if rows.isEmpty {
              Text("当前周期没有发生错误的时段")
                .foregroundStyle(.secondary)
                .accessibilityIdentifier("magpie.native.usage.breakdown.empty")
              Button("清除筛选") { options.errorsOnly = false }
                .buttonStyle(.bordered)
                .accessibilityIdentifier("magpie.native.usage.breakdown.clear")
            }
            ForEach(rows) { row in
              UsageIntervalRow(row: row, title: trend.intervalTitle(row.point))
            }
          } else {
            Label("当前口径的分时统计未通过校验。请返回用量页切换口径或刷新。", systemImage: "exclamationmark.shield")
          }
        }
        .padding(16)
        .frame(maxWidth: 760)
        .frame(maxWidth: .infinity)
      }
      .background(NativePalette.background.ignoresSafeArea())
      .accessibilityIdentifier("magpie.native.usage.breakdown.list")
      .navigationTitle("分时明细")
      .navigationBarTitleDisplayMode(.inline)
      .toolbar {
        ToolbarItem(placement: .confirmationAction) {
          Button("完成") { dismiss() }
            .accessibilityIdentifier("magpie.native.usage.breakdown.done")
        }
      }
    }
  }

  private func controls(count: Int) -> some View {
    VStack(alignment: .leading, spacing: 8) {
      Text("\(periodTitle) · \(trend.bucketTitle) · \(count) 个时段")
        .font(.headline)
        .accessibilityIdentifier("magpie.native.usage.breakdown.scope")
      Text(includingCache ? "Token 含缓存 · 时段汇总，非逐请求日志" : "Token 不含缓存 · 时段汇总，非逐请求日志")
        .font(.caption).foregroundStyle(.secondary)
      Menu {
        Picker("排序", selection: $options.order) {
          ForEach(NativeUsageOrder.allCases, id: \.self) { order in
            Text(order.rawValue).tag(order)
          }
        }
      } label: {
        Label(options.order.rawValue, systemImage: "arrow.up.arrow.down")
          .frame(minHeight: 44)
      }
      .accessibilityLabel("排序：\(options.order.rawValue)")
      .accessibilityIdentifier("magpie.native.usage.breakdown.sort")
      Toggle("仅有错误", isOn: $options.errorsOnly)
        .accessibilityIdentifier("magpie.native.usage.breakdown.errors")
    }
    .padding(14)
    .magpieGlassSurface(in: RoundedRectangle(cornerRadius: 17, style: .continuous))
  }
}

private struct UsageIntervalRow: View {
  let row: NativeUsageTokenSeries.Bar
  let title: String
  private final class Expansion: ObservableObject {
    @Published var isOpen = false
  }
  @StateObject private var expansion = Expansion()

  var body: some View {
    let point = row.point
    let heading = "\(title) · 第 \(row.id + 1) 段"
    let outcomes = "调用 \(point.calls.formatted()) · 错误 \(point.errors.formatted())"
    let tokens = "Token \(row.total.formatted())"
    VStack(alignment: .leading, spacing: 10) {
      Button { expansion.isOpen.toggle() } label: {
        HStack {
          VStack(alignment: .leading, spacing: 4) {
            Text(heading).font(.headline)
            Text(outcomes)
            Text(tokens).foregroundStyle(.secondary)
          }
          .fixedSize(horizontal: false, vertical: true)
          Spacer(minLength: 4)
          Image(systemName: expansion.isOpen ? "chevron.up" : "chevron.down")
            .foregroundStyle(.secondary)
        }
        .contentShape(Rectangle())
      }
      .buttonStyle(.plain)
      .accessibilityLabel("\(heading)，\(outcomes)，\(tokens)")
      .accessibilityValue(expansion.isOpen ? "已展开" : "已折叠")
      .accessibilityHint("展开或收起输入、输出和缓存计数")
      .accessibilityIdentifier("magpie.native.usage.breakdown.row.\(row.id)")
      if expansion.isOpen {
        Divider()
        Text("输入 \(point.input.formatted())\n输出 \(point.output.formatted())\n缓存读取 \(point.cacheRead.formatted())\n缓存写入 \(point.cacheWrite.formatted())")
          .lineSpacing(4)
          .fixedSize(horizontal: false, vertical: true)
          .accessibilityIdentifier("magpie.native.usage.breakdown.details.\(row.id)")
      }
    }
    .monospacedDigit()
    .padding(14)
    .magpieGlassSurface(in: RoundedRectangle(cornerRadius: 17, style: .continuous))
  }
}
