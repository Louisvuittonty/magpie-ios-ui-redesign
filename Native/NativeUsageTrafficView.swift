import SwiftUI

@MainActor
struct NativeUsageTrafficView: View {
  let read: @MainActor () async -> NativeUsageTraffic?
  @Environment(\.scenePhase) private var phase
  @State private var enabled = false
  @State private var reading = NativeUsageTraffic.Reading.waiting
  @State private var retry = UUID()

  private var active: Bool { enabled && phase == .active }

  var body: some View {
    VStack(alignment: .leading, spacing: 8) {
      Toggle("网关实时流量", isOn: $enabled)
        .accessibilityIdentifier("magpie.native.usage.traffic.enabled")
        .accessibilityHint("打开后在前台约每秒采样一次，不按账本日期或状态筛选")
      if enabled {
        Text("整个网关与上游之间的实时速率，不受日期或筛选影响。")
          .font(.caption).foregroundStyle(.secondary)
        Text(message)
          .font(.subheadline.weight(.medium)).monospacedDigit()
          .fixedSize(horizontal: false, vertical: true)
          .accessibilityIdentifier("magpie.native.usage.traffic.reading")
        if reading == .unavailable || reading == .notServed {
          Button("重新采样") { retry = UUID() }
            .buttonStyle(.bordered)
            .accessibilityIdentifier("magpie.native.usage.traffic.retry")
        }
      }
    }
    .padding(14)
    .magpieGlassSurface(in: RoundedRectangle(cornerRadius: 17, style: .continuous))
    .task(id: active ? retry : nil) { await sample() }
    .onDisappear { reading = .waiting }
  }

  private var message: String {
    guard active else { return "采样已暂停" }
    switch reading {
    case .waiting: return "正在采样…"
    case .idle: return "网关空闲"
    case .notServed: return "当前进程未托管网关"
    case .unavailable: return "暂时无法读取流量"
    case let .live(up, down, requests):
      return "↑ \(NativeUsageTraffic.rate(up))  ·  ↓ \(NativeUsageTraffic.rate(down))\n正在处理 \(requests.formatted()) 个请求"
    }
  }

  private func sample() async {
    guard !Task.isCancelled else { return }
    reading = .waiting
    // Restart with a fresh baseline after backgrounding, retrying or reappearing.
    var window = NativeUsageTraffic.Window()
    while active && !Task.isCancelled {
      let next = ContinuousClock.now + .seconds(1)
      let sample = await read()
      guard !Task.isCancelled, active else { return }
      let value = window.record(sample)
      if value != reading { reading = value }
      if value == .unavailable || value == .notServed { return }
      do { try await Task.sleep(until: next, clock: .continuous) } catch { return }
    }
  }
}
