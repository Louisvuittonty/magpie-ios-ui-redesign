import Foundation
import CoreFoundation
import SwiftUI
import Combine

enum NativeUsageRankDimension: String, CaseIterable, Identifiable {
  case providers = "供应商"
  case models = "模型"
  var id: String { rawValue }
}

enum NativeUsageRankSort: String, CaseIterable, Identifiable {
  case tokens = "Token 用量"
  case calls = "调用次数"
  var id: String { rawValue }
}

// Only response-local ordinals, constant product labels and safe counts survive.
// Never retain IDs, provider/model strings, hosts, costs or the source dictionaries.
struct NativeUsageRankRow: Identifiable, Equatable {
  let id: Int
  let label: String
  let calls: Int
  let errors: Int
  let input: Int
  let output: Int
  let cacheRead: Int
  let cacheWrite: Int
  let timing: NativeUsageRankTiming?

  var tokensIncludingCache: Int { input + output + cacheRead + cacheWrite }
  var tokensWithoutCache: Int { input + output }
  func metric(includingCache: Bool, sort: NativeUsageRankSort) -> Int {
    sort == .calls ? calls : (includingCache ? tokensIncludingCache : tokensWithoutCache)
  }
}

struct NativeUsageRanking: Equatable {
  let period: String
  // nil is unavailable/invalid, [] is a validated empty dimension.
  let providers: [NativeUsageRankRow]?
  let models: [NativeUsageRankRow]?

  init?(response: Any, expectedPeriod: String) {
    guard let root = response as? [String: Any], let period = root["period"] as? String,
          ["today", "7d", "30d", "all"].contains(period), period == expectedPeriod else { return nil }
    self.period = period
    // Some versions omit empty slices or encode them as null. Only the
    // zero-call summary makes that unambiguously an empty ranking.
    let emptyPeriod = Self.count(root["calls"]) == 0
    providers = Self.project(root["providers"], dimension: .providers, emptyPeriod: emptyPeriod)
    models = Self.project(root["models"], dimension: .models, emptyPeriod: emptyPeriod)
  }

  private static let maximum = 9_007_199_254_740_991
  // Exact matches only; values in the DTO come from these constants, not input.
  private static let providerProducts = [
    "OpenAI": "OpenAI", "Anthropic": "Anthropic", "Google": "Google",
    "DeepSeek": "DeepSeek", "Mistral": "Mistral"
  ]
  private static let modelProducts = [
    "GPT-4o": "GPT-4o", "gpt-4o": "GPT-4o",
    "GPT-4.1": "GPT-4.1", "gpt-4.1": "GPT-4.1",
    "Claude Sonnet 4": "Claude Sonnet 4", "claude-sonnet-4": "Claude Sonnet 4",
    "Gemini 2.5 Pro": "Gemini 2.5 Pro", "gemini-2.5-pro": "Gemini 2.5 Pro"
  ]

  private static func project(_ raw: Any?, dimension: NativeUsageRankDimension,
                              emptyPeriod: Bool) -> [NativeUsageRankRow]? {
    if emptyPeriod && (raw == nil || raw is NSNull) { return [] }
    guard let groups = raw as? [[String: Any]], groups.count <= 512 else { return nil }
    var rows: [NativeUsageRankRow] = []
    var totals = Array(repeating: 0, count: 7)
    for (index, group) in groups.enumerated() {
      // usage.Group.id and usageapi.Group.name are non-omitempty strings.
      // Model/provider are omitempty and may legitimately be absent or empty.
      guard group["id"] is String, let name = group["name"] as? String,
            group["provider"] == nil || group["provider"] is String,
            group["model"] == nil || group["model"] is String,
            let calls = count(group["calls"]), let errors = count(group["errors"]), errors <= calls,
            let input = count(group["input"]), let output = count(group["output"]),
            let read = count(group["cache_read"]), let write = count(group["cache_write"]),
            let write1h = count(group["cache_write_1h"] ?? 0), write1h <= write,
            let tokens = sum([input, output, read, write]),
            let unknown = count(group["cache_unknown"] ?? 0), unknown <= input + write,
            let unknownCalls = count(group["cache_unknown_calls"] ?? 0), unknownCalls <= calls,
            let retried = count(group["retried"] ?? 0), retried <= calls - errors,
            let canceled = count(group["canceled"] ?? 0), canceled <= calls - errors - retried,
            let loops = count(group["loops"] ?? 0), loops <= errors,
            count(group["reasoning"] ?? 0) != nil else { return nil }
      // Bound both row and dimension sums, using checked integers only.
      // Do not compare with the overview: providers are enabled/non-hidden only,
      // and model groups may be split by provider/host or router selection.
      let values = [calls, errors, input, output, read, write, tokens]
      for i in values.indices {
        guard let next = sum([totals[i], values[i]]) else { return nil }
        totals[i] = next
      }
      let product = (dimension == .providers ? providerProducts : modelProducts)[name]
      let ordinal = "\(dimension == .providers ? "供应商" : "模型") \(index + 1)"
      rows.append(NativeUsageRankRow(id: index, label: product.map { ordinal + " · " + $0 } ?? ordinal,
        calls: calls, errors: errors, input: input, output: output, cacheRead: read, cacheWrite: write,
        timing: NativeUsageRankTiming(group: group, answered: calls - errors - canceled, output: output)))
    }
    return rows
  }

