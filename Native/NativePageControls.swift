import SwiftUI
import WebKit

enum NativePageCommand: String, CaseIterable, Hashable {
  case refresh = "sync"
  case search = "find"
  case settings = "prefs"
  case back = "navBack"
  case agents, sessions, library, artifacts, providers, routing, groups, gateway, usage, masking, plugins

  var isPage: Bool {
    switch self {
    case .refresh, .search, .settings, .back: return false
    default: return true
    }
  }

  var title: String {
    switch self {
    case .refresh: return "刷新当前页数据"
    case .search: return "查找设置"
    case .settings: return "网页设置"
    case .back: return "返回上一页"
    case .agents: return "智能体"
    case .sessions: return "会话"
    case .library: return "资源库"
    case .artifacts: return "制品"
    case .providers: return "供应商"
    case .routing: return "路由"
    case .groups: return "路由组"
    case .gateway: return "网关"
    case .usage: return "用量"
    case .masking: return "脱敏"
    case .plugins: return "插件"
    }
  }

  static func pages(isRemote: Bool) -> [Self] {
    allCases.filter { $0.isPage && (isRemote || $0 != .agents) }
  }

  static func displayedPage(_ name: String, isRemote: Bool) -> Self? {
    if name == "settings" { return .settings }
    guard let command = Self(rawValue: name), command.isPage,
          isRemote || command != .agents else { return nil }
    return command
  }

  var selector: String {
    isPage ? "#nav button[data-view=\"\(rawValue)\"]" : "#\(rawValue)"
  }
}

struct NativePluginPage: Decodable, Hashable, Identifiable {
  let key: String
  let title: String

  var id: String { key }
  var isGPTFree: Bool { key == "plugin-magpie-gptfree" || key.hasPrefix("plugin-magpie-gptfree-") }
}

@MainActor
final class NativePageControls: ObservableObject {
  weak var session: NativePageSession?
  @Published var canGoBack: Bool = false
  @Published private(set) var pluginPages: [NativePluginPage] = []

  enum CatalogStatus { case ready, incomplete, unavailable }
  @Published private(set) var catalogStatus: CatalogStatus = .ready
  private struct Catalog: Decodable {
    let items: [NativePluginPage]
    let incomplete: Bool
  }

  func receiveCatalog(_ value: String) {
    guard value.utf8.count <= 2_097_152,
          let result = try? JSONDecoder().decode(Catalog.self, from: Data(value.utf8)) else {
      if catalogStatus != .unavailable {
        catalogStatus = .unavailable
        session?.usageBridge.invalidate()
      }
      return
    }
    let checked: [NativePluginPage] = Self.validated(result.items)
    if let activePlugin, !checked.contains(where: { $0.key == activePlugin.key }) {
      session?.usageBridge.invalidate(revoke: true)
    }
    let status: CatalogStatus = result.incomplete || checked.count != result.items.count ? .incomplete : .ready
    if catalogStatus != status { catalogStatus = status }
    if pluginPages != checked { pluginPages = checked }
  }

  func updatePluginPages(_ value: String) {
    guard let data = value.data(using: .utf8),
          let pages = try? JSONDecoder().decode([NativePluginPage].self, from: data) else { return }
    let checked = Self.validated(pages)
    if checked != pluginPages { pluginPages = checked }
  }

  private static func validated(_ pages: [NativePluginPage]) -> [NativePluginPage] {
    var seen: Set<String> = []
    return pages.filter { page in
      let valid: Bool = page.key.hasPrefix("plugin-") && page.key.count > 7 && page.key.utf8.count <= 240
        && page.key.utf8.allSatisfy { ($0 >= 48 && $0 <= 57) || ($0 >= 65 && $0 <= 90) || ($0 >= 97 && $0 <= 122) || $0 == 45 || $0 == 95 }
        && !page.title.isEmpty && page.title.count <= 120 && !seen.contains(page.key)
      if valid { seen.insert(page.key) }
      return valid
    }
  }

  func containsPluginPage(_ key: String) -> Bool {
    catalogStatus != .unavailable && pluginPages.contains { $0.key == key }
  }

  func openPluginPage(_ key: String, model: NativeHostModel) {
    guard containsPluginPage(key), let session, session.canPresent, !session.pageIsLoading,
          let webView, !webView.isLoading, let page = webView.url, let target = session.pageURL,
          page.scheme == target.scheme, page.host == target.host, page.port == target.port else {
      model.setNotice("页面尚未就绪，请稍后再试。")
      return
    }
    let document = session.documentID
    let recover: () -> Void = { [weak self, weak webView, weak session] in
      guard let self, let webView, let session, self.webView === webView,
            session.documentID == document, session.pageURL == target else { return }
      session.refreshPluginPages(manual: true)
    }
    if session.pageIsRemote {
      webView.magpieScript(Self.pluginClickScript, arguments: ["key":key]) { result in
        if case .success(let value) = result, value as? Bool == true { return }
        recover()
      }
    } else {
      MagpieRefreshCatalog(webView, "return await window.magpieOpenPage(key)", ["key":key]) { value, error in
        if error != nil || value as? Bool != true { recover() }
      }
    }
  }

