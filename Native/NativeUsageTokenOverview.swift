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

// Keep the original bucket IDs even for repeated labels. The chart never owns
// private request data; only the viewport changes when the user turns a page.
struct NativeUsageChartWindow {
  static let width = 5
  private(set) var first = 0
  private(set) var selectedIndex: Int?

  func range(count: Int) -> Range<Int> {
    guard first < count else { return 0..<0 }
    return first..<min(first + Self.width, count)
  }

  mutating func show(_ start: Int, count: Int) {
    guard start >= 0, start < count, start.isMultiple(of: Self.width), start != first else { return }
    first = start
    selectedIndex = nil
  }

  mutating func toggle(_ index: Int, count: Int) {
    guard range(count: count).contains(index) else { return }
    selectedIndex = selectedIndex == index ? nil : index
  }
}

struct NativeUsageTokenOverview: View {
  let summary: NativeUsageAdminSummary?
  let trend: NativeUsageTrend?
  @AppStorage("magpie.native.usageWithCache") private var includingCache = false

  var body: some View {
    let total = summary?.tokenTotal(includingCache: includingCache)
    VStack(alignment: .leading, spacing: 10) {
      if summary != nil {
        Picker("Token 统计口径", selection: $includingCache) {
          Text("不含缓存").tag(false)
          Text("含缓存").tag(true)
        }
        .pickerStyle(.segmented)
        .accessibilityIdentifier("magpie.native.usage.token-mode")
        if let total {
          VStack(alignment: .leading, spacing: 3) {
            Text("周期 Token 总量").font(.caption).foregroundStyle(.secondary)
            Text(total.formatted())
              .font(.title2.weight(.semibold)).monospacedDigit()
              .lineLimit(1).minimumScaleFactor(0.6)
            Text(includingCache ? "输入 + 输出 + 缓存读取 + 缓存写入" : "输入 + 输出")
              .font(.caption).foregroundStyle(.secondary)
          }
          .accessibilityElement(children: .combine)
          .accessibilityIdentifier("magpie.native.usage.token-total")
        } else {
          Text("Token 总量超出可精确显示的范围，请查看分项。")
            .font(.caption).foregroundStyle(.secondary)
        }
      }
      if let trend {
        NativeUsageCharts(trend: trend, series: validatedSeries(trend, total: total), includingCache: includingCache)
      }
    }
    .frame(maxWidth: .infinity, alignment: .leading)
  }

  private func validatedSeries(_ trend: NativeUsageTrend, total: Int?) -> NativeUsageTokenSeries? {
    guard let total, trend.period == summary?.period else { return nil }
    return NativeUsageTokenSeries(trend: trend, includingCache: includingCache, expectedTotal: total)
  }
}

private struct NativeUsageCharts: View {
  let trend: NativeUsageTrend
  let series: NativeUsageTokenSeries?
  let includingCache: Bool
  @State private var window = NativeUsageChartWindow()
  @State private var choosingRange = false

  private var count: Int { trend.points.count }
  private var range: Range<Int> { window.range(count: count) }

  var body: some View {
    VStack(alignment: .leading, spacing: 8) {
      Divider()
      pager
      if let series { tokens(series) }
      callsAndCache
    }
    .accessibilityElement(children: .contain)
    .accessibilityIdentifier("magpie.native.usage.trend")
    .sheet(isPresented: $choosingRange) { rangePicker }
  }

