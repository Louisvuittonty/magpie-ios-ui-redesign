import Foundation
import SwiftUI

// A deliberately tiny, immutable projection of the upstream usage ledger.
// No request, provider, model, account, session, key, cost, or error text crosses
// the same-origin WebKit boundary.
// Same mutually exclusive filters as the upstream ledger. A failed attempt
// may be followed by a successful answer; it is not a final error count.
enum NativeUsageRequestFilter: String, CaseIterable {
  case all, failed, retried

  var title: String {
    switch self {
    case .all: return "全部"
    case .failed: return "有过失败"
    case .retried: return "重试成功"
    }
  }

  var explanation: String {
    switch self {
    case .all: return "按所选时段查询全部记录。转交的尝试不代表请求最终失败。"
    case .failed: return "包括失败记录、转交前的失败尝试和重试后成功的记录，不含取消。"
    case .retried: return "只看重试后得到答复的请求，不含转交的中间尝试。"
    }
  }

  func accepts(_ result: NativeUsageRequestResult) -> Bool {
    switch self {
    case .all: return true
    case .failed: return result == .failed || result == .handedOn || result == .retried
    case .retried: return result == .retried
    }
  }
}

enum NativeUsageRequestResult: String, Equatable {
  case completed, failed, canceled, retried, handedOn

  var title: String {
    switch self {
    case .completed: return "已完成"
    case .retried: return "重试成功"
    case .handedOn: return "尝试失败，已转交"
    case .failed: return "失败"
    case .canceled: return "已取消"
    }
  }
}

struct NativeUsageRequest: Identifiable, Equatable {
  let ordinal: Int
  let timeText: String
  let status: Int
  let result: NativeUsageRequestResult
  let input: Int
  let output: Int
  let cacheRead: Int
  let cacheWrite: Int

  var id: Int { ordinal }
  var isFailed: Bool { result == .failed || result == .handedOn }

  private static let requiredKeys: Set<String> = [
    "t", "status", "result", "in", "out", "cache_read", "cache_write"
  ]

  init?(projection: Any, ordinal: Int) {
    guard let object = projection as? [String: Any], Set(object.keys) == Self.requiredKeys,
          let time = object["t"] as? String, Self.validTimestamp(time),
          let status = NativeAdminPageModel.safeUsageCount(object["status"]),
          status == 0 || (100...599).contains(status),
          let resultText = object["result"] as? String,
          let result = NativeUsageRequestResult(rawValue: resultText),
          result != .canceled || status == 499,
          (result != .completed && result != .retried) || status < 400,
          let input = NativeAdminPageModel.safeUsageCount(object["in"]),
          let output = NativeAdminPageModel.safeUsageCount(object["out"]),
          let cacheRead = NativeAdminPageModel.safeUsageCount(object["cache_read"]),
          let cacheWrite = NativeAdminPageModel.safeUsageCount(object["cache_write"]) else { return nil }
    self.ordinal = ordinal
    timeText = time
    self.status = status
    self.result = result
    self.input = input
    self.output = output
    self.cacheRead = cacheRead
    self.cacheWrite = cacheWrite
  }

  private static func validTimestamp(_ text: String) -> Bool {
    guard text.utf8.count <= 35,
          let match = text.range(of: #"[0-9]{4}-(0[1-9]|1[0-2])-(0[1-9]|[12][0-9]|3[01])T([01][0-9]|2[0-3]):[0-5][0-9]:[0-5][0-9](\.[0-9]{1,9})?(Z|[+-]([01][0-9]|2[0-3]):[0-5][0-9])"#,
                                 options: .regularExpression),
          match == (text.startIndex..<text.endIndex) else { return false }
    let parts = text.prefix(10).split(separator: "-").compactMap { Int($0) }
    guard parts.count == 3 else { return false }
    let year = parts[0]
    let leap = year % 4 == 0 && (year % 100 != 0 || year % 400 == 0)
    let days = [31, leap ? 29 : 28, 31, 30, 31, 30, 31, 31, 30, 31, 30, 31]
    return parts[2] <= days[parts[1] - 1]
  }
}

// Unlike the live gateway counters, these totals follow the selected
// period and server-side filter and are repeated on every ledger page.
struct NativeUsageRequestVolume: Equatable {
  let up: Int
  let down: Int
  let saved: Int