  static let pluginClickScript: String = """
  const button = [...document.querySelectorAll('#nav button[data-plugin-page]')].find(b => b.dataset.view === key)
  if (!button || button.disabled) return false
  button.click()
  return true
  """

  static let restoreViewportScript: String = """
  if (!document.body?.matches('body.web.window')) return false
  const view = document.querySelector('main.view:not([hidden])')
  if (!view || !['view-plugins','view-providers'].includes(view.id)) return false
  if (window.visualViewport && Math.abs(visualViewport.scale - 1) > 0.01) return false
  const root = document.scrollingElement
  if (root && root.scrollTop) root.scrollTop = 0
  window.dispatchEvent(new Event('resize'))
  return true
  """

  func reset() {
    current = nil
    activeKey = nil
    instance = nil
    pluginPages = []
    catalogStatus = .ready
    canGoBack = false
  }
  weak var webView: WKWebView?
  @Published private(set) var current: NativePageCommand?
  @Published private var activeKey: String?
  var activePlugin: NativePluginPage? {
    guard let activeKey, session?.pageDataStoreIdentifier == instance else { return nil }
    return pluginPages.first { $0.key == activeKey }
  }
  private var instance: UUID?

  func selection(for model: NativeHostModel) -> NativePageCommand? {
    guard let session, session.pageURL != nil, session.pageDataStoreIdentifier == instance else { return nil }
    return current
  }

  func display(_ name: String, in model: NativeHostModel) {
    guard let session else { return }
    let page = NativePageCommand.displayedPage(name, isRemote: session.pageIsRemote)
    let dynamic = name.hasPrefix("plugin-") && name.utf8.count <= 240 ? name : nil
    guard current != page || activeKey != dynamic || instance != session.pageDataStoreIdentifier else { return }
    activeKey = dynamic
    instance = session.pageDataStoreIdentifier
    current = page
  }

  static let channel = "magpieDisplayedPage"
  static let pluginPagesChannel = "magpiePluginPages"
  static let catalogChannel = "magpieCatalog"
  static let navigationScript: String = navigation(remote: true)
  static let localNavigationScript: String = navigation(remote: false)
  private static func navigation(remote: Bool) -> String {
    """
  (() => {
    if (!document.body?.matches('body.web.window')) return
    const pages = new Set([\(NativePageCommand.pages(isRemote: true).map { "'\($0.rawValue)'" }.joined(separator: ",")), 'settings'])
    let previous
    const report = () => {
      const main = document.querySelector('body > main.view[id^="view-"]:not([hidden])')
      const key = main?.id.slice(5)
      const page = key === 'gallery' ? 'groups' : pages.has(key) || (main?.classList.contains('plugin-page') && key?.startsWith('plugin-')) ? key : 'other'
      if (page === previous) return
      previous = page
      window.webkit.messageHandlers.\(channel).postMessage(page)
    }
    const back = document.getElementById('navBack')
    const reportBack = () => window.webkit.messageHandlers.\(channel).postMessage(back && !back.hidden && !back.disabled ? 'back-on' : 'back-off')
    if (back) new MutationObserver(reportBack).observe(back, {attributeFilter: ['hidden','disabled']})
    reportBack()
    const watch = main => observer.observe(main, {attributeFilter: ['hidden']})
    const observer = new MutationObserver(records => {
      let changed = false
      for (const record of records) {
        if (record.type === 'attributes') {
          changed = true
          continue
        }
        for (const node of record.addedNodes) {
          if (!node.matches?.('main.view')) continue
          watch(node)
          if (!node.hidden) changed = true
        }
        for (const node of record.removedNodes) {
          if (node.matches?.('main.view') && !node.hidden) changed = true
        }
      }
      if (changed) report()
    })
    observer.observe(document.body, {childList: true})
    document.querySelectorAll('body > main.view').forEach(watch)
    window.addEventListener('pageshow', event => {
      if (!event.persisted) return
      previous = undefined
      report()
    })
    report()
    window.addEventListener('magpie-plugin-change', () => window.webkit.messageHandlers.\(pluginPagesChannel).postMessage('catalog-changed'))
    const nav = \(remote ? "document.querySelector('#nav')" : "null")
    if (nav) {
      let sent
      const reportPages = () => {
        const pluginPages = [...nav.querySelectorAll('button[data-plugin-page]')].map(button => ({
          key: button.dataset.view || '',
          title: Array.from(button.querySelector('span')?.textContent?.trim() || button.textContent?.trim() || button.dataset.view || '').slice(0,120).join('')
        }))
        const value = JSON.stringify(pluginPages)
        if (value === sent) return
        sent = value
        window.webkit.messageHandlers.\(pluginPagesChannel).postMessage(value)
      }
      const pagesObserver = new MutationObserver(reportPages)
      pagesObserver.observe(nav, {childList:true, subtree:true, characterData:true, attributes:true, attributeFilter:['data-view','data-plugin-page']})
      window.addEventListener('pageshow', () => { sent = undefined; reportPages() })
      window.addEventListener('magpie-plugin-index', () => { sent = undefined; reportPages() })
      reportPages()
    }
  })()
  """
  }

