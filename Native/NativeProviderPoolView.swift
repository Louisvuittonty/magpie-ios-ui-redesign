import SwiftUI

struct NativeProviderPoolSheet: View {
  @ObservedObject var page: NativeAdminPageModel
  let id: String
  let generation: UUID
  @Environment(\.dismiss) private var dismiss

  var body: some View {
    NavigationStack {
      Group {
        if let pool = page.providerPool(id: id, generation: generation) {
          NativeProviderPoolView(pool: pool)
        } else {
          Text("供应商列表已更新，请关闭并重新打开。")
            .foregroundStyle(.secondary).padding()
        }
      }
      .toolbar { ToolbarItem(placement: .confirmationAction) { Button("关闭") { dismiss() } } }
    }
  }
}

struct NativeProviderPoolView: View {
  typealias Pool = NativeProviderPoolDetails
  let pool: Pool
  @State private var filter = Pool.Filter.all
  @State private var kind: Pool.Kind?
  @State private var showingFilters = false
  private let prefix = "magpie.native.providers.pool."

  var body: some View {
    let visible = pool.rows(filter, kind: kind)
    List {
      Section {
        if pool.malformedList {
          Label("部分列表格式异常，未展示该部分。", systemImage: "exclamationmark.triangle")
            .font(.footnote).foregroundStyle(.orange)
        }
        ForEach(Pool.Kind.allCases, id: \.self) { section in
          if pool.unavailableWeights.contains(section) {
            Label("\(section.rawValue) 列表或权重数据不完整，未显示该组权重。", systemImage: "exclamationmark.triangle")
              .font(.footnote).foregroundStyle(.orange)
          }
          if let total = pool.truncatedTotals[section] {
            Label("\(section.rawValue) 共 \(total) 条，仅展示、统计和筛选前 \(Pool.limit) 条。", systemImage: "info.circle")
              .font(.footnote).foregroundStyle(.secondary)
          }
        }
        if !pool.members.isEmpty {
          filters
          Text(pool.truncated ? "已载入 \(pool.members.count) 条，筛选后显示 \(visible.count) 条" : "显示 \(visible.count) / \(pool.members.count) 条")
            .font(.subheadline.monospacedDigit()).foregroundStyle(.secondary)
            .accessibilityIdentifier(prefix + "count")
        }
      } footer: {
        Text("编号仅用于本次列表。当前登录或首选不代表正在处理请求。限制提醒不表示仍在休息；模型级限制只涉及相应模型，不代表整条登录或整个 Key 停用。")
      }
      if visible.isEmpty && !pool.members.isEmpty {
        Label("没有符合条件的记录", systemImage: "line.3.horizontal.decrease.circle")
          .foregroundStyle(.secondary).accessibilityIdentifier(prefix + "empty")
      }
      ForEach(Pool.Kind.allCases, id: \.self) { section in
        let rows = visible.filter { $0.kind == section }
        if !rows.isEmpty {
          Section("\(section.rawValue) · \(rows.count)") {
            ForEach(rows) { member in memberRow(member) }
          }
        }
      }
      Section {
        Text("仅展示上次加载时的状态。请返回供应商列表刷新，或在原版页面管理登录和密钥。")
          .font(.footnote).foregroundStyle(.secondary)
        if pool.members.contains(where: { $0.weight != nil }) {
          Text("权重按已保存的路由设置显示。占比按同类成员的配置计算并取整，筛选不会改变分母，实际请求分布还受会话保持和可用性影响。")
            .font(.footnote).foregroundStyle(.secondary)
          if pool.members.contains(where: { $0.weight != nil && $0.weight?.percent == nil }) {
            Text("部分登录需另查额度才能确认是否参与分流，本页仅显示其权重。")
              .font(.footnote).foregroundStyle(.secondary)
          }
        }
        if pool.members.contains(where: { $0.lane != nil }) {
          Text("仅统计上次加载时占用和等待并发名额的请求。占用名额的请求仍可能在等速率限制解除。没有读数不代表空闲，并发已满也不等于用量或消费达限。")
            .font(.footnote).foregroundStyle(.secondary)
        }
        if pool.members.contains(where: { $0.balance != nil }) {
          Text("手填余额由 Magpie 按用量估算，不是厂商实时余额。余额为零或负数不代表 Key 已停用或达到消费上限。")
            .font(.footnote).foregroundStyle(.secondary)
        }
        if pool.members.contains(where: { $0.usage?.window != nil }) {
          Text("用量达限时显示占用比例最高的达限窗口。固定额度换算为百分比时，上限向上取整。达限状态以 Magpie 返回的结果为准。")
            .font(.footnote).foregroundStyle(.secondary)
        }
        if pool.members.contains(where: { $0.spend.configured }) {
          Text("消费进度按 Magpie 的用量记录估算，不等于厂商账单。达限时，网关会跳过该 Key，可尝试其他 Key 或备用供应商。")
            .font(.footnote).foregroundStyle(.secondary)
        }
      }
    }
    .navigationTitle("账户池详情").navigationBarTitleDisplayMode(.inline)
    .magpiePage()
    .sheet(isPresented: $showingFilters) {
      NativePoolStatusPicker(preview: pool.filterPreview(kind: kind), selection: $filter, prefix: prefix)
    }
  }