  static func count(_ value: Any?) -> Int? {
    guard let number = value as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID() else { return nil }
    let d = number.doubleValue
    guard d.isFinite, d >= 0, d.rounded() == d, d <= Double(maximum) else { return nil }
    let result = number.intValue
    // Converting a high-precision fractional JSON number to Double can round it to an integer.
    if let decimal = number as? NSDecimalNumber,
       decimal.compare(NSDecimalNumber(value: result)) != .orderedSame { return nil }
    return result
  }

  private static func sum(_ values: [Int]) -> Int? {
    var total = 0
    for value in values {
      let (next, overflow) = total.addingReportingOverflow(value)
      guard !overflow, next <= maximum else { return nil }
      total = next
    }
    return total
  }

  func rows(_ dimension: NativeUsageRankDimension, includingCache: Bool,
            sort: NativeUsageRankSort) -> [NativeUsageRankRow]? {
    let source = dimension == .providers ? providers : models
    return source?.sorted {
      let a = $0.metric(includingCache: includingCache, sort: sort)
      let b = $1.metric(includingCache: includingCache, sort: sort)
      return a == b ? $0.id < $1.id : a > b
    }
  }

  static func relativeShare(value: Int, leader: Int) -> Double? {
    guard leader > 0, value >= 0, value <= leader else { return nil }
    return Double(value) / Double(leader)
  }
}

private final class UsageRankingOptions: ObservableObject {
  @Published var dimension = NativeUsageRankDimension.providers
  @Published var sort = NativeUsageRankSort.tokens
  @Published var expanded = Set<Int>()
}

struct NativeUsageRankingView: View {
  let ranking: NativeUsageRanking?
  let summary: NativeUsageAdminSummary
  let periodTitle: String
  @Environment(\.dismiss) private var dismiss
  @AppStorage("magpie.native.usageWithCache") private var includingCache = false
  @StateObject private var options = UsageRankingOptions()

