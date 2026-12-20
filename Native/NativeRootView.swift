import SwiftUI

struct NativeRootView: View {
  @StateObject private var model = NativeHostModel()
  @Environment(\.scenePhase) private var scenePhase
  @State private var selectedTab = 0
  @State private var showingDashboard = ProcessInfo.processInfo.environment["MAGPIE_UI_TEST"] != "1" || ProcessInfo.processInfo.environment["MAGPIE_UI_FORCE_DASHBOARD"] == "1"
  @State private var pendingLocalPage: NativePageCommand?
  @State private var showingImport = false
  @State private var showingRemoteLink = false
  @State private var showingNotice = false
  @State private var shareItem: NativeShareItem?
  @State private var browserDestination: NativeBrowserDestination?

  var body: some View {
    rootTabs
      .tint(.indigo)
      .background(NativePalette.background.ignoresSafeArea())
      .magpieTabBehavior()
      .magpieOnChange(of: selectedTab, initial: true) { _, tab in
        model.pluginScreenIsVisible = tab == 3
        model.home.setVisible(tab == 0 && !showingDashboard)
        model.plugins.setVisible(tab == 3)
        if tab == 3, model.plugins.pageURL == nil, model.localState == .running {
          model.plugins.openLocalView("plugins")
        }
      }
      .magpieOnChange(of: showingDashboard, initial: true) { _, isDashboard in
        model.home.setVisible(selectedTab == 0 && !isDashboard)
      }
      .magpieOnChange(of: model.localState) { _, state in
        guard state == .running, let page = pendingLocalPage else { return }
        pendingLocalPage = nil
        model.home.openLocalView(page.rawValue)
      }
      .magpieOnChange(of: model.pluginImportRevision) { _, _ in
        model.plugins.openLocalView("plugins")
        selectedTab = 3
      }
      .onReceive(NotificationCenter.default.publisher(for: UIApplication.didReceiveMemoryWarningNotification)) { _ in
        if selectedTab != 3 { model.plugins.evict() }
        if selectedTab != 0 || showingDashboard { model.home.evict() }
      }
      .modifier(NativeRootLifecycleModifier(model: model))
      .modifier(NativeRootPresentationStateModifier(model: model, showingImport: $showingImport, showingRemoteLink: $showingRemoteLink, showingNotice: $showingNotice, shareItem: $shareItem))
      .modifier(NativeRootSheetsModifier(model: model, selectedTab: $selectedTab, showingImport: $showingImport, showingRemoteLink: $showingRemoteLink, shareItem: $shareItem, browserDestination: $browserDestination))
      .modifier(NativeRootAlertsModifier(model: model, showingNotice: $showingNotice, browserDestination: $browserDestination))
      .preferredColorScheme(testAppearance ?? model.pageTheme.scheme)
  }

  private var testAppearance: ColorScheme? {
    guard model.isUITest, let style: String = ProcessInfo.processInfo.environment["MAGPIE_UI_APPEARANCE"] else { return nil }
    return NativePageTheme(rawValue: style)?.scheme
  }

  private var rootTabs: some View {
    TabView(selection: $selectedTab) {
      Group {
        if showingDashboard {
          NativeWorkbenchScreen(
            model: model,
            session: model.home,
            openPage: openWorkbenchPage,
            openPlugins: { selectedTab = 3 },
            openConnections: { selectedTab = 1 },
            openSettings: { selectedTab = 2 }
          )
        } else {
          NativeWebScreen(
            model: model,
            session: model.home,
            pageControls: model.home.controls,
            requestedView: "providers",
            onOpenPlugins: { selectedTab = 3 },
            onReturnToDashboard: { showingDashboard = true }
          )
        }
      }
      .tabItem { Label("工作台", systemImage: "square.grid.2x2") }
      .tag(0)

      NativePluginsScreen(model: model, session: model.plugins)
        .tabItem { Label("插件", systemImage: "puzzlepiece.extension") }
        .tag(3)
      connectionsTab
      settingsTab
    }
  }

  private func openWorkbenchPage(_ page: NativePageCommand) {
    selectedTab = 0
    if model.home.pageIsRemote {
      showingDashboard = false
      model.home.openWebView(page.rawValue)
      return
    }
    switch model.localState {
    case .running:
      showingDashboard = false
      model.home.openLocalView(page.rawValue)
    case .starting:
      pendingLocalPage = page
      showingDashboard = false
    case .stopped:
      model.setNotice("本机服务尚未运行。请退出并重新打开 Magpie 后再试。")
    case .stopping:
      model.setNotice("本机服务正在停止，请稍后再试。")
    case .failed:
      model.setNotice("本机服务启动失败。请退出并重新打开 Magpie，或改用远程实例。")
    }
  }

