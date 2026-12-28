import SwiftUI

// Both sheets edit a copy. Swiping a sheet away or cancelling never modifies
// the parent's draft; Done only stages the change for an explicit Save.
struct NativeProviderModelPicker: View {
  let catalog: [NativeProviderChoice]
  @Binding var selection: NativeProviderPicks
  @State private var pending: NativeProviderPicks
  @State private var query = ""
  @State private var selectedOnly = false
  @State private var typed = ""
  @State private var checking: Task<Void, Never>?
  // Picks equality deliberately ignores a preview. A check must update its own
  // observable state even when the user has not changed any selection.
  @State private var verified: NativeProviderPatternPreview?
  @State private var issue: String?
  @State private var matchesOnly = false
  let savedRules: [String]
  let verify: ([String]) async -> NativeProviderPatternPreview.Outcome
  @Environment(\.dismiss) private var dismiss

  init(catalog: [NativeProviderChoice], selection: Binding<NativeProviderPicks>, savedRules: [String],
       verify: @escaping ([String]) async -> NativeProviderPatternPreview.Outcome) {
    self.catalog = catalog
    self.savedRules = savedRules
    self.verify = verify
    _selection = selection
    var copy = selection.wrappedValue
    _verified = State(initialValue: copy.preview?.rules == copy.patterns ? copy.preview : nil)
    copy.preview = nil
    _pending = State(initialValue: copy)
  }

  var body: some View {
    NavigationStack {
      List {
        Section {
          Picker("提供方式", selection: $pending.mode) {
            ForEach(NativeProviderPicks.Mode.allCases, id: \.self) { mode in Text(mode.rawValue).tag(mode) }
          }
          .pickerStyle(.menu)
          .accessibilityIdentifier("magpie.native.providers.models.mode")
          if pending.mode != .explicit {
            Text("此方式将在保存时清除手选模型和匹配规则。跟随默认规则可能自动提供新模型。")
              .font(.footnote).foregroundStyle(.secondary)
            if !typed.isEmpty {
              Text("还有未添加的模型 ID。请返回指定模型，添加或清空后再完成。")
                .font(.footnote).foregroundStyle(.orange)
            }
            Button("指定模型与匹配规则") { pending.mode = .explicit }
          }
        }
        if pending.mode == .explicit { picks }
      }
      .navigationTitle("模型选择").navigationBarTitleDisplayMode(.inline)
      .toolbar {
        ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
        ToolbarItem(placement: .confirmationAction) {
          Button("完成") {
            guard let staged else { return }
            selection = staged
            dismiss()
          }.disabled(staged == nil).accessibilityIdentifier("magpie.native.providers.models.done")
        }
      }
      .onChange(of: pending.mode) { _ in cancelCheck() }
      .onChange(of: pending.patterns) { _ in cancelCheck() }
      .onDisappear { cancelCheck() }
    }
  }

  private var currentPreview: NativeProviderPatternPreview? {
    guard let verified, verified.rules == pending.patterns else { return nil }
    return verified
  }

  private var staged: NativeProviderPicks? {
    pending.stagedSelection(savedRules: savedRules, unadded: typed, checking: checking != nil, verified: verified)
  }

  private func cancelCheck() {
    checking?.cancel()
    checking = nil
    verified = nil
    issue = nil
    matchesOnly = false
  }

  private func checkRules() {
    let rules = pending.patterns
    guard checking == nil, !rules.isEmpty else { return }
    verified = nil
    matchesOnly = false
    issue = nil
    checking = Task { @MainActor in
      let result = await verify(rules)
      guard !Task.isCancelled else { return }
      checking = nil
      guard rules == pending.patterns else { return }
      switch result {
      case .checked(let preview): verified = preview
      case .refused(let message): issue = message
      case .unavailable: issue = "无法校验，请检查连接或使用原版页面。未修改配置。"
      case .stale: issue = "供应商目录已更新，请返回并刷新。"
      }
    }
  }

