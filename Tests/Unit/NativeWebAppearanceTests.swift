import Foundation
import XCTest
@testable import Magpie

final class NativeWebAppearanceTests: XCTestCase {
  private var snapshot: [String: Any] {
    ["theme": "system", "lang": "zh", "tray": "panel", "currency": "provider",
     "noBird": true, "noSavings": false, "noSavingsPanel": true, "dayStart": 5,
     "builtins": [["id": "gateway"]], "onNetwork": true, "mtls": true]
  }

  func testAppearanceDefaultsAndPresets() throws {
    let defaults = try XCTUnwrap(NativeWebAppearance(snapshot))
    XCTAssertEqual(defaults.theme, .system)
    XCTAssertEqual(defaults.contrast, .system)
    XCTAssertEqual(defaults.language, .zh)
    XCTAssertEqual(defaults.accent, "")
    XCTAssertEqual(defaults.accentTitle, "默认")
    XCTAssertEqual(NativeWebAppearance.Language.allCases.map(\.rawValue),
                   ["system", "en", "zh", "zh-TW", "ja", "de", "ko"])
    XCTAssertEqual(NativeWebAppearance.presets.map { $0.hex },
                   ["", "#2563eb", "#0d9488", "#16a34a", "#ea580c", "#db2777", "#52525b"])
    let custom = try XCTUnwrap(NativeWebAppearance(["theme": "light", "contrast": "normal", "lang": "ja", "accent": "#aB02Ff"]))
    XCTAssertEqual(custom.theme, .light)
    XCTAssertEqual(custom.contrast, .normal)
    XCTAssertEqual(custom.language, .ja)
    XCTAssertEqual(custom.accent, "#ab02ff")
    XCTAssertEqual(custom.accentTitle, "#AB02FF")
    XCTAssertEqual(try XCTUnwrap(NativeWebAppearance(["theme": "dark"])).language, .system)
  }

  func testAppearanceRejectsMalformedAndUnrecognizedFields() {
    XCTAssertNil(NativeWebAppearance([:]))
    for value: Any in ["other", "", NSNull(), 0, true] as [Any] {
      XCTAssertNil(NativeWebAppearance(["theme": value]))
    }
    for value: Any in ["high", "system", NSNull(), true, 1] as [Any] {
      XCTAssertNil(NativeWebAppearance(["theme": "dark", "contrast": value]))
    }
    for value: Any in ["", "zh-Hans", "fr", NSNull(), true, 1] as [Any] {
      XCTAssertNil(NativeWebAppearance(["theme": "dark", "lang": value]))
    }
    for value: Any in ["#abc", "112233", "#001122ff", "#12abz0", "#11aa22\n", "＃112233", "#12🌐", "#-12345", NSNull(), 0, ["rgb": 1]] as [Any] {
      XCTAssertNil(NativeWebAppearance(["theme": "dark", "accent": value]))
    }
  }

  @MainActor
  func testAppearanceMergesFreshSnapshotWithoutDerivedFields() throws {
    let original = try XCTUnwrap(NativeWebAppearance(snapshot))
    var next = original
    next.theme = .dark
    next.contrast = .more
    next.language = .ja
    next.accent = "#2563eb"
    let edit = NativeAdminPageModel.SettingsEdit.appearance(from: original, to: next)
    var fresh = snapshot
    fresh["noBird"] = false
    fresh["dayStart"] = 8
    let body = try XCTUnwrap(NativeAdminPageModel.settingsPatchBody(current: fresh, edit: edit))
    XCTAssertEqual(body["theme"] as? String, "dark")
    XCTAssertEqual(body["contrast"] as? String, "more")
    XCTAssertEqual(body["accent"] as? String, "#2563eb")
    XCTAssertEqual(body["lang"] as? String, "ja")
    XCTAssertEqual(body["dayStart"] as? Int, 8)
    XCTAssertEqual(body["noBird"] as? Bool, false)
    XCTAssertEqual(body["currency"] as? String, "provider")
    for key in ["noSavings", "noSavingsPanel", "builtins", "onNetwork", "mtls"] {
      XCTAssertNil(body[key])
    }
    XCTAssertTrue(NativeAdminPageModel.settingsEditConfirmed(edit, by: body))
    XCTAssertFalse(NativeAdminPageModel.settingsEditConfirmed(edit, by: fresh))
    XCTAssertFalse(NativeAdminPageModel.settingsEditConfirmed(edit, by: ["theme": "dark"]))
  }