  @ViewBuilder private var filters: some View {
    if pool.members.contains(where: { $0.kind == .login }) && pool.members.contains(where: { $0.kind == .key }) {
      Picker("类型", selection: $kind) {
        Text("全部").tag(nil as Pool.Kind?)
        ForEach(Pool.Kind.allCases, id: \.self) { option in Text(option.rawValue).tag(Optional(option)) }
      }.pickerStyle(.segmented).accessibilityIdentifier(prefix + "kind")
        .onChange(of: kind) { value in
          if !pool.availableFilters(kind: value).contains(filter) { filter = .all }
        }
    }
    Button { showingFilters = true } label: {
      LabeledContent {
        Text(filter.rawValue).foregroundStyle(.secondary)
      } label: {
        Label("状态筛选", systemImage: "line.3.horizontal.decrease.circle")
      }
      .frame(minHeight: 44)
    }
    .accessibilityLabel("账户池状态筛选")
    .accessibilityValue(filter.rawValue)
    .accessibilityHint("按状态或分组搜索，选择前可查看匹配条数")
    .accessibilityIdentifier(prefix + "filter")
    if kind != nil || filter != .all {
      Button("清除筛选") { kind = nil; filter = .all }.accessibilityIdentifier(prefix + "reset")
    }
  }

  private func memberRow(_ member: Pool.Member) -> some View {
    VStack(alignment: .leading, spacing: 8) {
      VStack(alignment: .leading, spacing: 6) {
        LabeledContent {
          Text(member.roleLabel).font(.subheadline)
        } label: {
          Label(member.title, systemImage: member.kind == .key ? "key.horizontal" : "person.crop.circle")
        }
        if !member.flags.isEmpty {
          Text(member.flags.joined(separator: " · "))
            .font(.footnote).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
      }
      .accessibilityElement(children: .combine).accessibilityIdentifier(prefix + member.id)
      if let weight = member.weight {
        Text(weight.description)
          .font(.footnote.monospacedDigit()).foregroundStyle(.secondary)
          .fixedSize(horizontal: false, vertical: true)
          .accessibilityElement(children: .ignore)
          .accessibilityLabel("\(member.title)，按权重路由")
          .accessibilityValue(weight.description)
          .accessibilityIdentifier(prefix + member.id + ".weight")
      }
      if let lane = member.lane {
        Text(lane.description)
          .font(.footnote.monospacedDigit())
          .foregroundStyle(lane.full || lane.queued || lane.incomplete ? Color.orange : Color.secondary)
          .fixedSize(horizontal: false, vertical: true)
          .accessibilityElement(children: .ignore)
          .accessibilityLabel("\(member.title)，并发与排队")
          .accessibilityValue(lane.description)
          .accessibilityIdentifier(prefix + member.id + ".lane")
      }
      if let usage = member.usage, let window = usage.window {
        VStack(alignment: .leading, spacing: 4) {
          Text(usage.title).font(.footnote.weight(.medium)).foregroundStyle(.orange)
          Text(window.description).font(.footnote.monospacedDigit()).foregroundStyle(.secondary)
        }
        .fixedSize(horizontal: false, vertical: true)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(member.title)，\(usage.title)")
        .accessibilityValue(window.description)
        .accessibilityIdentifier(prefix + member.id + ".usage")
      }
      if let balance = member.balance {
        VStack(alignment: .leading, spacing: 4) {
          Text("手填余额估算").font(.footnote.weight(.medium))
          Text(balance.description).font(.footnote)
            .foregroundStyle(balance.state.nonPositive ? Color.orange : Color.secondary)
        }
        .fixedSize(horizontal: false, vertical: true)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(member.title)，手填余额估算")
        .accessibilityValue(balance.description)
        .accessibilityIdentifier(prefix + member.id + ".balance")
      }
      if case let .estimated(period, progress) = member.spend {
        VStack(alignment: .leading, spacing: 4) {
          Text(period.title).font(.footnote.weight(.medium))
          Text(spendDescription(progress, period: period)).font(.footnote.monospacedDigit())
            .foregroundStyle(progress == .held ? Color.orange : Color.secondary)
          if let fraction = progress.fraction {
            ProgressView(value: fraction).tint(progress == .held ? Color.orange : Color.accentColor)
          }
        }
        .fixedSize(horizontal: false, vertical: true)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(member.title)，\(period.title)")
        .accessibilityValue(spendDescription(progress, period: period))
        .accessibilityIdentifier(prefix + member.id + ".spend")
      }
    }
    .padding(.vertical, 3)
    .accessibilityElement(children: .contain)
  }

  private func spendDescription(_ progress: NativeProviderKeySpend.Progress, period: NativeProviderKeySpend.Period) -> String {
    if let renewal = period.renewalNote { return progress.title + " · " + renewal }
    return progress.title
  }
}

private struct NativePoolStatusPicker: View {
  typealias Pool = NativeProviderPoolDetails
  let preview: Pool.FilterPreview
  @Binding var selection: Pool.Filter
  let prefix: String
  @Environment(\.dismiss) private var dismiss
  @State private var query = ""

