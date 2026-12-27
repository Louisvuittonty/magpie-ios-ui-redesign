import SwiftUI

struct NativeWorkbenchScreen: View {
  @ObservedObject var model: NativeHostModel
  @ObservedObject var session: NativePageSession
  var openPage: (NativePageCommand) -> Void
  var openPlugins: () -> Void
  var openConnections: () -> Void
  var openSettings: () -> Void
  var openMagpieSettings: () -> Void

  private let columns: [GridItem] = [
    GridItem(.flexible(), spacing: 10),
    GridItem(.flexible(), spacing: 10)
  ]

  private var groups: [WorkbenchGroup] {
    [
      WorkbenchGroup(
        title: "接入与网关",
        subtitle: "管理模型服务来源与 API 入口",
        actions: [
          WorkbenchAction(.providers, title: "供应商", detail: "模型与密钥", symbol: "server.rack"),
          WorkbenchAction(.gateway, title: "网关", detail: "API 服务", symbol: "point.3.connected.trianglepath.dotted")
        ]
      ),
      WorkbenchGroup(
        title: "路由与策略",
        subtitle: "控制请求如何匹配、分配与保护",
        actions: [
          WorkbenchAction(.routing, title: "路由", detail: "请求规则", symbol: "arrow.triangle.branch"),
          WorkbenchAction(.groups, title: "路由组", detail: "模型分组", symbol: "square.3.layers.3d"),
          WorkbenchAction(.masking, title: "脱敏", detail: "隐私规则", symbol: "eye.slash")
        ]
      ),
      WorkbenchGroup(
        title: "数据与工作区",
        subtitle: "查看运行用量、会话与项目资料",
        actions: [
          WorkbenchAction(.usage, title: "用量", detail: "调用统计", symbol: "chart.bar.xaxis"),
          WorkbenchAction(.sessions, title: "会话", detail: "对话记录", symbol: "bubble.left.and.bubble.right"),
          WorkbenchAction(.library, title: "资源库", detail: "规则与知识", symbol: "books.vertical"),
          WorkbenchAction(.artifacts, title: "制品", detail: "生成结果", symbol: "shippingbox")
        ]
      ),
      WorkbenchGroup(
        title: "扩展",
        subtitle: "管理当前实例提供的插件",
        actions: [
          WorkbenchAction(.plugins, title: "插件配置", detail: "查看和管理扩展", symbol: "puzzlepiece.extension")
        ]
      )
    ]
  }

