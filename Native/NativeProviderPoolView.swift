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
      }
    }
    .navigationTitle("账户池详情").navigationBarTitleDisplayMode(.inline)
    .magpiePage()
  }

  @ViewBuilder private var filters: some View {
    if pool.members.contains(where: { $0.kind == .login }) && pool.members.contains(where: { $0.kind == .key }) {
      Picker("类型", selection: $kind) {
        Text("全部").tag(nil as Pool.Kind?)
        ForEach(Pool.Kind.allCases, id: \.self) { option in Text(option.rawValue).tag(Optional(option)) }
      }.pickerStyle(.segmented).accessibilityIdentifier(prefix + "kind")
    }
    Menu {
      ForEach(Pool.Filter.allCases, id: \.self) { option in
        Button { filter = option } label: {
          if option == filter { Label(option.rawValue, systemImage: "checkmark") }
          else { Text(option.rawValue) }
        }
      }
    } label: {
      Label(filter.rawValue, systemImage: "line.3.horizontal.decrease.circle")
    }
    .accessibilityValue(filter.rawValue).accessibilityIdentifier(prefix + "filter")
    if kind != nil || filter != .all {
      Button("清除筛选") { kind = nil; filter = .all }.accessibilityIdentifier(prefix + "reset")
    }
  }

  private func memberRow(_ member: Pool.Member) -> some View {
    VStack(alignment: .leading, spacing: 6) {
      LabeledContent {
        Text(member.roleLabel).font(.subheadline)
      } label: {
        Label(member.title, systemImage: member.kind == .key ? "key.horizontal" : "person.crop.circle")
      }
      if member.needsAttention {
        Text(member.flags.joined(separator: " · "))
          .font(.footnote).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
      }
    }
    .padding(.vertical, 3)
    .accessibilityElement(children: .combine).accessibilityIdentifier(prefix + member.id)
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
    let keys: [Pool.Row] = [["active": true, "on": true, "rests": [["until": until], notice]],
                            ["active": false, "on": true, "spend": ["held": true], "rest": notice],
                            ["active": false, "on": true, "rest": ["until": until]]]
    let snapshot = Date(timeIntervalSince1970: 1_767_225_600)
    let limits: [String: [Pool.Row]] = ["fixture-a": [["until": until], ["model": "sample", "notice": true, "until": until]],
                                        "fixture-b": [notice], "fixture-c": [["by": "disabled", "until": until]]]
    return Self(pool: Pool(["account": ["logins": logins], "accountRests": limits, "keyList": keys], asOf: snapshot))
  }
}
#endif
