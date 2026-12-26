import SwiftUI

struct NativeProviderEditor: View {
  @ObservedObject var page: NativeAdminPageModel
  @Environment(\.dismiss) private var dismiss
  @State private var generation: UUID?
  @State private var draft: NativeProviderDraft
  @State private var pending: Task<Void, Never>?
  @State private var modelsOpen = false
  @State private var poolOpen = false
  @State private var chainOpen = false
  @State private var confirmAvailability = false
  @State private var confirmSave = false
  @State private var confirmUnredacted = false
  @State private var failure: String?

  init(page: NativeAdminPageModel, record: NativeAdminRecord) {
    self.page = page
    _generation = State(initialValue: page.providerGeneration)
    _draft = State(initialValue: NativeProviderDraft(record: record))
  }

  private var entry: NativeProviderInventory.Entry? {
    guard let generation, page.providerGeneration == generation else { return nil }
    return page.providerInventory?[draft.id]
  }
  private var canSave: Bool {
    guard pending == nil, draft.hasChanges, let entry else { return false }
    if !entry.canEditConfig {
      return !draft.changesConfiguration && (draft.routing != draft.originalRouting) != (draft.affinity != draft.originalAffinity)
    }
    return draft.hasEndpoint && NativeProviderChoice.valid(draft.name) && draft.picks.valid
  }
  private var actionName: String { draft.originalOff ? "启用供应商" : "停用供应商" }

  var body: some View {
    Form {
      if let generation, let budget = page.providerBudget(id: draft.id, generation: generation) {
        NativeProviderBudgetSection(budget: budget)
      }
      if let generation, let limits = page.providerRequestLimits(id: draft.id, generation: generation) {
        NativeProviderRequestLimitsSection(limits: limits)
      }
      if let generation, let pricing = page.providerPricing(id: draft.id, generation: generation) {
        NativeProviderPricingSection(pricing: pricing)
      }
      if let generation, let billing = page.providerBilling(id: draft.id, generation: generation) {
        NativeProviderBillingSection(billing: billing)
      }
      if let generation, let keyPrices = page.providerKeyPriceSummary(id: draft.id, generation: generation) {
        NativeProviderKeyPriceSummarySection(summary: keyPrices)
      }
      if let generation, let endpointPrices = page.providerEndpointPriceSummary(id: draft.id, generation: generation) {
        NativeProviderEndpointPriceSummarySection(summary: endpointPrices)
      }
      if let generation, let relayFactors = page.providerKeyRateFactorSummary(id: draft.id, generation: generation) {
        NativeProviderKeyRateFactorSummarySection(summary: relayFactors)
      }
      if let generation, let pool = page.providerPool(id: draft.id, generation: generation) {
        Section {
          Button { poolOpen = true } label: {
            LabeledContent {
              if pool.malformedList { Text("部分不可用") }
              else if pool.truncated { Text("仅显示部分记录") }
              else { Text("\(pool.members.count) 条 · \(pool.attentionCount) 条需关注") }
            } label: {
              Label("账户池详情", systemImage: "person.2")
            }
          }.accessibilityIdentifier("magpie.native.providers.pool.open")
        }
      }
      if let entry {
        Section {
          LabeledContent(entry.name, value: entry.off ? "已停用" : "已启用")
          Button(actionName, role: entry.off ? nil : .destructive) { confirmAvailability = true }
            .disabled(draft.hasChanges)
            .accessibilityIdentifier("magpie.native.providers.availability")
          if draft.hasChanges { Text("请先保存或放弃草稿，再单独启停。").font(.caption).foregroundStyle(.secondary) }
        }
        if entry.canEditConfig {
          Section("模型与备用") {
            Button { modelsOpen = true } label: {
              LabeledContent("模型选择", value: draft.picks.title)
            }.accessibilityIdentifier("magpie.native.providers.models")
            Button { chainOpen = true } label: {
              LabeledContent("备用顺序", value: "\(draft.chain.ids.count) 个目标")
            }.accessibilityIdentifier("magpie.native.providers.chain")
          }
        }
        policies(entry)
        if entry.canEditConfig { configuration(entry) }
      } else {
        Text("当前供应商的配置不完整或页面已更新。请返回并刷新列表，或使用原版页面。")
      }
    }
    .disabled(pending != nil)
    .magpiePage()
    .navigationTitle("编辑供应商").navigationBarTitleDisplayMode(.inline)
    .toolbar {
      ToolbarItem(placement: .confirmationAction) {
        Button(pending != nil ? "处理中…" : "保存") { confirmSave = true }
          .disabled(!canSave).accessibilityIdentifier("magpie.native.providers.save")
      }
    }
    .sheet(isPresented: $poolOpen) {
      if let generation { NativeProviderPoolSheet(page: page, id: draft.id, generation: generation) }
    }
    .sheet(isPresented: $modelsOpen) {
      if let entry, let generation {
        NativeProviderModelPicker(catalog: entry.catalog, selection: $draft.picks, savedRules: draft.initialPicks.patterns) { rules in
          await page.previewProviderPatterns(rules, id: entry.id, generation: generation)
        }
      }
    }
    .sheet(isPresented: $chainOpen) {
      if let inventory = page.providerInventory {
        NativeProviderChainPicker(choices: inventory.options(for: draft.id), chain: $draft.chain)
      }
    }
    .alert(actionName + "？", isPresented: $confirmAvailability) {
      Button("取消", role: .cancel) {}
      Button(actionName, role: draft.originalOff ? nil : .destructive) { submit(.switchAvailability) }
    } message: {
      Text(draft.originalOff ? "将立即启用此供应商，恢复符合条件的模型，并取消定时停用。" : "停用后智能体将无法使用此供应商的模型，可能被切换到其他供应商。配置和密钥不会删除。")
    }
    .alert("保存到当前实例？", isPresented: $confirmSave) {
      Button("取消", role: .cancel) {}
      Button("确认保存") { submit(.save) }
    } message: {
      Text("\(draft.name) · \(draft.picks.title)\n更改会影响后续请求。保存前会重新核对配置。")
    }
    .alert("确认绕过脱敏？", isPresented: $confirmUnredacted) {
      Button("取消", role: .cancel) {}
      Button("绕过脱敏", role: .destructive) { draft.unredacted = true }
    } message: {
      Text("此供应商的请求内容将绕过 Magpie 脱敏规则。只对你信任且需要此行为的服务启用。")
    }
    .alert("供应商", isPresented: Binding(get: { failure != nil }, set: { if !$0 { failure = nil } })) {
      Button("知道了", role: .cancel) {}
    } message: { Text(failure ?? "") }
    .onDisappear { pending?.cancel(); draft.apiKey = ""; draft.proxy = "" }
  }