  var body: some View {
    ScrollView {
      VStack(alignment: .leading, spacing: 22) {
        introduction
        serviceCard
        #if DEBUG && targetEnvironment(simulator)
        if model.isUITest, ProcessInfo.processInfo.environment["MAGPIE_UI_REMOTE_CLIENT_FIXTURE"] == "1" {
          NavigationLink("远程列表测试样例") {
            ScrollView { NativeRemoteClientList.testFixture.padding() }
          }
          .accessibilityIdentifier("magpie.test.remote-clients")
        }
        if model.isUITest, ProcessInfo.processInfo.environment["MAGPIE_UI_PROVIDER_LIMITS_FIXTURE"] == "1" {
          NavigationLink("供应商请求限制测试样例") { NativeProviderRequestLimitsSection.testFixture }
            .accessibilityIdentifier("magpie.test.provider-limits")
        }
        if model.isUITest, ProcessInfo.processInfo.environment["MAGPIE_UI_PROVIDER_PRICING_FIXTURE"] == "1" {
          NavigationLink("供应商计价测试样例") { NativeProviderPricingSection.testFixture }
            .accessibilityIdentifier("magpie.test.provider-pricing")
        }
        if model.isUITest, ProcessInfo.processInfo.environment["MAGPIE_UI_PROVIDER_BUDGET_FIXTURE"] == "1" {
          NavigationLink("供应商预算测试样例") { Form { NativeProviderBudgetSection.testFixture } }
            .accessibilityIdentifier("magpie.test.provider-budget")
        }
        if model.isUITest, ProcessInfo.processInfo.environment["MAGPIE_UI_PROVIDER_POOL_FIXTURE"] == "1" {
          NavigationLink("账户池测试样例") { NativeProviderPoolView.testFixture }
            .accessibilityIdentifier("magpie.test.provider-pool")
        }
        if model.isUITest, ProcessInfo.processInfo.environment["MAGPIE_UI_ROUTING_DECISION_FIXTURE"] == "1" {
          NavigationLink("路由摘要测试样例") { NativeRoutingDecisionSummary.testFixture }
            .accessibilityIdentifier("magpie.test.routing-decision")
        }
        if model.isUITest, ProcessInfo.processInfo.environment["MAGPIE_UI_GROUP_PATTERN_FIXTURE"] == "1" {
          NavigationLink("路由组预览测试样例") { NativeGroupPatternPreviewResult.testFixture }
            .accessibilityIdentifier("magpie.test.group-pattern-preview")
        }
        if model.isUITest, ProcessInfo.processInfo.environment["MAGPIE_UI_GROUP_FILTER_FIXTURE"] == "1" {
          NavigationLink("路由组筛选测试样例") { NativeGroupSummaryFilterFixture() }
            .accessibilityIdentifier("magpie.test.group-filter")
        }
        if model.isUITest, ProcessInfo.processInfo.environment["MAGPIE_UI_RANK_TIMING_FIXTURE"] == "1" {
          NativeUsageRankTimingFixture()
        }
        if model.isUITest, ProcessInfo.processInfo.environment["MAGPIE_UI_SPEED_BOARD_FIXTURE"] == "1" {
          NavigationLink("测速榜测试样例") { NativeUsageSpeedBoardView.testFixture }
            .accessibilityIdentifier("magpie.test.speed-board")
        }
        #endif
        ForEach(groups) { group in
          groupSection(group)
        }
        workspaceShortcuts
        if session.pageIsRemote {
          remoteAgentCard
        }
      }
      .frame(maxWidth: 720, alignment: .leading)
      .frame(maxWidth: .infinity)
      .padding(.horizontal, 18)
      .padding(.top, 10)
      .padding(.bottom, 28)
    }
    .background(NativePalette.background.ignoresSafeArea())
    .navigationTitle("工作台")
    .navigationBarTitleDisplayMode(.inline)
    .toolbar {
      ToolbarItem(placement: .topBarTrailing) {
        Menu {
          Button(action: openConnections) {
            Label("远程实例", systemImage: "network")
          }
          Button(action: openSettings) {
            Label("设备设置", systemImage: "gearshape")
          }
          Button(action: openMagpieSettings) {
            Label("Magpie 设置", systemImage: "slider.horizontal.3")
          }
        } label: {
          Image(systemName: "ellipsis.circle")
            .font(.title3)
            .frame(width: 44, height: 44)
            .contentShape(Rectangle())
            .magpieFloatingControl()
        }
        .accessibilityLabel("工作台更多选项")
        .accessibilityIdentifier("magpie.workbench.more")
      }
    }
    .accessibilityIdentifier("magpie.workbench")
  }

  private var introduction: some View {
    HStack(alignment: .center, spacing: 14) {
      VStack(alignment: .leading, spacing: 5) {
        Text("MAGPIE · WORKSPACE")
          .font(.caption.weight(.semibold))
          .tracking(1.2)
          .foregroundStyle(.secondary)
        Text("管理你的 AI 工作流")
          .font(.title2.bold())
          .foregroundStyle(.primary)
          .accessibilityAddTraits(.isHeader)
        Text("接入、路由、数据与扩展，按任务清晰归类。")
          .font(.subheadline)
          .foregroundStyle(.secondary)
          .fixedSize(horizontal: false, vertical: true)
      }
      Spacer(minLength: 0)
      Image(systemName: "bird")
        .font(.title2.weight(.medium))
        .foregroundStyle(Color.accentColor)
        .frame(width: 52, height: 52)
        .background(Color.accentColor.opacity(0.11), in: RoundedRectangle(cornerRadius: 17, style: .continuous))
        .accessibilityHidden(true)
    }
    .padding(.top, 6)
  }

  private var serviceCard: some View {
    VStack(alignment: .leading, spacing: 15) {
      HStack(alignment: .top) {
        Label(session.pageIsRemote ? "远程实例" : "本机核心", systemImage: session.pageIsRemote ? "network" : "cpu")
          .font(.subheadline.weight(.semibold))
          .foregroundStyle(.white.opacity(0.88))
        Spacer(minLength: 8)
        statusBadge
      }
      VStack(alignment: .leading, spacing: 4) {
        Text(serviceTitle)
          .font(.title3.bold())
          .foregroundStyle(.white)
        Text(serviceDescription)
          .font(.subheadline)
          .foregroundStyle(.white.opacity(0.78))
          .fixedSize(horizontal: false, vertical: true)
      }
      HStack {
        Label(session.instanceLabel, systemImage: session.pageIsRemote ? "network" : "iphone")
          .font(.caption.weight(.medium))
          .foregroundStyle(.white.opacity(0.82))
          .lineLimit(1)
        Spacer(minLength: 10)
        Button(action: { openPage(.providers) }) {
          HStack(spacing: 6) {
            Text("打开管理")
            Image(systemName: "arrow.up.right")
          }
          .font(.subheadline.weight(.semibold))
          .foregroundStyle(Color.accentColor)
          .padding(.horizontal, 14)
          .frame(minHeight: 40)
          .background(.white, in: Capsule())
        }
        .accessibilityIdentifier("magpie.workbench.openManagement")
      }
    }
    .padding(18)
    .background {
      RoundedRectangle(cornerRadius: 24, style: .continuous)
        .fill(LinearGradient(
          colors: [Color(red: 0.20, green: 0.27, blue: 0.55), Color(red: 0.34, green: 0.31, blue: 0.68)],
          startPoint: .topLeading,
          endPoint: .bottomTrailing
        ))
    }
    .overlay(alignment: .topTrailing) {
      Circle()
        .fill(.white.opacity(0.06))
        .frame(width: 124, height: 124)
        .offset(x: 36, y: -54)
        .accessibilityHidden(true)
    }
    .magpieGlassOverlay(in: RoundedRectangle(cornerRadius: 24, style: .continuous))
    .clipShape(RoundedRectangle(cornerRadius: 24, style: .continuous))
    .accessibilityElement(children: .contain)
    .accessibilityIdentifier("magpie.workbench.serviceCard")
  }