  static let shellScript: String = """
  (() => {
    const install = () => {
      const root = document.documentElement
      if (!root || document.getElementById('magpie-ios-native-shell')) return
      const style = document.createElement('style')
      style.id = 'magpie-ios-native-shell'
      style.textContent = `
        html:has(> body.web.window) { overflow-x: clip; }
        body.web.window {
          --tabbar: calc(var(--magpie-tab-inset, 0px) / var(--wz, 1)) !important;
          --side-w: 0px !important;
          padding: 0 !important;
          overflow-x: hidden;
        }
        body.web.window #modal { padding-bottom: max(8px, calc(var(--tabbar) + 8px)) !important; }
        body.web.window #modal .msheet { box-sizing: border-box; padding-bottom: max(var(--msheet-pad), calc(var(--tabbar) + 10px)) !important; }
        body.web.window #modal .msheet > .mnames { min-height: 0; overflow-y: auto; scroll-padding-block: 54px 16px; }
        body.web.window #view-plugins { overflow-anchor: none; }
        body.web.window #view-plugins .pm-manual {
          position: relative !important; inset: auto !important; transform: none !important; translate: none !important; flex-shrink: 0; z-index: auto; margin: 0;
        }
        body.web.window > main.view {
          --page-end: 8px;
          padding-bottom: calc(var(--tabbar) + var(--page-end));
          scroll-padding-bottom: calc(var(--tabbar) + var(--page-end));
        }
        @media (max-width: 760px), (pointer: coarse) and (max-width: 1024px) {
          body.web.window > main.view { --page-end: 12px; }
        }
        body.web.window > main.view.plugin-page { --page-end: 0px; }
        body.web.window .lib-savebar { bottom: calc(var(--tabbar) + 8px); }
        body.web.window .lib-pickbar { bottom: calc(var(--tabbar) + 12px); }
        body.web.window :is(.view-foot,.led-hscroll) { bottom: var(--tabbar); }
        body.web.window > .view-ends { margin-bottom: var(--tabbar); }
        body.web.window > header.top,
        body.web.window > #side {
          display: none !important;
        }
        body.web.window > :is(#view-providers,#view-plugins) {
          min-width: 0; max-width: 100%; overflow-x: hidden; overscroll-behavior-x: none;
          scroll-padding-bottom: calc(var(--tabbar) + var(--page-end));
        }
        body.web.window > :is(#view-providers,#view-plugins) > * { min-width: 0; max-width: 100%; }
        body.web.window #view-providers :is(.pv-head,.pv-sel,.row.provider > .uses) { flex-wrap: wrap; max-width: 100%; }
        body.web.window #view-providers :is(.excluded,#fileError,#movable) { overflow-wrap: anywhere; }
        body.web.window #view-providers .pv-q { min-width: 0; flex: 0 1 220px; }
        body.web.window #view-providers :is(.add-tools,.provider-discovery .actions) { min-width: 0; max-width: 100%; }
        body.web.window #addSheet .grid { grid-template-columns: repeat(auto-fill, minmax(min(100%, 220px), 1fr)); }
        body.web.window #addSheet .grid:has(> .tile.two) { grid-template-columns: repeat(auto-fill, minmax(min(100%, 260px), 1fr)); }
        body.web.window #view-providers > #pvHead,
        body.web.window #view-providers > .after-list {
          position: relative; inset: auto; z-index: auto; margin: 0;
        }
        body.web.window #view-providers > #pvHead::before,
        body.web.window #view-providers > .after-list::before,
        body.web.window #view-plugins .pm-manual::before { content: none; }
        body.web.window #view-providers > .after-list { padding: 3px 4px; }
        body.web.window #view-providers:not(.loading) > .after-list.away { opacity: 1; visibility: visible; }
        body.web.window #addProvider { min-height: 44px; padding: 0 8px; }
        body.web.window #view-plugins { padding-top: 0; }
        body.web.window #view-plugins > .pm-head {
          position: sticky; inset: 0 auto auto; height: auto; flex-wrap: wrap;
          margin: 0; padding: 4px 0 7px; background: var(--ground); gap: 6px 10px;
        }
        body.web.window.side-nav #view-plugins .lib-tabs:not([hidden]) { display: inline-flex !important; }
        body.web.window #view-plugins > .pm-head::before { inset: 0; border-radius: 0; }
        body.web.window #view-plugins .pm-manual { padding: 6px; gap: 4px; }
        body.web.window #view-plugins .pm-grid { grid-template-columns: repeat(auto-fill, minmax(min(100%, 262px), 1fr)); }
        body.web.window #view-plugins :is(.pm-stats,.pm-hact) { flex-wrap: wrap; }
        body.web.window #view-plugins :is(.pm-find input,.pm-minput,.pm-reg-input) { font-size: 16px; }
        body.web.window #view-plugins :is(.pm-find,.pm-minput) { height: 38px; border-radius: 11px; }
        body.web.window #view-plugins :is(.pm-mrow button,.pm-mirror,.lib-tabs .opt,.pm-act) { min-height: 36px; }
        body.web.window #view-plugins :is(.pm-hero,.pm-rank,.pm-list,.pm-row,.pm-rec,.pm-bar) { min-width: 0; max-width: 100%; }
        body.web.window #view-plugins :is(.pm-md,.pm-meta,.pm-desc,.pm-fact .v,.pm-empty,.pm-foot,.pm-opts-err) { overflow-wrap: anywhere; min-width: 0; }
        body.web.window #view-plugins :is(.pm-md pre,.pm-table,.pm-bar .segs) { max-width: 100%; overflow-x: auto; }
        @media (max-width: 580px) {
          body.web.window #view-providers .pv-q { flex: 1 1 120px; }
          body.web.window #view-plugins .pm-find { flex: 1 1 100%; width: 100%; }
          body.web.window #view-plugins .pm-mlabel { position: absolute; width: 1px; height: 1px; overflow: hidden; clip-path: inset(50%); }
          body.web.window #view-plugins .pm-hero { padding: 12px; }
          body.web.window #view-plugins .pm-act::before { top: -4px; bottom: -4px; }
          body.web.window #view-plugins .pm-mrow { flex: 1 1 100%; gap: 6px; }
          body.web.window #view-plugins .pm-minput { font-family: inherit; }
          body.web.window #view-plugins .pm-minput::placeholder { font-size: 13px; }
        }
        @media (max-height: 440px) {
          body.web.window #view-plugins > .pm-head { position: relative; inset: auto; }
          body.web.window #view-plugins { scroll-padding: 6px 6px calc(var(--tabbar) + 6px); }
        }
      `
      root.appendChild(style)
      const mark = () => {
        const field = document.querySelector('body.web.window #view-plugins .pm-minput')
        if (field) {
          field.id = 'magpie-plugins-manual'
          field.setAttribute('aria-label', field.getAttribute('aria-label') || 'npm package or GitHub repository')
        }
        const form = document.querySelector('body.web.window #view-plugins .pm-manual')
        if (form) form.id = 'magpie-plugins-manual-form'
      }
      mark()
      new MutationObserver(mark).observe(document.body, {childList:true, subtree:true})
    }
    if (document.documentElement) install()
    else document.addEventListener('DOMContentLoaded', install, {once: true})
  })()
  """