  init?(projection: Any) {
    guard let values = projection as? [String: Any], values.count == 3,
          let up = NativeAdminPageModel.safeUsageCount(values["up"]),
          let down = NativeAdminPageModel.safeUsageCount(values["down"]),
          let saved = NativeAdminPageModel.safeUsageCount(values["saved"]),
          up > 0 || down > 0 else { return nil }
    self.up = up
    self.down = down
    self.saved = saved
  }
}

struct NativeUsageRequestPage: Equatable {
  static let supportedPeriods: Set<String> = ["today", "7d", "30d", "all"]
  static let maximumPageSize = 100

  // No arbitrary ranges or time components. The upstream treats a date on
  // both ends as one whole civil day, including on daylight-saving changes.
  static func supports(_ period: String) -> Bool {
    if supportedPeriods.contains(period) { return true }
    guard period.utf8.count == 22 else { return false }
    let day = String(period.prefix(10))
    return NativeMemoryStats.validDate(day) && period == day + ".." + day
  }
  let period: String
  let filter: NativeUsageRequestFilter
  let offset: Int
  let total: Int
  let rows: [NativeUsageRequest]
  let volume: NativeUsageRequestVolume?
  let board: NativeUsageSpeedBoard?

  private static let requiredKeys: Set<String> = ["period", "offset", "total", "rows"]

  init?(projection: Any, expectedPeriod: String, expectedOffset: Int, limit: Int,
        filter: NativeUsageRequestFilter = .all) {
    guard Self.supports(expectedPeriod),
          (0...9_007_199_254_740_991).contains(expectedOffset), (1...Self.maximumPageSize).contains(limit),
          let root = projection as? [String: Any], Set(root.keys).subtracting(["volume", "board"]) == Self.requiredKeys,
          let period = root["period"] as? String, period == expectedPeriod,
          let total = NativeAdminPageModel.safeUsageCount(root["total"]),
          let offset = NativeAdminPageModel.safeUsageCount(root["offset"]), offset == min(expectedOffset, total),
          let rawRows = root["rows"] as? [Any], rawRows.count == min(limit, total - offset) else { return nil }
    var parsed: [NativeUsageRequest] = []
    parsed.reserveCapacity(rawRows.count)
    for (index, raw) in rawRows.enumerated() {
      guard let row = NativeUsageRequest(projection: raw, ordinal: offset + index),
            filter.accepts(row.result) else { return nil }
      parsed.append(row)
    }
    self.period = period
    self.filter = filter
    self.offset = offset
    self.total = total
    rows = parsed
    volume = total > 0 ? root["volume"].flatMap { NativeUsageRequestVolume(projection: $0) } : nil
    board = root["board"].flatMap { NativeUsageSpeedBoard(projection: $0, total: total) }
  }

  static func appending(currentRows: [NativeUsageRequest], currentPeriod: String,
                        currentTotal: Int, next: NativeUsageRequestPage,
                        filter: NativeUsageRequestFilter = .all) -> [NativeUsageRequest]? {
    guard next.period == currentPeriod, next.filter == filter, next.total == currentTotal,
          next.offset == currentRows.count, currentRows.count <= currentTotal,
          !next.rows.isEmpty, next.rows.count <= currentTotal - currentRows.count,
          next.rows.first?.ordinal == currentRows.count else { return nil }
    return currentRows + next.rows
  }
}

struct NativeUsageRequestOwner: Equatable {
  let document: UUID
  let generation: UUID
  let period: String
  let filter: NativeUsageRequestFilter

  init(document: UUID, generation: UUID, period: String, filter: NativeUsageRequestFilter = .all) {
    self.document = document
    self.generation = generation
    self.period = period
    self.filter = filter
  }
}

struct NativeUsageRequestPagination {
  enum Action { case first, more, refresh }
  enum Failure: Equatable {
    case unavailable, rangeChanged

    var message: String {
      switch self {
      case .unavailable: return "请求明细暂不可用。原始错误与调用内容不会显示；可重试。"
      case .rangeChanged: return "分页期间请求范围发生变化，旧列表已清除；请重新读取。"
      }
    }
  }

