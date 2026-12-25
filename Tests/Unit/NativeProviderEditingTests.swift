import Foundation
import XCTest
@testable import Magpie

final class NativeProviderEditingTests: XCTestCase {
  private typealias Row = [String: Any]
  private func provider(_ id: String = "relay") -> Row {
    ["id": id, "name": "My Relay", "preset": "", "chat": "https://example.invalid/chat", "anthropic": "",
     "catalog": "", "responses": "", "takesListOff": true, "routing": "rotate", "affinity": "session",
     "ready": true, "off": false, "unlisted": true, "searches": false, "pinUpstream": true, "unredacted": false,
     "noModels": false, "freeOnly": false, "bestInFamily": false, "fallback": ["group/next"],
     "keyList": [], "key": ["set": false, "masked": ""], "headers": ["X-Example": "opaque"],
     "chosen": ["hidden", "a,b"], "match": ["m*"],
     "models": [["id": "a,b", "name": "Alpha", "on": true, "extra": "private-notes"],
                ["id": "max", "name": "Extra", "on": true], ["id": "unused", "name": "Excluded", "on": false]]]
  }

  private func root(_ rows: [Row]) -> Row {
    ["providers": rows, "gateway": ["groups": [["id": "group/next", "name": "Group", "providers": ["private-notes"]]]]]
  }

  @MainActor private func draft(_ row: Row) -> NativeProviderDraft {
    NativeProviderDraft(record: .provider(id: "relay-0", title: "My Relay", values: NativeAdminPageModel.sanitizedProviderRecord(row)))
  }

  @MainActor func testRenamePreservesChosenVisibilityHeadersAndUnknownRouting() throws {
    var row = provider()
    row["routing"] = "relay/special"
    row["unknownField"] = "private-notes"
    let inv = NativeProviderInventory(root([row]))
    var edited = draft(row)
    XCTAssertFalse(edited.hasChanges)
    edited.name = "Renamed"
    let request = try XCTUnwrap(inv.plan(edited, operation: .save, refreshed: inv))
    XCTAssertEqual(request.path, "/api/provider/save")
    XCTAssertEqual(request.body["models"] as? [String], ["hidden", "a,b"])
    XCTAssertEqual(request.body["unlisted"] as? Bool, true)
    XCTAssertEqual(request.body["fallback"] as? [String], ["group/next"])
    XCTAssertEqual(request.body["headers"] as? [String: String], ["X-Example": "opaque"])
    for field in ["routing", "affinity", "match", "off", "key", "chosen", "proxy", "noModels", "unknownField"] {
      XCTAssertNil(request.body[field])
    }
    let safe = NativeAdminPageModel.sanitizedProviderRecord(row)
    for field in ["headers", "models", "unknownField", "keyList"] { XCTAssertNil(safe[field]) }
    XCTAssertFalse(NativeProviderInventory.acknowledges(request, response: root([row])))
    row["name"] = "Renamed"
    XCTAssertTrue(NativeProviderInventory.acknowledges(request, response: root([row])))
  }

  @MainActor func testFilteredSelectionRetainsOtherIDsAndEmptyExplicitCannotSave() throws {
    let row = provider(), inv = NativeProviderInventory(root([row]))
    let catalog = try XCTUnwrap(inv["relay"]?.catalog)
    var edited = draft(row)
    let hits = edited.picks.rows(in: catalog, query: "EXTRA", selectedOnly: false)
    XCTAssertEqual(hits.map(\.id), ["max"])
    edited.picks.select(hits.map(\.id) + ["max"])
    XCTAssertEqual(edited.picks.ids, ["hidden", "a,b", "max"])
    edited.picks.deselect(["max"])
    XCTAssertFalse(edited.hasChanges)
    edited.picks.deselect(["hidden", "a,b"])
    XCTAssertTrue(edited.picks.valid)
    edited.picks.match = ""
    XCTAssertFalse(edited.picks.valid)
    XCTAssertNil(inv.plan(edited, operation: .save, refreshed: inv))
    for mode in NativeProviderPicks.Mode.allCases where mode != .explicit {
      edited.picks.mode = mode
      let body = try XCTUnwrap(inv.plan(edited, operation: .save, refreshed: inv)?.body)
      XCTAssertEqual(body["name"] as? String, "My Relay")
      XCTAssertEqual(body["models"] as? [String], [])
      XCTAssertEqual(body["match"] as? [String], [])
      XCTAssertEqual(body["noModels"] as? Bool, mode == .none)
      XCTAssertEqual(body["freeOnly"] as? Bool, mode == .free)
      XCTAssertEqual(body["bestInFamily"] as? Bool, mode == .family)
    }
  }

  @MainActor func testFallbackOrderAndEligibility() {
    var off = provider("off"), other = provider("next")
    off["off"] = true
    let row = provider(), inv = NativeProviderInventory(root([row, other, off]))
    XCTAssertEqual(inv.options(for: "relay").map(\.id), ["group/next", "relay/a,b", "relay/max", "next/a,b", "next/max"])
    var edited = draft(row)
    for id in ["next/max", "next/max", "", "missing", "group/next"] { edited.chain.add(id) }
    edited.chain.move("next/max", up: true)
    XCTAssertEqual(edited.chain.ids, ["next/max", "group/next"])
    other["ready"] = false
    XCTAssertNil(inv.plan(edited, operation: .save, refreshed: NativeProviderInventory(root([row, other]))))
    edited.chain.remove("next/max")
    XCTAssertFalse(edited.hasChanges)
  }