  @ViewBuilder private func ruleResults(selected: Set<String>) -> some View {
    Section("规则预览") {
      if checking != nil {
        HStack {
          ProgressView().accessibilityHidden(true)
          Text("正在校验规则…").font(.subheadline)
          Spacer()
          Button("取消校验") { cancelCheck() }
            .buttonStyle(.borderless)
            .accessibilityIdentifier("magpie.native.providers.patterns.cancel")
        }
      } else {
        Button(currentPreview == nil ? "校验并预览规则" : "重新校验规则") { checkRules() }
          .accessibilityIdentifier("magpie.native.providers.patterns.check")
      }
      if let issue {
        Text(issue).font(.footnote).foregroundStyle(.orange)
          .accessibilityIdentifier("magpie.native.providers.patterns.issue")
      } else if let preview = currentPreview {
        let extra = preview.matched.subtracting(selected).count
        Text("手选 \(selected.count) 个 · 规则另选 \(extra) 个 · 去重后 \(selected.count + extra) 个")
          .accessibilityIdentifier("magpie.native.providers.patterns.summary")
        ForEach(preview.rules.indices, id: \.self) { index in
          LabeledContent { Text("\(preview.counts[index]) 个") } label: {
            Text(verbatim: preview.rules[index]).font(.footnote.monospaced())
          }
        }
        if preview.matched.isEmpty {
          Text("当前目录没有命中。保存后规则仍会匹配以后新增的模型。")
            .font(.footnote).foregroundStyle(.orange)
        } else {
          Toggle("只看规则命中（\(preview.matched.count)）", isOn: $matchesOnly)
            .accessibilityIdentifier("magpie.native.providers.patterns.only")
        }
      } else if checking == nil {
        Text("修改规则后请先校验。仅将规则、供应商 ID、模型 ID 和免费标记交给当前实例解析，不保存配置，也不调用模型。")
          .font(.footnote).foregroundStyle(.secondary)
      }
    }
  }

  @ViewBuilder private var picks: some View {
    let selected = Set(pending.ids)
    let matched = currentPreview?.matched ?? []
    let rows = pending.rows(in: catalog, query: query, selectedOnly: selectedOnly)
      .filter { !matchesOnly || matched.contains($0.id) }
    Section {
      TextField("搜索名称或模型 ID", text: $query)
        .autocorrectionDisabled().textInputAutocapitalization(.never)
        .accessibilityIdentifier("magpie.native.providers.models.search")
      Toggle("只看已选（\(selected.count)）", isOn: $selectedOnly)
      HStack {
        Button("全选结果") { pending.select(rows.map(\.id)) }
          .disabled(rows.allSatisfy { selected.contains($0.id) })
          .accessibilityIdentifier("magpie.native.providers.models.select")
        Spacer()
        Button("取消选择结果") { pending.deselect(rows.map(\.id)) }
          .disabled(!rows.contains { selected.contains($0.id) })
          .accessibilityIdentifier("magpie.native.providers.models.clear")
      }.buttonStyle(.borderless)
      if !pending.valid {
        Text(pending.ids.isEmpty && pending.patterns.isEmpty
          ? "请保留至少一个模型或一条规则。要全部停用，请在提供方式中选“不提供模型”。"
          : "请检查重复、过长或含控制字符的模型 ID 和匹配规则。")
          .font(.footnote).foregroundStyle(.orange)
      }
    }
    Section("手动添加与匹配") {
      HStack {
        TextField("模型 ID（每行一个）", text: $typed, axis: .vertical)
          .autocorrectionDisabled().textInputAutocapitalization(.never)
          .accessibilityIdentifier("magpie.native.providers.models.manual")
        Button("添加") { pending.select(NativeProviderPicks.lines(typed)); typed = "" }
          .disabled(NativeProviderPicks.lines(typed).isEmpty || !NativeProviderPicks.validList(NativeProviderPicks.lines(typed)))
      }
      if !typed.isEmpty {
        Button("清空尚未添加的模型 ID") { typed = "" }
          .accessibilityHint("清空后可继续完成选择，不影响手选模型或已校验规则")
          .accessibilityIdentifier("magpie.native.providers.models.discard-input")
      }
      TextField("匹配规则（每行一条）", text: $pending.match, axis: .vertical)
        .autocorrectionDisabled().textInputAutocapitalization(.never)
        .accessibilityIdentifier("magpie.native.providers.patterns.input")
      Text("可用 * 通配、re: 正则或 free: 免费限制。多条规则取并集；取消手选不会排除规则命中。")
        .font(.footnote).foregroundStyle(.secondary)
    }
    if !pending.patterns.isEmpty { ruleResults(selected: selected) }
    Section("\(rows.count) 个结果 · 勾选代表手动指定") {
      if rows.isEmpty { Text("没有匹配的模型").foregroundStyle(.secondary) }
      ForEach(rows) { row in
        let picked = selected.contains(row.id)
        Button {
          if picked { pending.deselect([row.id]) } else { pending.select([row.id]) }
        } label: {
          HStack {
            Image(systemName: picked ? "checkmark.circle.fill" : "circle").foregroundStyle(Color.accentColor)
            choiceLabel(row)
            if matched.contains(row.id) {
              Text("规则命中").font(.caption).foregroundStyle(.secondary)
            }
          }.frame(minHeight: 44)
        }
        .buttonStyle(.plain).accessibilityValue(picked ? "已选" : "未选")
      }
    }
  }
}