  private func policies(_ entry: NativeProviderInventory.Entry) -> some View {
    Section("路由策略") {
      policy("路由模式", selection: $draft.routing, saved: draft.originalRouting, choices: NativeProviderChoice.routing)
        .disabled(!entry.canEditConfig && draft.affinity != draft.originalAffinity)
      policy("会话保持", selection: $draft.affinity, saved: draft.originalAffinity, choices: NativeProviderChoice.affinity)
        .disabled(!entry.canEditConfig && draft.routing != draft.originalRouting)
      if draft.affinity == "strict" {
        Text("严格保持不会切换账户。额度耗尽或被限流时，错误会直接返回给智能体。")
          .font(.footnote).foregroundStyle(.secondary)
      }
      if !entry.canEditConfig {
        Text("此类型只支持单独保存一项策略或启停。请在原版页面管理账户、地址和模型。")
          .font(.footnote).foregroundStyle(.secondary)
      }
    }
  }

  private func policy(_ title: String, selection: Binding<String>, saved: String, choices: [NativeProviderChoice]) -> some View {
    Picker(title, selection: selection) {
      if !choices.contains(where: { $0.id == saved }) { Text("保留自定义策略").tag(saved) }
      ForEach(choices) { option in Text(option.name).tag(option.id) }
    }.pickerStyle(.menu)
  }

  @ViewBuilder private func configuration(_ entry: NativeProviderInventory.Entry) -> some View {
    Section("基本信息") {
      TextField("显示名称", text: $draft.name)
      TextField("Chat Completions 地址", text: $draft.chat)
      TextField("Responses 地址", text: $draft.responses)
      TextField("Anthropic 地址", text: $draft.anthropic)
      TextField("Gemini 地址", text: $draft.gemini)
      if !draft.hasEndpoint || !NativeProviderChoice.valid(draft.name) {
        Text("请填写有效名称并保留至少一个地址。").font(.footnote).foregroundStyle(.orange)
      }
    }.textInputAutocapitalization(.never).autocorrectionDisabled()
    Section("凭据与代理") {
      if entry.canEnterKey {
        SecureField("API Key", text: $draft.apiKey).privacySensitive()
      } else {
        Text("\(draft.keyStatus) · 请在原版密钥管理中更换，避免丢失已有密钥关联。")
      }
      if draft.proxyWasSet {
        Label("已配置代理，保存会保留现有代理。请在原版页面更换。", systemImage: "lock.fill")
      } else {
        SecureField("代理地址（可选）", text: $draft.proxy).privacySensitive()
      }
    }.textInputAutocapitalization(.never).autocorrectionDisabled()
    Section("高级开关") {
      Toggle("供应商自行搜索", isOn: $draft.searches)
      Toggle("按免费用量计入", isOn: $draft.countFree)
      Toggle("绕过脱敏", isOn: Binding(
        get: { draft.unredacted }, set: { enabled in
          if enabled && !draft.unredacted { confirmUnredacted = true }
          else { draft.unredacted = enabled }
        }))
    }
  }

  private func submit(_ operation: NativeProviderInventory.Operation) {
    guard pending == nil, let generation, entry != nil,
          operation == .save ? canSave : !draft.hasChanges else { return }
    let snapshot = draft
    pending = Task { @MainActor in
      let outcome = await page.commitProvider(snapshot, generation: generation, operation: operation)
      pending = nil
      guard !Task.isCancelled else { return }
      switch outcome {
      case .confirmed: dismiss()
      case .readFailed: failure = "无法复核配置，未提交。请检查连接后重试。"
      case .conflict: failure = "配置或候选目标已变化，或输入不兼容，未提交。请返回并刷新供应商列表。"
      case .stale, .uncertain: failure = "无法确认当前实例的保存结果。请返回刷新并核对状态，不要重复提交。"
      }
    }
  }
}
