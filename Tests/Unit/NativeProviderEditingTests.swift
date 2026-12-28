import Foundation
import XCTest
@testable import Magpie

final class NativeProviderEditingTests: XCTestCase {
  private typealias Row = [String: Any]
  private func provider(_ id: String = "relay") -> Row {
    ["id": id, "name": "My Relay", "preset": "", "chat": "https://example.invalid/chat", "anthropic": "",
     "catalog": "", "proxy": "", "responses": "", "takesListOff": true, "routing": "rotate", "affinity": "session",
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

  @MainActor func testBudgetUpdatesDoNotInvalidateOrEnterAnOrdinaryProviderEdit() throws {
    var row = provider()
    row["budgets"] = [["period": "week", "usd": 10, "spent": 0] as Row]
    let initial = NativeProviderInventory(root([row]))
    var edit = draft(row)
    edit.name = "Renamed"
    row["budgets"] = [["period": "week", "usd": 10, "spent": 12, "held": true] as Row]
    let refreshed = NativeProviderInventory(root([row]), includePools: false)
    XCTAssertNil(refreshed.budget(for: "relay"))
    XCTAssertEqual(initial.budget(for: "relay")?.held, false)
    XCTAssertEqual(NativeProviderInventory(root([row])).budget(for: "relay")?.held, true)
    let plan = try XCTUnwrap(initial.plan(edit, operation: .save, refreshed: refreshed))
    XCTAssertEqual(plan.path, "/api/provider/save")
    XCTAssertFalse(plan.body.keys.contains { $0.lowercased().contains("budget") })
    row["name"] = "Renamed"
    XCTAssertTrue(NativeProviderInventory.acknowledges(plan, response: root([row])))
  }

  @MainActor func testWeightUpdatesDoNotConflictWithAnOrdinaryRename() throws {
    var row = provider()
    row["routing"] = "weight"
    row["keyList"] = [["on": true, "active": true, "weight": 3] as Row, ["on": true, "active": false] as Row]
    let before = NativeProviderInventory(root([row]))
    XCTAssertEqual(before.pool(for: "relay")?.members.first?.weight?.percent, 75)
    var edit = draft(row)
    edit.name = "Renamed"
    row["keyList"] = [["on": true, "active": true, "weight": 4] as Row, ["on": true, "active": false] as Row]
    let plan = try XCTUnwrap(before.plan(edit, operation: .save, refreshed: NativeProviderInventory(root([row]), includePools: false)))
    XCTAssertEqual(edit.originalRouting, "weight")
    XCTAssertNil(plan.body["routing"])
    for key in ["weight", "accountWeights", "keyWeight", "keyList"] {
      XCTAssertNil(plan.body[key])
      XCTAssertNil(NativeAdminPageModel.sanitizedProviderRecord(row)[key])
    }
    row["name"] = "Renamed"
    XCTAssertTrue(NativeProviderInventory.acknowledges(plan, response: root([row])))
  }

  @MainActor func testRequestLimitsAndLaneChangesAreNotSearchableOrEditable() throws {
    var row = provider()
    row["maxConcurrency"] = 3
    row["maxAccounts"] = NSNull()
    row["maxRPM"] = 100
    row["queueWait"] = 50
    row["accountConcurrency"] = ["private-member": 2]
    row["keyList"] = [["id": "private-member", "on": true, "active": true] as Row]
    var snapshot = root([row])
    var gateway = try XCTUnwrap(snapshot["gateway"] as? Row)
    gateway["lanes"] = ["relay#private-member": ["busy": 2, "waiting": 3]]
    snapshot["gateway"] = gateway
    let before = NativeProviderInventory(snapshot)
    XCTAssertEqual(before.pool(for: "relay")?.rows(.full).count, 1)
    let sanitized = NativeAdminPageModel.sanitizedProviderResponse(snapshot, inventory: before)
    let serialized = try JSONSerialization.data(withJSONObject: sanitized)
    let visible = String(decoding: serialized, as: UTF8.self)
    var edit = draft(row)
    edit.name = "Renamed"
    row["maxConcurrency"] = 0; row["maxRPM"] = 2; row["queueWait"] = 12; row["noQueue"] = true
    row["accountConcurrency"] = ["private-member": 1]
    let after = NativeProviderInventory(root([row]), includePools: false)
    XCTAssertNil(after.limits(for: "relay"))
    XCTAssertNil(after.pool(for: "relay"))
    let request = try XCTUnwrap(before.plan(edit, operation: .save, refreshed: after))
    for field in ["gateway", "lanes", "busy", "waiting", "accountConcurrency", "maxConcurrency", "pluginConcurrency",
                  "maxAccounts", "pluginAccounts", "queueLimit", "queueWait", "noQueue", "maxRPM", "maxSessions", "firstToken", "private-member"] {
      XCTAssertNil(request.body[field])
      XCTAssertFalse(visible.contains(field))
    }
    row["name"] = "Renamed"
    XCTAssertTrue(NativeProviderInventory.acknowledges(request, response: root([row])))
  }

  @MainActor func testImageLimitsStayReadOnlyAndOutsideOrdinarySaves() throws {
    var row = provider()
    row["maxConcurrency"] = 3
    row["keyList"] = [["id": "private-member", "on": true, "active": true] as Row]
    row["maxImages"] = ["*": 8, "private-image-model": 12, "cleared-image-model": 0]
    row["imageSide"] = 1500
    let before = NativeProviderInventory(root([row]))
    let limits = try XCTUnwrap(before.limits(for: "relay"))
    XCTAssertEqual(limits.images, .init(general: 8, overrides: 1, side: 1500))
    XCTAssertTrue(limits.hasOtherLimits)
    XCTAssertFalse(limits.incomplete)
    // Concurrency is still the provider's own, unaffected by the image fields.
    XCTAssertEqual(limits.requests, .init(count: 3, source: .provider))
    XCTAssertEqual(before.pool(for: "relay")?.members.first?.lane?.limit, .init(count: 3, source: .provider))
    // Neither field, its keys or any model id reaches the anonymous record.
    let sanitized = NativeAdminPageModel.sanitizedProviderResponse(root([row]), inventory: before)
    let visible = String(decoding: try JSONSerialization.data(withJSONObject: sanitized), as: UTF8.self)
    for text in ["maxImages", "imageSide", "private-image-model", "cleared-image-model"] {
      XCTAssertFalse(visible.contains(text), text)
    }
    let visibleRow = ((sanitized as? Row)?["providers"] as? [Row])?.first ?? [:]
    let record = NativeAdminRecord.provider(id: "relay-0", title: "My Relay", values: visibleRow)
    XCTAssertTrue(NativeAdminRecord.matching([record], query: "private-image-model").isEmpty)
    XCTAssertTrue(NativeAdminRecord.matching([record], query: "image").isEmpty)
    XCTAssertEqual(NativeAdminRecord.matching([record], query: "Relay").count, 1)
    // Moving the image policy must not conflict with, or enter, a rename.
    var edit = draft(row)
    edit.name = "Renamed"
    row["maxImages"] = ["*": 6, "another-image-model": 3]
    row["imageSide"] = 0
    let after = NativeProviderInventory(root([row]), includePools: false)
    XCTAssertNil(after.limits(for: "relay"))
    let request = try XCTUnwrap(before.plan(edit, operation: .save, refreshed: after))
    XCTAssertEqual(request.path, "/api/provider/save")
    for field in ["maxImages", "imageSide", "another-image-model", "imageCaps", "gateway"] {
      XCTAssertNil(request.body[field], field)
    }
    let body = String(decoding: try JSONSerialization.data(withJSONObject: request.body), as: UTF8.self)
    XCTAssertFalse(body.contains("image"))
    row["name"] = "Renamed"
    XCTAssertTrue(NativeProviderInventory.acknowledges(request, response: root([row])))
    XCTAssertEqual(NativeProviderInventory(root([row])).limits(for: "relay")?.images,
                   .init(general: 6, overrides: 1, side: 0))
    // Older responses without the image fields gain nothing and stay quiet.
    var legacy = provider()
    legacy["maxConcurrency"] = 3
    let old = try XCTUnwrap(NativeProviderInventory(root([legacy])).limits(for: "relay"))
    XCTAssertNil(old.images)
    XCTAssertTrue(old.hasOtherLimits)
    XCTAssertFalse(old.incomplete)
    XCTAssertEqual(old.requests, .init(count: 3, source: .provider))
  }

  @MainActor func testPoolChangesNeverConflictWithOrEnterConfigurationWrites() throws {
    var row = provider()
    let estimate: Row = ["period": "day", "usd": 12, "spent": 3]
    row["takesOwnBalance"] = true
    row["keyList"] = [["on": true, "active": true, "rest": ["notice": true], "spend": estimate, "balance": ["left": 4]] as Row]
    let first = NativeProviderInventory(root([row]))
    var edit = draft(row)
    edit.name = "Renamed"
    let held: Row = ["period": "day", "usd": 12, "spent": 12, "held": true]
    let usage: Row = ["used": 82.5, "cap": 79.9, "free": ["example"]]
    row["keyList"] = [["on": true, "active": true, "spend": held, "balance": ["left": -1], "usageCap": true, "capHeld": usage] as Row]
    let latest = NativeProviderInventory(root([row]), includePools: false)
    XCTAssertEqual(NativeProviderInventory(root([row])).pool(for: "relay")?.members.first?.usage?.window?.description,
                   "窗口已用 82.5% · 上限 79.9%")
    XCTAssertEqual(first.pool(for: "relay")?.members.first?.balance?.state, .positive)
    XCTAssertEqual(NativeProviderInventory(root([row])).pool(for: "relay")?.rows(.balanceLow).map(\.id), ["key.1"])
    XCTAssertEqual(first.pool(for: "relay")?.rows(.notice).count, 1)
    XCTAssertEqual(first.pool(for: "relay")?.rows(.spendConfigured).first?.spend, .estimated(.day, .used(25)))
    XCTAssertEqual(NativeProviderInventory(root([row])).pool(for: "relay")?.rows(.spendHeld).map(\.id), ["key.1"])
    XCTAssertNil(latest.pool(for: "relay"))
    let plan = try XCTUnwrap(first.plan(edit, operation: .save, refreshed: latest))
    XCTAssertEqual(plan.path, "/api/provider/save")
    for field in ["account", "keyList", "spend", "keySpendCaps", "keyNoticeCount", "keyHeldCount", "keyModelNoticeCount", "keyRestCount",
                  "usageCap", "capHeld", "used", "free", "back", "takesOwnBalance", "balance", "keyOwnBalances", "left", "balanceAuth", "refill", "expiring"] {
      XCTAssertNil(plan.body[field])
    }
    row["name"] = "Renamed"
    XCTAssertTrue(NativeProviderInventory.acknowledges(plan, response: root([row])))
  }

  @MainActor func testLoginRestrictionsNeverEnterRoutingChangesOrInterfereWithSaving() throws {
    var row = provider()
    row["account"] = ["logins": [["user": "private-owner", "active": true, "on": true] as Row]]
    row["accountRests"] = ["private-owner": [["notice": true, "until": "0001-01-01T00:00:00Z"] as Row]]
    let before = NativeProviderInventory(root([row]))
    XCTAssertEqual(before.pool(for: "relay")?.rows(.notice).map(\.id), ["login.1"])
    var edit = draft(row)
    edit.routing = "order"
    row["accountRests"] = ["private-owner": [["model": "private-model", "until": "2999-01-01T00:00:00Z"]]]
    let reread = NativeProviderInventory(root([row]), includePools: false)
    let request = try XCTUnwrap(before.plan(edit, operation: .save, refreshed: reread))
    XCTAssertEqual(request.path, "/api/provider/route")
    XCTAssertEqual(request.body as? [String: String], ["id": "relay", "routing": "order"])
    XCTAssertNil(reread.pool(for: "relay"))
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

  @MainActor func testCanSetFirstProxyButNeverOverwritesOrClearsExistingProxy() throws {
    let row = provider(), inv = NativeProviderInventory(root([row]))
    var edited = draft(row)
    edited.proxy = "http://proxy.example.invalid"
    let request = try XCTUnwrap(inv.plan(edited, operation: .save, refreshed: inv))
    XCTAssertEqual(request.body["proxy"] as? String, "http://proxy.example.invalid")
    let response = request.body
    let encoded = try JSONSerialization.data(withJSONObject: response)
    let payload = try XCTUnwrap(try JSONSerialization.jsonObject(with: encoded) as? Row)
    XCTAssertEqual(payload["proxy"] as? String, "http://proxy.example.invalid")
    XCTAssertFalse(NativeProviderInventory.acknowledges(request, response: root([row])))
    var proxyRow = row
    proxyRow["proxy"] = "http://already-present.example.invalid"
    proxyRow["proxyConfigured"] = true
    let existing = draft(proxyRow)
    XCTAssertNil(NativeProviderInventory(root([proxyRow])).plan(existing, operation: .save,
                                                        refreshed: NativeProviderInventory(root([proxyRow]))))
    edited = existing
    edited.name = "Changed"
    let preserved = try XCTUnwrap(NativeProviderInventory(root([proxyRow])).plan(
      edited, operation: .save, refreshed: NativeProviderInventory(root([proxyRow]))))
    XCTAssertNil(preserved.body["proxy"])
    edited.proxy = "http://different.example.invalid"
    let protectedInventory = NativeProviderInventory(root([proxyRow]))
    XCTAssertNil(protectedInventory.plan(edited, operation: .save, refreshed: protectedInventory))
    var echo = row
    echo["proxy"] = "http://different.example.invalid"
    XCTAssertFalse(NativeProviderInventory.acknowledges(request, response: root([echo])))
    echo["proxy"] = request.body["proxy"]
    XCTAssertTrue(NativeProviderInventory.acknowledges(request, response: root([echo])))
  }

  @MainActor func testOnlyTheOriginalDraftAndCompleteSnapshotCanBePaired() {
    let row = provider()
    var edited = draft(row)
    edited.name = "Changed"
    for field in ["headers", "chosen", "unlisted", "proxy", "key", "fallback", "name", "routing", "match"] {
      var changed = row
      changed[field] = nil
      let replacement = NativeProviderInventory(root([changed]))
      XCTAssertNil(replacement.plan(edited, operation: .save, refreshed: replacement))
    }
    var updated = row
    updated["chosen"] = ["max"]
    let newer = NativeProviderInventory(root([updated]))
    XCTAssertNil(newer.plan(edited, operation: .save, refreshed: newer))
    updated["key"] = ["set": false, "masked": "••••"]
    XCTAssertNil(NativeProviderInventory(root([updated]))["relay"])
  }

  @MainActor func testSpecialProvidersRejectGenericEditsEvenWithValidEndpoints() {
    for patch in [["preset": "google-vertex"], ["preset": "remote-magpie"], ["vertex": [:]],
                  ["account": ["logins": []]], ["takesListOff": false], ["chat": "", "decide": "local"]] as [Row] {
      let row = provider().merging(patch) { _, new in new }
      let inventory = NativeProviderInventory(root([row]))
      var edited = draft(row)
      edited.name = "New"
      edited.chat = "https://example.invalid/chat"
      XCTAssertEqual(inventory["relay"]?.canEditConfig, false)
      XCTAssertNil(inventory.plan(edited, operation: .save, refreshed: inventory))
    }
  }

  @MainActor func testRetainedFallbackBecomingUnavailableBlocksRenameOrReordering() {
    var row = provider(), target = provider("target")
    row["fallback"] = ["group/next", "target/max"]
    let inv = NativeProviderInventory(root([row, target]))
    var edited = draft(row)
    edited.name = "Changed"
    target["off"] = true
    let stale = NativeProviderInventory(root([row, target]))
    XCTAssertNil(inv.plan(edited, operation: .save, refreshed: stale))
    edited.chain.move("target/max", up: true)
    XCTAssertNil(inv.plan(edited, operation: .save, refreshed: stale))
    edited.chain.remove("target/max")
    XCTAssertNotNil(inv.plan(edited, operation: .save, refreshed: stale))
    edited.chain.add("manual/model")
    XCTAssertNotNil(inv.plan(edited, operation: .save, refreshed: stale))
    XCTAssertNil(inv.plan(edited, operation: .save, refreshed: NativeProviderInventory(["providers": [row]])))
  }

  @MainActor func testUnchangedSettingsMustSurviveTheSaveResponse() throws {
    let row = provider(), inv = NativeProviderInventory(root([row]))
    var edited = draft(row)
    edited.name = "Updated"
    let request = try XCTUnwrap(inv.plan(edited, operation: .save, refreshed: inv))
    var echo = row
    echo["name"] = edited.name
    XCTAssertTrue(NativeProviderInventory.acknowledges(request, response: root([echo])))
    for (field, value) in ["match": [], "unlisted": false, "headers": ["X-Example": "different"], "chosen": [],
                           "routing": "", "affinity": "", "off": true, "proxy": "unexpected",
                           "key": ["set": true, "masked": "••••"]] as Row {
      var other = echo
      other[field] = value
      XCTAssertFalse(NativeProviderInventory.acknowledges(request, response: root([other])))
    }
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

  @MainActor func testRulePreviewSendsOnlyCatalogFactsAndNeverExpandsHandPicks() async throws {
    var row = provider()
    var catalog = try XCTUnwrap(row["models"] as? [Row])
    catalog[1]["free"] = true
    row["models"] = catalog
    let inv = NativeProviderInventory(root([row]))
    let rules = ["*a*", "free:relay/m*", "re:^a,b$", "!glm*"]
    var edited = draft(row)
    edited.picks.match = rules.joined(separator: "\n")
    XCTAssertNil(inv.plan(edited, operation: .save, refreshed: inv))
    var requests = 0
    let result = await NativeProviderPatternPreview.check(provider: "relay", rules: rules, in: inv, current: { true }) { body in
      requests += 1
      XCTAssertEqual(Set(body.keys), Set(["provider", "patterns", "models"]))
      XCTAssertEqual(body["provider"] as? String, "relay")
      XCTAssertEqual(body["patterns"] as? [String], rules)
      let sent = try XCTUnwrap(body["models"] as? [Row])
      XCTAssertEqual(sent.compactMap { $0["id"] as? String }, ["a,b", "max", "unused"])
      XCTAssertEqual(sent.compactMap { $0["free"] as? Bool }, [false, true, false])
      for item in sent { XCTAssertEqual(Set(item.keys), Set(["id", "free"])) }
      let matches = [["a,b", "max"], ["max"], ["a,b"], []]
      let echo: [Row] = rules.enumerated().map { index, rule in
        ["pattern": rule, "clean": rule, "models": matches[index]]
      }
      return ["patterns": echo]
    }
    XCTAssertEqual(requests, 1)
    guard case .checked(let preview) = result else { XCTFail("合法规则被拒绝"); return }
    XCTAssertEqual(preview.counts, [2, 1, 1, 0])
    XCTAssertEqual(preview.matched, Set(["a,b", "max"]))
    edited.picks.preview = preview
    let request = try XCTUnwrap(inv.plan(edited, operation: .save, refreshed: NativeProviderInventory(root([row]))))
    XCTAssertEqual(request.body["models"] as? [String], ["hidden", "a,b"])
    XCTAssertEqual(request.body["match"] as? [String], rules)
    let otherLoad = NativeProviderInventory(root([row]))
    XCTAssertNil(otherLoad.plan(edited, operation: .save, refreshed: otherLoad))
    XCTAssertFalse(preview.applies(to: "other", rules: rules, in: inv))
    edited.picks.match = "changed*"
    XCTAssertNil(edited.picks.preview)
    XCTAssertNil(inv.plan(edited, operation: .save, refreshed: inv))
    edited.picks.match = "m*"
    edited.picks.select(["max"])
    let handOnly = try XCTUnwrap(inv.plan(edited, operation: .save, refreshed: inv))
    XCTAssertNil(handOnly.body["match"])
    row["models"] = [["id": "max", "on": true, "free": 1]]
    XCTAssertNil(NativeProviderInventory(root([row]))["relay"])
  }

  @MainActor func testModelPickerStagesVerifiedRulesWithoutChangingParentUntilDone() async throws {
    let row = provider(), inv = NativeProviderInventory(root([row]))
    var parent = draft(row)
    let saved = parent.initialPicks.patterns
    var pending = parent.picks
    pending.ids = []
    pending.match = "  ma*  \n"
    XCTAssertNil(pending.stagedSelection(savedRules: saved, unadded: "", checking: false, verified: nil))
    let reply = await NativeProviderPatternPreview.check(provider: "relay", rules: pending.patterns,
                                                         in: inv, current: { true }) { body in
      XCTAssertEqual(body["patterns"] as? [String], ["ma*"])
      return ["patterns": [["pattern": "ma*", "clean": "ma*", "models": ["max"]] as Row]]
    }
    guard case .checked(let proof) = reply else { XCTFail("规则未通过校验"); return }
    XCTAssertNil(pending.stagedSelection(savedRules: saved, unadded: "", checking: true, verified: proof))
    XCTAssertNil(pending.stagedSelection(savedRules: saved, unadded: "unused", checking: false, verified: proof))
    let staged = try XCTUnwrap(pending.stagedSelection(savedRules: saved, unadded: "", checking: false, verified: proof))
    XCTAssertEqual(staged.match, "ma*")
    XCTAssertEqual(staged.preview, proof)
    XCTAssertTrue(staged.ids.isEmpty)
    XCTAssertNil(pending.preview)
    XCTAssertFalse(parent.hasChanges)
    XCTAssertNil(inv.plan(parent, operation: .save, refreshed: inv))
    pending.match = "other*"
    XCTAssertNil(pending.stagedSelection(savedRules: saved, unadded: "", checking: false, verified: proof))
    parent.picks = staged
    let plan = try XCTUnwrap(inv.plan(parent, operation: .save, refreshed: inv))
    XCTAssertEqual(plan.body["models"] as? [String], [])
    XCTAssertEqual(plan.body["match"] as? [String], ["ma*"])
    let reloaded = NativeProviderInventory(root([row]))
    XCTAssertNil(reloaded.plan(parent, operation: .save, refreshed: reloaded))
  }

  func testModelPickerKeepsUnchangedRulesAndStagesOnlyTheChosenMode() throws {
    var picks = NativeProviderPicks(["chosen": ["max"], "match": ["m*"]])
    func staged() -> NativeProviderPicks? {
      picks.stagedSelection(savedRules: ["m*"], unadded: "", checking: false, verified: nil)
    }
    let unchanged = try XCTUnwrap(staged())
    XCTAssertEqual(unchanged, picks)
    picks.match = "m*\nm*"
    XCTAssertNil(staged())
    picks.ids = []
    picks.match = ""
    XCTAssertNil(staged())
    picks.ids = ["max"]
    picks.match = "other*"
    for mode in NativeProviderPicks.Mode.allCases where mode != .explicit {
      picks.mode = mode
      let completed = try XCTUnwrap(staged())
      XCTAssertEqual(completed.mode, mode)
      XCTAssertTrue(completed.ids.isEmpty)
      XCTAssertTrue(completed.match.isEmpty)
      XCTAssertNil(completed.preview)
    }
    XCTAssertEqual(picks.ids, ["max"])
    XCTAssertEqual(picks.match, "other*")
  }

  @MainActor func testRuleOnlyEditMustBeCheckedAndZeroHitsAreNotAnEmptyRule() async throws {
    let row = provider(), inv = NativeProviderInventory(root([row]))
    var edited = draft(row)
    edited.picks.ids = []
    for text in ["re:(", "max", "not-found*"] {
      edited.picks.match = text
      XCTAssertNil(inv.plan(edited, operation: .save, refreshed: inv))
    }
    let response = await NativeProviderPatternPreview.check(provider: "relay", rules: ["not-found*"], in: inv, current: { true }) { _ in
      ["patterns": [["pattern": "not-found*", "clean": "not-found*", "models": [], "meant": "*", "meantModels": ["max"]] as Row]]
    }
    guard case .checked(let preview) = response else { XCTFail("零命中规则仍有效"); return }
    XCTAssertTrue(preview.matched.isEmpty)
    edited.picks.preview = preview
    let request = try XCTUnwrap(inv.plan(edited, operation: .save, refreshed: inv))
    XCTAssertEqual(request.body["match"] as? [String], ["not-found*"])
    XCTAssertEqual(request.body["models"] as? [String], [])
    edited.picks.match = ""
    XCTAssertNil(inv.plan(edited, operation: .save, refreshed: inv))
  }

  @MainActor func testInvalidOrStalePreviewCannotBeUsedAsVerification() async {
    let inv = NativeProviderInventory(root([provider()]))
    let rule = "free:*"
    let base: Row = ["pattern": rule, "clean": rule, "models": []]
    let patches: [Row] = [["pattern": "changed*"], ["clean": "*"], ["clean": NSNull()], ["models": [1]],
                          ["models": ["unrelated"]], ["models": ["max"]], ["refused": "id", "error": "private"],
                          ["refused": "regexp", "error": "private"], ["refused": NSNull()], ["error": "private"]]
    for patch in patches {
      let bad = base.merging(patch) { _, value in value }
      let result = await NativeProviderPatternPreview.check(provider: "relay", rules: [rule], in: inv, current: { true }) { _ in
        ["patterns": [bad]]
      }
      if case .checked = result { XCTFail("异常响应不可用作保存凭据") }
      if case .refused(let message) = result { XCTAssertFalse(message.contains("private")) }
    }
    for models in [["max", "max"], ["max", "a,b"]] {
      let result = await NativeProviderPatternPreview.check(provider: "relay", rules: ["*"], in: inv, current: { true }) { _ in
        ["patterns": [["pattern": "*", "clean": "*", "models": models] as Row]]
      }
      XCTAssertEqual(result, .unavailable)
    }
    var current = true, sends = 0
    let stale = await NativeProviderPatternPreview.check(provider: "relay", rules: [rule], in: inv, current: { current }) { _ in
      sends += 1
      current = false
      return ["patterns": [base]]
    }
    XCTAssertEqual(stale, .stale)
    for rules in [[], [rule, rule], (0...64).map { "\($0)*" }] {
      let check = await NativeProviderPatternPreview.check(provider: "relay", rules: rules, in: inv, current: { true }) { _ in
        sends += 1; return NSNull()
      }
      if case .checked = check { XCTFail("规则数量不合法") }
    }
    XCTAssertEqual(sends, 1)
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
