import AVFoundation
import SwiftUI
import UniformTypeIdentifiers
import WebKit

struct NativeWebScreen: View {
  @ObservedObject var model: NativeHostModel
  @ObservedObject var session: NativePageSession
  @ObservedObject var pageControls: NativePageControls
  var requestedView: String
  var onOpenPlugins: (() -> Void)? = nil
  var onReturnToDashboard: (() -> Void)? = nil
  var pluginTools: NativePluginTools? = nil

  @State private var immersive = false
  @State private var showingBrowser: Bool = false
  @State private var showingContinuation: Bool = false
  @State private var showingUsage: Bool = false
  @State private var openDetailedUsage: Bool = false
  @Environment(\.accessibilityReduceMotion) private var reduceMotion

  private var selection: NativePageCommand? {
    hasPageFailure ? nil : pageControls.selection(for: model)
  }

  private var pageTitle: String {
    (hasPageFailure ? nil : pageControls.activePlugin?.title) ?? selection?.title ?? (requestedView == "plugins" ? "插件" : "Magpie")
  }

  private var navigationAnimation: Animation? {
    reduceMotion ? nil : .magpieNavigation
  }

  var body: some View {
    NavigationStack {
      ZStack {
        NativePalette.background.ignoresSafeArea()
        if session.pageURL != nil && !session.evicted {
          GeometryReader { area in
            NativeMagpieWebView(model: model, session: session, bottom: immersive ? 0 : area.safeAreaInsets.bottom)
              .id(session.generation)
              .frame(width: area.size.width, height: area.size.height + area.safeAreaInsets.bottom)
              .accessibilityIdentifier("magpie.web")
          }

          if hasPageFailure {
            NativeUnavailableView {
              Label("页面未能加载", systemImage: "exclamationmark.triangle")
            } description: {
              Text(session.pageMessage)
            } actions: {
              Button("重试") { session.reloadPage() }
                .frame(minWidth: 44, minHeight: 44)
                .accessibilityIdentifier("magpie.web.retry")
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(NativePalette.background)
          }
        } else {
          NativeUnavailableView {
            if session.pageIsLoading {
              ProgressView()
              Text("正在启动 Magpie")
            } else {
              Label("Magpie", systemImage: "bird")
            }
          } description: {
            Text(session.pageMessage)
          } actions: {
            EmptyView()
          }
          .frame(maxWidth: .infinity, maxHeight: .infinity)
          .accessibilityIdentifier("magpie.web")
        }
      }
      .ignoresSafeArea(.keyboard, edges: .bottom)
      .navigationTitle(pageTitle)
      .navigationBarTitleDisplayMode(.inline)
      .toolbar {
        instanceMenu
        if let pluginTools {
          pluginTools
        } else {
          pageHeading
          workbenchTool
          reloadTool
        }
      }
      .toolbar(immersive ? .hidden : .automatic, for: .navigationBar, .tabBar)
      .overlay(alignment: .topTrailing) {
        if immersive {
          Button {
            withAnimation(navigationAnimation) { immersive = false }
          } label: {
            Image(systemName: "arrow.down.right.and.arrow.up.left")
              .frame(width: 44, height: 44)
              .contentShape(Circle())
              .magpieFloatingControl()
          }
          .accessibilityLabel("退出全屏")
          .accessibilityIdentifier("magpie.web.exitFullscreen")
          .padding(8)
          .transition(.scale.combined(with: .opacity))
        }
      }
      .sheet(isPresented: $showingContinuation) {
        NavigationStack {
          Form {
            Toggle("后台继续处理", isOn: $model.backgroundGraceEnabled)
            NativeGatewayContinuationRow(continuation: model.gatewayContinuation, enabled: model.backgroundGraceEnabled && model.localState == .running && !model.isUITest)
          }
          .magpiePage()
          .navigationTitle("锁屏处理")
          .navigationBarTitleDisplayMode(.inline)
          .toolbar {
            ToolbarItem(placement: .confirmationAction) {
              Button("完成") { showingContinuation = false }
            }
          }
        }
        .magpieSheet()
        .presentationDragIndicator(.visible)
        .presentationDetents([.medium, .large])
      }
      .sheet(isPresented: $showingBrowser) {
        NativeBrowserStartScreen()
          .magpieSheet()
          .presentationDetents([.large])
          .presentationDragIndicator(.visible)
      }
      .sheet(isPresented: $showingUsage, onDismiss: {
        if openDetailedUsage {
          openDetailedUsage = false
          pageControls.perform(.usage, model: model)
        }
      }) {
        NativeUsageSummary(model: model, session: session, controls: pageControls, showDetails: {
          openDetailedUsage = true
          showingUsage = false
        })
        .magpieSheet()
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
      }
    }
    .accessibilityIdentifier("magpie.web")
  }

  @ToolbarContentBuilder
  private var workbenchTool: some ToolbarContent {
    if let onReturnToDashboard {
      ToolbarItem(placement: .topBarTrailing) {
        Button(action: onReturnToDashboard) {
          Image(systemName: "square.grid.2x2")
            .frame(minWidth: 44, minHeight: 44)
            .contentShape(Rectangle())
        }
        .accessibilityLabel("返回工作台")
        .accessibilityIdentifier("magpie.web.workbench")
      }
    }
  }

  private var pageHeading: some ToolbarContent {
    ToolbarItem(placement: .principal) {
      VStack(spacing: 1) {
        Text(pageTitle)
          .font(.headline)
          .lineLimit(1)
          .minimumScaleFactor(0.8)
          .contentTransition(.opacity)
          .animation(navigationAnimation, value: pageTitle)
          .accessibilityIdentifier("magpie.web.pageTitle")
          .accessibilityAddTraits(.isHeader)
        HStack(spacing: 4) {
          Circle()
            .fill(statusColor)
            .frame(width: 5, height: 5)
            .accessibilityHidden(true)
          Text(session.currentPageStatus)
            .accessibilityIdentifier("magpie.web.serviceStatus")
            .layoutPriority(1)
          Text("·")
            .accessibilityHidden(true)
          Text(pageStatusSummary)
            .foregroundStyle(hasPageFailure ? Color.red : Color.secondary)
            .accessibilityLabel(session.pageMessage)
            .accessibilityIdentifier("magpie.web.pageStatus")
        }
        .font(.caption2)
        .foregroundStyle(.secondary)
        .lineLimit(1)
        .minimumScaleFactor(0.8)
      }
      .accessibilityElement(children: .contain)
    }
  }

  private var reloadTool: some ToolbarContent {
    ToolbarItem(placement: .topBarTrailing) {
      Button {
        session.reloadPage()
      } label: {
        Group {
          if session.pageIsLoading {
            ProgressView()
          } else {
            Image(systemName: "arrow.clockwise")
          }
        }
        .frame(minWidth: 44, minHeight: 44)
        .contentShape(Rectangle())
      }
      .accessibilityLabel("刷新")
      .accessibilityValue(session.pageIsLoading ? "正在加载" : "")
      .accessibilityIdentifier("magpie.web.refresh")
      .disabled(session.pageURL == nil || session.pageIsLoading)
    }
  }

  private var instanceMenu: some ToolbarContent {
    ToolbarItem(placement: .topBarLeading) {
      Menu {
        if session.pageIsRemote || !model.remoteConnections.isEmpty || hasPageFailure {
          Menu {
            Button {
              if session.pageIsRemote || hasPageFailure { session.openLocalView(requestedView) }
            } label: {
              Label("本机 Magpie", systemImage: session.pageIsRemote ? "iphone" : "checkmark")
            }
            ForEach(NativeConnection.visible(model.remoteConnections, activeID: session.pageDataStoreIdentifier, filter: "")) { connection in
              Button {
                if connection.id != session.pageDataStoreIdentifier || hasPageFailure {
                  _ = model.openRemote(connection, requestedView: requestedView)
                }
              } label: {
                Label(connection.name, systemImage: connection.id == session.pageDataStoreIdentifier ? "checkmark" : "network")
              }
            }
            if session.pageIsRemote, let pluginTools {
              Button(action: pluginTools.chooseRemote) {
                Label("选择远程实例", systemImage: "network")
              }
            }
          } label: {
            Label("切换实例", systemImage: "network")
          }
        }
        #if DEBUG && targetEnvironment(simulator)
        if model.isUITest && ProcessInfo.processInfo.environment["MAGPIE_UI_HOT_IMPORT"] == "1" && model.pluginImportRevision == 0 && !session.pageIsRemote {
          Button("导入回归原包") { model.importTestPage() }
            .accessibilityIdentifier("magpie.test.importOriginal")
        }
        #endif
        Section("页面插件") {
          if pageControls.activePlugin != nil {
            Button { pageControls.perform(.plugins, model: model) } label: {
              Label("返回插件列表", systemImage: "chevron.backward")
            }
          } else if selection != .plugins {
            pageButton(.plugins)
          }
          if !session.pageIsRemote, pageControls.catalogStatus != .unavailable, pageControls.activePlugin?.key.hasPrefix("plugin-magpie-chatgpt-usage") == true {
            Button { session.usageBridge.permissionMenu() } label: {
              Label("官网用量权限", systemImage: "hand.raised")
            }
          }
          if pageControls.pluginPages.count > 4 {
            Menu {
              pluginButtons
            } label: {
              Label("已启用的页面（\(pageControls.pluginPages.count)）", systemImage: "puzzlepiece.extension")
            }
          } else {
            pluginButtons
          }
          if pageControls.pluginPages.isEmpty || pluginTools != nil || pageControls.catalogStatus != .ready {
            refreshCatalog
          }
        }
        Section {
          if pageControls.canGoBack && pageControls.activePlugin == nil {
            Button {
              pageControls.perform(.back, model: model)
            } label: {
              Label(NativePageCommand.back.title, systemImage: "chevron.backward")
            }
            .disabled(session.pageURL == nil || session.pageIsLoading)
            .accessibilityIdentifier("magpie.web.back")
          }
          Menu {
            Section("接入与网关") {
              pageButton(.providers)
              pageButton(.gateway)
            }
            Section("路由与策略") {
              pageButton(.routing)
              pageButton(.groups)
              pageButton(.masking)
            }
            Section("用量与工作区") {
              pageButton(.usage)
              if session.pageIsRemote { pageButton(.agents) }
              pageButton(.sessions)
              pageButton(.library)
              pageButton(.artifacts)
            }
            Section {
              pageButton(.settings)
            }
          } label: {
            Label("切换页面", systemImage: "rectangle.grid.2x2")
          }
          .accessibilityIdentifier("magpie.web.pages")
          Button {
            withAnimation(navigationAnimation) { immersive = true }
          } label: {
            Label("全屏浏览", systemImage: "arrow.up.left.and.arrow.down.right")
          }
          .accessibilityIdentifier("magpie.web.enterFullscreen")
          Button {
            showingUsage = true
          } label: {
            Label("用量速览", systemImage: "chart.bar.xaxis")
          }
          .disabled(session.pageURL == nil || session.pageIsLoading || hasPageFailure)
          .accessibilityIdentifier("magpie.web.usageSummary")
          Menu {
            if pluginTools != nil {
              Button { session.reloadPage() } label: {
                Label("刷新网页", systemImage: "arrow.clockwise")
              }
              .disabled(session.pageURL == nil || session.pageIsLoading)
              .accessibilityIdentifier("magpie.web.refresh")
            } else if !pageControls.pluginPages.isEmpty && pageControls.catalogStatus == .ready {
              refreshCatalog
            }
            if #available(iOS 26.0, *), !session.pageIsRemote {
              Button {
                showingContinuation = true
              } label: {
                Label("锁屏处理", systemImage: "lock.iphone")
              }
              .accessibilityIdentifier("magpie.web.continuation")
            }
            Button {
              pageControls.perform(.refresh, model: model)
            } label: {
              Label("刷新当前页数据", systemImage: "arrow.clockwise")
            }
            .disabled(session.pageURL == nil || session.pageIsLoading)
            .accessibilityIdentifier("magpie.web.refreshData")
            Button {
              pageControls.perform(.search, model: model)
            } label: {
              Label("查找设置", systemImage: "magnifyingglass")
            }
            .disabled(session.pageURL == nil || session.pageIsLoading)
            Button {
              showingBrowser = true
            } label: {
              Label("内置浏览器", systemImage: "safari")
            }
            .accessibilityIdentifier("magpie.web.browser")
          } label: {
            Label("更多操作", systemImage: "ellipsis.circle")
          }
          .accessibilityIdentifier("magpie.web.more")
        }
      } label: {
        if pluginTools != nil {
          Group {
            if session.pageIsRemote { instanceLabel } else { Image(systemName: "ellipsis") }
          }
            .overlay(alignment: .topTrailing) {
              Circle().fill(statusColor).frame(width: 6, height: 6).offset(x: 4, y: -6)
            }
        } else {
          instanceLabel
        }
      }
      .accessibilityLabel("\(session.instanceLabel)，切换实例与页面")
      .accessibilityValue("\(pageTitle)，\(session.currentPageStatus)，\(pageStatusSummary)" + documentMarker)
      .accessibilityIdentifier("magpie.web.instanceMenu")
    }
  }