  struct Load: Equatable {
    let owner: NativeUsageRequestOwner
    let offset: Int
    private let id = UUID()
  }

  private(set) var rows: [NativeUsageRequest] = []
  private(set) var total: Int?
  private(set) var volume: NativeUsageRequestVolume?
  private(set) var board: NativeUsageSpeedBoard?
  private(set) var failure: Failure?
  private(set) var snapshotID = UUID()
  private var owner: NativeUsageRequestOwner?
  private var active: Load?

  var filter: NativeUsageRequestFilter { owner?.filter ?? .all }
  var isLoading: Bool { active != nil }
  var hasMore: Bool { total.map { rows.count < $0 } ?? false }
  var canRefresh: Bool { active?.offset != 0 }

  mutating func begin(_ action: Action, owner: NativeUsageRequestOwner) -> Load? {
    if self.owner != owner { self = Self() }
    switch action {
    case .first: guard active == nil, total == nil else { return nil }
    case .more: guard active == nil, hasMore else { return nil }
    case .refresh:
      guard canRefresh else { return nil }
      self = Self()
    }
    let load = Load(owner: owner, offset: rows.count)
    self.owner = owner
    active = load
    failure = nil
    return load
  }

  mutating func finish(_ load: Load, with page: NativeUsageRequestPage?) {
    guard active == load else { return }
    active = nil
    guard let page, page.period == load.owner.period, page.filter == load.owner.filter else {
      failure = .unavailable
      return
    }
    if load.offset == 0 {
      guard page.offset == 0 else { failure = .unavailable; return }
      rows = page.rows
      total = page.total
      volume = page.volume
      board = page.board
    } else {
      guard let total, let combined = NativeUsageRequestPage.appending(
        currentRows: rows, currentPeriod: load.owner.period, currentTotal: total,
        next: page, filter: load.owner.filter) else {
        self = Self()
        owner = load.owner
        failure = .rangeChanged
        return
      }
      // Never add repeated totals. If snapshots disagree, hide the
      // aggregate until refresh rather than mixing it across pages.
      if page.volume != volume { volume = nil }
      if page.board != board { board = nil }
      rows = combined
    }
  }
}

@MainActor
private final class NativeUsageRequestViewState: ObservableObject {
  @Published var errorsOnly = false
  @Published var expanded = Set<Int>()
}

@MainActor
struct NativeUsageRequestsView: View {
  @ObservedObject var page: NativeAdminPageModel
  let periodTitle: String
  let dayRequest: NativeUsageDayRequest?

  init(page: NativeAdminPageModel, periodTitle: String, dayRequest: NativeUsageDayRequest? = nil) {
    self.page = page
    self.periodTitle = periodTitle
    self.dayRequest = dayRequest
  }

  private func load(_ action: NativeUsageRequestPagination.Action = .first) async {
    await page.loadUsageRequests(action, day: dayRequest)
  }

  @Environment(\.dismiss) private var dismiss
  @StateObject private var state = NativeUsageRequestViewState()

  private var visibleRows: [NativeUsageRequest] {
    let rows = page.usageRequests.rows
    return state.errorsOnly ? rows.filter(\.isFailed) : rows
  }

