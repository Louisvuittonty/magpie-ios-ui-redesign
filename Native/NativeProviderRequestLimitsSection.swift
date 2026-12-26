import SwiftUI

struct NativeProviderRequestLimitsSection: View {
  let limits: NativeProviderRequestLimits
  private let prefix = "magpie.native.providers.limits."

  var body: some View {
    Section {
      DisclosureGroup {
        reading("requests", "每个成员的并发上限", limits.requests?.description)
        reading("accounts", "同时使用的成员上限", limits.accounts?.description)
        reading("rpm", "每分钟请求数", bound(limits.perMinute))
        if let rate = limits.perMinute, rate > 0 {
          reading("rateWait", "限速最长等待", bound(limits.rateWait, unit: " 秒"))
        }
        reading("sessions", "活跃会话上限", bound(limits.sessions))
        switch limits.queue {
        case .disabled:
          reading("queue", "并发已满时", "不排队")
        case let .enabled(size, wait):
          reading("size", "排队容量", bound(size))
          reading("wait", "排队最长等待", bound(wait, unit: " 秒"))
        case .unknown:
          reading("queue", "排队策略", nil)
        }
        reading("firstToken", "流式首内容等待", limits.firstToken.map { $0 == 0 ? "供应商未设置" : "\($0) 秒" })
        if let load = limits.unassigned {
          reading("unassigned", "未指定成员的请求", load.description)
        }
        VStack(alignment: .leading, spacing: 5) {
          Text("每个账户或 Key 算一个成员，分别计算并发、速率（含重试）、会话和排队限制。成员单独设置的并发上限优先。")
          if let accounts = limits.accounts, accounts.count > 0 {
            Text("优先使用列表靠前的可用成员，其余成员备用。")
          }
          if let sessions = limits.sessions, sessions > 0 {
            Text("会话空闲 30 分钟后不再占用名额。达到上限时，已有会话仍可继续。")
          }
          if limits.queue == .disabled {
            Text("不排队只针对并发名额。名额用尽时会尝试其他成员，没有可用成员时拒绝请求。")
          }
          if limits.firstToken == 0 {
            Text("供应商未设置流式首内容等待时，路由组请求按组策略处理。")
          }
          Text("以上是上次加载的快照。成员占用情况见账户池详情，请在原版页面修改限制。")
        }
        .font(.footnote).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
      } label: {
        Label("请求限制", systemImage: "speedometer")
      }
      if limits.incomplete {
        Label("部分请求限制无法读取，请刷新供应商列表核对。", systemImage: "exclamationmark.triangle")
          .font(.footnote).foregroundStyle(.orange).accessibilityIdentifier(prefix + "incomplete")
      }
    }
  }

  private func bound(_ n: Int?, unit: String = "") -> String? {
    n.map { $0 == 0 ? "不限" : String($0) + unit }
  }

  private func reading(_ key: String, _ title: String, _ value: String?) -> some View {
    LabeledContent {
      Text(value ?? "未提供").font(.subheadline.monospacedDigit()).fixedSize(horizontal: false, vertical: true)
    } label: {
      Text(title).fixedSize(horizontal: false, vertical: true)
    }
    .accessibilityElement(children: .ignore)
    .accessibilityLabel(title)
    .accessibilityValue(value ?? "未提供")
    .accessibilityIdentifier(prefix + key)
  }
}

#if DEBUG && targetEnvironment(simulator)
extension NativeProviderRequestLimitsSection {
  static var testFixture: some View {
    typealias Row = NativeProviderPoolDetails.Row
    let logins: [Row] = [["user": "Example", "active": true, "on": true]]
    let keys: [Row] = [["id": "first", "active": true, "on": true], ["id": "next", "weight": 3, "active": false, "on": true]]
    let row: Row = ["id": "fixture", "account": ["logins": logins], "keyList": keys, "routing": "weight",
                    "maxConcurrency": NSNull(), "pluginConcurrency": 3, "maxAccounts": 0, "pluginAccounts": 2,
                    "maxRPM": 60, "maxSessions": 4, "queueLimit": 8, "queueWait": 30, "firstToken": 9,
                    "accountConcurrency": ["first": 0, "next": 1]]
    let lanes: Row = ["fixture@example": ["busy": 3, "waiting": 2], "fixture#first": ["busy": 4, "waiting": 0]]
    return Form {
      NavigationLink("账户池详情") { NativeProviderPoolView(pool: .init(row, lanes: lanes)) }
        .accessibilityIdentifier("magpie.test.provider-limits.pool")
      if let limits = NativeProviderRequestLimits(row) { Self(limits: limits) }
    }
  }
}
#endif
