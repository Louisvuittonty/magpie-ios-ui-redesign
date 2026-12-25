import Foundation

// Match only the displayed name/description and projected state. No schema, config,
// diagnostics, plugin IDs or search provider names participate in text matching.
enum NativeBuiltinPluginFilter: String, CaseIterable {
  case all = "全部内置插件"
  case running = "已启用"
  case inactive = "未运行"
  case inUse = "正在使用"
  case settings = "有设置项"
  case accessible = "可打开设置"
  case attention = "需处理"

  func includes(_ plugin: NativeBuiltinPlugin) -> Bool {
    switch self {
    case .all: return true
    case .running: return plugin.isOn
    case .inactive: return !plugin.isOn
    case .inUse: return plugin.inUse > 0
    case .settings: return plugin.hasSettings
    case .accessible: return plugin.canOpenSettings
    case .attention: return plugin.needsAttention
    }
  }
}

extension NativeBuiltinPlugin {
  enum Runtime: String {
    case active, pending, failed, off, disposed
  }

  enum Source: String {
    case defaults = "default", preset, user, inUse = "in use"

    var label: String {
      switch self {
      case .defaults: return "默认配置"
      case .preset: return "来自预设"
      case .user: return "用户选择"
      case .inUse: return "使用中覆盖"
      }
    }
  }

  var canOpenSettings: Bool { hasSettings && isOn && !broken }
  var needsAttention: Bool { broken || runtime == .pending || runtime == .failed }

  var statusTitle: String {
    if isOn { return "已启用" }
    switch runtime {
    case .pending: return "等待依赖"
    case .failed: return "启动失败"
    case .off, .disposed: return "已停用"
    default: return "未运行"
    }
  }

  static func matching(_ plugins: [Self], query: String, filter: NativeBuiltinPluginFilter) -> [Self] {
    let text = query.trimmingCharacters(in: .whitespacesAndNewlines)
    return plugins.filter { item in
      filter.includes(item) && (text.isEmpty || item.name.localizedCaseInsensitiveContains(text) ||
        item.subtitle.localizedCaseInsensitiveContains(text))
    }
  }
}