  var body: some View {
    NavigationStack {
      ScrollView {
        LazyVStack(alignment: .leading, spacing: 10) {
          scopeCard
          if let board = page.usageRequests.board {
            NavigationLink {
              NativeUsageSpeedBoardView(board: board, scope: "\(periodTitle) · \(page.usageRequests.filter.title)")
            } label: {
              HStack {
                Label("模型测速榜", systemImage: "speedometer")
                Spacer()
                Image(systemName: "chevron.right").font(.caption).accessibilityHidden(true)
              }
              .padding(.horizontal, 14).frame(minHeight: 48)
              .magpieGlassSurface(in: RoundedRectangle(cornerRadius: 17, style: .continuous))
            }
            .accessibilityHint("查看全部匹配页的测速中位数，不受只看错误行影响")
            .accessibilityIdentifier("magpie.native.speed.open")
            .disabled(page.usageRequests.isLoading)
          }
          NativeUsageTrafficView { await page.usageTraffic(day: dayRequest) }
          if page.usageRequests.isLoading && page.usageRequests.rows.isEmpty {
            ProgressView("正在安全读取请求元数据…")
              .frame(maxWidth: .infinity, minHeight: 88)
          }
          if let failure = page.usageRequests.failure {
            VStack(alignment: .leading, spacing: 8) {
              Label(failure.message, systemImage: "exclamationmark.triangle")
                .foregroundStyle(.secondary)
              if page.usageRequests.total == nil {
                Button("重试") { Task { await load() } }
                  .buttonStyle(.bordered)
                  .accessibilityIdentifier("magpie.native.usage.requests.retry")
              }
            }
            .padding(14)
            .magpieGlassSurface(in: RoundedRectangle(cornerRadius: 17, style: .continuous))
          }
          if page.usageRequests.total != nil && visibleRows.isEmpty {
            Text(emptyMessage)
              .font(.body).foregroundStyle(.secondary)
              .frame(maxWidth: .infinity, minHeight: 100)
              .accessibilityIdentifier("magpie.native.usage.requests.empty")
          }
          ForEach(visibleRows) { row in
            requestRow(row)
          }
          if page.usageRequests.hasMore {
            Button {
              Task { await load(.more) }
            } label: {
              HStack {
                if page.usageRequests.isLoading { ProgressView().controlSize(.small) }
                Text(page.usageRequests.isLoading ? "正在加载…" :
                       page.usageRequests.failure != nil ? "重试加载下一页" : "加载更多（每页最多 100 条）")
              }
              .frame(maxWidth: .infinity, minHeight: 46)
            }
            .buttonStyle(.borderedProminent)
            .disabled(page.usageRequests.isLoading)
            .accessibilityIdentifier("magpie.native.usage.requests.more")
          }
        }
        .padding(16)
        .frame(maxWidth: 760)
        .frame(maxWidth: .infinity)
      }
      .background(NativePalette.background.ignoresSafeArea())
      .accessibilityIdentifier("magpie.native.usage.requests.list")
      .navigationTitle("逐请求明细")
      .navigationBarTitleDisplayMode(.inline)
      .toolbar {
        ToolbarItem(placement: .navigationBarLeading) {
          Button("刷新") { Task { await load(.refresh) } }
            .disabled(!page.usageRequests.canRefresh)
            .accessibilityIdentifier("magpie.native.usage.requests.refresh")
        }
        ToolbarItem(placement: .confirmationAction) {
          Button("完成") { dismiss() }
            .accessibilityIdentifier("magpie.native.usage.requests.done")
        }
      }
      .task { await load() }
      .onChange(of: page.usageRequests.snapshotID) { _ in state.expanded.removeAll() }
    }
  }

  private var emptyMessage: String {
    if state.errorsOnly { return "已加载的记录中没有错误" }
    switch page.usageRequests.filter {
    case .failed: return "所选时段没有失败尝试"
    case .retried: return "所选时段没有重试成功的请求"
    case .all: return dayRequest == nil ? "此周期暂无请求记录" : "当日暂无请求记录"
    }
  }

  private var statusPicker: some View {
    Picker("查询范围", selection: Binding(
      get: { page.usageRequests.filter },
      set: { filter in
        guard filter != page.usageRequests.filter else { return }
        state.errorsOnly = false
        state.expanded.removeAll()
        Task { await page.loadUsageRequests(day: dayRequest, selecting: filter) }
      }
    )) {
      ForEach(NativeUsageRequestFilter.allCases, id: \.self) { filter in
        Text(filter.title).tag(filter)
      }
    }
    .pickerStyle(.segmented)
    .accessibilityHint("在所选时段的所有记录中筛选，从第一页重新加载")
    .accessibilityIdentifier("magpie.native.usage.requests.status")
  }

