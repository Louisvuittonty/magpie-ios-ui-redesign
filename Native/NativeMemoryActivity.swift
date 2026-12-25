import Foundation
import SwiftUI

/// The base memory counts are independent of this optional, window-specific report.
struct NativeMemoryActivity {
  enum Period: Int, CaseIterable {
    case sevenDays = 7, thirtyDays = 30

    var endpoint: String { "/api/memory/stats?days=\(rawValue)" }
    var title: String { "近 \(rawValue) 日" }
  }

  struct Request: Equatable {
    fileprivate let id = UUID()
    let document: UUID
    let period: Period
  }

  private var document: UUID?
  var isBound: Bool { document != nil }
  private(set) var period: Period = .thirtyDays
  private(set) var pending: Request?
  private(set) var stats: NativeMemoryStats?

  mutating func invalidate() {
    document = nil
    pending = nil
    stats = nil
  }

  /// Bind only after the parent /api/memory response passes its own generation check.
  mutating func open(document: UUID) -> Request {
    return start(period, document: document)
  }

  /// nil means retry a failed optional report, not refresh the base memory list.
  mutating func select(_ requested: Period?, document: UUID?) -> Request? {
    guard let document, self.document == document, pending == nil else { return nil }
    if let requested {
      guard requested != period else { return nil }
      return start(requested, document: document)
    }
    guard stats == nil else { return nil }
    return start(period, document: document)
  }

  private mutating func start(_ selected: Period, document: UUID) -> Request {
    self.document = document
    period = selected
    stats = nil
    let request = Request(document: document, period: selected)
    pending = request
    return request
  }

  mutating func finish(_ request: Request, document: UUID?, stats: NativeMemoryStats?) {
    guard pending == request else { return }
    pending = nil
    guard document == request.document else { invalidate(); return }
    guard request.period == period, stats?.daysCount == period.rawValue else { return }
    self.stats = stats
  }
}

extension NativeMemoryStats {
  var hitRate: Double? {
    guard searchTotal > 0 else { return nil }
    return Double(foundTotal) / Double(searchTotal)
  }

  var cleanupRate: Double? {
    // Each input is <= 2^53 - 1. The sum fits Int on all supported devices.
    let population = active + candidates + cleanedTotal
    guard recordedDays > 0, population > 0 else { return nil }
    return Double(cleanedTotal) / Double(population)
  }

  static func rateLabel(_ value: Double?, locale: Locale = .autoupdatingCurrent) -> String {
    guard let value else { return "—" }
    let style = FloatingPointFormatStyle<Double>.Percent.percent.precision(.fractionLength(0...1)).locale(locale)
    if value > 0 && value < 0.001 { return "<" + 0.001.formatted(style) }
    if value < 1 && value > 0.999 { return ">" + 0.999.formatted(style) }
    return value.formatted(style)
  }
}

struct NativeMemoryRatesView: View {
  let stats: NativeMemoryStats

  var body: some View {
    VStack(alignment: .leading, spacing: 9) {
      LabeledContent("搜索命中率", value: NativeMemoryStats.rateLabel(stats.hitRate))
        .accessibilityIdentifier("magpie.native.library.memory.stats.hit-rate")
      LabeledContent("清理率", value: NativeMemoryStats.rateLabel(stats.cleanupRate))
        .accessibilityIdentifier("magpie.native.library.memory.stats.cleanup-rate")
      Divider()
      Text("完整统计 \(stats.recordedDays) / \(stats.daysCount) 天")
        .font(.caption.weight(.semibold))
        .accessibilityIdentifier("magpie.native.library.memory.stats.coverage")
      if stats.recordedDays == 0 {
        Text(stats.backfilledDays == 0 ? "这段时间还未开始统计。" : "仅有 \(stats.backfilledDays) 天按文件日期补录了新增数，其他活动尚未统计。")
          .font(.caption).foregroundStyle(.secondary)
          .fixedSize(horizontal: false, vertical: true)
      } else if stats.recordedDays < stats.daysCount {
        Text(stats.backfilledDays == 0 ? "统计开始前的日期没有活动记录。" : "统计开始前有 \(stats.backfilledDays) 天按文件日期补录了新增数，未记录其他活动。")
          .font(.caption).foregroundStyle(.secondary)
          .fixedSize(horizontal: false, vertical: true)
      }
      if stats.recordedDays > 0 && stats.searchTotal == 0 {
        Text("有统计的日期内没有 Agent 搜索。")
          .font(.caption).foregroundStyle(.secondary)
      }
      DisclosureGroup("如何计算比率") {
        Text("命中率是至少返回一条记忆的 Agent 搜索次数占比。清理率 = 清理数 ÷（当前启用数 + 候选数 + 清理数）。没有统计或分母为 0 时显示 —。")
          .font(.caption).foregroundStyle(.secondary)
          .fixedSize(horizontal: false, vertical: true)
          .padding(.top, 4)
      }
      .font(.caption)
    }
    .font(.subheadline.monospacedDigit())
    .padding(14)
    .magpieGlassSurface(in: RoundedRectangle(cornerRadius: 19, style: .continuous))
  }
}
