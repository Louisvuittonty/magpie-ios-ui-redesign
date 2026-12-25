import SwiftUI

struct NativeUsageHeatmapView: View {
  let load: @MainActor () async -> NativeUsageHeatmap?
  let openRequests: @MainActor (NativeUsageHeatmap.Day) -> Void
  @Environment(\.dismiss) private var dismiss
  @State private var result: NativeUsageHeatmap?
  @State private var failed = false
  @State private var request = UUID()

  var body: some View {
    NavigationStack {
      ScrollView {
        VStack(alignment: .leading, spacing: 14) {
          if let result {
            UsageCalendar(report: result, openRequests: openRequests)
          } else if failed {
            Label("暂时无法读取热力图。", systemImage: "calendar.badge.exclamationmark")
              .foregroundStyle(.secondary)
            Button("重新读取") {
              failed = false
              request = UUID()
            }
            .buttonStyle(.bordered)
            .accessibilityIdentifier("magpie.native.usage.heatmap.retry")
          } else {
            ProgressView("正在读取最近 53 周用量…")
              .frame(maxWidth: .infinity, minHeight: 140)
          }
          Text("按实例日期统计请求账本，从周一开始，含本周截至今天的数据。Token 始终包含输入、输出及缓存读写，不随概览的周期或缓存开关变化。")
            .font(.caption).foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
        }
        .padding(16)
      }
      .navigationTitle("用量热力图")
      .navigationBarTitleDisplayMode(.inline)
      .toolbar {
        ToolbarItem(placement: .confirmationAction) {
          Button("完成") { dismiss() }.accessibilityIdentifier("magpie.native.usage.heatmap.done")
        }
      }
      .task(id: request) {
        // Returning from the day ledger must not replace this calendar or selection.
        guard result == nil, !failed else { return }
        let pending = request
        let report = await load()
        guard !Task.isCancelled, pending == request else { return }
        result = report
        failed = report == nil
      }
    }
  }
}

private struct UsageCalendar: View {
  typealias Heatmap = NativeUsageHeatmap
  let report: Heatmap
  let openRequests: @MainActor (Heatmap.Day) -> Void
  @State private var selectedID: Int?
  @State private var metric: Heatmap.Metric = .tokens
  @ScaledMetric(relativeTo: .caption) private var side: CGFloat = 44
  private let weekdays = ["一", "二", "三", "四", "五", "六", "日"]
  private var latest: Int { report.days.count - 1 }
  private var selection: Heatmap.Day { report.days[selectedID ?? latest] }
  private var cellSize: CGFloat { max(44, side) }
  private let prefix = "magpie.native.usage.heatmap."

  var body: some View {
    VStack(alignment: .leading, spacing: 12) {
      Text("最近 53 周 · \(report.requestDays) 天有调用")
        .font(.headline).fixedSize(horizontal: false, vertical: true)
      Text("\(report.from) 至 \(report.to)")
        .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
      Picker("着色指标", selection: $metric) {
        ForEach(Heatmap.Metric.allCases, id: \.self) { item in Text(item.rawValue).tag(item) }
      }
      .pickerStyle(.segmented)
      .accessibilityIdentifier(prefix + "metric")
      Text(metric == .calls ? "共 \(report.calls.formatted()) 次调用" : "共 \(report.tokens.formatted()) Token（含缓存）")
        .font(.subheadline.weight(.semibold)).monospacedDigit()
        .fixedSize(horizontal: false, vertical: true)
      ScrollViewReader { proxy in
        VStack(alignment: .leading, spacing: 8) {
          dateControls(proxy)
          HStack(spacing: 6) {
            VStack(spacing: 0) {
              Color.clear.frame(height: cellSize * 0.6)
              ForEach(weekdays, id: \.self) { name in
                Text(name).font(.caption).foregroundStyle(.secondary).frame(height: cellSize)
              }
            }
            .accessibilityHidden(true)
            ScrollView(.horizontal) {
              LazyHStack(alignment: .top, spacing: 0) {
                ForEach(0..<Heatmap.weekCount, id: \.self) { week in
                  weekColumn(week).id(week)
                }
              }
              .frame(height: cellSize * 7.6, alignment: .top)
            }
            .accessibilityIdentifier(prefix + "grid")
            .onAppear { proxy.scrollTo(selection.week, anchor: .trailing) }
          }
          legend
        }
      }
    }
  }

  private func select(_ index: Int, _ proxy: ScrollViewProxy) {
    guard report.days.indices.contains(index) else { return }
    selectedID = index
    proxy.scrollTo(report.days[index].week, anchor: index == latest ? .trailing : .center)
  }