  private var scopeCard: some View {
    VStack(alignment: .leading, spacing: 8) {
      Text("上游请求账本 · \(periodTitle)")
        .font(.headline)
        .accessibilityIdentifier("magpie.native.usage.requests.scope")
      Text(dayRequest == nil
           ? "与上方汇总使用相同周期；时间按服务器原始 ISO 8601（含原偏移）显示。此列表是单次调用记录，不是分时、供应商或模型汇总。"
           : "只查实例当天的请求，不改变概览周期。时间保留服务器原始偏移；账本可能已更新，记录条数不一定等于当天调用数。")
        .font(.caption).foregroundStyle(.secondary)
      statusPicker
      Text(page.usageRequests.filter.explanation)
        .font(.caption).foregroundStyle(.secondary)
        .fixedSize(horizontal: false, vertical: true)
      if let total = page.usageRequests.total {
        Text("已加载 \(page.usageRequests.rows.count) / \(total) 条")
          .font(.subheadline.weight(.medium))
          .accessibilityIdentifier("magpie.native.usage.requests.loaded-count")
      }
      if let volume = page.usageRequests.volume {
        Divider()
        VStack(alignment: .leading, spacing: 5) {
          Text("\(dayRequest == nil ? "周期" : "当日")累计流量 · \(page.usageRequests.filter.title)")
            .font(.subheadline.weight(.semibold))
          Text("上行 \(NativeUsageTraffic.byteCount(Double(volume.up)))  ·  下行 \(NativeUsageTraffic.byteCount(Double(volume.down)))")
            .font(.subheadline).monospacedDigit()
          if volume.saved > 0 {
            Text("图片文件节省 \(NativeUsageTraffic.byteCount(Double(volume.saved)))")
              .font(.caption).foregroundStyle(.secondary)
          }
          Text("统计所有匹配页，不受「只看错误行」影响。")
            .font(.caption).foregroundStyle(.secondary)
        }
        .fixedSize(horizontal: false, vertical: true)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("magpie.native.usage.requests.volume")
      }
      if page.usageRequests.filter != .retried {
        Toggle("只看错误行（已加载 \(page.usageRequests.rows.count) 条）", isOn: $state.errorsOnly)
          .accessibilityIdentifier("magpie.native.usage.requests.errors")
          .disabled(page.usageRequests.rows.isEmpty)
      }
    }
    .padding(14)
    .magpieGlassSurface(in: RoundedRectangle(cornerRadius: 17, style: .continuous))
  }

  private func requestRow(_ row: NativeUsageRequest) -> some View {
    let expanded = state.expanded.contains(row.ordinal)
    let statusText = row.status == 0 ? "未记录 HTTP 状态" : "HTTP \(row.status)"
    return VStack(alignment: .leading, spacing: 10) {
      Button {
        if expanded { state.expanded.remove(row.ordinal) }
        else { state.expanded.insert(row.ordinal) }
      } label: {
        VStack(alignment: .leading, spacing: 7) {
          HStack(alignment: .firstTextBaseline) {
            Text(row.timeText).font(.caption.monospaced()).foregroundStyle(.secondary)
              .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 8)
            Image(systemName: expanded ? "chevron.up" : "chevron.down")
              .font(.caption.weight(.semibold))
          }
          Text("\(row.result.title) · \(statusText)")
            .font(.body.weight(.semibold))
            .foregroundStyle(row.result == .failed ? Color.red : Color.primary)
        }
        .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
        .contentShape(Rectangle())
      }
      .buttonStyle(.plain)
      .accessibilityLabel("第 \(row.ordinal + 1) 条，\(row.timeText)，\(row.result.title)，\(statusText)")
      .accessibilityHint(expanded ? "收起 Token 计数" : "展开 Token 计数")
      .accessibilityIdentifier("magpie.native.usage.requests.row.\(row.ordinal)")
      if expanded {
        LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], alignment: .leading, spacing: 9) {
          requestMetric("输入 Token（不含缓存）", row.input)
          requestMetric("输出 Token", row.output)
          requestMetric("缓存读取 Token", row.cacheRead)
          requestMetric("缓存写入 Token", row.cacheWrite)
        }
        .accessibilityIdentifier("magpie.native.usage.requests.counts.\(row.ordinal)")
      }
    }
    .padding(14)
    .magpieGlassSurface(in: RoundedRectangle(cornerRadius: 17, style: .continuous))
  }

  private func requestMetric(_ title: String, _ value: Int) -> some View {
    VStack(alignment: .leading, spacing: 3) {
      Text(title).font(.caption).foregroundStyle(.secondary)
      Text(value.formatted()).font(.body.monospacedDigit().weight(.semibold))
    }
    .frame(maxWidth: .infinity, alignment: .leading)
    .accessibilityElement(children: .combine)
  }
}
