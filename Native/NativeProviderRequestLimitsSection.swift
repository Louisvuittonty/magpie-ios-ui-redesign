import SwiftUI

struct NativeProviderRequestLimitsSection: View {
  let limits: NativeProviderRequestLimits
  private let prefix = "magpie.native.providers.limits."

  var body: some View {
    Section {
      details
      if limits.incomplete {
        Label("部分请求限制无法读取，请刷新供应商列表核对。", systemImage: "exclamationmark.triangle")
          .font(.footnote).foregroundStyle(.orange).accessibilityIdentifier(prefix + "incomplete")
      }
    }
  }

  // Neither set of rows speaks for the other: older responses without the
  // image fields draw no image rows, and one with only those draws no other
  // limits, rather than an invented zero or an unlimited default.
  private var details: some View {
    DisclosureGroup {
      if limits.hasOtherLimits {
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
      }
      if let images = limits.images {
        reading("maxImages", "每次请求图片数（通用）", images.general.map { $0 == 0 ? "未设置" : "\($0) 张" } ?? "无法读取")
        reading("imageOverrides", "单独设置上限的模型", images.overrides.map { "\($0) 个" } ?? "无法读取")
        reading("imageSide", "内嵌图片长边目标", images.side.map { $0 == 0 ? "不缩图" : "\($0) px" } ?? "无法读取")
        VStack(alignment: .leading, spacing: 5) {
          Text("这里只显示供应商保存的配置，不是厂家的硬限制或实测值；网关还可能从厂商的拒绝里学到更低的上限，本页不猜测。")
          Text("图片数按整个请求计数，历史消息和工具结果都算在内。模型单独设置正值时优先于通用上限，超出的图不会保留。")
          Text("超出上限时先移除较早的图片，最新一条用户消息里的图不删；若它自己就超出，网关不改动请求，仍可能被厂商拒绝。")
          Text("长边只是缩图目标，不是保证：远程图片、无法读取或缩小后没有变小的图片会按原样发送。请在原版页面修改。")
        }
        .font(.footnote).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
      }
    } label: {
      Label("请求限制", systemImage: "speedometer")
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
    // Only the two image fields, so the sample also proves no concurrency row
    // or missing default is invented; the original row above stays for its test.
    let onlyImages: Row = ["id": "fixture", "maxImages": ["*": 8, "image-fixture-only": 12], "imageSide": 1500]
    let input = ProcessInfo.processInfo.environment["MAGPIE_UI_PROVIDER_IMAGES_FIXTURE"] == "1" ? onlyImages : row
    return Form {
      NavigationLink("账户池详情") { NativeProviderPoolView(pool: .init(row, lanes: lanes)) }
        .accessibilityIdentifier("magpie.test.provider-limits.pool")
      if let limits = NativeProviderRequestLimits(input) { Self(limits: limits) }
    }
  }
}
#endif