  private var connectionsTab: some View {
    NativeConnectionsScreen(model: model) { connection in
      guard model.openRemote(connection, requestedView: "providers") else { return }
      showingDashboard = false
      selectedTab = 0
    }
    .tabItem { Label("连接", systemImage: "network") }
    .tag(1)
    .accessibilityIdentifier("magpie.connections")
  }

  private var settingsTab: some View {
    NativeSettingsScreen(model: model) { url in
      shareItem = NativeShareItem(url: url)
    }
    .tabItem { Label("设置", systemImage: "gearshape") }
    .tag(2)
    .accessibilityIdentifier("magpie.settings")
  }
}

struct NativeRemoteSignInConfirmation: View {
  var preview: NativeRemoteSignInPreview
  var onConfirm: () -> Void
  var onCancel: () -> Void

  var body: some View {
    NavigationStack {
      List {
        Section("远程 Web 管理界面") {
          LabeledContent("主机", value: preview.host)
          Label("已检测到 Web 管理密钥。密钥内容会隐藏并安全存入钥匙串。", systemImage: "key.fill")
          Text("确认后，密钥只会随首次 ?k= 请求发送到此来源。Magpie 页面可将其换成 HttpOnly 会话 Cookie。远程页面不会获得原生 JavaScript 权限桥接。")
            .font(.footnote)
            .foregroundStyle(.secondary)
        }
        Section {
          Text("登录链接中的密钥不会留在链接里。保存的服务地址不包含查询参数。")
            .foregroundStyle(.secondary)
        }
      }
      .magpiePage()
      .navigationTitle("连接到 Magpie？")
      .navigationBarTitleDisplayMode(.inline)
      .toolbar {
        ToolbarItem(placement: .cancellationAction) {
          Button("取消", action: onCancel)
        }
        ToolbarItem(placement: .confirmationAction) {
          Button("连接", action: onConfirm)
        }
      }
    }
  }
}

struct NativeImportConfirmation: View {
  var preview: NativeImportPreview
  var onConfirm: () -> Void
  var onCancel: () -> Void

  var body: some View {
    NavigationStack {
      List {
        Section("服务商") {
          LabeledContent("名称", value: preview.name)
          if let preset = preview.preset, !preset.isEmpty {
            LabeledContent("预设", value: preset)
          }
          if !preview.modelNames.isEmpty {
            LabeledContent("模型", value: preview.modelNames.joined(separator: ", "))
          }
          if preview.containsCredential {
            Label("链接中包含 API 密钥，密钥内容已隐藏。", systemImage: "key.fill")
          }
        }
        Section("服务地址") {
          if preview.endpoints.isEmpty {
            Text("链接没有提供服务地址。")
              .foregroundStyle(.secondary)
          }
          ForEach(Array(preview.endpoints.enumerated()), id: \.offset) { _, endpoint in
            Text(Self.safeEndpointLabel(endpoint))
              .font(.footnote.monospaced())
              .textSelection(.enabled)
          }
        }
        if let rejection = preview.rejection {
          Section("无法导入") {
            Text(rejection)
              .foregroundStyle(.red)
          }
        } else {
          Section {
            Text("继续打开 Magpie 原版导入预览。保存前，请在原版页面检查服务商、路由组、插件或资源库条目。")
              .foregroundStyle(.secondary)
          }
        }
      }
      .magpiePage()
      .navigationTitle("检查导入链接")
      .navigationBarTitleDisplayMode(.inline)
      .toolbar {
        ToolbarItem(placement: .cancellationAction) {
          Button("取消", action: onCancel)
        }
        ToolbarItem(placement: .confirmationAction) {
          Button("确认") { onConfirm() }
            .disabled(preview.rejection != nil)
        }
      }
    }
  }

  private static func safeEndpointLabel(_ rawValue: String) -> String {
    guard let components = URLComponents(string: rawValue),
          let scheme = components.scheme,
          let host = components.host else {
      return "地址无效"
    }
    let path = components.path.isEmpty ? "" : components.path
    return "\(scheme)://\(host)\(path)"
  }
}

struct NativeShareItem: Identifiable {
  var id = UUID()
  var url: URL
}
