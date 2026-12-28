import SwiftUI

struct NativeProviderPricingSection: View {
  let pricing: NativeProviderPricing
  private let prefix = "magpie.native.providers.pricing."
  @State private var expanded = false

  private var overview: String {
    let base = pricing.listFactor.map(NativeProviderPricing.factor) ?? "无法读取"
    let current = pricing.currentFactor.map(NativeProviderPricing.current) ?? "无法读取"
    return "基础 \(base) · 上次加载通用 \(current)" + (pricing.incomplete ? " · 信息不完整" : "")
  }

  var body: some View {
    Section {
      // Keep the header identifier off the Form rows that VoiceOver reads individually.
      Button { expanded.toggle() } label: {
        HStack(spacing: 12) {
          Image(systemName: "clock").foregroundStyle(Color.accentColor)
          VStack(alignment: .leading, spacing: 4) {
            Text("计价倍率与时段")
            if !expanded {
              Text(overview).font(.footnote.monospacedDigit()).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            }
          }
          Spacer(minLength: 0)
          Image(systemName: expanded ? "chevron.down" : "chevron.forward")
            .font(.footnote.weight(.semibold)).foregroundStyle(.secondary)
        }
        .frame(minHeight: 44).contentShape(Rectangle())
      }
      .buttonStyle(.plain)
      .accessibilityLabel("计价倍率与时段")
      .accessibilityValue(expanded ? "已展开" : "已折叠，\(overview)")
      .accessibilityHint(expanded ? "收起计价明细" : "展开计价明细")
      .accessibilityIdentifier(prefix + "disclosure")
      if expanded {
        reading("base", "基础倍率", pricing.listFactor.map(NativeProviderPricing.factor))
        reading("current", "上次加载通用倍率", pricing.currentFactor.map(NativeProviderPricing.current))
        reading("windows", "计价时段", pricing.windowCount.map { "\($0) 个" })
        reading("scoped", "其中限定模型的时段", pricing.scopedWindowCount.map { "\($0) 个" })
        VStack(alignment: .leading, spacing: 5) {
          Text("倍率和时段是上次加载的只读快照；当前值由服务器提供，本页不按本机时钟推算。")
          Text("时段按服务器所用计算机的当地时间判断，跨夜时归属开始日。模型、Key、接口等实际计价可能不同；请在原版页面修改。")
          Text("限定模型只显示时段数量，不展示或保留模型 ID、Key 或原始映射。")
        }
        .font(.footnote).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        if pricing.incomplete {
          Label("部分计价信息无法读取，请刷新供应商列表核对。", systemImage: "exclamationmark.triangle")
            .font(.footnote).foregroundStyle(.orange).accessibilityIdentifier(prefix + "incomplete")
        }
      }
    }
  }

  private func reading(_ key: String, _ title: String, _ value: String?) -> some View {
    LabeledContent {
      Text(value ?? "无法读取").font(.subheadline.monospacedDigit()).fixedSize(horizontal: false, vertical: true)
    } label: {
      Text(title).fixedSize(horizontal: false, vertical: true)
    }
    .accessibilityElement(children: .ignore)
    .accessibilityLabel(title)
    .accessibilityValue(value ?? "无法读取")
    .accessibilityIdentifier(prefix + key)
  }
}

#if DEBUG && targetEnvironment(simulator)
extension NativeProviderPricingSection {
  static var testFixture: some View {
    let pricing = NativeProviderPricing([
      "priceRate": 0.75,
      "rateNow": 0.000001,
      "rateWindows": [
        ["start": " 9:00 ", "end": "24:00", "rate": 1.25, "days": [1, 2, 3], "models": ["private-fixture-model"]],
        ["start": "22:00", "end": "02:00", "rate": 0.5, "days": [6]]
      ]
    ])!
    let billing = NativeProviderBilling(["billing": "", "billingKind": "mixed"])!
    return Form {
      NativeProviderPricingSection(pricing: pricing)
      NativeProviderBillingSection(billing: billing)
      NativeProviderKeyPriceSummarySection.testFixture
      NativeProviderEndpointPriceSummarySection.testFixture
      NativeProviderKeyRateFactorSummarySection.testFixture
    }
  }
}
#endif