  private var pager: some View {
    HStack(spacing: 4) {
      Button { window.show(window.first - NativeUsageChartWindow.width, count: count) } label: {
        Image(systemName: "chevron.backward").frame(width: 44, height: 44).contentShape(Rectangle())
      }
      .disabled(window.first == 0)
      .accessibilityLabel("上一组时段")
      .accessibilityIdentifier("magpie.native.usage.trend.previous")
      Button { choosingRange = true } label: {
        HStack(spacing: 5) {
          Text("\(trend.bucketTitle) · \(range.lowerBound + 1)–\(range.upperBound) / \(count)")
            .font(.subheadline.weight(.medium)).monospacedDigit()
          if count > NativeUsageChartWindow.width { Image(systemName: "chevron.down").font(.caption2) }
        }
        .frame(maxWidth: .infinity, minHeight: 44)
        .contentShape(Rectangle())
      }
      .disabled(count <= NativeUsageChartWindow.width)
      .accessibilityLabel("\(trend.bucketTitle)，第 \(range.lowerBound + 1) 至 \(range.upperBound) 个时段，共 \(count) 个")
      .accessibilityHint(count > NativeUsageChartWindow.width ? "选择一组时段，同时更新三张趋势图" : "")
      .accessibilityIdentifier("magpie.native.usage.trend.range")
      Button { window.show(range.upperBound, count: count) } label: {
        Image(systemName: "chevron.forward").frame(width: 44, height: 44).contentShape(Rectangle())
      }
      .disabled(range.upperBound == count)
      .accessibilityLabel("下一组时段")
      .accessibilityIdentifier("magpie.native.usage.trend.next")
    }
    .buttonStyle(.borderless)
  }

