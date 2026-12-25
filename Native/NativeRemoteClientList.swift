import SwiftUI

struct NativeRemoteClientList: View {
  let snapshot: NativeRemoteClientSnapshot
  @State private var search = ""
  @State private var remoteClientFilter: NativeRemoteClientFilter = .all
  @State private var remoteClientOrder: NativeRemoteClientOrder = .original

  private func remoteClientControls(shown: Int, total: Int) -> some View {
    VStack(alignment: .leading, spacing: 5) {
      HStack {
        Text("客户端 \(shown) / \(total) 条").monospacedDigit()
          .accessibilityIdentifier("magpie.native.agents.count")
        Spacer()
        if !search.isEmpty || remoteClientFilter != .all || remoteClientOrder != .original {
          Button("重置") {
            search = ""
            remoteClientFilter = .all
            remoteClientOrder = .original
          }
          .accessibilityIdentifier("magpie.native.agents.reset")
        }
      }
      .font(.caption)
      LazyVGrid(columns: [GridItem(.adaptive(minimum: 148), alignment: .leading)], alignment: .leading) {
        Menu {
          ForEach(NativeRemoteClientFilter.allCases, id: \.self) { option in
            Button(option.rawValue) { remoteClientFilter = option }
          }
        } label: {
          Label(remoteClientFilter.rawValue, systemImage: "line.3.horizontal.decrease.circle")
            .fixedSize(horizontal: false, vertical: true).frame(minHeight: 44)
        }
        .accessibilityLabel("客户端类型")
        .accessibilityValue(remoteClientFilter.rawValue)
        .accessibilityIdentifier("magpie.native.agents.filter")
        Menu {
          ForEach(NativeRemoteClientOrder.allCases, id: \.self) { option in
            Button(option.rawValue) { remoteClientOrder = option }
          }
        } label: {
          Label(remoteClientOrder.rawValue, systemImage: "arrow.up.arrow.down")
            .fixedSize(horizontal: false, vertical: true).frame(minHeight: 44)
        }
        .accessibilityLabel("客户端排序")
        .accessibilityValue(remoteClientOrder.rawValue)
        .accessibilityIdentifier("magpie.native.agents.order")
      }
      .buttonStyle(.bordered)
      .font(.subheadline)
      if remoteClientFilter != .all || remoteClientOrder != .original {
        Text("类型和排序只应用于客户端。设备报告仅按搜索词筛选。")
          .font(.caption2).foregroundStyle(.secondary)
      }
    }
  }

  private var clientEmptyMessage: String {
    if snapshot.clients.isEmpty && snapshot.callersIncomplete { return "没有可展示的有效客户端记录。" }
    if !search.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || remoteClientFilter != .all {
      return "没有匹配的远程客户端记录。"
    }
    return "最近 30 天没有远程客户端调用记录。"
  }

  private var deviceEmptyMessage: String {
    if snapshot.devices.isEmpty && snapshot.devicesIncomplete { return "没有可展示的有效设备报告。" }
    return search.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
      ? "暂时没有其他 Magpie 实例主动报告设备。" : "没有匹配的设备报告。"
  }

