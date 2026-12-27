import SwiftUI

struct NativeGroupSummaryFilterControls: View {
  let title: String
  let description: String
  @Binding var search: String
  @Binding var filter: NativeGroupFilter
  let totalCount: Int
  let matchingCount: Int

  var body: some View {
    let countText = search.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && filter == .all
      ? "\(totalCount) 个" : "\(matchingCount) / \(totalCount) 个"
    VStack(alignment: .leading, spacing: 10) {
      HStack {
        Text(title).font(.headline)
        Spacer()
        Text(countText)
          .font(.caption).foregroundStyle(.secondary)
          .accessibilityValue(countText)
          .accessibilityIdentifier("magpie.native.groups.count")
      }
      Text(description)
        .font(.caption).foregroundStyle(.secondary)
        .fixedSize(horizontal: false, vertical: true)
      HStack(spacing: 9) {
        Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
        TextField("搜索组名、模式、状态或规则/模式数", text: $search)
          .textInputAutocapitalization(.never)
          .autocorrectionDisabled()
          .accessibilityLabel("搜索路由组")
          .accessibilityHint("可按组名、模式、状态、规则数或模式数筛选")
          .accessibilityIdentifier("magpie.native.groups.search")
        if !search.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || filter != .all {
          Button {
            search = ""
            filter = .all
          } label: {
            Image(systemName: "xmark.circle")
              .frame(width: 44, height: 44)
          }
          .buttonStyle(.plain)
          .accessibilityLabel("清除路由组筛选")
          .accessibilityIdentifier("magpie.native.groups.reset-filters")
        }
      }
      .padding(.horizontal, 12)
      .frame(minHeight: 44)
      .magpieGlassSurface(in: RoundedRectangle(cornerRadius: 15, style: .continuous))
      Picker("路由组状态", selection: $filter) {
        ForEach(NativeGroupFilter.allCases) { option in
          Text(option.title).tag(option)
        }
      }
      .pickerStyle(.segmented)
      .accessibilityLabel("路由组状态筛选")
      .accessibilityValue(filter.title)
      .accessibilityIdentifier("magpie.native.groups.filter")
    }
  }
}

#if DEBUG && targetEnvironment(simulator)
struct NativeGroupSummaryFilterFixture: View {
  @State private var search = ""
  @State private var filter: NativeGroupFilter = .all

  private var matching: [NativeGroupSummary] {
    NativeGroupSummary.matching(Self.groups, query: search, filter: filter)
  }

  var body: some View {
    ScrollView {
      VStack(alignment: .leading, spacing: 10) {
        NativeGroupSummaryFilterControls(
          title: "路由组筛选样例",
          description: "固定的合成组数据；不会读取实例或发出请求。",
          search: $search, filter: $filter,
          totalCount: Self.groups.count, matchingCount: matching.count
        )
        if matching.isEmpty {
          Text("没有匹配的路由组。")
            .font(.footnote).foregroundStyle(.secondary)
            .frame(maxWidth: .infinity, minHeight: 46)
            .accessibilityIdentifier("magpie.native.groups.no-matches")
        }
        ForEach(matching) { group in
          Text(group.name)
            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
            .accessibilityIdentifier("magpie.test.group-filter.row.\(group.id)")
        }
      }
      .padding(14)
    }
    .navigationTitle("路由组筛选样例")
    .navigationBarTitleDisplayMode(.inline)
  }

  private static let groups = [
    row("1", "Aurora", ready: true, mode: "smart", affinity: "session", automatic: true, rules: 4, patterns: 2),
    row("2", "Offline", ready: false, mode: "order"),
    row("3", "Hidden", ready: true, hidden: true),
    row("4", "Paused", ready: true, offMembers: 2),
    row("5", "Stable", ready: true, mode: "manual", members: 0)
  ]

  private static func row(_ id: String, _ name: String, ready: Bool, mode: String = "smart",
                          affinity: String = "auto", hidden: Bool = false, automatic: Bool = false,
                          members: Int = 2, offMembers: Int = 0, rules: Int = 0,
                          patterns: Int = 0) -> NativeGroupSummary {
    NativeGroupSummary(
      id: id, sourceIndex: Int(id) ?? 0, name: name, ready: ready, memberCount: members,
      routingMode: mode, affinityMode: affinity, ruleCount: rules, patternCount: patterns,
      offMemberCount: offMembers, holdsCount: 0, intentRuleCount: 0, pauseRuleCount: 0,
      agentRuleCount: 0, folderRuleCount: 0, timeRuleCount: 0, conditionRuleCount: 0,
      imageRuleCount: 0, tokenConditionCount: 0, effortConditionCount: 0,
      agentConditionCount: 0, subagentConditionCount: 0, textConditionCount: 0,
      classifierConfigured: false, isAuto: automatic, isHidden: hidden
    )
  }
}
#endif