  var body: some View {
    NavigationStack {
      ScrollView {
        LazyVStack(alignment: .leading, spacing: 12) {
          Picker("排行维度", selection: $options.dimension) {
            ForEach(NativeUsageRankDimension.allCases) { Text($0.rawValue).tag($0) }
          }
          .pickerStyle(.segmented).accessibilityIdentifier("magpie.native.usage.ranking.dimension")
          Picker("排行依据", selection: $options.sort) {
            ForEach(NativeUsageRankSort.allCases) { Text($0.rawValue).tag($0) }
          }
          .pickerStyle(.segmented).accessibilityIdentifier("magpie.native.usage.ranking.sort")
          Text("\(periodTitle) · Token \(includingCache ? "含缓存" : "不含缓存")")
            .font(.caption).foregroundStyle(.secondary)
            .accessibilityIdentifier("magpie.native.usage.ranking.scope")
          Text(options.dimension == .providers
            ? "仅本次响应中当前启用、未隐藏且有调用的供应商，不代表全部用量。"
            : "仅本次响应的模型分组；同一产品可能按供应商或主机分组，并非全量份额。")
            .font(.caption).foregroundStyle(.secondary)
          Text("序号沿用本次响应顺序，不代表跨周期身份。条形仅相对本维度、当前口径的榜首，非概览占比。")
            .font(.caption).foregroundStyle(.secondary)
          if let ranking, ranking.period == summary.period,
             let rows = ranking.rows(options.dimension, includingCache: includingCache, sort: options.sort) {
            if rows.isEmpty {
              Label("此周期此维度暂无排行数据", systemImage: "chart.bar")
                .foregroundStyle(.secondary).accessibilityElement(children: .combine)
                .accessibilityIdentifier("magpie.native.usage.ranking.empty")
            } else {
              let leader = rows[0].metric(includingCache: includingCache, sort: options.sort)
              ForEach(rows) { row in rankCard(row, leader: leader) }
            }
          } else {
            Label("此维度排行不可用或未通过校验；用量概览仍可使用。", systemImage: "exclamationmark.shield")
              .accessibilityIdentifier("magpie.native.usage.ranking.unavailable")
          }
        }
        .padding(16).frame(maxWidth: 760).frame(maxWidth: .infinity)
      }
      .background(NativePalette.background.ignoresSafeArea())
      .accessibilityIdentifier("magpie.native.usage.ranking.list")
      .navigationTitle("用量排行").navigationBarTitleDisplayMode(.inline)
      .toolbar { ToolbarItem(placement: .confirmationAction) {
        Button("完成") { dismiss() }.accessibilityIdentifier("magpie.native.usage.ranking.done")
      }}
      .onChange(of: options.dimension) { _ in options.expanded.removeAll() }
      .onChange(of: includingCache) { _ in options.expanded.removeAll() }
    }
  }

  private func rankCard(_ row: NativeUsageRankRow, leader: Int) -> some View {
    let metric = row.metric(includingCache: includingCache, sort: options.sort)
    let share = NativeUsageRanking.relativeShare(value: metric, leader: leader)
    return VStack(alignment: .leading, spacing: 8) {
      Button {
        if options.expanded.contains(row.id) { options.expanded.remove(row.id) }
        else { options.expanded.insert(row.id) }
      } label: {
        VStack(alignment: .leading, spacing: 7) {
          HStack(alignment: .firstTextBaseline) {
            Text(row.label).font(.headline).lineLimit(2)
            Spacer(minLength: 8)
            Text(options.sort == .calls ? "\(metric.formatted()) 次" : "\(metric.formatted()) Token")
              .monospacedDigit().foregroundStyle(.secondary)
          }
          if let share {
            GeometryReader { geometry in
              Capsule().fill(Color.accentColor.opacity(0.14)).overlay(alignment: .leading) {
                Capsule().fill(Color.accentColor).frame(width: geometry.size.width * CGFloat(share))
              }
            }.frame(height: 6).accessibilityHidden(true)
            Text("相对榜首 \(share.formatted(.percent.precision(.fractionLength(0...1))))")
              .font(.caption).foregroundStyle(.secondary)
          } else {
            Text("榜首为零，未显示相对比例").font(.caption).foregroundStyle(.secondary)
          }
        }.contentShape(Rectangle())
      }
      .buttonStyle(.plain)
      .accessibilityLabel("\(row.label)，调用 \(row.calls.formatted())，错误 \(row.errors.formatted())，Token \(row.metric(includingCache: includingCache, sort: .tokens).formatted())")
      .accessibilityValue(options.expanded.contains(row.id) ? "已展开" : "已折叠")
      .accessibilityHint(row.timing == nil ? "展开输入、输出及缓存读写" : "展开 Token 明细和回复计时")
      .accessibilityIdentifier("magpie.native.usage.ranking.row.\(row.id)")
      if options.expanded.contains(row.id) {
        Text("调用 \(row.calls.formatted()) · 错误 \(row.errors.formatted())\n输入 \(row.input.formatted()) · 输出 \(row.output.formatted())\n缓存读取 \(row.cacheRead.formatted()) · 缓存写入 \(row.cacheWrite.formatted())")
          .font(.subheadline).lineSpacing(4).fixedSize(horizontal: false, vertical: true)
          .accessibilityIdentifier("magpie.native.usage.ranking.detail.\(row.id)")
        if let timing = row.timing { performance(timing, id: row.id) }
      }
    }
    .padding(14).magpieGlassSurface(in: RoundedRectangle(cornerRadius: 17, style: .continuous))
  }

