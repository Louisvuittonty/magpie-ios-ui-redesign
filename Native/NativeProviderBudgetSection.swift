import SwiftUI

struct NativeProviderBudgetSection: View {
  let budget: NativeProviderBudget
  private let prefix = "magpie.native.providers.budget."

  var body: some View {
    Section {
      if budget.held {
        Label("网关暂时跳过此供应商", systemImage: "pause.circle.fill")
          .font(.subheadline.weight(.medium)).foregroundStyle(.orange)
          .accessibilityIdentifier(prefix + "held")
      }
      ForEach(budget.windows) { window in
        VStack(alignment: .leading, spacing: 7) {
          LabeledContent(window.period.title) {
            Text(window.status.title).font(.subheadline.monospacedDigit())
              .fixedSize(horizontal: false, vertical: true)
          }
          if let progress = window.status.progress {
            ProgressView(value: progress)
              .tint(window.status == .exhausted ? Color.orange : Color.accentColor)
          }
        }
        .padding(.vertical, 3)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(window.period.title)
        .accessibilityValue(window.status.title)
        .accessibilityIdentifier(prefix + window.period.rawValue)
      }
      if budget.incomplete {
        Label("部分预算数据异常，请刷新供应商列表核对。", systemImage: "exclamationmark.triangle")
          .font(.footnote).foregroundStyle(.orange)
          .accessibilityIdentifier(prefix + "incomplete")
      }
    } header: {
      Text("供应商预算")
    } footer: {
      VStack(alignment: .leading, spacing: 5) {
        if budget.exhaustedCount > 0 { Text("任一周期的预算用尽，整个供应商都会受限，直到相应预算重置。") }
        if budget.unreadableCount > 0 { Text("网关读不到用量记录时会暂停使用此供应商，这不表示预算已用尽。") }
        Text("此供应商的所有 Key 和模型共用预算。进度按上次加载时的实例用量估算，可能与厂商账单不同。")
      }
      .fixedSize(horizontal: false, vertical: true)
    }
  }
}

#if DEBUG && targetEnvironment(simulator)
extension NativeProviderBudgetSection {
  static var testFixture: Self {
    let rows: [[String: Any]] = [
      ["period": "month", "usd": 100, "spent": 0, "held": true, "unknown": true],
      ["period": "day", "usd": 8, "spent": 3],
      ["period": "week", "usd": 21, "spent": 21, "held": true]
    ]
    return Self(budget: NativeProviderBudget(["budgets": rows]))
  }
}
#endif