private func choiceLabel(_ row: NativeProviderChoice) -> some View {
  VStack(alignment: .leading, spacing: 3) {
    Text(verbatim: row.name).foregroundStyle(.primary)
    if row.id != row.name { Text(verbatim: row.id).font(.caption).foregroundStyle(.secondary) }
  }.frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
}

struct NativeProviderChainPicker: View {
  let choices: [NativeProviderChoice]
  @Binding var chain: NativeProviderChain
  @State private var pending: NativeProviderChain
  @State private var query = ""
  @Environment(\.dismiss) private var dismiss

  init(choices: [NativeProviderChoice], chain: Binding<NativeProviderChain>) {
    self.choices = choices
    _chain = chain
    _pending = State(initialValue: chain.wrappedValue)
  }

  var body: some View {
    let selected = Set(pending.ids)
    let hits = choices.filter { !selected.contains($0.id) && $0.matches(query) }
    NavigationStack {
      List {
        Section("从上到下依次尝试") {
          if pending.ids.isEmpty { Text("未设置备用目标").foregroundStyle(.secondary) }
          ForEach(pending.ids, id: \.self) { id in
            VStack(alignment: .leading, spacing: 3) {
              Text(verbatim: id).font(.subheadline.weight(.medium))
              HStack(spacing: 20) {
                Button { pending.move(id, up: true) } label: { Label("上移", systemImage: "arrow.up") }
                  .disabled(pending.ids.first == id)
                Button { pending.move(id, up: false) } label: { Label("下移", systemImage: "arrow.down") }
                  .disabled(pending.ids.last == id)
                Spacer()
                Button(role: .destructive) { pending.remove(id) } label: { Label("移除", systemImage: "minus.circle") }
              }.labelStyle(.iconOnly).buttonStyle(.borderless).frame(minHeight: 44)
            }
          }
        }
        Section("添加模型或路由组") {
          TextField("搜索或输入 供应商/模型", text: $query)
            .autocorrectionDisabled().textInputAutocapitalization(.never)
            .accessibilityIdentifier("magpie.native.providers.chain.search")
          if hits.isEmpty { Text("没有匹配的候选").foregroundStyle(.secondary) }
          if NativeProviderChain.valid(query), !selected.contains(query), !choices.contains(where: { $0.id == query }) {
            Button("手动添加：\(query)") { pending.add(query); query = "" }
          }
          ForEach(hits) { row in
            Button { pending.add(row.id); query = "" } label: {
              HStack { choiceLabel(row); Image(systemName: "plus.circle") }.frame(minHeight: 44)
            }
          }.disabled(pending.ids.count >= 512)
        }
      }
      .navigationTitle("备用顺序").navigationBarTitleDisplayMode(.inline)
      .toolbar {
        ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
        ToolbarItem(placement: .confirmationAction) {
          Button("完成") { chain = pending; dismiss() }.accessibilityIdentifier("magpie.native.providers.chain.done")
        }
      }
    }
  }
}