  private var statusBadge: some View {
    HStack(spacing: 6) {
      Circle()
        .fill(statusColor)
        .frame(width: 7, height: 7)
      Text(statusTitle)
        .font(.caption.weight(.semibold))
        .lineLimit(1)
    }
    .foregroundStyle(.white)
    .padding(.horizontal, 10)
    .padding(.vertical, 6)
    .background(.white.opacity(0.15), in: Capsule())
    .accessibilityElement(children: .combine)
    .accessibilityLabel("当前实例状态：\(statusTitle)")
    .accessibilityValue(Text(managementStatus))
    .accessibilityIdentifier("magpie.workbench.serviceStatus")
  }

  // The local process can be running before the management document has loaded.
  private var managementStatus: String {
    if !session.pageIsRemote && model.localState != .running { return "" }
    if session.hasPageFailure { return "管理页面加载失败" }
    if session.pageIsLoading || session.documentID == nil { return "正在准备管理页面" }
    return "管理页面已就绪"
  }

  private var statusTitle: String {
    if session.pageIsRemote {
      if session.hasPageFailure { return "连接异常" }
      return session.pageIsLoading ? "连接中" : "已连接"
    }
    switch model.localState {
    case .running: return "运行中"
    case .starting: return "启动中"
    case .stopped: return "已停止"
    case .stopping: return "停止中"
    case .failed: return "启动异常"
    }
  }

  private var serviceTitle: String {
    session.pageIsRemote ? session.instanceLabel : "本机 Magpie 网关"
  }

  private var serviceDescription: String {
    if session.pageIsRemote {
      return session.hasPageFailure ? "远程页面暂不可用，请检查连接或重新加载。" : "当前通过远程 Magpie 实例管理模型与工作区。"
    }
    switch model.localState {
    case .running:
      return "本机服务已就绪；iOS 前台运行期间可处理请求。"
    case .starting:
      return "正在准备服务。稍后即可进入供应商与路由管理。"
    case .stopped:
      return "本机服务当前未运行；可前往设置查看运行状态。"
    case .stopping:
      return "服务正在停止，请稍候。"
    case .failed:
      return "本机服务暂不可用；可检查设置或改用远程实例。"
    }
  }

  private var statusColor: Color {
    if session.pageIsRemote {
      return session.hasPageFailure ? .red : session.pageIsLoading ? .orange : .blue
    }
    switch model.localState {
    case .running: return Color.green
    case .starting, .stopping: return Color.orange
    case .stopped: return Color.white.opacity(0.72)
    case .failed: return Color.red
    }
  }

  private func groupSection(_ group: WorkbenchGroup) -> some View {
    VStack(alignment: .leading, spacing: 11) {
      HStack(alignment: .firstTextBaseline) {
        VStack(alignment: .leading, spacing: 3) {
          Text(group.title)
            .font(.headline)
            .foregroundStyle(.primary)
          Text(group.subtitle)
            .font(.caption)
            .foregroundStyle(.secondary)
        }
        Spacer(minLength: 0)
      }
      LazyVGrid(columns: columns, spacing: 10) {
        ForEach(group.actions) { action in
          actionTile(action)
        }
      }
    }
    .accessibilityIdentifier("magpie.workbench.group.\(group.id)")
  }

