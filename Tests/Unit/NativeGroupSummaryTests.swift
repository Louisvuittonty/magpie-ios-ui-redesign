import XCTest
@testable import Magpie

final class NativeGroupSummaryTests: XCTestCase {
  private func group(_ id: String, _ name: String, ready: Bool, mode: String = "smart",
                     affinity: String = "auto", hidden: Bool = false, automatic: Bool = false,
                     members: Int = 2, offMembers: Int = 0, rules: Int = 0,
                     patterns: Int = 0) -> NativeGroupSummary {
    NativeGroupSummary(
      id: id, sourceIndex: Int(id) ?? 0, name: name, ready: ready, memberCount: members,
      routingMode: mode, affinityMode: affinity, ruleCount: rules, patternCount: patterns,
      offMemberCount: offMembers, holdsCount: 0, intentRuleCount: 0, pauseRuleCount: 0,
      agentRuleCount: 0, folderRuleCount: 0, timeRuleCount: 0, conditionRuleCount: 0,
      imageRuleCount: 0, tokenConditionCount: 0, effortConditionCount: 0,
      agentConditionCount: 0, subagentConditionCount: 0, textConditionCount: 0,
      classifierConfigured: false, isAuto: automatic, isHidden: hidden
    )
  }

  func testGroupFilterPreservesOrderAndCombinesReadyAndAttentionStates() {
    let rows = [
      group("1", "Aurora", ready: true, mode: "smart", affinity: "session", automatic: true, rules: 4, patterns: 2),
      group("2", "Offline", ready: false, mode: "order"),
      group("3", "Hidden", ready: true, hidden: true),
      group("4", "Paused", ready: true, offMembers: 2),
      group("5", "Empty", ready: true, mode: "manual", members: 0)
    ]
    func ids(_ query: String = "", _ filter: NativeGroupFilter = .all) -> [String] {
      NativeGroupSummary.matching(rows, query: query, filter: filter).map(\.id)
    }
    XCTAssertEqual(ids(), ["1", "2", "3", "4", "5"])
    XCTAssertEqual(ids(" \n\t "), ids())
    XCTAssertEqual(ids("", .ready), ["1", "3", "4", "5"])
    XCTAssertEqual(ids("", .attention), ["2", "3", "4"])
    XCTAssertEqual(ids("智能"), ["1", "3", "4"])
    XCTAssertEqual(ids("会话保持"), ["1"])
    XCTAssertEqual(ids("自动发现"), ["1"])
    XCTAssertEqual(ids("2"), ["1"])
    XCTAssertEqual(ids("4"), ["1"])
    XCTAssertEqual(ids("unmatched"), [])
    XCTAssertEqual(ids(" \n\t ", .attention), ["2", "3", "4"])
    XCTAssertEqual(ids("未就绪"), ["2"])
    XCTAssertEqual(ids("已隐藏"), ["3"])
    XCTAssertEqual(ids("需检查"), ["2", "4"])
    XCTAssertEqual(ids("需处理"), ["2", "3", "4"])
    XCTAssertEqual(ids("可用"), ["1", "3", "4", "5"])
    XCTAssertEqual(ids("可用", .attention), ["3", "4"])
    XCTAssertEqual(ids("需处理", .ready), ["3", "4"])
    XCTAssertEqual(ids("智能", .attention), ["3", "4"])
  }
}