  private var pluginButtons: some View {
    ForEach(pageControls.pluginPages) { page in
      if pageControls.activePlugin?.key != page.key {
        Button {
          pageControls.openPluginPage(page.key, model: model)
        } label: {
          Label(page.title, systemImage: page.isGPTFree ? NativePalette.accountSymbol : "puzzlepiece.extension")
        }
        .disabled(pageControls.catalogStatus == .unavailable || session.pageIsLoading || hasPageFailure)
        .accessibilityIdentifier("magpie.web.pluginPage.\(page.key)")
      }
    }
  }

  private var refreshCatalog: some View {
    let title: String
    switch pageControls.catalogStatus {
    case .unavailable: title = "目录不可用，点按重试"
    case .incomplete: title = "部分插件不可用，点按重试"
    case .ready: title = pageControls.pluginPages.isEmpty ? "检查页面插件" : "刷新页面插件"
    }
    return Button {
      session.refreshPluginPages(manual: true)
    } label: {
      Label(title, systemImage: pageControls.catalogStatus == .ready ? "arrow.triangle.2.circlepath" : "exclamationmark.triangle")
    }
    .accessibilityIdentifier("magpie.web.refreshPluginPages")
    .disabled(session.pageURL == nil || session.pageIsLoading)
  }

  private var documentMarker: String {
    guard model.isUITest, let id = session.documentID else { return "" }
    return "，文档:\(id.uuidString)"
  }