  @MainActor func testDedicatedActionsNeverWriteUnrelatedSettings() throws {
    for off in [false, true] {
      var row = provider()
      row["off"] = off
      row["account"] = ["logins": []]
      let inv = NativeProviderInventory(root([row]))
      var edited = draft(row)
      let request = try XCTUnwrap(inv.plan(edited, operation: .switchAvailability, refreshed: inv))
      XCTAssertEqual(request.path, off ? "/api/provider/on" : "/api/provider/off")
      XCTAssertEqual(request.body as? [String: String], ["id": "relay"])
      XCTAssertFalse(NativeProviderInventory.acknowledges(request, response: root([row])))
      row["off"] = !off
      XCTAssertTrue(NativeProviderInventory.acknowledges(request, response: root([row])))
      edited.routing = "order"
      XCTAssertNil(inv.plan(edited, operation: .switchAvailability, refreshed: inv))
      let route = try XCTUnwrap(inv.plan(edited, operation: .save, refreshed: inv))
      XCTAssertEqual(route.path, "/api/provider/route")
      XCTAssertEqual(route.body as? [String: String], ["id": "relay", "routing": "order"])
      edited.affinity = ""
      XCTAssertNil(inv.plan(edited, operation: .save, refreshed: inv))
      edited.routing = "rotate"
      let stay = try XCTUnwrap(inv.plan(edited, operation: .save, refreshed: inv))
      XCTAssertEqual(stay.path, "/api/provider/affinity")
      XCTAssertEqual(stay.body as? [String: String], ["id": "relay", "affinity": ""])
      edited.name = "Changed"
      XCTAssertNil(inv.plan(edited, operation: .save, refreshed: inv))
    }
  }

  @MainActor func testInvalidSnapshotsAndSettingsAreNotWritable() {
    let row = provider()
    let inv = NativeProviderInventory(root([row]))
    var edited = draft(row)
    for value in ["cheap", "expiring", "manual", "unknown"] {
      edited.routing = value
      XCTAssertNil(inv.plan(edited, operation: .save, refreshed: inv))
    }
    let duplicates = root([row, row])
    XCTAssertNil(NativeProviderInventory(duplicates)["relay"])
    XCTAssertNil(NativeAdminPageModel.providerHeaderSnapshots(duplicates)["relay"])
    for field in ["chosen", "fallback", "noModels", "headers", "models", "off", "unlisted", "keyList"] {
      var invalid = row
      invalid[field] = 1
      XCTAssertNil(NativeProviderInventory(root([invalid]))["relay"])
    }
    var keyed = row
    keyed["keyList"] = [["on": true, "active": true]]
    keyed["key"] = ["set": true, "masked": "••••"]
    edited = draft(keyed)
    edited.apiKey = "replacement"
    let keyedInventory = NativeProviderInventory(root([keyed]))
    XCTAssertNil(keyedInventory.plan(edited, operation: .save, refreshed: keyedInventory))
  }

  @MainActor func testLiveChangesAndStaleDocumentsBlockWrites() async {
    let row = provider(), inv = NativeProviderInventory(root([row]))
    var edited = draft(row)
    edited.name = "New Name"
    var writes = 0
    for (key, value) in ["headers": ["X-Example": "different"], "name": "Other", "chosen": ["max"],
                         "off": true, "unlisted": false, "fallback": ["other/id"], "affinity": "", "routing": "order"] as Row {
      var updated = row
      updated[key] = value
      let result = await inv.commit(edited, operation: .save, current: { true }, read: { self.root([updated]) },
                                    write: { _ in writes += 1; return NSNull() })
      XCTAssertEqual(result, .conflict)
    }
    var current = true
    let stale = await inv.commit(edited, operation: .save, current: { current }, read: {
      current = false
      return self.root([row])
    }, write: { _ in writes += 1; return NSNull() })
    XCTAssertEqual(stale, .stale)
    XCTAssertEqual(writes, 0)
    let result = await inv.commit(edited, operation: .save, current: { true }, read: { self.root([row]) },
                                  write: { _ in writes += 1; return NSNull() })
    XCTAssertEqual(result, .uncertain)
    XCTAssertEqual(writes, 1)
  }

  @MainActor func testJSONRoundTripOverEveryBuiltInStrategyAndSelection() throws {
    let wire = try JSONSerialization.data(withJSONObject: root([provider()]))
    let decoded = try JSONSerialization.jsonObject(with: wire)
    let original = try XCTUnwrap(((decoded as? Row)?["providers"] as? [Row])?.first)
    let inv = NativeProviderInventory(decoded)
    let initial = draft(original)
    var combinations = 0
    for route in NativeProviderChoice.routing {
      for affinity in NativeProviderChoice.affinity {
        for mode in NativeProviderPicks.Mode.allCases {
          var edited = initial
          edited.name = "Edited"
          edited.routing = route.id
          edited.affinity = affinity.id
          edited.picks.mode = mode
          let request = try XCTUnwrap(inv.plan(edited, operation: .save, refreshed: inv))
          let encoded = try JSONSerialization.data(withJSONObject: request.body)
          let payload = try XCTUnwrap(try JSONSerialization.jsonObject(with: encoded) as? Row)
          XCTAssertEqual(payload["routing"] as? String, route.id == "rotate" ? nil : route.id)
          XCTAssertEqual(payload["affinity"] as? String, affinity.id == "session" ? nil : affinity.id)
          var echo = original
          for (key, value) in payload where key != "from" { echo[key == "models" ? "chosen" : key] = value }
          XCTAssertTrue(NativeProviderInventory.acknowledges(request, response: root([echo])))
          combinations += 1
        }
      }
    }
    XCTAssertEqual(combinations, 250)
  }
}
