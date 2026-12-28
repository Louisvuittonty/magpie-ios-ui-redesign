import Foundation
import XCTest
@testable import Magpie

final class NativeBuiltinPluginFilterTests: XCTestCase {
  @MainActor
  func testBuiltinProjectionAndStatusUseOnlyKnownRuntimeValues() throws {
    let raw: [[String: Any]] = [
      ["id": "hidden-id", "name": "Search", "on": true, "chosen": true, "inUse": 0,
       "state": "active", "source": "default", "config": ["note": "omitted"], "searches": ["omitted"]],
      ["id": "two", "name": "Page", "on": false, "inUse": 0,
       "state": "omitted", "source": "omitted", "why": "omitted"],
      ["id": "three", "name": "Alerts", "on": true, "inUse": 0, "state": "failed", "source": "user"],
      ["id": "four", "name": "Locked", "on": true, "broken": "omitted", "inUse": 1,
       "state": "active", "source": "user", "schema": ["private": "omitted"]]
    ]
    let projection = NativeAdminPageModel.sanitizedBuiltinResponse(raw)
    XCTAssertFalse(String(reflecting: projection).contains("omitted"))
    let rows = projection.compactMap(NativeBuiltinPlugin.init(object:))
    XCTAssertEqual(rows.count, 4)
    guard rows.count == 4 else { return }
    XCTAssertEqual(rows.first?.source, .defaults)
    XCTAssertEqual(rows[0].statusTitle, "已启用")
    XCTAssertNil(rows[1].source)
    XCTAssertNil(rows[1].runtime)
    XCTAssertNil(rows[2].runtime)
    XCTAssertFalse(rows[2].needsAttention)
    XCTAssertNil(rows[3].source)
    XCTAssertFalse(rows[3].canOpenSettings)
    XCTAssertFalse(rows[3].canTurnOff)
    XCTAssertTrue(rows[3].needsAttention)
    for query in ["omitted", "hidden-id", "default", "user"] {
      XCTAssertTrue(NativeBuiltinPlugin.matching(rows, query: query, filter: .all).isEmpty)
    }
  }

  @MainActor
  func testBuiltinMalformedStatusCannotProduceAnUnlockedControl() {
    let raw: [Any] = [NSNull(),
      ["id":"a", "name":"Broken", "on":true, "inUse":false],
      ["id":"b", "name":"Missing", "on":false, "inUse":-1],
      ["id":"c", "name":"Invalid", "on":1, "inUse":0],
      ["id":"d", "name":"Malformed", "on":true, "inUse":0, "broken":1, "schema":[:]] as [String: Any],
      ["id":"e", "name":"Valid", "on":true, "inUse":0]
    ]
    let rows = NativeAdminPageModel.sanitizedBuiltinResponse(raw).compactMap(NativeBuiltinPlugin.init(object:))
    XCTAssertEqual(rows.map(\.id), ["d", "e"])
    XCTAssertEqual(rows.map(\.canTurnOff), [false, true])
    XCTAssertEqual(rows.map(\.canOpenSettings), [false, false])
  }

  @MainActor
  func testBuiltinSearchCombinesWithRuntimeAndSettingsWithoutReordering() {
    let raw: [[String: Any]] = [
      ["id":"p", "name":"System", "sub":"Check logs", "state":"pending", "on":false, "schema":[:], "inUse":0],
      ["id":"f", "name":"Check", "state":"failed", "on":false, "inUse":0],
      ["id":"a", "name":"Manual", "state":"active", "on":true, "source":"in use", "inUse":3, "schema":[:]],
      ["id":"b", "name":"Check", "state":"active", "on":true, "inUse":0, "schema":[:], "broken":"private"],
      ["id":"d", "name":"Extra", "state":"disposed", "on":false, "source":"preset", "inUse":0]
    ]
    let rows = NativeAdminPageModel.sanitizedBuiltinResponse(raw).compactMap(NativeBuiltinPlugin.init(object:))
    func ids(_ filter: NativeBuiltinPluginFilter, _ query: String = "") -> [String] {
      NativeBuiltinPlugin.matching(rows, query: query, filter: filter).map(\.id)
    }
    XCTAssertEqual(rows.map(\.statusTitle), ["等待依赖", "启动失败", "已启用", "已启用", "已停用"])
    XCTAssertEqual(ids(.all, "  "), ["p", "f", "a", "b", "d"])
    XCTAssertEqual(ids(.running), ["a", "b"])
    XCTAssertEqual(ids(.inactive), ["p", "f", "d"])
    XCTAssertEqual(ids(.inUse), ["a"])
    XCTAssertEqual(ids(.settings), ["p", "a", "b"])
    XCTAssertEqual(ids(.accessible), ["a"])
    XCTAssertEqual(ids(.attention), ["p", "f", "b"])
    XCTAssertEqual(ids(.settings, "  chECK "), ["p", "b"])
    XCTAssertEqual(ids(.accessible, "check"), [])
    XCTAssertEqual(ids(.inactive, "logs"), ["p"])
  }

  @MainActor
  func testGatewayEditorKeepsOneFieldPerKeyAndValidChoices() throws {
    let object: [String: Any] = [
      "id": "gateway", "name": "Gateway page", "on": true, "inUse": 0,
      "schema": ["x-order": ["callsPage", "callsPage"], "properties": [
        "callsPage": ["type": "integer", "default": 20, "enum": [10, 20, 50, 100]],
        "enabled": ["type": "boolean", "default": false]
      ] as [String: [String: Any]]] as [String: Any]
    ]
    let editor = try XCTUnwrap(NativeAdminPageModel.builtinEditor(from: [object], id: "gateway"))
    XCTAssertTrue(editor.plugin.canOpenSettings)
    XCTAssertEqual(editor.fields.map(\.id), ["callsPage", "enabled"])
    XCTAssertEqual(editor.fields.first?.choices, ["10", "20", "50", "100"])
    XCTAssertEqual(editor.fields.first?.value, "20")
    for broken in ["bad", NSNull(), 1] as [Any] {
      var row = object
      row["broken"] = broken
      let unusable = try XCTUnwrap(NativeAdminPageModel.builtinEditor(from: [row], id: "gateway"))
      XCTAssertFalse(unusable.plugin.canOpenSettings)
    }
  }
}