  private func actionTile(_ action: WorkbenchAction) -> some View {
    Button {
      openPage(action.page)
    } label: {
      HStack(spacing: 11) {
        Image(systemName: action.symbol)
          .font(.system(size: 17, weight: .semibold))
          .foregroundStyle(Color.accentColor)
          .frame(width: 38, height: 38)
          .background(Color.accentColor.opacity(0.10), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        VStack(alignment: .leading, spacing: 3) {
          Text(action.title)
            .font(.subheadline.weight(.semibold))
            .foregroundStyle(.primary)
            .lineLimit(1)
          Text(action.detail)
            .font(.caption2)
            .foregroundStyle(.secondary)
            .lineLimit(1)
        }
        Spacer(minLength: 0)
        Image(systemName: "chevron.right")
          .font(.caption2.weight(.bold))
          .foregroundStyle(.tertiary)
      }
      .padding(.horizontal, 11)
      .frame(maxWidth: .infinity, minHeight: 64, alignment: .leading)
      .magpieGlassSurface(in: RoundedRectangle(cornerRadius: 17, style: .continuous))
      .contentShape(RoundedRectangle(cornerRadius: 17, style: .continuous))
    }
    .buttonStyle(.plain)
    .accessibilityLabel("\(action.title)，\(action.detail)")
    .accessibilityIdentifier("magpie.workbench.page.\(action.page.rawValue)")
  }

  private var workspaceShortcuts: some View {
    VStack(alignment: .leading, spacing: 11) {
      VStack(alignment: .leading, spacing: 3) {
        Text("扩展与实例")
          .font(.headline)
        Text("插件、远程服务和设备级选项")
          .font(.caption)
          .foregroundStyle(.secondary)
      }
      HStack(spacing: 10) {
        shortcut(
          title: "插件工具",
          detail: "导入与动态页面",
          symbol: "puzzlepiece.extension",
          value: nil,
          identifier: "magpie.workbench.plugins",
          action: openPlugins
        )
        shortcut(
          title: "远程实例",
          detail: "已保存 \(model.remoteConnections.count) 个",
          symbol: "network",
          value: model.remoteConnections.count,
          identifier: "magpie.workbench.connections",
          action: openConnections
        )
      }
    }
  }

  private func shortcut(title: String, detail: String, symbol: String, value: Int?, identifier: String, action: @escaping () -> Void) -> some View {
    Button(action: action) {
      VStack(alignment: .leading, spacing: 11) {
        HStack {
          Image(systemName: symbol)
            .font(.headline)
            .foregroundStyle(Color.accentColor)
            .frame(width: 36, height: 36)
            .background(Color.accentColor.opacity(0.10), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
          Spacer(minLength: 0)
          if let value {
            Text(value.formatted())
              .font(.caption.weight(.semibold).monospacedDigit())
              .foregroundStyle(.secondary)
          }
        }
        VStack(alignment: .leading, spacing: 3) {
          Text(title).font(.subheadline.weight(.semibold)).foregroundStyle(.primary)
          Text(detail).font(.caption2).foregroundStyle(.secondary).lineLimit(2)
        }
      }
      .frame(maxWidth: .infinity, minHeight: 92, alignment: .leading)
      .padding(13)
      .magpieGlassSurface(in: RoundedRectangle(cornerRadius: 18, style: .continuous))
      .contentShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
    }
    .buttonStyle(.plain)
    .accessibilityIdentifier(identifier)
  }

  private var remoteAgentCard: some View {
    Button {
      openPage(.agents)
    } label: {
      HStack(spacing: 12) {
        Image(systemName: "sparkles")
          .foregroundStyle(Color.accentColor)
          .frame(width: 42, height: 42)
          .background(Color.accentColor.opacity(0.10), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        VStack(alignment: .leading, spacing: 3) {
          Text("智能体")
            .font(.subheadline.weight(.semibold))
            .foregroundStyle(.primary)
          Text("当前远程实例中的 Agent 与配置")
            .font(.caption)
            .foregroundStyle(.secondary)
        }
        Spacer()
        Image(systemName: "chevron.right")
          .font(.caption.weight(.bold))
          .foregroundStyle(.tertiary)
      }
      .padding(14)
      .magpieGlassSurface(in: RoundedRectangle(cornerRadius: 18, style: .continuous))
    }
    .buttonStyle(.plain)
    .accessibilityIdentifier("magpie.workbench.page.agents")
  }
}

private struct WorkbenchGroup: Identifiable {
  let title: String
  let subtitle: String
  let actions: [WorkbenchAction]
  var id: String { title }
}

private struct WorkbenchAction: Identifiable {
  let page: NativePageCommand
  let title: String
  let detail: String
  let symbol: String

  init(_ page: NativePageCommand, title: String, detail: String, symbol: String) {
    self.page = page
    self.title = title
    self.detail = detail
    self.symbol = symbol
  }

  var id: String { page.rawValue }
}
