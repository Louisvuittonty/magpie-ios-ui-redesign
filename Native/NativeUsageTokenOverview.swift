import SwiftUI

// Both the overview and its buckets are built from the same allowlisted counters.
protocol NativeUsageTokenCounts {
  var input: Int { get }
  var output: Int { get }
  var cacheRead: Int { get }
  var cacheWrite: Int { get }
}

extension NativeUsageAdminSummary: NativeUsageTokenCounts {}
extension NativeUsageTrendPoint: NativeUsageTokenCounts {}

extension NativeUsageTokenCounts {
  func tokenTotal(includingCache: Bool) -> Int? {
    // Reasoning is part of output; 1-hour writes are part of cacheWrite.
    NativeUsageTrend.safeTotal(includingCache ? [input, output, cacheRead, cacheWrite] : [input, output])
  }
}

struct NativeUsageTokenSeries {
  struct Bar: Identifiable {
    let point: NativeUsageTrendPoint
    let total: Int
    var id: Int { point.index }
    var prompt: Int { total - point.output }
  }

  let bars: [Bar]
  let peak: Int

  init?(trend: NativeUsageTrend, includingCache: Bool, expectedTotal: Int) {
    var bars: [Bar] = []
    for point in trend.points {
      guard let total = point.tokenTotal(includingCache: includingCache) else { return nil }
      bars.append(Bar(point: point, total: total))
    }
    guard NativeUsageTrend.safeTotal(bars.map(\.total)) == expectedTotal else { return nil }
    self.bars = bars
    peak = bars.map(\.total).max() ?? 0
  }
}

struct NativeUsageTokenOverview: View {
  let summary: NativeUsageAdminSummary
  let trend: NativeUsageTrend?
  @Binding var selectedTrendIndex: Int?
  @AppStorage("magpie.native.usageWithCache") private var includingCache = false

  var body: some View {
    VStack(alignment: .leading, spacing: 8) {
      Picker("Token 统计口径", selection: $includingCache) {
        Text("不含缓存").tag(false)
        Text("含缓存").tag(true)
      }
      .pickerStyle(.segmented)
      .accessibilityIdentifier("magpie.native.usage.token-mode")

      if let total = summary.tokenTotal(includingCache: includingCache) {
        VStack(alignment: .leading, spacing: 3) {
          Text("Token 总量").font(.caption).foregroundStyle(.secondary)
          Text(total.formatted())
            .font(.title2.weight(.semibold)).monospacedDigit()
            .lineLimit(1).minimumScaleFactor(0.6)
          Text(includingCache ? "输入 + 输出 + 缓存读取 + 缓存写入" : "输入 + 输出")
            .font(.caption).foregroundStyle(.secondary)
        }
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("magpie.native.usage.token-total")
        if let trend, trend.period == summary.period,
           let series = NativeUsageTokenSeries(trend: trend, includingCache: includingCache, expectedTotal: total) {
          NativeUsageTokenChart(
            series: series, bucket: trend.bucket, includingCache: includingCache,
            selectedIndex: $selectedTrendIndex
          )
          .id(trend.period)
        }
      } else {
        Text("Token 总量超出可精确显示的范围，请查看分项。")
          .font(.caption).foregroundStyle(.secondary)
      }
    }
    .frame(maxWidth: .infinity, alignment: .leading)
  }
}

private struct NativeUsageTokenChart: View {
  let series: NativeUsageTokenSeries
  let bucket: String
  let includingCache: Bool
  @Binding var selectedIndex: Int?

  var body: some View {
    VStack(alignment: .leading, spacing: 6) {
      HStack(spacing: 10) {
        Text("Token 趋势").fontWeight(.semibold)
        Spacer(minLength: 0)
        Label(includingCache ? "输入及缓存" : "输入", systemImage: "square.fill")
          .foregroundStyle(Color.accentColor)
        Label("输出", systemImage: "square.fill").foregroundStyle(.teal)
      }
      .font(.caption)
      ScrollView(.horizontal, showsIndicators: false) {
        LazyHStack(alignment: .bottom, spacing: 2) {
          ForEach(series.bars) { bar in
            column(bar)
          }
        }
      }
      .frame(height: 94)
      if let selectedIndex, series.bars.indices.contains(selectedIndex) {
        let bar = series.bars[selectedIndex]
        VStack(alignment: .leading, spacing: 3) {
          Text("\(timeLabel(bar.point)) · \(bar.total.formatted()) token · \(bar.point.calls.formatted()) 次调用")
            .fontWeight(.medium)
          Text(breakdown(bar.point)).foregroundStyle(.secondary)
        }
        .font(.caption).monospacedDigit()
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("magpie.native.usage.trend.tokens.selection")
      } else {
        Text("轻点柱形查看时段用量").font(.caption).foregroundStyle(.secondary)
      }
    }
  }

  private func timeLabel(_ point: NativeUsageTrendPoint) -> String {
    switch bucket {
    case "hour": return point.label + ":00"
    case "week": return point.label + " 起的一周"
    default: return point.label
    }
  }

  private func breakdown(_ point: NativeUsageTrendPoint) -> String {
    let io = "输入 \(point.input.formatted()) · 输出 \(point.output.formatted())"
    guard includingCache else { return io }
    return io + " · 缓存读取 \(point.cacheRead.formatted()) · 写入 \(point.cacheWrite.formatted())"
  }

  private func column(_ bar: NativeUsageTokenSeries.Bar) -> some View {
    let selected = bar.id == selectedIndex
    let scale = CGFloat(56) / CGFloat(max(1, series.peak))
    let label = bucket == "hour" ? timeLabel(bar.point) : bar.point.label
    return Button {
      selectedIndex = selected ? nil : bar.id
    } label: {
      VStack(spacing: 4) {
        VStack(spacing: 0) {
          if bar.total == 0 {
            Capsule().fill(Color.secondary.opacity(0.25)).frame(height: 2)
          } else {
            Rectangle().fill(Color.teal).frame(height: CGFloat(bar.point.output) * scale)
            Rectangle().fill(Color.accentColor).frame(height: CGFloat(bar.prompt) * scale)
          }
        }
        .frame(width: 19)
        .clipShape(RoundedRectangle(cornerRadius: 4, style: .continuous))
        .frame(height: 60, alignment: .bottom)
        Text(label).font(.caption2).lineLimit(1).minimumScaleFactor(0.7)
          .foregroundStyle(selected ? Color.accentColor : Color.secondary)
      }
      .frame(width: 46, height: 90)
      .background(Color.accentColor.opacity(selected ? 0.12 : 0), in: RoundedRectangle(cornerRadius: 9))
      .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .accessibilityLabel("\(timeLabel(bar.point))，\(bar.total.formatted()) token，\(bar.point.calls.formatted()) 次调用")
    .accessibilityValue(breakdown(bar.point))
    .accessibilityAddTraits(selected ? .isSelected : [])
    .accessibilityIdentifier("magpie.native.usage.trend.tokens.point.\(bar.id)")
  }
}