  @MainActor
  func testAppearanceResetUsesExplicitEmptyValuesAndAcceptsOmittedDefaults() throws {
    var current = snapshot
    current["contrast"] = "more"
    current["accent"] = "#0D9488"
    let original = try XCTUnwrap(NativeWebAppearance(current))
    let defaults = try XCTUnwrap(NativeWebAppearance(snapshot))
    let edit = NativeAdminPageModel.SettingsEdit.appearance(from: original, to: defaults)
    let body = try XCTUnwrap(NativeAdminPageModel.settingsPatchBody(current: current, edit: edit))
    XCTAssertEqual(body["contrast"] as? String, "")
    XCTAssertEqual(body["accent"] as? String, "")
    XCTAssertTrue(NativeAdminPageModel.settingsEditConfirmed(edit, by: snapshot))
    XCTAssertFalse(NativeAdminPageModel.settingsEditConfirmed(edit, by: current))
  }

  @MainActor
  func testAppearanceRejectsConflictsAndInvalidEdits() throws {
    let original = try XCTUnwrap(NativeWebAppearance(snapshot))
    var next = original
    next.theme = .dark
    var updated = snapshot
    updated["accent"] = "#0d9488"
    XCTAssertNil(NativeAdminPageModel.settingsPatchBody(current: updated, edit: .appearance(from: original, to: next)))
    updated = snapshot
    updated["lang"] = "de"
    XCTAssertNil(NativeAdminPageModel.settingsPatchBody(current: updated, edit: .appearance(from: original, to: next)))
    XCTAssertNil(NativeAdminPageModel.settingsPatchBody(current: snapshot, edit: .appearance(from: original, to: original)))
    next.accent = "#012345ff"
    XCTAssertNil(NativeAdminPageModel.settingsPatchBody(current: snapshot, edit: .appearance(from: original, to: next)))
    for key in ["theme", "lang", "tray", "currency"] {
      var incomplete = snapshot
      incomplete.removeValue(forKey: key)
      XCTAssertNil(NativeAdminPageModel.settingsPatchBody(current: incomplete, key: "noBird", value: false))
      incomplete[key] = "unsupported"
      XCTAssertFalse(NativeAdminPageModel.settingsSnapshotIsCompatible(incomplete))
    }
  }

