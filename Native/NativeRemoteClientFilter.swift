import Foundation

enum NativeRemoteClientFilter: String, CaseIterable {
  case all = "全部客户端", agents = "远程 Agent", readOnly = "只读客户端", reported = "已关联报告"

  func includes(_ client: NativeRemoteAgentRecord) -> Bool {
    switch self {
    case .all: return true
    case .agents: return client.typeKnown && !client.readOnly
    case .readOnly: return client.typeKnown && client.readOnly
    case .reported: return client.reportsDevice
    }
  }
}

enum NativeRemoteClientOrder: String, CaseIterable {
  case original = "原顺序", calls = "调用次数最多", recent = "最近调用"
}

extension NativeRemoteAgentRecord {
  var clientTypeLabel: String {
    guard typeKnown else { return "类型未知" }
    return readOnly ? NativeRemoteClientFilter.readOnly.rawValue : NativeRemoteClientFilter.agents.rawValue
  }

  static func matching(_ records: [Self], query: String, filter: NativeRemoteClientFilter,
                       order: NativeRemoteClientOrder) -> [Self] {
    let text = query.trimmingCharacters(in: .whitespacesAndNewlines)
    let visible = records.filter { item in
      guard filter.includes(item) else { return false }
      return text.isEmpty || [item.name, item.agent, item.device, item.keyName, item.model, item.provider]
        .contains { $0.localizedCaseInsensitiveContains(text) }
    }
    // Swift's stable sort preserves the server order of ties, including unknown dates.
    switch order {
    case .original: return visible
    case .calls: return visible.sorted { $0.calls > $1.calls }
    case .recent:
      return visible.sorted { first, second in
        guard let a = first.last else { return false }
        guard let b = second.last else { return true }
        return a > b
      }
    }
  }
}

/// Parse the bounded projection once per response, never once per search keystroke.
struct NativeRemoteClientSnapshot {
  let clients: [NativeRemoteAgentRecord]
  let devices: [NativeReportedDevice]
  let callersUnavailable: Bool
  let devicesUnavailable: Bool
  let callersIncomplete: Bool
  let devicesIncomplete: Bool

  init(projection: Any) {
    let root = projection as? [String: Any]
    let callers = root?["agents"] as? [[String: Any]]
    let reports = root?["devices"] as? [[String: Any]]
    callersUnavailable = callers == nil || root?["callersUnavailable"] as? Bool != false
    devicesUnavailable = reports == nil || root?["devicesUnavailable"] as? Bool != false
    callersIncomplete = !callersUnavailable && root?["unknown"] as? Bool == true
    devicesIncomplete = !devicesUnavailable && root?["devicesUnknown"] as? Bool == true
    clients = callersUnavailable ? [] : (callers ?? []).enumerated().compactMap {
      NativeRemoteAgentRecord(object: $0.element, index: $0.offset)
    }
    devices = devicesUnavailable ? [] : (reports ?? []).enumerated().compactMap {
      NativeReportedDevice(object: $0.element, index: $0.offset)
    }
  }

  func matchingDevices(query: String) -> [NativeReportedDevice] {
    let text = query.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !text.isEmpty else { return devices }
    func matches(_ value: String) -> Bool { value.localizedCaseInsensitiveContains(text) }
    return devices.filter { item in
      matches(item.name) || matches(item.os) || matches(item.version) || item.agents.contains {
        matches($0.name) || matches($0.model) || matches($0.effort)
      }
    }
  }
}
