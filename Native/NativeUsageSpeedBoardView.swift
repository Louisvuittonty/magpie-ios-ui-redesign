import SwiftUI

/// Pushed inside the ledger's NavigationStack. All interactions are local:
/// no new ledger page, gateway sampling, vendor probes or web storage.
struct NativeUsageSpeedBoardView: View {
  typealias Metric = NativeUsageSpeedBoard.Metric
  let board: NativeUsageSpeedBoard
  let scope: String
  @State private var split: Bool
  @State private var metric = Metric.rate
  @State private var ascending = false
  @State private var group: Int?

  init(board: NativeUsageSpeedBoard, scope: String) {
    self.board = board
    self.scope = scope
    _split = State(initialValue: board.models.isEmpty)
  }

  var body: some View {
    let rows = board.sorted(split: split, metric: metric, ascending: ascending, group: group)
    ScrollView {
      LazyVStack(alignment: .leading, spacing: 12) {
        Text(scope).font(.subheadline.weight(.semibold))
          .accessibilityIdentifier("magpie.native.speed.scope")
        if !board.models.isEmpty && !board.providers.isEmpty {
          Picker("对照方式", selection: Binding(get: { split }, set: { next in
            split = next
            group = nil
            if !next && metric.providerOnly { select(.rate) }
          })) {
            Text("按模型").tag(false)
            Text("按供应商").tag(true)
          }
          .pickerStyle(.segmented)
          .accessibilityIdentifier("magpie.native.speed.mode")
        }
        controls
        if let group, split {
          Button { self.group = nil } label: {
            Label("模型 \(group) · 显示全部模型", systemImage: "xmark.circle.fill")
          }
          .buttonStyle(.bordered)
          .accessibilityIdentifier("magpie.native.speed.reset")
        }
        Text("取全部匹配页的中位数。样本为已答复、首 Token 有计时且输出至少 100 Token 的请求，能测速的样本可能更少。未测得的值显示为 —。")
          .font(.caption).foregroundStyle(.secondary)
        Text(split ? "按模型和供应商分别统计。尝试数还包含失败和短回复，转交计入失败；其他模型答复不等于失败。" : "同一模型跨供应商汇总。模型与供应商编号只用于本次对比，不对应概览序号。")
          .font(.caption).foregroundStyle(.secondary)
        ForEach(rows) { row in card(row) }
      }
      .padding(16).frame(maxWidth: 700, alignment: .leading).frame(maxWidth: .infinity)
    }
    // Comparing a row far down a long list should show the first result,
    // not inherit the old scroll offset and hide the comparison controls.
    .id(group ?? (split ? -1 : 0))
    .background(NativePalette.background.ignoresSafeArea())
    .navigationTitle("模型测速榜").navigationBarTitleDisplayMode(.inline)
    .accessibilityIdentifier("magpie.native.speed.list")
  }

  private func select(_ key: Metric) {
    metric = key
    ascending = key.ascending
  }

  private func title(_ key: Metric) -> String {
    split && key == .count ? "尝试次数" : key.rawValue
  }

  private var controls: some View {
    HStack(spacing: 12) {
      Menu {
        ForEach(Metric.allCases.filter { split || !$0.providerOnly }, id: \.self) { key in
          Button { select(key) } label: {
            if key == metric { Label(title(key), systemImage: "checkmark") }
            else { Text(title(key)) }
          }
        }
      } label: {
        Label(title(metric), systemImage: "line.3.horizontal.decrease.circle")
      }
      .accessibilityIdentifier("magpie.native.speed.metric")
      Spacer(minLength: 2)
      Button { ascending.toggle() } label: {
        Label(ascending ? "升序" : "降序", systemImage: ascending ? "arrow.up" : "arrow.down")
      }
      .accessibilityLabel(ascending ? "升序" : "降序")
      .accessibilityHint("未测得的数据始终排在最后")
      .accessibilityIdentifier("magpie.native.speed.direction")
    }
    .buttonStyle(.bordered).frame(minHeight: 44)
  }