  @MainActor
  func testQuotaLeftUsesDedicatedBooleanOnlyContractAndStrictReceipt() throws {
    let current = snapshot
    XCTAssertTrue(NativeAdminPageModel.settingsSnapshotIsCompatible(current))
    XCTAssertNil(current["quotaLeft"])
    XCTAssertEqual(NativeAdminPageModel.quotaLeftValue(current), false)

    let turnOn = try XCTUnwrap(NativeAdminPageModel.quotaLeftRequestBody(current: current, from: false, to: true))
    XCTAssertEqual(Set(turnOn.keys), ["on"])
    XCTAssertEqual(turnOn["on"] as? Bool, true)
    XCTAssertNil(NativeAdminPageModel.settingsPatchBody(current: current, edit: .quotaLeft(from: false, to: true)))
    let onReceipt = current.merging(["quotaLeft": true]) { _, new in new }
    XCTAssertTrue(NativeAdminPageModel.settingsEditConfirmed(.quotaLeft(from: false, to: true), by: onReceipt))
    XCTAssertFalse(NativeAdminPageModel.settingsEditConfirmed(.quotaLeft(from: false, to: true), by: current))

    let turnOff = try XCTUnwrap(NativeAdminPageModel.quotaLeftRequestBody(current: onReceipt, from: true, to: false))
    XCTAssertEqual(Set(turnOff.keys), ["on"])
    XCTAssertEqual(turnOff["on"] as? Bool, false)
    XCTAssertTrue(NativeAdminPageModel.settingsEditConfirmed(.quotaLeft(from: true, to: false), by: current))
    XCTAssertFalse(NativeAdminPageModel.settingsEditConfirmed(.quotaLeft(from: true, to: false), by: onReceipt))
    XCTAssertNil(NativeAdminPageModel.quotaLeftRequestBody(current: current, from: false, to: false))
    XCTAssertNil(NativeAdminPageModel.quotaLeftRequestBody(current: onReceipt, from: false, to: true))

    for value: Any in [0, 1, NSNull(), "true", [true], ["on": true]] as [Any] {
      let invalid = current.merging(["quotaLeft": value]) { _, new in new }
      XCTAssertNil(NativeAdminPageModel.quotaLeftValue(invalid))
      XCTAssertFalse(NativeAdminPageModel.settingsSnapshotIsCompatible(invalid))
      XCTAssertNil(NativeAdminPageModel.quotaLeftRequestBody(current: invalid, from: false, to: true))
      XCTAssertFalse(NativeAdminPageModel.settingsEditConfirmed(.quotaLeft(from: false, to: true), by: invalid))
    }
    for key in ["theme", "lang", "tray", "currency"] {
      var incomplete = current
      incomplete.removeValue(forKey: key)
      XCTAssertFalse(NativeAdminPageModel.settingsSnapshotIsCompatible(incomplete))
      XCTAssertNil(NativeAdminPageModel.quotaLeftRequestBody(current: incomplete, from: false, to: true))
    }
    var ordinary = current
    ordinary["quotaLeft"] = true
    ordinary["noBird"] = false
    ordinary["dayStart"] = 9
    XCTAssertNil(NativeAdminPageModel.settingsPatchBody(current: ordinary, key: "quotaLeft", value: false))
    XCTAssertEqual(NativeAdminPageModel.safeSettingsToggles(ordinary).count, 5)
    XCTAssertFalse(NativeAdminPageModel.safeSettingsToggles(ordinary).contains { $0.id == "quotaLeft" })
    XCTAssertEqual(ordinary["noBird"] as? Bool, false)
    XCTAssertEqual(ordinary["dayStart"] as? Int, 9)
  }

  @MainActor
  func testTogglePreservesAppearanceRejectsNumbersAndChecksReceipt() throws {
    var current = snapshot
    current["accent"] = "#123ABC"
    current["contrast"] = "normal"
    let edit = NativeAdminPageModel.SettingsEdit.toggle(key: "noBird", value: false)
    var body = try XCTUnwrap(NativeAdminPageModel.settingsPatchBody(current: current, edit: edit))
    XCTAssertEqual(body["theme"] as? String, "system")
    XCTAssertEqual(body["contrast"] as? String, "normal")
    XCTAssertEqual(body["accent"] as? String, "#123ABC")
    XCTAssertNil(body["noSavings"])
    XCTAssertFalse(NativeAdminPageModel.settingsEditConfirmed(edit, by: current))
    body.removeValue(forKey: "noBird")
    XCTAssertTrue(NativeAdminPageModel.settingsEditConfirmed(edit, by: body))
    for key in ["theme", "contrast", "accent", "noSavings", "mtls"] {
      XCTAssertNil(NativeAdminPageModel.settingsPatchBody(current: current, key: key, value: true))
    }
    for value in [0, 1, "true", NSNull(), ["raw": 1]] as [Any] {
      current["noBird"] = value
      XCTAssertTrue(NativeAdminPageModel.sanitizedSettingsResponse(current) is NSNull)
      XCTAssertNil(NativeAdminPageModel.settingsPatchBody(current: current, edit: edit))
      XCTAssertFalse(NativeAdminPageModel.settingsEditConfirmed(edit, by: current))
    }
  }
}