  private var instanceLabel: some View {
    HStack(spacing: 3) {
      Text(session.instanceLabel)
        .font(.subheadline.weight(.medium))
        .lineLimit(1)
        .truncationMode(.tail)
        .frame(maxWidth: 80, alignment: .leading)
        .fixedSize(horizontal: false, vertical: true)
      Image(systemName: "chevron.down")
        .font(.caption2.weight(.semibold))
    }
    .frame(minWidth: 44, minHeight: 44)
    .contentShape(Rectangle())
  }

  private func pageButton(_ page: NativePageCommand) -> some View {
    let selected = selection == page
    let title = page == .plugins ? "插件管理与运行" : page.title
    return Button {
      if page == .plugins, let onOpenPlugins {
        onOpenPlugins()
      } else {
        pageControls.perform(page, model: model)
      }
    } label: {
      if selected {
        Label(title, systemImage: "checkmark")
      } else {
        Text(title)
      }
    }
    .disabled(page != .plugins && (session.pageURL == nil || session.pageIsLoading))
    .accessibilityAddTraits(selected ? .isSelected : [])
    .accessibilityIdentifier("magpie.web.\(page.rawValue)")
  }

  private var hasPageFailure: Bool {
    session.hasPageFailure
  }

  private var pageStatusSummary: String {
    if session.pageIsLoading { return "加载中" }
    if hasPageFailure { return "加载失败" }
    if session.pageURL == nil { return "未连接" }
    return "已加载"
  }