  var body: some View {
    let sections = preview.matching(query)
    let scope = preview.scope?.rawValue ?? "全部类型"
    NavigationStack {
      VStack(spacing: 0) {
        HStack(spacing: 9) {
          Image(systemName: "magnifyingglass").foregroundStyle(.secondary).accessibilityHidden(true)
          TextField("搜索状态或分组", text: $query)
            .textInputAutocapitalization(.never).autocorrectionDisabled().submitLabel(.search)
            .accessibilityLabel("搜索账户池筛选项")
            .accessibilityIdentifier(prefix + "filter.search")
          if !query.isEmpty {
            Button { query = "" } label: {
              Image(systemName: "xmark.circle.fill").frame(width: 44, height: 44)
            }
            .accessibilityLabel("清除搜索")
            .accessibilityIdentifier(prefix + "filter.clear")
          }
        }
        .padding(.horizontal, 12).frame(minHeight: 44)
        .magpieGlassSurface(in: RoundedRectangle(cornerRadius: 15, style: .continuous))
        .padding(.horizontal).padding(.top, 8)
        Text("\(scope) · \(preview.truncated ? "仅已载入 " : "")\(preview.count) 条")
          .font(.footnote.monospacedDigit()).foregroundStyle(.secondary)
          .frame(maxWidth: .infinity, alignment: .leading)
          .padding(.horizontal, 20).padding(.top, 8)
          .accessibilityIdentifier(prefix + "filter.scope")
        List {
          if sections.isEmpty {
            Text("没有匹配的筛选项").foregroundStyle(.secondary)
              .accessibilityIdentifier(prefix + "filter.empty")
          }
          ForEach(sections) { section in
            Section {
              ForEach(section.choices) { choice in optionRow(choice) }
            } header: {
              Text(section.group.rawValue).textCase(nil)
                .accessibilityIdentifier(prefix + "filter.group." + section.group.rawValue)
            }
          }
        }
        .scrollDismissesKeyboard(.interactively)
        .magpiePage()
      }
      .background(NativePalette.background)
      .navigationTitle("账户池筛选").navigationBarTitleDisplayMode(.inline)
      .toolbar {
        ToolbarItem(placement: .cancellationAction) {
          Button("取消") { dismiss() }.accessibilityIdentifier(prefix + "filter.cancel")
        }
      }
    }
  }

  private func optionRow(_ choice: Pool.FilterSection.Choice) -> some View {
    let selected = selection == choice.filter
    return Button {
      selection = choice.filter
      dismiss()
    } label: {
      HStack {
        Text(choice.filter.rawValue).foregroundStyle(.primary).fixedSize(horizontal: false, vertical: true)
        Spacer(minLength: 6)
        Text("\(choice.count) 条").font(.subheadline.monospacedDigit()).foregroundStyle(.secondary)
          .layoutPriority(1)
        if selected { Image(systemName: "checkmark").foregroundStyle(Color.accentColor) }
      }
      .frame(minHeight: 44).contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .accessibilityLabel(choice.filter.rawValue)
    .accessibilityValue("\(choice.count) 条")
    .accessibilityAddTraits(selected ? .isSelected : [])
    .accessibilityIdentifier(prefix + "filter.option." + choice.filter.rawValue)
  }
}

#if DEBUG && targetEnvironment(simulator)
extension NativeProviderPoolView {
  static var testFixture: Self {
    let logins: [Pool.Row] = [["user": "Fixture-A", "active": true, "on": true, "paused": true],
                              ["user": "fixture-b", "active": false, "on": false, "lapsed": "fixture"],
                              ["user": "fixture-c", "active": false, "on": true]]
    let until = "2026-04-01T00:00:00Z"
    let notice: Pool.Row = ["notice": true, "until": "0001-01-01T00:00:00Z"]
    let day: Pool.Row = ["period": "day", "usd": 8, "spent": 3]
    let total: Pool.Row = ["period": "total", "usd": 20, "spent": 20, "held": true]
    let unknown: Pool.Row = ["left": NSNull(), "spentUnknown": true]
    let keys: [Pool.Row] = [["active": true, "on": true, "rests": [["until": until], notice], "spend": day, "balance": ["left": -1]],
                            ["active": false, "on": true, "spend": total, "rest": notice, "balance": unknown],
                            ["active": false, "on": true, "rest": ["until": until], "usageCap": true,
                             "capHeld": ["used": 82.5, "cap": 79.9, "free": ["example"]] as Pool.Row]]
    let snapshot = Date(timeIntervalSince1970: 1_767_225_600)
    let limits: [String: [Pool.Row]] = ["fixture-a": [["until": until], ["model": "sample", "notice": true, "until": until]],
                                        "fixture-b": [notice], "fixture-c": [["by": "disabled", "until": until]]]
    return Self(pool: Pool(["account": ["logins": logins], "accountRests": limits, "takesOwnBalance": true, "keyList": keys], asOf: snapshot))
  }
}
#endif
