import SwiftUI

struct NativeRoutingDecisionSummary: View {
  let eventID: String
  let decision: NativeRoutingDecision

  var body: some View {
    VStack(alignment: .leading, spacing: 4) {
      if !decision.countsText.isEmpty {
        Text(decision.countsText)
          .font(.caption2.monospacedDigit())
          .foregroundStyle(.secondary)
          .fixedSize(horizontal: false, vertical: true)
          .accessibilityIdentifier("magpie.native.routing.event.\(eventID).candidates")
      }
      if !decision.marksText.isEmpty {
        Text("尝试结果：\(decision.marksText)")
          .font(.caption2)
          .foregroundStyle(.secondary)
          .fixedSize(horizontal: false, vertical: true)
          .accessibilityIdentifier("magpie.native.routing.event.\(eventID).attempt-marks")
      }
      if decision.incomplete {
        Label("候选或尝试分类不完整", systemImage: "exclamationmark.triangle")
          .font(.caption2).foregroundStyle(.orange)
          .fixedSize(horizontal: false, vertical: true)
          .accessibilityIdentifier("magpie.native.routing.event.\(eventID).decision-incomplete")
      }
    }
  }

  #if DEBUG && targetEnvironment(simulator)
  static var testFixture: some View {
    let decision = NativeRoutingDecision([
      "candidateCount": 4, "remainingCount": 1,
      "attemptMarks": ["rate": 1, "overloaded": 1, "effort": 1],
      "decisionIncomplete": true
    ], attempts: 3)
    return Form {
      Section("合成路由摘要") {
        NativeRoutingDecisionSummary(eventID: "fixture", decision: decision)
      }
      Section {
        Text("只显示数量与固定类别，不包含成员标识或错误正文。")
          .font(.caption).foregroundStyle(.secondary)
      }
    }
    .navigationTitle("路由摘要样例")
    .navigationBarTitleDisplayMode(.inline)
  }
  #endif
}