  private var statusColor: Color {
    if hasPageFailure { return .red }
    if session.pageIsRemote { return session.pageIsLoading ? .orange : .blue }
    return localStatusColor
  }

  private var localStatusColor: Color {
    switch model.localState {
    case .running:
      return .green
    case .starting, .stopping:
      return .orange
    case .stopped:
      return .secondary
    case .failed:
      return .red
    }
  }
}

struct NativeNavigationGate<Navigation: AnyObject> {
  private var current: Navigation?
  private var awaitingStart = false

  mutating func request(_ navigation: Navigation?) {
    current = navigation
    awaitingStart = navigation != nil
  }

  mutating func start(_ navigation: Navigation?) -> Bool {
    guard let navigation, !awaitingStart || current === navigation else { return false }
    current = navigation
    awaitingStart = false
    return true
  }

  mutating func complete(_ navigation: Navigation?) -> Bool {
    guard let navigation, current === navigation else { return false }
    request(nil)
    return true
  }
}

@MainActor
struct NativeMagpieWebView: UIViewRepresentable {
  let model: NativeHostModel
  @ObservedObject var session: NativePageSession
  let bottom: CGFloat
  private static let nativeShellScript = NativePageControls.shellScript

  static func preload(_ model: NativeHostModel, session: NativePageSession) {
    let link: Coordinator = Coordinator(model: model, session: session)
    let web: WKWebView = build(link, session: session)
    web.frame = UIApplication.shared.connectedScenes.compactMap { ($0 as? UIWindowScene)?.keyWindow?.bounds }.first ?? CGRect(x: 0, y: 0, width: 390, height: 844)
    link.update(url: session.pageURL, reloadRevision: session.pageReloadRevision)
  }

  func makeCoordinator() -> Coordinator {
    if let current = session.retained?.navigationDelegate as? Coordinator { return current }
    return Coordinator(model: model, session: session)
  }

  func makeUIView(context: Context) -> WKWebView {
    session.retained ?? Self.build(context.coordinator, session: session)
  }

