import SwiftUI

@MainActor
struct NativeUsageRecapView: View {
  let load: @MainActor (Int) async -> NativeUsageRecap?
  let openRequests: @MainActor (NativeUsageRecap) -> Void
  @Environment(\.dismiss) private var dismiss
  @AppStorage("magpie.native.usageWithCache") private var includingCache = false
  @State private var selection = NativeUsageRecapSelection()

  var body: some View {
    let pending = selection.request
    return NavigationStack {
      ScrollView {
        VStack(alignment: .leading, spacing: 16) {
          if selection.years.count > 1 {
            Picker("统计年份", selection: Binding(get: { selection.request.year }, set: { selection.select($0) })) {
              ForEach(selection.years, id: \.self) { year in Text(String(year)).tag(year) }
            }
            .pickerStyle(.segmented)
            .accessibilityIdentifier("magpie.native.usage.recap.year")
          }
          if let report = selection.result {
            if let busiest = report.busiest {
              summary(report, busiest: busiest)
              tokens(report)
            } else {
              VStack(spacing: 12) {
                Image(systemName: "calendar").font(.largeTitle).foregroundStyle(.secondary)
                  .accessibilityHidden(true)
                Text("\(String(report.year)) 年暂无调用记录")
                  .font(.headline)
                  .accessibilityIdentifier("magpie.native.usage.recap.empty")
                Text("截至 \(report.to)").font(.subheadline).foregroundStyle(.secondary)
              }
              .frame(maxWidth: .infinity, minHeight: 210)
            }
          } else if selection.failed {
            Label("暂时无法读取 \(String(pending.year)) 年的用量。", systemImage: "exclamationmark.circle")
              .foregroundStyle(.secondary)
            Button("重新读取") { selection.retry() }
              .buttonStyle(.bordered)
              .accessibilityIdentifier("magpie.native.usage.recap.retry")
          } else {
            ProgressView("正在读取 \(String(pending.year)) 年的用量…")
              .frame(maxWidth: .infinity, minHeight: 180)
          }
          Text("按实例的自然日统计全年调用，不受概览所选周期影响。")
            .font(.caption).foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
        }
        .padding(16)
        .frame(maxWidth: 680, alignment: .leading)
        .frame(maxWidth: .infinity)
      }
      .background(NativePalette.background.ignoresSafeArea())
      .navigationTitle("年度用量回顾")
      .navigationBarTitleDisplayMode(.inline)
      .toolbar {
        ToolbarItem(placement: .confirmationAction) {
          Button("完成") { dismiss() }.accessibilityIdentifier("magpie.native.usage.recap.done")
        }
      }
      .task(id: pending) {
        guard !Task.isCancelled, selection.request == pending, selection.result == nil, !selection.failed else { return }
        let report = await load(pending.year)
        guard !Task.isCancelled else { return }
        selection.finish(pending, with: report)
      }
    }
  }

  private func summary(_ report: NativeUsageRecap, busiest: NativeUsageRecap.Peak) -> some View {
    VStack(alignment: .leading, spacing: 12) {
      Label("\(String(report.year)) 年调用总量", systemImage: "calendar")
        .font(.headline).foregroundStyle(Color.accentColor)
      Text(report.calls.formatted())
        .font(.system(.largeTitle, design: .rounded, weight: .bold)).monospacedDigit()
        .accessibilityIdentifier("magpie.native.usage.recap.calls")
      Text("首次调用 \(report.from) · 截至 \(report.to)")
        .font(.caption).foregroundStyle(.secondary)
      Divider()
      LabeledContent("活跃天数", value: "\(report.days) 天")
        .accessibilityIdentifier("magpie.native.usage.recap.days")
      LabeledContent("最繁忙的一天") {
        VStack(alignment: .trailing, spacing: 3) {
          Text(busiest.date)
          Text("\(busiest.calls.formatted()) 次调用").font(.caption).foregroundStyle(.secondary)
        }
      }
      .accessibilityElement(children: .combine)
      .accessibilityIdentifier("magpie.native.usage.recap.peak")
      Button {
        guard selection.result == report else { return }
        openRequests(report)
      } label: {
        Label("查看当日请求", systemImage: "list.bullet.rectangle")
          .frame(maxWidth: .infinity, minHeight: 32)
      }
      .buttonStyle(.bordered)
      .accessibilityHint("按需读取 \(busiest.date) 的请求明细，不改变概览周期")
      .accessibilityIdentifier("magpie.native.usage.recap.requests")
    }
    .padding(18)
    .magpieGlassSurface(in: RoundedRectangle(cornerRadius: 20, style: .continuous))
  }

  private func tokens(_ report: NativeUsageRecap) -> some View {
    VStack(alignment: .leading, spacing: 10) {
      Label("Token 总量", systemImage: "chart.bar.fill").font(.headline)
      if let total = report.tokenTotal(includingCache: includingCache) {
        Text(total.formatted()).font(.title2.bold()).monospacedDigit()
          .accessibilityIdentifier("magpie.native.usage.recap.tokens")
      } else {
        Text("总量超出精确显示范围，请查看分项。")
      }
      Text(includingCache ? "沿用概览口径：输入、输出及缓存读写" : "沿用概览口径：仅输入与输出，不含缓存")
        .font(.caption).foregroundStyle(.secondary)
      Divider()
      LabeledContent("输入", value: report.input.formatted())
      LabeledContent("输出", value: report.output.formatted())
      LabeledContent("缓存读取", value: report.cacheRead.formatted())
      LabeledContent("缓存写入", value: report.cacheWrite.formatted())
    }
    .monospacedDigit()
    .padding(18)
    .magpieGlassSurface(in: RoundedRectangle(cornerRadius: 20, style: .continuous))
  }
}