  private func performance(_ timing: NativeUsageRankTiming, id: Int) -> some View {
    VStack(alignment: .leading, spacing: 10) {
      Divider()
      if let wait = timing.firstToken {
        timingLine("平均首 Token 延迟", value: "\(wait.milliseconds.formatted()) ms",
                   detail: "已计时的 \(wait.samples.formatted()) 条回复")
          .accessibilityIdentifier("magpie.native.usage.ranking.ttft.\(id)")
      }
      ForEach(timing.rates, id: \.isFloor) { rate in
        let kind = rate.isFloor ? "floor" : "speed"
        let number = rate.tokensPerSecond.formatted()
        let value = rate.isFloor ? "≥\(number) tok/s" : "\(number) tok/s"
        timingLine(rate.isFloor ? "输出速率下限" : "输出速率", value: value, detail: rateDetail(rate))
          .accessibilityIdentifier("magpie.native.usage.ranking.\(kind).\(id)")
      }
    }
  }

  private func rateDetail(_ rate: NativeUsageRankTiming.Rate) -> String {
    let sample = rate.samples.map { "\($0.formatted()) 条回复 · " } ?? ""
    let basis: String
    switch rate.basis {
    case .single: basis = "单次速率"
    case .median: basis = "速率中位数"
    case .aggregate: basis = "按总量和总时长折算"
    }
    return sample + basis + (rate.isFloor ? "，可能含首 Token 前的等待" : "，从首 Token 后计时")
  }

  private func timingLine(_ title: String, value: String, detail: String) -> some View {
    VStack(alignment: .leading, spacing: 3) {
      ViewThatFits(in: .horizontal) {
        HStack(alignment: .firstTextBaseline) {
          Text(title).fixedSize()
          Spacer(minLength: 8)
          Text(value).bold().fixedSize()
        }
        VStack(alignment: .leading, spacing: 3) {
          Text(title)
          Text(value).bold()
        }
      }
      .font(.subheadline).monospacedDigit()
      Text(detail).font(.caption).foregroundStyle(.secondary)
    }
    .fixedSize(horizontal: false, vertical: true)
    .accessibilityElement(children: .combine)
    .accessibilityLabel("\(title)，\(value)，\(detail)")
  }
}

#if DEBUG && targetEnvironment(simulator)
/// A synthetic, offline overview. Exercise the same projection and sheet as the workbench.
@MainActor
struct NativeUsageRankTimingFixture: View {
  @State private var presented = false

  var body: some View {
    Button("用量排行测试样例") { presented = true }
      .accessibilityIdentifier("magpie.test.usage-ranking")
      .sheet(isPresented: $presented) {
        let counts: [String: Any] = ["calls": 6, "errors": 0, "input": 50, "output": 1500,
                                     "cache_read": 12, "cache_write": 3]
        let provider = counts.merging(["name": "OpenAI", "id": "fixture-provider", "timed": 4,
          "ttft_ms": 1002, "decode_n": 1, "decode_out": 125, "decode_ms": 1000,
          "floor_n": 1, "floor_out": 1000, "floor_ms": 40000]) { _, new in new }
        let model = counts.merging(["name": "gpt-4o", "id": "fixture-model", "timed": 3,
          "ttft_ms": 600, "decode_n": 2, "decode_out": 287, "decode_ms": 3000,
          "rates": ["s": ["640": 1, "600": 1]]]) { _, new in new }
        let payload = counts.merging(["period": "today", "providers": [provider], "models": [model]]) { _, new in new }
        let safe = NativeAdminPageModel.sanitizedUsageResponse(payload, expectedPeriod: "today")
        if let summary = NativeAdminPageModel.usageSummary(fromProjection: safe) {
          NativeUsageRankingView(ranking: NativeUsageRanking(response: payload, expectedPeriod: "today"),
                                 summary: summary, periodTitle: "今天")
            .magpieSheet()
        }
      }
  }
}
#endif