  private func card(_ row: NativeUsageSpeedBoard.Entry) -> some View {
    VStack(alignment: .leading, spacing: 9) {
      Text(row.modelTitle).font(.headline)
      if let attempts = row.attempts {
        Text("供应商 \(attempts.vendor) · 尝试 \(attempts.count.formatted()) 次")
          .font(.subheadline).foregroundStyle(.secondary)
      }
      Divider()
      LabeledContent("输出速率", value: row.rate > 0 ? "\(Int(row.rate.rounded()).formatted()) tok/s" : "—")
        .foregroundStyle(metric == .rate ? Color.accentColor : Color.primary)
      LabeledContent("首 Token 延迟", value: milliseconds(row.first))
        .foregroundStyle(metric == .first ? Color.accentColor : Color.primary)
      LabeledContent("请求耗时", value: milliseconds(row.duration))
        .foregroundStyle(metric == .duration ? Color.accentColor : Color.primary)
      Text("计时样本 \(row.requests.formatted()) · 其中测速 \(row.measured.formatted())")
        .foregroundStyle(.secondary).font(.caption)
      if let attempts = row.attempts {
        Divider()
        LabeledContent("尝试失败", value: "\(attempts.failed.formatted()) 次 · \(failureText(attempts))")
        LabeledContent("其他模型答复", value: "\(attempts.switched.formatted()) 次")
      } else if board.providers.contains(where: { $0.group == row.group }) {
        Button {
          group = row.group
          split = true
        } label: {
          Label("对比此模型的供应商", systemImage: "arrow.left.arrow.right")
            .frame(maxWidth: .infinity, minHeight: 32)
        }
        .buttonStyle(.bordered)
        .accessibilityIdentifier("magpie.native.speed.compare.\(row.group)")
      }
    }
    .font(.subheadline).monospacedDigit()
    .padding(16).magpieGlassSurface(in: RoundedRectangle(cornerRadius: 18, style: .continuous))
    .accessibilityElement(children: .contain)
    .accessibilityIdentifier("magpie.native.speed.entry.\(row.id)")
  }

  private func milliseconds(_ ms: Int) -> String { ms == 0 ? "—" : "\(ms.formatted()) ms" }

  private func failureText(_ attempts: NativeUsageSpeedBoard.Attempts) -> String {
    let ratio = attempts.failureRate
    if ratio > 0 && ratio < 0.001 { return "<0.1%" }
    return ratio.formatted(.percent.precision(.fractionLength(ratio > 0 && ratio < 0.1 ? 1 : 0)))
  }
}

#if DEBUG && targetEnvironment(simulator)
extension NativeUsageSpeedBoardView {
  @ViewBuilder static var testFixture: some View {
    let one: [String: Any] = ["group": 1, "product": 1, "requests": 3, "measured": 3,
                              "rate": 120.4, "first": 250, "duration": 3200]
    let two: [String: Any] = ["group": 2, "product": 0, "requests": 1, "measured": 1,
                              "rate": 30.8, "first": 790, "duration": 7200]
    let first = one.merging(["vendor": 1, "attempts": 2, "failures": 0, "switched": 0,
                             "requests": 2, "measured": 2, "rate": 130.0]) { _, v in v }
    let second = one.merging(["vendor": 2, "attempts": 2, "failures": 1, "switched": 0,
                              "requests": 1, "measured": 1, "rate": 91.0]) { _, v in v }
    let other = two.merging(["vendor": 1, "attempts": 1, "failures": 0, "switched": 0]) { _, v in v }
    let data = ["combined": [one, two], "separate": [first, second, other]]
    if let board = NativeUsageSpeedBoard(projection: data, total: 5) {
      NativeUsageSpeedBoardView(board: board, scope: "今天 · 全部")
    }
  }
}
#endif