  private static func build(_ link: Coordinator, session: NativePageSession) -> WKWebView {
    let configuration = WKWebViewConfiguration()
    configuration.websiteDataStore = session.websiteDataStore
    configuration.allowsInlineMediaPlayback = true
    configuration.mediaTypesRequiringUserActionForPlayback = .all
    let scripts: WKUserContentController = configuration.userContentController
    scripts.addUserScript(WKUserScript(source: Self.nativeShellScript, injectionTime: .atDocumentStart, forMainFrameOnly: true, in: .defaultClient))
    if !session.pageIsRemote {
      scripts.add(link, contentWorld: .page, name: NativePageControls.catalogChannel)
      scripts.addScriptMessageHandler(session.usageBridge, contentWorld: .page, name: WebsiteUsageBridge.channel)
    }
    scripts.add(link, contentWorld: .defaultClient, name: NativePageTheme.channel)
    scripts.add(link, contentWorld: .defaultClient, name: NativePageControls.channel)
    scripts.add(link, contentWorld: .defaultClient, name: NativePageControls.pluginPagesChannel)
    scripts.addUserScript(WKUserScript(source: session.pageIsRemote ? NativePageControls.navigationScript : NativePageControls.localNavigationScript, injectionTime: .atDocumentEnd, forMainFrameOnly: true, in: .defaultClient))
    scripts.addUserScript(WKUserScript(source: NativePageTheme.script, injectionTime: .atDocumentEnd, forMainFrameOnly: true, in: .defaultClient))
    let webView = WKWebView(frame: .zero, configuration: configuration)
    webView.navigationDelegate = link
    webView.uiDelegate = link
    webView.allowsBackForwardNavigationGestures = true
    webView.scrollView.contentInsetAdjustmentBehavior = .never
    webView.scrollView.automaticallyAdjustsScrollIndicatorInsets = false
    webView.scrollView.alwaysBounceHorizontal = false
    webView.scrollView.isDirectionalLockEnabled = true
    webView.scrollView.keyboardDismissMode = .interactive
    webView.isOpaque = false
    webView.backgroundColor = NativePalette.uiBackground
    webView.scrollView.backgroundColor = NativePalette.uiBackground
    webView.underPageBackgroundColor = NativePalette.uiBackground
    link.attach(webView)
    session.cache(webView)
    return webView
  }

  func updateUIView(_ webView: WKWebView, context: Context) {
    context.coordinator.applyBottom(bottom)
    context.coordinator.update(url: session.pageURL, reloadRevision: session.pageReloadRevision)
  }

  @MainActor
  final class Coordinator: NSObject, WKNavigationDelegate, WKUIDelegate, WKScriptMessageHandler, WKDownloadDelegate, UIDocumentPickerDelegate, UINavigationControllerDelegate {
    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
      guard isActive, message.frameInfo.isMainFrame, let model, let session, let view = webView,
            message.webView === view, pageControls?.webView === view,
            instance == session.pageDataStoreIdentifier,
            let url = message.frameInfo.request.url, isTrustedOrigin(url),
            let raw = message.body as? String else { return }
      if message.name == NativePageControls.channel {
        if raw == "back-on" || raw == "back-off" {
          pageControls?.canGoBack = raw == "back-on"
        } else {
          pageControls?.display(raw, in: model)
        }
      } else if message.name == NativePageControls.catalogChannel, !session.pageIsRemote {
        pageControls?.receiveCatalog(raw)
      } else if message.name == NativePageControls.pluginPagesChannel {
        if raw == "catalog-changed" {
          let sibling = session === model.plugins ? model.home : model.plugins
          if sibling.pageDataStoreIdentifier == instance { sibling.refreshPluginPages() }
        } else if session.pageIsRemote {
          pageControls?.updatePluginPages(raw)
        }
      } else if message.name == NativePageTheme.channel, let theme = NativePageTheme(rawValue: raw) {
        session.applyPageTheme(theme)
      }
    }

    let firstFrame: NativeFirstFrame = NativeFirstFrame()
    private var navigations = NativeNavigationGate<WKNavigation>()
    private var responseFailure: NativePageFailure?
    private weak var model: NativeHostModel?
    private weak var webView: WKWebView?
    private var lastRequestedURL: URL?
    private var lastReloadRevision = -1
    private var canRefresh = false
    private var pendingOpenPanel: (([URL]?) -> Void)?
    private var activeDownloadURLs: Set<URL> = []

    private weak var pageControls: NativePageControls?
    private let instance: UUID?

    private weak var session: NativePageSession?
    private var bottom: Int = 0
    private var appliedBottom: Int?

    init(model: NativeHostModel, session: NativePageSession) {
      self.model = model
      self.session = session
      self.pageControls = session.controls
      instance = session.pageDataStoreIdentifier
      super.init()
      session.controls.session = session
    }

