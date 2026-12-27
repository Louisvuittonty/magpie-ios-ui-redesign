import Foundation

// A single trace snapshot. Counts refer to entries, not distinct accounts or
// providers. A retry can use the same candidate, even more than once.
struct NativeRoutingDecision: Equatable {
  enum Mark: String, CaseIterable {
    case rate, quota, credit, overloaded, auth, verify, restricted, suspended
    case offline, proxy, unreached, slow, overflow, room, floor, shape
    case sight, toolimages, prompt, refused, effort, update, foreign, loop, cut, other, canceled

    var title: String {
      switch self {
      case .rate: return "限流"
      case .quota: return "额度用尽"
      case .credit: return "余额不足"
      case .overloaded: return "服务过载"
      case .auth: return "需要登录"
      case .verify: return "需要验证"
      case .restricted: return "账户受限"
      case .suspended: return "厂商暂停服务"
      case .offline: return "网络离线"
      case .proxy: return "代理连接失败"
      case .unreached: return "主机未响应"
      case .slow: return "首个内容超时"
      case .overflow: return "上下文过长"
      case .room: return "回复空间不足"
      case .floor: return "回复上限过低"
      case .shape: return "请求格式不兼容"
      case .sight: return "图片被拒"
      case .toolimages: return "工具图片被拒"
      case .prompt: return "系统提示被拒"
      case .refused: return "安全策略拒绝"
      case .effort: return "不支持该推理级别"
      case .update: return "配置更新被拒"
      case .foreign: return "跨账户内容不兼容"
      case .loop: return "回复循环"
      case .cut: return "回复中断"
      case .other: return "其他失败"
      case .canceled: return "已取消"
      }
    }
  }

  let candidates: Int?
  let untried: Int?
  let marks: [Mark: Int]
  let incomplete: Bool

  // Validate the bridge's bounded counters again before publishing anything.
  // Unknown marks must not become either display strings or dictionary keys.
  init(_ row: [String: Any], attempts: Int) {
    var invalid = row["decisionIncomplete"].map { NativeAdminPageModel.safeUsageBoolean($0) != false } ?? false
    func count(_ key: String) -> Int? {
      guard let raw = row[key] else { return nil }
      guard let value = NativeAdminPageModel.safeUsageCount(raw), value <= 512 else {
        invalid = true
        return nil
      }
      return value
    }
    candidates = count("candidateCount")
    untried = count("remainingCount")
    var values: [Mark: Int] = [:]
    if let raw = row["attemptMarks"] {
      if let counts = raw as? [String: Any], counts.count <= Mark.allCases.count {
        for (key, number) in counts {
          guard let mark = Mark(rawValue: key),
                let value = NativeAdminPageModel.safeUsageCount(number), (1...512).contains(value) else {
            invalid = true
            continue
          }
          values[mark] = value
        }
        // Every try can have at most one mark. Never pick a subset by map order.
        if values.values.reduce(0, +) > attempts {
          values.removeAll()
          invalid = true
        }
      } else { invalid = true }
    }
    marks = values
    incomplete = invalid
  }

  var countsText: String {
    [candidates.map { "候选 \($0) 项" }, untried.map { "尚未尝试 \($0) 项" }]
      .compactMap { $0 }.joined(separator: " · ")
  }

  var marksText: String {
    guard !marks.isEmpty else { return "" }
    return Mark.allCases.compactMap { mark in
      marks[mark].map { "\(mark.title) \($0) 次" }
    }.joined(separator: " · ")
  }
}