  private func dateControls(_ proxy: ScrollViewProxy) -> some View {
    let day = selection
    return VStack(alignment: .leading, spacing: 4) {
      HStack(spacing: 2) {
        Menu {
          ForEach(report.monthStarts.reversed()) { first in
            Button(first.month) { select(first.id, proxy) }
          }
        } label: {
          Label("选月", systemImage: "calendar").frame(minHeight: 44)
        }
        .accessibilityIdentifier(prefix + "month")
        Spacer(minLength: 4)
        Button { select(day.id - 1, proxy) } label: {
          Image(systemName: "chevron.left").frame(width: 44, height: 44)
        }
        .accessibilityLabel("前一天").disabled(day.id == 0)
        .accessibilityIdentifier(prefix + "previous")
        Button { select(day.id + 1, proxy) } label: {
          Image(systemName: "chevron.right").frame(width: 44, height: 44)
        }
        .accessibilityLabel("后一天").disabled(day.id == latest)
        .accessibilityIdentifier(prefix + "next")
        Button { select(latest, proxy) } label: {
          Text("今天").frame(minWidth: 44, minHeight: 44)
        }
        .accessibilityIdentifier(prefix + "latest")
      }
      .font(.subheadline)
      Text(day.date + " · 周" + weekdays[day.id % 7])
        .font(.subheadline.weight(.semibold)).monospacedDigit()
        .accessibilityIdentifier(prefix + "date")
      Text(detail(day))
        .font(.subheadline.monospacedDigit()).foregroundStyle(.secondary)
        .fixedSize(horizontal: false, vertical: true)
      Button { openRequests(day) } label: {
        Label("查看当日请求", systemImage: "list.bullet.rectangle")
          .font(.subheadline.weight(.semibold)).frame(minHeight: 44)
      }
      .accessibilityHint("按实例日期读取 \(day.date) 的请求明细，每次最多 100 条")
      .accessibilityIdentifier(prefix + "requests")
    }
  }

  private func detail(_ day: Heatmap.Day) -> String {
    let calls = "\(day.calls.formatted()) 次调用"
    let tokens = "\(day.tokens.formatted()) Token"
    return metric == .calls ? calls + " · " + tokens : tokens + " · " + calls
  }

  private func color(_ level: Int) -> Color {
    if level == 0 { return Color.secondary.opacity(0.1) }
    return Color.teal.opacity([0.0, 0.22, 0.44, 0.70, 1.0][level])
  }

  private func weekColumn(_ week: Int) -> some View {
    let first = week * 7
    let range = first..<min(first + 7, report.days.count)
    let days = report.days[range]
    let heading = days.first { $0.id == 0 || $0.number == "01" }
    return VStack(spacing: 0) {
      Text(heading.map { String($0.month.suffix(2)) + "月" } ?? "")
        .font(.caption2).foregroundStyle(.secondary)
        .frame(width: cellSize, height: cellSize * 0.6).accessibilityHidden(true)
      ForEach(days) { day in
        dayButton(day)
      }
    }
  }

  private func dayButton(_ day: Heatmap.Day) -> some View {
    let level = report.levels(metric)[day.id]
    let chosen = day.id == selection.id
    let shape = RoundedRectangle(cornerRadius: 9, style: .continuous)
    return Button { selectedID = day.id } label: {
      Text(day.number).font(.caption.monospacedDigit().weight(chosen ? .bold : .regular))
        .foregroundStyle(level >= 3 ? Color.black : Color.primary)
        .frame(width: cellSize - 4, height: cellSize - 4)
        .background(color(level), in: shape)
        .overlay(shape.stroke(chosen ? Color.primary : Color.clear, lineWidth: 2))
        .padding(2).contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .accessibilityLabel(day.date + " 周" + weekdays[day.id % 7])
    .accessibilityValue(detail(day))
    .accessibilityAddTraits(chosen ? .isSelected : [])
    .accessibilityIdentifier(prefix + "day.\(day.id)")
  }

  private var legend: some View {
    HStack(spacing: 5) {
      Text("少")
      ForEach(0..<5, id: \.self) { level in
        RoundedRectangle(cornerRadius: 4).fill(color(level)).frame(width: 17, height: 14)
      }
      Text("多")
    }
    .font(.caption2).foregroundStyle(.secondary)
    .accessibilityElement(children: .ignore)
    .accessibilityLabel("按当前指标在最近 53 周内的相对用量着色，灰色表示零")
  }
}