    func attach(_ webView: WKWebView) {
      self.webView = webView
      firstFrame.attach(webView)
      NotificationCenter.default.addObserver(self, selector: #selector(restoreViewport), name: UIResponder.keyboardDidHideNotification, object: nil)
    }

    @objc private func restoreViewport() {
      guard canPresent, canRefresh, let webView else { return }
      Task { @MainActor [weak self, weak webView] in
        await Task.yield()
        guard let self, let webView, self.canPresent, self.canRefresh, self.webView === webView else { return }
        webView.superview?.layoutIfNeeded()
        webView.setNeedsLayout()
        webView.layoutIfNeeded()
        self.appliedBottom = nil
        self.applyBottom(CGFloat(self.bottom))
        webView.magpieScript(NativePageControls.restoreViewportScript) { [weak webView] result in
          guard case .success(let value) = result, value as? Bool == true, let scroll = webView?.scrollView,
                !scroll.isDragging, !scroll.isDecelerating, !scroll.isZooming, abs(scroll.zoomScale - 1) < 0.01 else { return }
          let origin: CGPoint = CGPoint(x: -scroll.adjustedContentInset.left, y: -scroll.adjustedContentInset.top)
          if abs(scroll.contentOffset.y - origin.y) > 1 { scroll.setContentOffset(origin, animated: false) }
        }
      }
    }

    func applyBottom(_ height: CGFloat) {
      bottom = max(0, Int(height.rounded(.up)))
      guard canRefresh, appliedBottom != bottom, let webView else { return }
      appliedBottom = bottom
      webView.magpieScript("document.documentElement.style.setProperty('--magpie-tab-inset', inset)", arguments: ["inset": "\(bottom)px"]) { _ in }
    }

    func update(url: URL?, reloadRevision: Int) {
      guard let webView, let url, let session,
            instance == session.pageDataStoreIdentifier, !session.hasPageFailure,
            lastRequestedURL != url || lastReloadRevision != reloadRevision,
            session.owns(webView) else { return }
      let refreshing = lastRequestedURL == url && canRefresh
      lastRequestedURL = url
      lastReloadRevision = reloadRevision
      responseFailure = nil
      if refreshing, let current = webView.url, isTrustedOrigin(current),
         NativeUsageEndpoint(current) == NativeUsageEndpoint(url), let navigation = webView.reload() {
        navigations.request(navigation)
        return
      }
      let load = webView.load(URLRequest(url: url, cachePolicy: .useProtocolCachePolicy, timeoutInterval: 45))
      navigations.request(load)
      if load == nil {
        Task { @MainActor [weak self] in
          guard let self, self.isActive, self.lastReloadRevision == reloadRevision else { return }
          self.session?.fail(.stalled)
        }
      }
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
      guard isActive, self.webView === webView, let session else { return }
      navigations.request(nil)
      canRefresh = false
      firstFrame.protect()
      session.recoverTerminatedPage()
    }

    func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
      guard isActive, self.webView === webView, navigations.start(navigation) else { return }
      responseFailure = nil
      canRefresh = false
      firstFrame.beginNavigation()
      session?.pageDidStart()
    }

    private var canPresent: Bool {
      isActive && session?.canPresent == true && webView?.window != nil
    }

    private var isActive: Bool {
      guard let webView, let session else { return false }
      return !session.hasPageFailure && pageControls?.webView === webView && instance == session.pageDataStoreIdentifier
        && lastRequestedURL == session.pageURL && lastReloadRevision == session.pageReloadRevision
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
      guard isActive, self.webView === webView, navigations.complete(navigation) else { return }
      if let responseFailure {
        session?.fail(responseFailure)
        return
      }
      canRefresh = true
      appliedBottom = nil
      applyBottom(CGFloat(bottom))
      firstFrame.revealWhenPainted()
      session?.pageDidFinish()
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
      guard isActive, self.webView === webView, navigations.complete(navigation) else { return }
      session?.pageDidFail(error)
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
      guard isActive, self.webView === webView, navigations.complete(navigation) else { return }
      session?.pageDidFail(error, provisional: true)
      if session?.documentID != nil {
        canRefresh = true
        firstFrame.revealWhenPainted()
      }
    }