struct NativeProviderBillingSection: View {
  let billing: NativeProviderBilling
  private let prefix = "magpie.native.providers.billing."

  var body: some View {
    Section {
      reading("kind", "计费方式", billing.kind?.title ?? "上游未能判定")
      reading("source", "信息来源", billing.source?.rawValue ?? "未判定")
      if billing.incomplete {
        Label("计费类别数据不完整，请刷新供应商列表核对。", systemImage: "exclamationmark.triangle")
          .font(.footnote).foregroundStyle(.orange).accessibilityIdentifier(prefix + "incomplete")
      }
    } header: {
      Text("计费方式")
    } footer: {
      Text("按上次加载的服务端分类显示；不根据供应商、账户或 Key 信息猜测。此类别不是免费标记，也不等同于价格倍率，请在原版页面修改计费设置。")
        .fixedSize(horizontal: false, vertical: true)
    }
  }

  private func reading(_ key: String, _ title: String, _ value: String) -> some View {
    LabeledContent {
      Text(value).font(.subheadline).fixedSize(horizontal: false, vertical: true)
    } label: {
      Text(title).fixedSize(horizontal: false, vertical: true)
    }
    .accessibilityElement(children: .ignore)
    .accessibilityLabel(title)
    .accessibilityValue(value)
    .accessibilityIdentifier(prefix + key)
  }
}


struct NativeProviderKeyPriceSummarySection: View {
  let summary: NativeProviderKeyPriceSummary

  var body: some View {
    Section {
      LabeledContent {
        Text(summary.overrideCount.map { "\($0) 把" } ?? "无法读取")
          .font(.subheadline.monospacedDigit())
      } label: {
        Text("单独设置价格倍率的 Key")
      }
      .accessibilityElement(children: .ignore)
      .accessibilityLabel("单独设置价格倍率的 Key")
      .accessibilityValue(summary.overrideCount.map { "\($0) 把" } ?? "无法读取")
      .accessibilityIdentifier("magpie.native.providers.key-price-overrides.count")
      if summary.incomplete {
        Label("部分单 Key 倍率无法读取，请刷新供应商列表核对。", systemImage: "exclamationmark.triangle")
          .font(.footnote).foregroundStyle(.orange)
          .accessibilityIdentifier("magpie.native.providers.key-price-overrides.incomplete")
      }
    } header: {
      Text("单 Key 价格倍率")
    } footer: {
      Text("这里只统计供应商已保存的单 Key 覆盖数量，不显示 Key 标识或具体倍率；上游实时读取的组倍率和 Key 因子不在此列。请在原版页面修改。")
        .fixedSize(horizontal: false, vertical: true)
    }
  }
}

#if DEBUG && targetEnvironment(simulator)
extension NativeProviderKeyPriceSummarySection {
  static var testFixture: some View {
    NativeProviderKeyPriceSummarySection(summary: NativeProviderKeyPriceSummary([
      "keyPriceRates": ["private-key-alpha": 0.75, "private-key-beta": 1.25]
    ])!)
  }
}
#endif


struct NativeProviderEndpointPriceSummarySection: View {
  let summary: NativeProviderEndpointPriceSummary

  var body: some View {
    Section {
      LabeledContent {
        Text(summary.overrideCount.map { "\($0) 个" } ?? "无法读取")
          .font(.subheadline.monospacedDigit())
      } label: {
        Text("单独设置倍率的 API 端点")
      }
      .accessibilityElement(children: .ignore)
      .accessibilityLabel("单独设置倍率的 API 端点")
      .accessibilityValue(summary.overrideCount.map { "\($0) 个" } ?? "无法读取")
      .accessibilityIdentifier("magpie.native.providers.endpoint-price-overrides.count")
      if summary.incomplete {
        Label("部分端点倍率无法读取，请刷新供应商列表核对。", systemImage: "exclamationmark.triangle")
          .font(.footnote).foregroundStyle(.orange)
          .accessibilityIdentifier("magpie.native.providers.endpoint-price-overrides.incomplete")
      }
    } header: {
      Text("API 端点价格倍率")
    } footer: {
      Text("只显示供应商已保存倍率的端点数量，不显示端点或具体倍率；单 Key 覆盖率优先。请在原版页面修改。")
        .fixedSize(horizontal: false, vertical: true)
    }
  }
}