  static let clickScript: String = """
  if (!document.body.matches('body.web.window')) return false
  let button = document.querySelector(selector)
  if (selector === '#navBack') {
    const back = [...document.querySelectorAll('main.view:not([hidden]) button[data-back]')]
      .find(node => !node.disabled && node.getClientRects().length)
    if (back) button = back
    if (button?.hidden) return false
  }
  if (!(button instanceof HTMLButtonElement) || button.disabled) return false
  button.click()
  return true
  """

  func perform(_ command: NativePageCommand, model: NativeHostModel) {
    guard let session, command != .agents || session.pageIsRemote else { return }
    guard let webView, let page = webView.url, let target = session.pageURL,
          !session.pageIsLoading, !webView.isLoading,
          page.scheme == target.scheme, page.host == target.host, page.port == target.port else {
      model.setNotice("请等页面加载完成再试。")
      return
    }
    webView.magpieScript(Self.clickScript, arguments: ["selector": command.selector]) { [weak self, weak model, weak webView] result in
      guard let model, let webView, self?.webView === webView, session.pageURL == target else { return }
      if case .success(let value) = result, (value as? Bool) == true { return }
      if command.isPage {
        session.openWebView(command.rawValue)
      } else {
        model.setNotice(command == .back ? "当前没有可返回的页面。" : "此实例暂不支持该操作。")
      }
    }
  }
}