    func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction, decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
      guard let url = navigationAction.request.url else {
        decisionHandler(.cancel)
        return
      }
      if url.scheme?.lowercased() == "magpie" {
        if canPresent { model?.handleIncomingURL(url) }
        decisionHandler(.cancel)
        return
      }
      if isTrustedOrigin(url) {
        decisionHandler(.allow)
        return
      }
      if navigationAction.targetFrame?.isMainFrame == false {
        if url.scheme?.lowercased() == "https" {
          decisionHandler(.allow)
        } else {
          decisionHandler(.cancel)
        }
        return
      }
      if canPresent { model?.requestExternalURL(url, fromLocal: session?.pageIsRemote == false) }
      decisionHandler(.cancel)
    }

    func webView(_ webView: WKWebView, decidePolicyFor navigationResponse: WKNavigationResponse, decisionHandler: @escaping (WKNavigationResponsePolicy) -> Void) {
      if navigationResponse.canShowMIMEType {
        if isActive, self.webView === webView, navigationResponse.isForMainFrame,
           let response = navigationResponse.response as? HTTPURLResponse,
           let url = response.url, isTrustedOrigin(url), let target = session?.pageURL, target.path == url.path {
          let localRoot = instance == nil && model?.localURL.map { NativeLocalWeb.matches(base: $0, target: url) } == true
          responseFailure = NativePageFailure.response(status: response.statusCode, localRoot: localRoot)
        }
        decisionHandler(.allow)
      } else if #available(iOS 14.5, *) {
        decisionHandler(.download)
      } else {
        decisionHandler(.cancel)
      }
    }

    func webView(_ webView: WKWebView, navigationAction: WKNavigationAction, didBecome download: WKDownload) {
      download.delegate = self
    }

    func webView(_ webView: WKWebView, navigationResponse: WKNavigationResponse, didBecome download: WKDownload) {
      download.delegate = self
    }

    func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration, for navigationAction: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
      if let url = navigationAction.request.url {
        if url.scheme?.lowercased() == "magpie" {
          if canPresent { model?.handleIncomingURL(url) }
        } else {
          if canPresent { model?.requestExternalURL(url, fromLocal: session?.pageIsRemote == false) }
        }
      }
      return nil
    }

    func webView(_ webView: WKWebView, runJavaScriptAlertPanelWithMessage message: String, initiatedByFrame frame: WKFrameInfo, completionHandler: @escaping () -> Void) {
      presentMessage(title: "Magpie 页面", message: Self.safeScriptMessage(message), buttons: [("知道了", .default)], completion: { _ in completionHandler() })
    }

    func webView(_ webView: WKWebView, runJavaScriptConfirmPanelWithMessage message: String, initiatedByFrame frame: WKFrameInfo, completionHandler: @escaping (Bool) -> Void) {
      presentMessage(title: "确认", message: Self.safeScriptMessage(message), buttons: [("取消", .cancel), ("知道了", .default)], completion: { index in completionHandler(index == 1) })
    }

    func webView(_ webView: WKWebView, runJavaScriptTextInputPanelWithPrompt prompt: String, defaultText: String?, initiatedByFrame frame: WKFrameInfo, completionHandler: @escaping (String?) -> Void) {
      guard canPresent else { completionHandler(nil); return }
      let alert = UIAlertController(title: "Magpie 页面", message: Self.safeScriptMessage(prompt), preferredStyle: .alert)
      alert.addTextField { field in
        field.text = defaultText
        field.clearButtonMode = .whileEditing
      }
      alert.addAction(UIAlertAction(title: "取消", style: .cancel) { _ in completionHandler(nil) })
      alert.addAction(UIAlertAction(title: "知道了", style: .default) { _ in completionHandler(alert.textFields?.first?.text) })
      topViewController()?.present(alert, animated: true)
    }

    @available(iOS 15.0, *)
    func webView(_ webView: WKWebView, requestMediaCapturePermissionFor origin: WKSecurityOrigin, initiatedByFrame frame: WKFrameInfo, type: WKMediaCaptureType, decisionHandler: @escaping (WKPermissionDecision) -> Void) {
      guard canPresent, isTrustedOrigin(origin) else { decisionHandler(.deny); return }
      let host: String = origin.host.isEmpty ? "此页面" : origin.host
      let title: String
      switch type {
      case .camera:
        title = "允许“\(host)”使用相机？"
      case .microphone:
        title = "允许“\(host)”使用麦克风？"
      case .cameraAndMicrophone:
        title = "允许“\(host)”使用相机和麦克风？"
      @unknown default:
        decisionHandler(.deny)
        return
      }
      let alert = UIAlertController(title: title, message: "只有在你确认且 iOS 授权后才会处理此请求。", preferredStyle: .alert)
      alert.addAction(UIAlertAction(title: "拒绝", style: .cancel) { _ in decisionHandler(.deny) })
      alert.addAction(UIAlertAction(title: "允许", style: .default) { _ in
        self.requestCapturePermission(type: type) { granted in
          decisionHandler(granted ? .grant : .deny)
        }
      })
      topViewController()?.present(alert, animated: true)
    }

    @available(iOS 18.4, *)
    func webView(_ webView: WKWebView, runOpenPanelWith parameters: WKOpenPanelParameters, initiatedByFrame frame: WKFrameInfo, completionHandler: @escaping ([URL]?) -> Void) {
      guard canPresent, isTrustedOrigin(frame.securityOrigin) else {
        completionHandler(nil)
        return
      }
      pendingOpenPanel = completionHandler
      let picker = UIDocumentPickerViewController(forOpeningContentTypes: [.item], asCopy: true)
      picker.allowsMultipleSelection = parameters.allowsMultipleSelection
      picker.delegate = self
      topViewController()?.present(picker, animated: true)
    }

    func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
      let completion = pendingOpenPanel
      pendingOpenPanel = nil
      completion?(urls)
      if let url = urls.first {
        model?.selectDocument(.success([url]))
      }
    }

    func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) {
      let completion = pendingOpenPanel
      pendingOpenPanel = nil
      completion?(nil)
    }

    func download(_ download: WKDownload, decideDestinationUsing response: URLResponse, suggestedFilename: String, completionHandler: @escaping (URL?) -> Void) {
      let safeName = Self.safeFilename(suggestedFilename)
      let downloads = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent("MagpieDownloads", isDirectory: true)
      do {
        try FileManager.default.createDirectory(at: downloads, withIntermediateDirectories: true)
        var destination = downloads.appendingPathComponent(safeName, isDirectory: false)
        if FileManager.default.fileExists(atPath: destination.path) {
          destination = downloads.appendingPathComponent(UUID().uuidString + "-" + safeName, isDirectory: false)
        }
        activeDownloadURLs.insert(destination)
        completionHandler(destination)
      } catch {
        completionHandler(nil)
        model?.setNotice("无法准备下载位置。")
      }
    }

    func downloadDidFinish(_ download: WKDownload) {
      guard let destination = activeDownloadURLs.first(where: { FileManager.default.fileExists(atPath: $0.path) }) else {
        model?.setNotice("下载已完成，但找不到文件。")
        return
      }
      activeDownloadURLs.remove(destination)
      model?.shareDownloadedFile(destination)
    }

    func download(_ download: WKDownload, didFailWithError error: Error, resumeData: Data?) {
      model?.setNotice("下载失败，未分享文件。")
    }

    private func isTrustedOrigin(_ url: URL) -> Bool {
      guard let current = session?.pageURL,
            let lhs = URLComponents(url: current, resolvingAgainstBaseURL: false),
            let rhs = URLComponents(url: url, resolvingAgainstBaseURL: false) else {
        return false
      }
      return lhs.scheme?.lowercased() == rhs.scheme?.lowercased()
        && lhs.host?.lowercased() == rhs.host?.lowercased()
        && effectivePort(lhs) == effectivePort(rhs)
    }

    private func isTrustedOrigin(_ origin: WKSecurityOrigin) -> Bool {
      guard let current = session?.pageURL else { return false }
      let currentPort = current.port ?? (current.scheme?.lowercased() == "https" ? 443 : 80)
      return origin.host.lowercased() == current.host?.lowercased() && origin.port == currentPort
    }

    private func effectivePort(_ components: URLComponents) -> Int? {
      if let port = components.port { return port }
      return components.scheme?.lowercased() == "https" ? 443 : 80
    }

    private func presentMessage(title: String, message: String, buttons: [(String, UIAlertAction.Style)], completion: @escaping (Int) -> Void) {
      guard canPresent else { completion(0); return }
      let alert = UIAlertController(title: title, message: message, preferredStyle: .alert)
      for (index, item) in buttons.enumerated() {
        alert.addAction(UIAlertAction(title: item.0, style: item.1) { _ in completion(index) })
      }
      topViewController()?.present(alert, animated: true)
    }

    private func requestCapturePermission(type: WKMediaCaptureType, completion: @escaping (Bool) -> Void) {
      let types: [AVMediaType]
      switch type {
      case .camera:
        types = [.video]
      case .microphone:
        types = [.audio]
      case .cameraAndMicrophone:
        types = [.video, .audio]
      @unknown default:
        completion(false)
        return
      }
      requestCapturePermission(types: types, index: 0, granted: true, completion: completion)
    }

    private func requestCapturePermission(types: [AVMediaType], index: Int, granted: Bool, completion: @escaping (Bool) -> Void) {
      guard index < types.count else {
        completion(granted)
        return
      }
      let type = types[index]
      switch AVCaptureDevice.authorizationStatus(for: type) {
      case .authorized:
        requestCapturePermission(types: types, index: index + 1, granted: granted, completion: completion)
      case .notDetermined:
        AVCaptureDevice.requestAccess(for: type) { allowed in
          Task { @MainActor in
            self.requestCapturePermission(types: types, index: index + 1, granted: granted && allowed, completion: completion)
          }
        }
      case .denied, .restricted:
        completion(false)
      @unknown default:
        completion(false)
      }
    }

    private func topViewController() -> UIViewController? {
      let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
      let root = scenes.flatMap(\.windows).first(where: \.isKeyWindow)?.rootViewController
      var current = root
      while let presented = current?.presentedViewController {
        current = presented
      }
      return current
    }

    private static func safeScriptMessage(_ value: String) -> String {
      let clipped = String(value.prefix(1000))
      guard let expression = try? NSRegularExpression(pattern: "(?i)([?&]k=)[^&#\\s]+") else { return clipped }
      let range = NSRange(clipped.startIndex..<clipped.endIndex, in: clipped)
      return expression.stringByReplacingMatches(in: clipped, range: range, withTemplate: "$1[redacted]")
    }

    private static func safeFilename(_ value: String) -> String {
      let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-_. "))
      let cleaned = String(value.unicodeScalars.map { allowed.contains($0) ? Character($0) : "_" })
        .trimmingCharacters(in: CharacterSet(charactersIn: ". "))
      return cleaned.isEmpty ? "magpie-download" : String(cleaned.prefix(120))
    }
  }
}