#if DEBUG && targetEnvironment(simulator)
extension NativeProviderEndpointPriceSummarySection {
  static var testFixture: some View {
    NativeProviderEndpointPriceSummarySection(summary: NativeProviderEndpointPriceSummary([
      "endpointPriceRates": ["chat": 0.8, "gemini": 1.25]
    ])!)
  }
}
#endif


struct NativeProviderKeyRateFactorSummarySection: View {
  let summary: NativeProviderKeyRateFactorSummary

  var body: some View {
    Section {
      LabeledContent {
        Text(conversionText).font(.subheadline)
      } label: {
        Text("Relay 代充换算")
      }
      .accessibilityElement(children: .ignore)
      .accessibilityLabel("Relay 代充换算")
      .accessibilityValue(conversionText)
      .accessibilityIdentifier("magpie.native.providers.key-rate-factors.conversion")
      LabeledContent {
        Text(factorText).font(.subheadline.monospacedDigit())
      } label: {
        Text("单 Key 因子覆盖")
      }
      .accessibilityElement(children: .ignore)
      .accessibilityLabel("单 Key 因子覆盖")
      .accessibilityValue(factorText)
      .accessibilityIdentifier("magpie.native.providers.key-rate-factors.count")
      LabeledContent {
        Text(summary.readKeyCount.map { "\($0) 把" } ?? "无法读取").font(.subheadline.monospacedDigit())
      } label: {
        Text("已读取组倍率的 Key")
      }
      .accessibilityElement(children: .ignore)
      .accessibilityLabel("已读取组倍率的 Key")
      .accessibilityValue(summary.readKeyCount.map { "\($0) 把" } ?? "无法读取")
      .accessibilityIdentifier("magpie.native.providers.key-rate-factors.read-count")
      if let interval = summary.readInterval {
        let value = interval.displayText
        LabeledContent {
          Text(value).font(.subheadline.monospacedDigit())
        } label: {
          Text("组倍率读取间隔")
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("组倍率读取间隔")
        .accessibilityValue(value)
        .accessibilityIdentifier("magpie.native.providers.key-rate-factors.interval")
      }
      if summary.incomplete {
        Label("部分 Relay 因子无法读取，请刷新供应商列表核对。", systemImage: "exclamationmark.triangle")
          .font(.footnote).foregroundStyle(.orange)
          .accessibilityIdentifier("magpie.native.providers.key-rate-factors.incomplete")
      }
    } header: {
      Text("Relay Key 价格因子")
    } footer: {
      Text("仅统计已保存的非默认因子，不代表实际使用。读取间隔是配置值，不代表实际刷新时间或读取结果。请在原版页面修改。")
        .fixedSize(horizontal: false, vertical: true)
    }
  }

  private var conversionText: String {
    switch summary.conversionConfigured {
    case .some(true): return "已设置"
    case .some(false): return "未设置"
    case .none: return "无法读取"
    }
  }

  private var factorText: String {
    switch summary.conversionConfigured {
    case .none: return "无法读取"
    case .some(false): return "未启用"
    case .some(true): return summary.factorCount.map { "\($0) 把" } ?? "无法读取"
    }
  }
}

#if DEBUG && targetEnvironment(simulator)
extension NativeProviderKeyRateFactorSummarySection {
  static var testFixture: some View {
    NativeProviderKeyRateFactorSummarySection(summary: NativeProviderKeyRateFactorSummary([
      "topUpRate": 0.0714, "rateReadHours": 6,
      "keyGroupRates": ["private-relay-group": 7.6543],
      "keyRateFactors": ["private-relay-key-a": 1.25, "private-relay-key-b": 0.8]
    ])!)
  }
}
#endif