  var body: some View {
    let allClients = snapshot.clients
    let matchingRemoteAgents = NativeRemoteAgentRecord.matching(allClients, query: search,
      filter: remoteClientFilter, order: remoteClientOrder)
    let devices = snapshot.matchingDevices(query: search)
    return LazyVStack(alignment: .leading, spacing: 12) {
      HStack {
        Text("其他电脑的 Agent").font(.headline)
        Spacer()
        Text("最近 30 天").font(.caption).foregroundStyle(.secondary)
      }
      Text("这些记录来自本机网关用量与其他 Magpie 实例主动报告。这里只读展示，不会访问、控制或更改其他电脑；网关密钥原文和报告 ID 不会显示。")
        .font(.caption).foregroundStyle(.secondary)
        .fixedSize(horizontal: false, vertical: true)
      HStack(spacing: 9) {
        Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
        TextField("搜索设备、Agent、模型或密钥名称", text: $search)
          .textInputAutocapitalization(.never)
          .autocorrectionDisabled()
          .accessibilityIdentifier("magpie.native.agents.search")
      }
      .padding(.horizontal, 12)
      .frame(minHeight: 46)
      .magpieGlassSurface(in: RoundedRectangle(cornerRadius: 15, style: .continuous))

      if !snapshot.callersUnavailable {
        remoteClientControls(shown: matchingRemoteAgents.count, total: allClients.count)
        if snapshot.callersIncomplete {
          Label("客户端数据不完整，仅展示已通过校验的记录。", systemImage: "exclamationmark.triangle")
            .font(.caption).foregroundStyle(.orange)
        }
      }
      if snapshot.callersUnavailable {
        Label("无法读取远程客户端记录；请检查实例的用量日志。", systemImage: "exclamationmark.triangle")
          .font(.caption).foregroundStyle(.orange)
          .padding(12).frame(maxWidth: .infinity, alignment: .leading)
          .magpieGlassSurface(in: RoundedRectangle(cornerRadius: 15, style: .continuous))
      } else if matchingRemoteAgents.isEmpty {
        Text(clientEmptyMessage)
          .font(.caption).foregroundStyle(.secondary)
          .padding(12).frame(maxWidth: .infinity, alignment: .leading)
          .magpieGlassSurface(in: RoundedRectangle(cornerRadius: 15, style: .continuous))
      } else {
        ForEach(matchingRemoteAgents) { item in
          VStack(alignment: .leading, spacing: 7) {
            HStack(alignment: .firstTextBaseline) {
              Text(item.name).font(.subheadline.weight(.semibold))
              Spacer()
              Text(item.clientTypeLabel)
                .font(.caption2.weight(.medium))
                .foregroundStyle(item.typeKnown && !item.readOnly ? Color.accentColor : Color.secondary)
            }
            Label(item.device, systemImage: "desktopcomputer")
              .font(.caption).foregroundStyle(.secondary)
            if !item.model.isEmpty {
              Text(item.model + (item.provider.isEmpty ? "" : " · " + item.provider))
                .font(.caption).lineLimit(2)
            }
            HStack(spacing: 10) {
              if !item.keyName.isEmpty { Label("密钥：\(item.keyName)", systemImage: "key.horizontal") }
              if item.calls > 0 { Text("\(item.calls) 次调用") }
              if let last = item.last { Text(last, style: .relative).lineLimit(1) }
            }
            .font(.caption2).foregroundStyle(.secondary)
            if item.reportsDevice {
              Label("设备也在主动报告 Agent 配置", systemImage: "arrow.triangle.2.circlepath")
                .font(.caption2).foregroundStyle(.secondary)
            }
          }
          .padding(13)
          .magpieGlassSurface(in: RoundedRectangle(cornerRadius: 17, style: .continuous))
          .accessibilityIdentifier("magpie.native.agents.remote.\(item.id)")
        }
      }

      HStack {
        Text("主动报告的设备").font(.headline)
        Spacer()
        if !snapshot.devicesUnavailable {
          Text("\(devices.count) 台").font(.caption).foregroundStyle(.secondary)
        }
      }
      if snapshot.devicesIncomplete {
        Label("报告不完整，仅展示已通过校验的设备或 Agent。", systemImage: "exclamationmark.triangle")
          .font(.caption).foregroundStyle(.orange)
      }
      if snapshot.devicesUnavailable {
        Label("无法读取设备报告。", systemImage: "exclamationmark.triangle")
          .font(.caption).foregroundStyle(.orange)
          .padding(12).frame(maxWidth: .infinity, alignment: .leading)
          .magpieGlassSurface(in: RoundedRectangle(cornerRadius: 15, style: .continuous))
      } else if devices.isEmpty {
        Text(deviceEmptyMessage)
          .font(.caption).foregroundStyle(.secondary)
          .padding(12).frame(maxWidth: .infinity, alignment: .leading)
          .magpieGlassSurface(in: RoundedRectangle(cornerRadius: 15, style: .continuous))
      } else {
        ForEach(devices) { device in
          VStack(alignment: .leading, spacing: 8) {
            HStack {
              Label(device.name, systemImage: "desktopcomputer")
                .font(.subheadline.weight(.semibold))
              Spacer()
              if let reportedAt = device.reportedAt {
                Text(reportedAt, style: .relative).font(.caption2).foregroundStyle(.secondary)
              }
            }
            let platform = [device.os, device.version].filter { !$0.isEmpty }.joined(separator: " · ")
            if !platform.isEmpty { Text(platform).font(.caption).foregroundStyle(.secondary) }
            if device.agents.isEmpty {
              Text("没有可展示的 Agent 配置。").font(.caption).foregroundStyle(.secondary)
            } else {
              ForEach(device.agents) { agent in
                VStack(alignment: .leading, spacing: 3) {
                  HStack {
                    Text(agent.name).font(.caption.weight(.medium))
                    if agent.isRemote { Text("远程") .font(.caption2).foregroundStyle(.secondary) }
                  }
                  if !agent.model.isEmpty { Text(agent.model).font(.caption2).foregroundStyle(.secondary) }
                  if !agent.effort.isEmpty { Text("推理强度：\(agent.effort)").font(.caption2).foregroundStyle(.secondary) }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(9)
                .background(.thinMaterial, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
              }
            }
          }
          .padding(13)
          .magpieGlassSurface(in: RoundedRectangle(cornerRadius: 17, style: .continuous))
          .accessibilityIdentifier("magpie.native.agents.device.\(device.id)")
        }
      }
    }
    .accessibilityElement(children: .contain)
    .accessibilityIdentifier("magpie.native.agents.remote-list")
  }
}

#if DEBUG && targetEnvironment(simulator)
extension NativeRemoteClientList {
  // No remote page, session or network access in UI tests.
  @MainActor static var testFixture: Self {
    let rows: [[String: Any]] = [
      ["name": "编辑器", "device": "192.0.2.1", "calls": 5],
      ["name": "编辑器", "device": "192.0.2.2", "calls": 12, "readOnly": true],
      ["name": "终端", "device": "工作站", "calls": 8, "reported": "example", "last": "2026-01-02T04:00:00Z"]
    ]
    let raw: [String: Any] = ["agents": rows, "devices": [["device": "工作站", "agents": [["name": "终端"]]]]]
    let projection = NativeAdminPageModel.sanitizedRemoteAgentsResponse(raw)
    return Self(snapshot: NativeRemoteClientSnapshot(projection: projection))
  }
}
#endif