  private var rangePicker: some View {
    NavigationStack {
      List(Array(stride(from: 0, to: count, by: NativeUsageChartWindow.width)), id: \.self) { start in
        let end = min(count, start + NativeUsageChartWindow.width)
        let current = window.first == start
        Button {
          window.show(start, count: count)
          choosingRange = false
        } label: {
          HStack {
            VStack(alignment: .leading, spacing: 4) {
              Text("第 \(start + 1)–\(end) 个时段").font(.subheadline.weight(.medium))
              Text(start + 1 == end ? timeLabel(trend.points[start]) :
                   timeLabel(trend.points[start]) + " – " + timeLabel(trend.points[end - 1]))
                .font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            if current { Image(systemName: "checkmark").foregroundStyle(Color.accentColor) }
          }
          .frame(minHeight: 44).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(current ? .isSelected : [])
        .accessibilityIdentifier("magpie.native.usage.trend.range.\(start)")
      }
      .navigationTitle("选择时段")
      .navigationBarTitleDisplayMode(.inline)
      .toolbar {
        ToolbarItem(placement: .cancellationAction) {
          Button("取消") { choosingRange = false }
            .accessibilityIdentifier("magpie.native.usage.trend.cancel")
        }
      }
    }
    .magpieSheet()
  }

  private func tokens(_ series: NativeUsageTokenSeries) -> some View {
    VStack(alignment: .leading, spacing: 6) {
      HStack(spacing: 10) {
        Text("Token 趋势").fontWeight(.semibold)
        Spacer(minLength: 0)
        Label(includingCache ? "输入及缓存" : "输入", systemImage: "square.fill")
          .foregroundStyle(Color.accentColor)
        Label("输出", systemImage: "square.fill").foregroundStyle(.teal)
      }
      .font(.caption)
      HStack(alignment: .bottom, spacing: 2) {
        ForEach(range, id: \.self) { index in
          column(series.bars[index], peak: series.peak)
        }
      }
      if let index = window.selectedIndex, range.contains(index) {
        let bar = series.bars[index]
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

  private var callsAndCache: some View {
    VStack(alignment: .leading, spacing: 8) {
      Divider()
      Text("调用趋势").font(.subheadline.weight(.semibold))
      Text("全周期 \(trend.totalCalls) 次调用 · \(trend.totalErrors) 次错误")
        .font(.caption).foregroundStyle(.secondary)
      HStack(alignment: .bottom, spacing: 2) {
        ForEach(range, id: \.self) { index in
          let point = trend.points[index]
          VStack(spacing: 4) {
            Capsule()
              .fill(Color.accentColor.opacity(point.calls == 0 ? 0.25 : 0.85))
              .frame(width: 17, height: trend.peakCalls == 0 ? 2 : max(2, CGFloat(point.calls) / CGFloat(trend.peakCalls) * 56))
            axisLabel(point)
          }
          .frame(maxWidth: .infinity)
          .accessibilityElement(children: .ignore)
          .accessibilityLabel("第 \(index + 1) 个时段，\(timeLabel(point))：\(point.calls) 次调用，\(point.errors) 次错误")
          .accessibilityIdentifier("magpie.native.usage.trend.point.\(point.index)")
        }
      }
      HStack(spacing: 8) {
        Text("缓存趋势").font(.subheadline.weight(.semibold))
        Spacer(minLength: 0)
        Label("读取", systemImage: "circle.fill").foregroundStyle(.green)
        Label("5 分钟", systemImage: "circle.fill").foregroundStyle(.orange)
        Label("1 小时", systemImage: "circle.fill").foregroundStyle(.purple)
      }
      .font(.caption2)
      HStack(alignment: .bottom, spacing: 2) {
        ForEach(range, id: \.self) { index in
          let point = trend.points[index]
          VStack(spacing: 4) {
            HStack(alignment: .bottom, spacing: 1) {
              Capsule()
                .fill(Color.green.opacity(point.cacheRead == 0 ? 0.25 : 0.85))
                .frame(width: 5, height: trend.peakCacheRead == 0 ? 2 : max(2, CGFloat(point.cacheRead) / CGFloat(trend.peakCacheRead) * 40))
              Capsule()
                .fill(Color.orange.opacity(point.cacheWriteFiveMinute == 0 ? 0.25 : 0.85))
                .frame(width: 5, height: trend.peakCacheWriteFiveMinute == 0 ? 2 : max(2, CGFloat(point.cacheWriteFiveMinute) / CGFloat(trend.peakCacheWriteFiveMinute) * 40))
              Capsule()
                .fill(Color.purple.opacity(point.cacheWrite1h == 0 ? 0.25 : 0.85))
                .frame(width: 5, height: trend.peakCacheWrite1h == 0 ? 2 : max(2, CGFloat(point.cacheWrite1h) / CGFloat(trend.peakCacheWrite1h) * 40))
            }
            .frame(width: 18, height: 44, alignment: .bottom)
            axisLabel(point)
          }
          .frame(maxWidth: .infinity)
          .accessibilityElement(children: .ignore)
          .accessibilityLabel("第 \(index + 1) 个时段，\(timeLabel(point))：缓存读取 \(point.cacheRead)，5 分钟写入 \(point.cacheWriteFiveMinute)，1 小时写入 \(point.cacheWrite1h) token")
          .accessibilityIdentifier("magpie.native.usage.trend.cache.point.\(point.index)")
        }
      }
      Text("缓存读写按各自的全周期峰值缩放，仅显示聚合 token 数。")
        .font(.caption2).foregroundStyle(.secondary)
    }
  }

  private func axisLabel(_ point: NativeUsageTrendPoint) -> some View {
    Text(trend.bucket == "hour" ? timeLabel(point) : point.label)
      .font(.caption2).lineLimit(1).minimumScaleFactor(0.7)
      .foregroundStyle(.secondary)
  }

  private func timeLabel(_ point: NativeUsageTrendPoint) -> String {
    switch trend.bucket {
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

  private func column(_ bar: NativeUsageTokenSeries.Bar, peak: Int) -> some View {
    let selected = bar.id == window.selectedIndex
    let scale = CGFloat(56) / CGFloat(max(1, peak))
    let label = trend.bucket == "hour" ? timeLabel(bar.point) : bar.point.label
    return Button {
      window.toggle(bar.id, count: trend.points.count)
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
      .frame(height: 90)
      .frame(maxWidth: .infinity)
      .background(Color.accentColor.opacity(selected ? 0.12 : 0), in: RoundedRectangle(cornerRadius: 9))
      .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .accessibilityLabel("第 \(bar.id + 1) 个时段，\(timeLabel(bar.point))，\(bar.total.formatted()) token，\(bar.point.calls.formatted()) 次调用")
    .accessibilityValue(breakdown(bar.point))
    .accessibilityAddTraits(selected ? .isSelected : [])
    .accessibilityIdentifier("magpie.native.usage.trend.tokens.point.\(bar.id)")
  }
}
