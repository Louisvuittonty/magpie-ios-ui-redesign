import Foundation
import XCTest
@testable import Magpie

final class NativeRemoteClientFilterTests: XCTestCase {
  @MainActor
  func testRemoteClientPrivacyAndIndependentFilters() throws {
    let raw: [String: Any] = ["agents": [
      ["name":"App", "device":"192.0.2.1", "reported":"report-marker", "keyName":"office", "calls":3],
      ["name":"App", "device":"192.0.2.2", "keyName":"office", "calls":2, "readOnly":true],
      ["name":"App", "calls":1, "readOnly":1]
    ] as [[String: Any]], "devices": []]
    let safe = try XCTUnwrap(NativeAdminPageModel.sanitizedRemoteAgentsResponse(raw) as? [String: Any])
    let rows = try XCTUnwrap(safe["agents"] as? [[String: Any]])
    let clients = rows.enumerated().compactMap { NativeRemoteAgentRecord(object: $0.element, index: $0.offset) }
    XCTAssertEqual(clients.map(\.id), ["caller-0", "caller-1", "caller-2"])
    XCTAssertEqual(clients.first?.device, clients.dropFirst().first?.device)
    XCTAssertFalse(String(reflecting: clients).contains("report-marker"))
    XCTAssertEqual(NativeRemoteAgentRecord.matching(clients, query:" OFFice ", filter:.reported, order:.original).map(\.calls), [3])
    XCTAssertEqual(NativeRemoteAgentRecord.matching(clients, query:"app", filter:.agents, order:.original).map(\.calls), [3])
    XCTAssertEqual(NativeRemoteAgentRecord.matching(clients, query:"", filter:.readOnly, order:.original).map(\.calls), [2])
    for text in ["192.0.2.1", "report-marker", "caller-0"] {
      XCTAssertEqual(NativeRemoteAgentRecord.matching(clients, query:text, filter:.all, order:.recent).count, 0)
    }
  }

  func testRemoteClientStableOrderingAndMissingDates() {
    let clients = ["", "2025-03-01T01:00:00Z", "2026-01-01T01:00:00Z", "2025-03-01T01:00:00Z", "invalid"]
      .enumerated().compactMap { offset, date in
        NativeRemoteAgentRecord(object: ["name":"Agent", "last":date, "calls":[1, 2, 1, 2, 4][offset]], index:offset)
      }
    func ordered(_ order: NativeRemoteClientOrder) -> [String] {
      NativeRemoteAgentRecord.matching(clients, query:"", filter:.all, order:order).map(\.id)
    }
    XCTAssertEqual(ordered(.original), clients.map(\.id))
    XCTAssertEqual(ordered(.calls), [4, 1, 3, 0, 2].map { "caller-\($0)" })
    XCTAssertEqual(ordered(.recent), [2, 1, 3, 0, 4].map { "caller-\($0)" })
  }

  @MainActor
  func testRemoteClientNestedRowsAndIsolatedServerFailures() throws {
    let nested: [Any] = [NSNull(), ["name": "Editor", "model": "Studio", "remote": true], false]
    var root: [String: Any] = [
      "agents": [["name": "Sample", "last": "2026-04-01T12:34:56.123456789+08:00", "readOnly": 0]],
      "devices": [["device": "Desk", "agents": nested, "id": "omitted-id", "user": "omitted-user"]]
    ]
    @MainActor func snapshot(_ raw: [String: Any]) -> NativeRemoteClientSnapshot {
      NativeRemoteClientSnapshot(projection: NativeAdminPageModel.sanitizedRemoteAgentsResponse(raw))
    }
    let result = snapshot(root)
    XCTAssertTrue(result.callersIncomplete)
    XCTAssertTrue(result.devicesIncomplete)
    XCTAssertEqual(result.clients.first?.clientTypeLabel, "类型未知")
    XCTAssertNotNil(result.clients.first?.last)
    XCTAssertEqual(result.devices.first?.agents.map(\.name), ["Editor"])
    XCTAssertEqual(result.matchingDevices(query: " STUdio ").map(\.id), ["device-0"])
    XCTAssertTrue(result.matchingDevices(query: "omitted").isEmpty)
    XCTAssertEqual(result.devices.first?.agents.first?.id, "device-0-agent-0")
    root["unknown"] = "private-error"
    let noClients = snapshot(root)
    XCTAssertTrue(noClients.callersUnavailable)
    XCTAssertFalse(noClients.callersIncomplete)
    XCTAssertTrue(noClients.clients.isEmpty)
    XCTAssertEqual(noClients.devices.count, 1)
    root["unknown"] = nil
    root["devicesUnknown"] = "private-error"
    let noDevices = snapshot(root)
    XCTAssertTrue(noDevices.devicesUnavailable)
    XCTAssertTrue(noDevices.devices.isEmpty)
    XCTAssertEqual(noDevices.clients.count, 1)
    XCTAssertFalse(String(reflecting: noDevices).contains("private-error"))
    let missing = snapshot([:])
    XCTAssertTrue(missing.callersUnavailable && missing.devicesUnavailable)
    let empty = snapshot(["agents": [], "devices": []])
    XCTAssertFalse(empty.callersUnavailable || empty.devicesUnavailable || empty.callersIncomplete || empty.devicesIncomplete)
  }

  @MainActor
  func testRemoteClientPartialListsDoNotOverrideServerErrors() throws {
    var raw: [String: Any] = ["agents": [["name":"OK"], NSNull()] as [Any],
                              "devices": [false, ["device":"Laptop"]] as [Any]]
    let partial = try XCTUnwrap(NativeAdminPageModel.sanitizedRemoteAgentsResponse(raw) as? [String: Any])
    XCTAssertEqual(partial["unknown"] as? Bool, true)
    XCTAssertEqual(partial["devicesUnknown"] as? Bool, true)
    XCTAssertEqual((partial["agents"] as? [[String: Any]])?.count, 1)
    XCTAssertEqual((partial["devices"] as? [[String: Any]])?.count, 1)
    XCTAssertEqual(partial["callersUnavailable"] as? Bool, false)
    XCTAssertEqual(partial["devicesUnavailable"] as? Bool, false)
    raw["unknown"] = "private-error"
    raw["devicesUnknown"] = "private-error"
    let unavailable = try XCTUnwrap(NativeAdminPageModel.sanitizedRemoteAgentsResponse(raw) as? [String: Any])
    XCTAssertEqual(unavailable["callersUnavailable"] as? Bool, true)
    XCTAssertEqual(unavailable["devicesUnavailable"] as? Bool, true)
    XCTAssertFalse(String(reflecting: unavailable).contains("private-error"))
  }
}
