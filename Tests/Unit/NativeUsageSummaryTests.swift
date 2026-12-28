import Foundation
import WebKit
import XCTest
@testable import Magpie

final class NativeUsageSummaryTests: XCTestCase {
  private let empty: String = #"{"period":"today","calls":0,"errors":0,"input":0,"output":0,"cache_read":0,"cache_write":0,"models":[]}"#

  @MainActor
  func testNativeAdminSensitiveFieldNamesAreNeverDisplayable() {
    for field in ["key", "apiKey", "clientKey", "secretAccessKey", "password", "authorization", "cookie", "refreshToken", "privateKey"] {
      XCTAssertTrue(NativeAdminPageModel.isSensitive(field), field)
    }
    for field in ["name", "status", "models", "updatedAt"] {
      XCTAssertFalse(NativeAdminPageModel.isSensitive(field), field)
    }
  }

  func testGatewaySummary() throws {
    let json: String = #"""
    {"period":"7d","since":"2026-11-01T00:00:00+08:00","bucket":"day",
     "calls":10,"errors":2,"retried":1,"input":80,"output":20,"cache_read":60,
     "cache_write":40,"cache_unknown":30,"reasoning":4,"series":[],"agents":[],
     "models":[{"name":"One","model":"a","calls":2,"sub":"omitted"},
               {"name":"One","model":"a","calls":3},{"model":"Two","calls":3},
               {"name":"B","calls":1},{"name":"A","calls":1}]}
    """#
    let value: NativeUsageSnapshot = try NativeUsageSnapshot.decode(json, for: .week)
    XCTAssertEqual([value.calls, value.errors, value.input, value.output, value.cacheRead, value.cacheWrite], [10, 2, 80, 20, 60, 40])
    XCTAssertEqual(value.hitRate, 0.4)
    XCTAssertEqual(value.ranking.map(\.name), ["One", "Two", "A"])
    XCTAssertEqual(value.ranking.map(\.calls), [5, 3, 1])
    XCTAssertFalse(value.isEmpty)
  }

  func testPeriodsAndEmpty() throws {
    XCTAssertEqual(NativeUsagePeriod.allCases.map(\.rawValue), ["today", "7d", "30d"])
    let value: NativeUsageSnapshot = try NativeUsageSnapshot.decode(empty, for: .today)
    XCTAssertTrue(value.isEmpty)
    XCTAssertNil(value.hitRate)
    XCTAssertTrue(value.ranking.isEmpty)
    XCTAssertThrowsError(try NativeUsageSnapshot.decode(empty, for: .month))
  }

  func testInvalidTotals() {
    for number: String in ["true", "null", "-1", "1.5", "9007199254740992", "\"0\""] {
      let json: String = empty.replacingOccurrences(of: "\"calls\":0", with: "\"calls\":\(number)")
      XCTAssertThrowsError(try NativeUsageSnapshot.decode(json, for: .today))
    }
    XCTAssertThrowsError(try NativeUsageSnapshot.decode("{}", for: .today))
  }

  func testInstanceBoundary() throws {
    let base: NativeUsageEndpoint = try XCTUnwrap(NativeUsageEndpoint(URL(string: "https://example.invalid:443/magpie/?view=usage#tab")))
    XCTAssertEqual(base.base, "https://example.invalid/magpie")
    XCTAssertNotEqual(base, NativeUsageEndpoint(URL(string: "https://example.invalid/other")))
    XCTAssertNotEqual(base, NativeUsageEndpoint(URL(string: "https://example.invalid:4430/magpie")))
    XCTAssertNil(NativeUsageEndpoint(URL(string: "file:///page")))
  }
}

extension NativeUsageSummaryTests {
  @MainActor
  func testIsolatedSummaryRequestAndProjection() async throws {
    let configuration: WKWebViewConfiguration = WKWebViewConfiguration()
    configuration.websiteDataStore = .nonPersistent()
    let web: WKWebView = WKWebView(frame: .zero, configuration: configuration)
    let ready: XCTestExpectation = expectation(description: "加载本地用量页面")
    let observer: UsagePageObserver = UsagePageObserver(ready)
    web.navigationDelegate = observer
    web.loadHTMLString("<body class='web window'></body>", baseURL: nil)
    await fulfillment(of: [ready], timeout: 45)
    withExtendedLifetime(observer) {}
    let script: String = """
    const location = new URL('http://127.0.0.1:8080/demo/')
    const fetch = async (url, options) => {
      if (url !== location.href + 'api/usage?period=30d&tz=Asia%2FShanghai' ||
          options.mode !== 'same-origin' || options.redirect !== 'error' ||
          options.referrerPolicy !== 'no-referrer' || options.method !== 'GET') throw new Error()
      return {
        url, ok: true, redirected: false, headers: new Headers({'Content-Type':'application/json'}),
        json: async () => ({period, calls: 1, errors: 0, input: 3, output: 5, cache_read: 0, cache_write: 0,
          accounts: ['omitted'], sessions: ['omitted'], models: [{name: 'A', sub: 'omitted', calls: 1}]})
      }
    }
    \(NativeUsageEndpoint.script)
    """
    let arguments: [String: Any] = ["base": "http://127.0.0.1:8080/demo", "period": "30d", "zone": "Asia/Shanghai"]
    let raw: Any? = try await web.magpieScript(script, arguments: arguments)
    let json: String = try XCTUnwrap(raw as? String)
    XCTAssertFalse(json.contains("omitted"))
    let value: NativeUsageSnapshot = try NativeUsageSnapshot.decode(json, for: .month)
    XCTAssertEqual(value.ranking, [.init(name: "A", calls: 1)])
    XCTAssertEqual(value.input, 3)
  }
}

@MainActor
private final class UsagePageObserver: NSObject, WKNavigationDelegate {
  private let ready: XCTestExpectation

  init(_ ready: XCTestExpectation) {
    self.ready = ready
    super.init()
  }

  func webView(_ webView: WKWebView, didCommit navigation: WKNavigation!) {
    ready.fulfill()
  }
}

extension NativeUsageSummaryTests {
  @MainActor
  func testHeatmapBridgeKeepsCivilDatesAndCountsOnly() async throws {
    let configuration = WKWebViewConfiguration()
    configuration.websiteDataStore = .nonPersistent()
    let web = WKWebView(frame: .zero, configuration: configuration)
    let ready = expectation(description: "用量热力图测试页就绪")
    let observer = UsagePageObserver(ready)
    web.navigationDelegate = observer
    web.loadHTMLString("<body class='web window'></body>", baseURL: URL(string: "http://127.0.0.1:8080/demo/"))
    await fulfillment(of: [ready], timeout: 45)
    withExtendedLifetime(observer) {}
    let script = """
    const fetch = async (url, options) => {
      if (url !== 'http://127.0.0.1:8080/demo/api/usage/heatmap' || options.method !== 'GET' ||
          options.credentials !== 'same-origin' || options.redirect !== 'error') throw new Error('unexpected heatmap request')
      const fixture = {from:'2024-01-01',to:'2025-01-05',identity:'private-marker',
        days:[{date:'2024-12-31',calls:3,tokens:4,cost:10,provider:'private-marker',unpriced:2}]}
      return {url, status:200, redirected:false, headers:new Headers({'Content-Type':'application/json'}),
        text:async () => JSON.stringify(fixture)}
    }
    \(NativeAdminAPI.sameOriginScript)
    """
    let raw = try await web.magpieScript(script, arguments: [
      "base":"http://127.0.0.1:8080/demo", "path":"/api/usage/heatmap", "query":"", "method":"GET", "body":NSNull()
    ])
    let text = try XCTUnwrap(raw as? String)
    for key in ["private-marker", "cost", "unpriced", "identity", "provider"] { XCTAssertFalse(text.contains(key)) }
    let envelope = try XCTUnwrap(try JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any])
    let body = try XCTUnwrap(envelope["body"] as? String)
    let projection = try JSONSerialization.jsonObject(with: Data(body.utf8))
    let result = try XCTUnwrap(NativeUsageHeatmap(projection: projection))
    XCTAssertEqual(result.days[365].calls, 3)
    XCTAssertEqual(result.tokens, 4)
  }

  @MainActor
  func testSessionOverviewCountsOnlyBeforeCrossingWebKitBridge() async throws {
    let configuration = WKWebViewConfiguration()
    configuration.websiteDataStore = .nonPersistent()
    let web = WKWebView(frame: .zero, configuration: configuration)
    let ready = expectation(description: "会话统计页就绪")
    let observer = UsagePageObserver(ready)
    web.navigationDelegate = observer
    web.loadHTMLString("<body class='web window'></body>", baseURL: URL(string: "http://127.0.0.1:8080/demo/"))
    await fulfillment(of: [ready], timeout: 45)
    withExtendedLifetime(observer) {}
    let script = """
    const fetch = async (url, options) => {
      if (url !== 'http://127.0.0.1:8080/demo/api/sessions/overview?days=1' ||
          options.method !== 'GET' || options.credentials !== 'same-origin' || options.redirect !== 'error') throw new Error('unexpected overview request')
      const fixture = {count:1, median:12, p90:12, days:[1], messages:[2], output:[4],
        top:{tokens:[{cwd:'private-marker', title:'private-marker'}]}, tools:{top:['private-marker']},
        shape:{messages:{edges:[1,6,16,31,61,121],counts:[1,0,0,0,0,0],total:1,extra:'private-marker'}}}
      return {url, status:200, redirected:false, headers:new Headers({'Content-Type':'application/json'}),
        text:async () => JSON.stringify(fixture)}
    }
    \(NativeAdminAPI.sameOriginScript)
    """
    let raw = try await web.magpieScript(script, arguments: [
      "base":"http://127.0.0.1:8080/demo", "path":"/api/sessions/overview", "query":"days=1",
      "method":"GET", "body":NSNull()
    ])
    let text = try XCTUnwrap(raw as? String)
    XCTAssertFalse(text.contains("private-marker"))
    let envelope = try XCTUnwrap(try JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any])
    let body = try XCTUnwrap(envelope["body"] as? String)
    let projection = try JSONSerialization.jsonObject(with: Data(body.utf8))
    let result = try XCTUnwrap(NativeSessionOverview(projection: projection, period: .today))
    XCTAssertEqual(result.distributions[.messages]?.samples, 1)
    XCTAssertEqual(result.output, 4)
  }

  @MainActor
  func testNativeAdminTransportStaysSameOriginAndPreservesMethodAndQuery() async throws {
    let configuration = WKWebViewConfiguration()
    configuration.websiteDataStore = .nonPersistent()
    let web = WKWebView(frame: .zero, configuration: configuration)
    let ready = expectation(description: "管理页面就绪")
    let observer = UsagePageObserver(ready)
    web.navigationDelegate = observer
    web.loadHTMLString("<body class='web window'></body>", baseURL: URL(string: "http://127.0.0.1:8080/demo/"))
    await fulfillment(of: [ready], timeout: 45)
    withExtendedLifetime(observer) {}
    let script = """
    const fetch = async (url, options) => {
      if (url !== 'http://127.0.0.1:8080/demo/api/providers?view=all' ||
          options.method !== 'POST' || options.mode !== 'same-origin' ||
          options.credentials !== 'same-origin' || options.redirect !== 'error' ||
          options.headers['Content-Type'] !== 'application/json' || options.body !== '{\"enabled\":true}') throw new Error('request escaped its contract')
      return {url, status: 200, redirected: false,
        headers: new Headers({'Content-Type':'application/json'}), text: async () => '{\"ok\":true}'}
    }
    \(NativeAdminAPI.sameOriginScript)
    """
    let raw = try await web.magpieScript(script, arguments: [
      "base":"http://127.0.0.1:8080/demo", "path":"/api/providers", "query":"view=all",
      "method":"POST", "body":"{\"enabled\":true}"
    ])
    let envelope = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(try XCTUnwrap(raw as? String).utf8)) as? [String: Any])
    XCTAssertEqual(envelope["status"] as? Int, 200)
    XCTAssertEqual(envelope["body"] as? String, "{\"ok\":true}")
  }

  @MainActor
  func testGroupPatternBridgeKeepsOnlyRuleTextAndAnonymousCounts() async throws {
    let configuration = WKWebViewConfiguration()
    configuration.websiteDataStore = .nonPersistent()
    let web = WKWebView(frame: .zero, configuration: configuration)
    let ready = expectation(description: "组规则桥接测试页就绪")
    let observer = UsagePageObserver(ready)
    web.navigationDelegate = observer
    web.loadHTMLString("<body class='web window'></body>", baseURL: URL(string: "http://127.0.0.1:8080/demo/"))
    await fulfillment(of: [ready], timeout: 45)
    withExtendedLifetime(observer) {}
    let fixture = """
    const fetch = async (url, options) => {
      if (url.endsWith('/api/groups')) {
        if (options.method !== 'GET' || options.credentials !== 'same-origin' || options.redirect !== 'error') throw new Error('bad group snapshot request')
        return {url, status:200, redirected:false, headers:new Headers({'Content-Type':'application/json'}),
          text:async () => JSON.stringify({groups:[{id:'private-group-0',name:'private-name-0',match:[]},
            {id:'private-group-1',name:'private-name-1',members:['private-member'],match:['re:alpha.*'],matched:['private-model']}]})}
      }
      if (url.endsWith('/api/groups/patterns')) {
        if (options.method !== 'POST' || options.credentials !== 'same-origin' || options.redirect !== 'error' ||
            options.headers['Content-Type'] !== 'application/json' ||
            !['{"patterns":["re:alpha.*"]}', '{"patterns":["private-id"]}'].includes(options.body)) throw new Error('bad pattern preview request')
        const refused = options.body === '{"patterns":["private-id"]}'
        return {url, status:200, redirected:false, headers:new Headers({'Content-Type':'application/json'}),
          text:async () => JSON.stringify({patterns:[refused
            ? {pattern:'private-id',refused:'id',error:'private-error',models:['private-model'],meantModels:['private-meant']}
            : {pattern:'re:alpha.*',clean:'re:alpha.*',models:['private-model-1','private-model-2'],
              meant:'private-meant',meantModels:['private-model-3'],extra:'private-error'}]})}
      }
      throw new Error('unexpected URL')
    }
    """
    let getRaw = try await web.magpieScript(fixture + "\n" + NativeAdminAPI.sameOriginScript, arguments: [
      "base":"http://127.0.0.1:8080/demo", "path":"/api/groups", "query":"", "method":"GET", "body":NSNull(),
      "groupPatternIndex":1
    ])
    let getText = try XCTUnwrap(getRaw as? String)
    for marker in ["private-group", "private-name", "private-member", "private-model"] { XCTAssertFalse(getText.contains(marker)) }
    let getEnvelope = try XCTUnwrap(try JSONSerialization.jsonObject(with: Data(getText.utf8)) as? [String: Any])
    let getBody = try XCTUnwrap(getEnvelope["body"] as? String)
    let snapshot = try XCTUnwrap(try JSONSerialization.jsonObject(with: Data(getBody.utf8)) as? [String: Any])
    XCTAssertEqual(snapshot["patterns"] as? [String], ["re:alpha.*"])
    XCTAssertEqual(snapshot["unsupported"] as? Bool, false)

    let requestBody = String(data: try JSONSerialization.data(withJSONObject: ["patterns": ["re:alpha.*"]],
                                                               options: [.sortedKeys]), encoding: .utf8)
    let postRaw = try await web.magpieScript(fixture + "\n" + NativeAdminAPI.sameOriginScript, arguments: [
      "base":"http://127.0.0.1:8080/demo", "path":"/api/groups/patterns", "query":"", "method":"POST",
      "body":try XCTUnwrap(requestBody), "groupPatternIndex":NSNull()
    ])
    let postText = try XCTUnwrap(postRaw as? String)
    for marker in ["private-model", "private-meant", "private-error", "models"] { XCTAssertFalse(postText.contains(marker)) }
    let postEnvelope = try XCTUnwrap(try JSONSerialization.jsonObject(with: Data(postText.utf8)) as? [String: Any])
    let postBody = try XCTUnwrap(postEnvelope["body"] as? String)
    let projection = try XCTUnwrap(try JSONSerialization.jsonObject(with: Data(postBody.utf8)) as? [String: Any])
    let results = try XCTUnwrap(projection["results"] as? [[String: Any]])
    XCTAssertEqual(results.count, 1)
    XCTAssertEqual(results.first?["index"] as? Int, 0)
    XCTAssertEqual(results.first?["state"] as? String, "matched")
    XCTAssertEqual(results.first?["count"] as? Int, 2)

    let refusalRaw = try await web.magpieScript(fixture + "\n" + NativeAdminAPI.sameOriginScript, arguments: [
      "base":"http://127.0.0.1:8080/demo", "path":"/api/groups/patterns", "query":"", "method":"POST",
      "body":"{\"patterns\":[\"private-id\"]}", "groupPatternIndex":NSNull()
    ])
    let refusalText = try XCTUnwrap(refusalRaw as? String)
    for marker in ["private-id", "private-model", "private-meant", "private-error", "models", "error"] {
      XCTAssertFalse(refusalText.contains(marker))
    }
    let refusalEnvelope = try XCTUnwrap(try JSONSerialization.jsonObject(with: Data(refusalText.utf8)) as? [String: Any])
    let refusalBody = try XCTUnwrap(refusalEnvelope["body"] as? String)
    let refusalProjection = try XCTUnwrap(try JSONSerialization.jsonObject(with: Data(refusalBody.utf8)) as? [String: Any])
    let refusalRows = try XCTUnwrap(refusalProjection["results"] as? [[String: Any]])
    XCTAssertEqual(refusalRows.count, 1)
    XCTAssertEqual(Set(refusalRows[0].keys), Set(["index", "state"]))
    XCTAssertEqual(refusalRows[0]["index"] as? Int, 0)
    XCTAssertEqual(refusalRows[0]["state"] as? String, "id")
  }

  @MainActor
  func testNativeAdminTransportRejectsRedirectResponses() async throws {
    let configuration = WKWebViewConfiguration()
    configuration.websiteDataStore = .nonPersistent()
    let web = WKWebView(frame: .zero, configuration: configuration)
    let ready = expectation(description: "管理页面就绪")
    let observer = UsagePageObserver(ready)
    web.navigationDelegate = observer
    web.loadHTMLString("<body class='web window'></body>", baseURL: URL(string: "http://127.0.0.1:8080/demo/"))
    await fulfillment(of: [ready], timeout: 45)
    withExtendedLifetime(observer) {}
    let script = """
    const fetch = async url => ({url, status: 200, redirected: true,
      headers: new Headers({'Content-Type':'application/json'}), text: async () => '{\"secret\":\"hidden\"}'})
    \(NativeAdminAPI.sameOriginScript)
    """
    let raw = try await web.magpieScript(script, arguments: [
      "base":"http://127.0.0.1:8080/demo", "path":"/api/providers", "query":"",
      "method":"GET", "body":NSNull()
    ])
    XCTAssertNil(raw as? String)
  }

}

extension NativeUsageSummaryTests {
  @MainActor
  func testProviderDraftPreservesUnknownFieldsAndNeverSendsMaskedKey() {
    let record = NativeAdminRecord(id: "relay-0", title: "Relay", subtitle: "", values: [
      "id": "relay", "name": "Relay", "preset": "custom",
      "chat": "https://old.example/v1", "responses": "", "anthropic": "",
      "proxyConfigured": true,
      "key": ["set": true, "masked": "sk-••••"],
      "chosen": ["m1", "m2"], "routing": "smart", "affinity": "conversation",
      "searches": true, "pinUpstream": true, "countFree": false, "unredacted": false, "off": false,
      "headersConfigured": true, "futureField": "must stay on server"
    ])
    var draft = NativeProviderDraft(record: record)
    draft.name = "Relay renamed"
    draft.apiKey = ""
    draft.models = "m1\nm3"
    let body = draft.requestBody()
    XCTAssertEqual(body["name"] as? String, "Relay renamed")
    XCTAssertEqual(body["models"] as? [String], ["m1", "m3"])
    XCTAssertNil(body["key"])
    XCTAssertNil(body["futureField"])
    XCTAssertEqual(draft.proxy, "")
    XCTAssertNil(body["proxy"], "Server preserves the existing proxy when the patch omits it")
    XCTAssertTrue(NativeAdminPageModel.isSensitive("headers"))
    XCTAssertTrue(NativeAdminPageModel.isSensitive("proxy"))
    XCTAssertTrue(NativeAdminPageModel.isSensitive("shared"))
    XCTAssertTrue(NativeAdminPageModel.isSensitive("transcript"))
    XCTAssertEqual(body["searches"] as? Bool, true)
    XCTAssertEqual(body["pinUpstream"] as? Bool, true)
    XCTAssertNil(body["headers"])
    XCTAssertNil(body["replyHeaders"])
    XCTAssertTrue(draft.hasChanges)
  }

}

extension NativeUsageSummaryTests {
  @MainActor
  func testProviderNameEditDoesNotClearUneditedModelSelection() {
    let record = NativeAdminRecord(id: "relay-1", title: "Relay", subtitle: "", values: [
      "id": "relay", "name": "Relay", "preset": "custom",
      "chosen": ["m1", "m2"], "models": [["id": "catalog-model", "name": "Catalog Model"]],
      "searches": true, "pinUpstream": true, "unredacted": false, "countFree": false
    ])
    var draft = NativeProviderDraft(record: record)
    draft.name = "Relay renamed"
    let body = draft.requestBody()
    XCTAssertEqual(body["name"] as? String, "Relay renamed")
    XCTAssertEqual(body["models"] as? [String], ["m1", "m2"], "Unedited model picks must be carried forward")
    XCTAssertEqual(body["searches"] as? Bool, true)
    XCTAssertEqual(body["pinUpstream"] as? Bool, true)
  }
}

extension NativeUsageSummaryTests {
  func testGatewayKeyProjectionDropsRawSecretAndUnknownFields() {
    let secret = "gw_raw_secret_must_not_escape"
    let projected = NativeGatewayKey(object: [
      "id": "local", "name": "Desktop", "secret": secret,
      "masked": "gw_••••", "lan": true, "readOnly": false,
      "browser": false, "off": false, "unknownSensitive": secret
    ])
    guard let projected else { XCTFail("Expected safe gateway key projection"); return }
    XCTAssertEqual(projected.masked, "gw_••••")
    XCTAssertEqual(projected.lan, true)
    let children = Mirror(reflecting: projected).children
    XCTAssertFalse(children.contains { $0.label?.lowercased().contains("secret") == true })
    XCTAssertFalse(children.contains { ($0.value as? String) == secret })
  }
}

extension NativeUsageSummaryTests {
  @MainActor
  func testGatewayResponseProjectionDropsScopesAccountsAndUsage() throws {
    let secret = "gateway-secret-must-not-be-retained"
    let response: [String: Any] = [
      "keys": [
        ["id": "local", "name": "Desktop", "masked": "gw_••••", "off": false, "lan": true,
         "readOnly": false, "browser": false, "expires": "2027-01-01T00:00:00Z", "secret": secret,
         "models": ["openai/gpt-5.5"], "aliases": ["private": "model"],
         "accounts": ["provider/private-account"], "mcp": ["private-server"],
         "limit": ["max": 100], "used": ["requests": 7], "usedAll": [["requests": 9]],
         "spend": ["today": 12.5], "admin": "any", "library": "any", "memory": true,
         "issues": true, "kinds": true, "maxConcurrency": 4, "maxSessions": 2,
         "noQueue": true, "serviceTier": "priority", "redact": "on", "routing": "smart"],
        ["id": "account-only", "name": "Account limited", "accounts": ["provider/private-account-a", "provider/!private-account-b"], "mcp": ["-"], "library": "local"],
        ["id": "no-models", "name": "MCP only", "models": ["-"], "mcp": ["-"]],
        ["id": "mixed-sentinel", "name": "Invalid scope", "models": ["-", "openai/gpt-5"]],
        ["id": "invalid-permission", "name": "Invalid permission", "admin": "everywhere"],
        ["id": "invalid-flag", "name": "Invalid", "off": 1],
        ["id": "local", "name": "Duplicate", "off": false]
      ],
      "accountNames": ["private-account"],
      "accountGroups": [
        ["id": "private-group-id", "name": "private-group", "accounts": ["provider/private-account-a", "provider/private-account-b"]],
        ["id": "empty-group", "name": "empty", "accounts": []],
        ["id": "bad-group", "name": "bad", "accounts": "private-account"]
      ],
      "usageHidden": false
    ]
    let safe = NativeAdminPageModel.sanitizedGatewayResponse(response) as? [String: Any]
    let keys = safe?["keys"] as? [[String: Any]]
    XCTAssertEqual(keys?.count, 3)
    let key = try XCTUnwrap(keys?.first)
    XCTAssertEqual(Set(key.keys), Set(["id", "name", "masked", "off", "lan", "readOnly", "browser", "expires", "modelScope", "modelScopeCount", "accountScopeCount", "mcpScope", "mcpScopeCount", "aliasCount", "limitCount", "quotas", "admin", "memory", "library", "issues", "kinds", "concurrencyLimited", "sessionsLimited", "noQueue", "serviceTierConfigured", "redactConfigured", "routingConfigured"]))
    XCTAssertEqual(key["modelScope"] as? String, "models+accounts")
    XCTAssertEqual(key["modelScopeCount"] as? Int, 1)
    XCTAssertEqual(key["accountScopeCount"] as? Int, 1)
    XCTAssertEqual(key["mcpScope"] as? String, "limited")
    XCTAssertEqual(key["mcpScopeCount"] as? Int, 1)
    XCTAssertEqual(key["aliasCount"] as? Int, 1)
    XCTAssertEqual(key["limitCount"] as? Int, 1)
    XCTAssertEqual(key["admin"] as? Bool, true)
    XCTAssertEqual(key["memory"] as? Bool, true)
    XCTAssertEqual(key["library"] as? Bool, true)
    XCTAssertEqual(key["issues"] as? Bool, true)
    XCTAssertEqual(key["kinds"] as? Bool, true)
    XCTAssertEqual(key["concurrencyLimited"] as? Bool, true)
    XCTAssertEqual(key["sessionsLimited"] as? Bool, true)
    XCTAssertEqual(key["noQueue"] as? Bool, true)
    XCTAssertEqual(key["serviceTierConfigured"] as? Bool, true)
    XCTAssertEqual(key["redactConfigured"] as? Bool, true)
    XCTAssertEqual(key["routingConfigured"] as? Bool, true)
    let accountOnly = try XCTUnwrap(keys?.first { $0["id"] as? String == "account-only" })
    XCTAssertEqual(accountOnly["modelScope"] as? String, "accounts")
    XCTAssertEqual(accountOnly["modelScopeCount"] as? Int, 0)
    XCTAssertEqual(accountOnly["accountScopeCount"] as? Int, 2)
    XCTAssertEqual(accountOnly["mcpScope"] as? String, "none")
    XCTAssertEqual(accountOnly["mcpScopeCount"] as? Int, 0)
    XCTAssertEqual(accountOnly["library"] as? Bool, true)
    let noModels = try XCTUnwrap(keys?.first { $0["id"] as? String == "no-models" })
    XCTAssertEqual(noModels["modelScope"] as? String, "none")
    XCTAssertNil(keys?.first { $0["id"] as? String == "mixed-sentinel" })
    XCTAssertEqual(key["name"] as? String, "Desktop")
    XCTAssertEqual(key["lan"] as? Bool, true)
    XCTAssertNil(safe?["accountNames"])
    XCTAssertNil(safe?["accountGroups"])
    XCTAssertNil(safe?["usageHidden"] as? String)
    XCTAssertEqual(safe?["usageHidden"] as? Bool, false)
    XCTAssertEqual(safe?["usageHiddenInvalid"] as? Bool, false)
    XCTAssertEqual(safe?["accountGroupCount"] as? Int, 2)
    XCTAssertEqual(safe?["accountGroupMemberCount"] as? Int, 2)
    XCTAssertEqual(safe?["accountGroupsInvalid"] as? Bool, true)
    let encoded = try JSONSerialization.data(withJSONObject: safe ?? [:])
    let text = try XCTUnwrap(String(data: encoded, encoding: .utf8))
    XCTAssertFalse(text.contains(secret))
    XCTAssertFalse(text.contains("private-account"))
    XCTAssertFalse(text.contains("gpt-5.5"))
    XCTAssertFalse(text.contains("private-server"))
    let malformed = try XCTUnwrap(NativeAdminPageModel.sanitizedGatewayResponse(["keys": [], "usageHidden": "not-a-bool"]) as? [String: Any])
    XCTAssertEqual(malformed["usageHidden"] as? Bool, false)
    XCTAssertEqual(malformed["usageHiddenInvalid"] as? Bool, true)
    let malformedPolicy = NativeAdminPageModel.sanitizedGatewayResponse([
      "keys": [["id": "bad-policy", "name": "Bad", "maxConcurrency": "4"]]
    ]) as? [String: Any]
    XCTAssertEqual((malformedPolicy?["keys"] as? [[String: Any]])?.count, 0)
  }
}

extension NativeUsageSummaryTests {
  func testGatewaySettingsProjectionOmitsCredentialsAndRawAllowLists() {
    let secret = "local_share_key_must_not_escape"
    let projected = NativeGatewaySettings(object: [
      "gateway": "http://user:\(secret)@127.0.0.1:3426?token=\(secret)#private", "port": 3426, "lan": true,
      "https": true, "mtls": false, "corsOrigins": ["https://client.example"],
      "allowIPs": ["10.0.0.0/8"], "allowIPsEnv": "10.0.0.0/8",
      "allowIPsFromEnv": ["10.0.0.0/8"], "addrEnv": "0.0.0.0:3426",
      "onNetwork": true, "inContainer": false,
      "lanKey": secret, "someSecret": secret
    ])
    XCTAssertEqual(projected.port, 3426)
    XCTAssertEqual(projected.address, "http://127.0.0.1:3426")
    XCTAssertTrue(projected.lan)
    XCTAssertTrue(projected.allowIPsOverridden)
    XCTAssertEqual(projected.allowIPCount, 1)
    let children = Mirror(reflecting: projected).children
    XCTAssertFalse(children.contains { ($0.value as? String) == secret })
    XCTAssertFalse(children.contains { ($0.value as? [Any])?.contains { ($0 as? String) == "10.0.0.0/8" } == true })
  }
}

extension NativeUsageSummaryTests {
  @MainActor
  func testProviderResponseProjectionDropsCredentialsButKeepsRequiredPatchSnapshot() {
    let secret = "private-material-must-not-enter-native-state"
    let response: [String: Any] = ["providers": [[
      "id": "relay", "name": "Relay", "preset": "custom",
      "chosen": ["m1", "m2"], "models": [["id": "catalog-only"]],
      "proxy": "http://user:\(secret)@proxy.example", "clientKey": secret,
      "clientCert": secret, "vertex": ["credentials": secret],
      "headers": ["Authorization": "Bearer \(secret)"],
      "account": ["email": "private@example.invalid", "logins": [
        ["user": "private@example.invalid", "lapsed": "private refusal body", "paused": false],
        ["user": "other@example.invalid", "offUntil": "2027-01-01T00:00:00Z", "paused": true]
      ]],
      "keyList": [["id": "private-key-id", "masked": "sk-••••", "active": true, "on": true,
                    "rest": ["error": "vendor private error", "model": "secret model", "until": "2027-01-01T00:00:00Z"]],
                   ["id": "other-key-id", "masked": "sk-xxxx", "active": false, "on": false]],
      "routing": "order", "affinity": "session",
      "agents": [
        ["id": "private-agent-id", "name": "Codex", "icon": "codex", "current": true,
         "group": "safe-group", "model": "gpt-5.5", "hides": ["private-model"]],
        ["id": "other-agent-id", "name": "Other Agent", "current": false, "model": "unused-model"],
        ["id": "numeric-current", "name": "Unexpected", "current": 1, "model": "ignored-model"]
      ],
      "key": ["set": true, "masked": "gw-••••"]
    ]]]
    let loaded = NativeProviderInventory(response, asOf: Date(timeIntervalSince1970: 1_767_225_600))
    guard let root = NativeAdminPageModel.sanitizedProviderResponse(response, inventory: loaded) as? [String: Any],
          let records = root["providers"] as? [[String: Any]], let item = records.first else {
      XCTFail("Expected projected provider response")
      return
    }
    XCTAssertEqual(item["chosen"] as? [String], ["m1", "m2"])
    XCTAssertNil(item["models"])
    XCTAssertNil(item["proxy"])
    XCTAssertEqual(item["proxyConfigured"] as? Bool, true)
    XCTAssertNil(item["clientKey"])
    XCTAssertNil(item["clientCert"])
    XCTAssertNil(item["vertex"])
    XCTAssertTrue(item["headersConfigured"] as? Bool == true)
    XCTAssertNil(item["headers"])
    XCTAssertNil(item["account"])
    XCTAssertNil(item["keyList"])
    XCTAssertNil(item["agents"])
    XCTAssertEqual(item["accountConfigured"] as? Bool, true)
    XCTAssertEqual(item["savedLoginCount"] as? Int, 2)
    XCTAssertEqual(item["keyCount"] as? Int, 2)
    XCTAssertEqual(item["keyOnCount"] as? Int, 1)
    XCTAssertEqual(item["keyActiveCount"] as? Int, 1)
    XCTAssertEqual(item["keyOffCount"] as? Int, 1)
    XCTAssertEqual(item["keyRestCount"] as? Int, 1)
    XCTAssertEqual(item["loginLapsedCount"] as? Int, 1)
    XCTAssertEqual(item["loginPausedCount"] as? Int, 1)
    XCTAssertEqual(item["routingMode"] as? String, "order")
    XCTAssertEqual(item["affinityMode"] as? String, "session")
    XCTAssertEqual(item["poolSummaryIncomplete"] as? Bool, false)
    let currentUses = item["currentAgentUses"] as? [[String: Any]]
    XCTAssertEqual(currentUses?.count, 1)
    XCTAssertEqual(currentUses?.first?["name"] as? String, "Codex")
    XCTAssertEqual(currentUses?.first?["group"] as? String, "safe-group")
    XCTAssertEqual(currentUses?.first?["model"] as? String, "gpt-5.5")
    XCTAssertNil(currentUses?.first?["id"])
    XCTAssertNil(currentUses?.first?["hides"])
    let headerSnapshots = NativeAdminPageModel.providerHeaderSnapshots(response)
    XCTAssertEqual(headerSnapshots["relay"]?["Authorization"], "Bearer \(secret)")
    XCTAssertEqual((item["key"] as? [String: Any])?["masked"] as? String, "gw-••••")
    XCTAssertFalse(item.values.contains { ($0 as? String) == secret })
  }
}

extension NativeUsageSummaryTests {
  @MainActor
  func testProviderPoolProjectionKeepsOnlyCountsAndRoutingModes() {
    let raw: [String: Any] = [
      "id": "relay", "name": "Relay", "routing": "order", "affinity": "session",
      "account": ["email": "person@example.invalid", "logins": [["user": "person@example.invalid", "lapsed": "private reason", "paused": true]]],
      "keyList": [["id": "secret-key", "on": true, "active": true, "rest": ["error": "private error", "model": "private model"]]],
      "headers": ["Authorization": "Bearer private-secret"]
    ]
    let safe = NativeAdminPageModel.sanitizedProviderRecord(raw)
    XCTAssertEqual(safe["accountConfigured"] as? Bool, true)
    XCTAssertEqual(safe["savedLoginCount"] as? Int, 1)
    XCTAssertEqual(safe["keyCount"] as? Int, 1)
    XCTAssertEqual(safe["keyOnCount"] as? Int, 1)
    XCTAssertEqual(safe["keyActiveCount"] as? Int, 1)
    XCTAssertEqual(safe["keyOffCount"] as? Int, 0)
    XCTAssertEqual(safe["keyRestCount"] as? Int, 1)
    XCTAssertEqual(safe["loginLapsedCount"] as? Int, 1)
    XCTAssertEqual(safe["loginPausedCount"] as? Int, 1)
    XCTAssertEqual(safe["routingMode"] as? String, "order")
    XCTAssertEqual(safe["affinityMode"] as? String, "session")
    XCTAssertNil(safe["account"])
    XCTAssertNil(safe["keyList"])
    XCTAssertNil(safe["headers"])
    let custom = NativeAdminPageModel.sanitizedProviderPoolSummary(["routing": "private-mode", "affinity": 7])
    XCTAssertEqual(custom["routingMode"] as? String, "custom")
    XCTAssertEqual(custom["affinityMode"] as? String, "custom")
    let malformed = NativeAdminPageModel.sanitizedProviderPoolSummary(["keyList": [["on": "yes", "active": true]]])
    XCTAssertEqual(malformed["poolSummaryIncomplete"] as? Bool, true)
    XCTAssertEqual(malformed["keyCount"] as? Int, 0)
    let malformedHealth = NativeAdminPageModel.sanitizedProviderPoolSummary([
      "account": ["logins": [["user": "hidden", "lapsed": 1]]],
      "keyList": [["on": true, "active": true, "rest": "private error"]]
    ])
    XCTAssertEqual(malformedHealth["poolSummaryIncomplete"] as? Bool, true)
    XCTAssertEqual(malformedHealth["loginLapsedCount"] as? Int, 0)
    XCTAssertEqual(malformedHealth["keyRestCount"] as? Int, 0)
  }

  @MainActor
  func testProviderPoolBadgesSeparateEnabledAndActiveKeys() {
    let values = NativeAdminPageModel.sanitizedProviderPoolSummary([
      "routing": "order", "affinity": "session",
      "account": ["logins": [["lapsed": "hidden"], ["paused": true]]],
      "keyList": [["on": true, "active": true, "rest": ["model": "hidden"]],
                  ["on": true, "active": false], ["on": false, "active": false]]
    ])
    let titles = NativeProviderPoolSummary(object: values)?.badges.map(\.title)
    XCTAssertEqual(titles, ["登录记录 2", "失效登录 1", "暂停登录 1", "启用 Key 2/3", "活动 Key 1",
                            "停用 Key 1", "休息中 Key 1", "路由 · 顺序", "亲和 · 会话保持"])
    let inactive = NativeAdminPageModel.sanitizedProviderPoolSummary([
      "keyList": [["on": false, "active": false]], "routing": "unknown", "affinity": "unknown"
    ])
    XCTAssertEqual(NativeProviderPoolSummary(object: inactive)?.badges.map(\.title),
                   ["启用 Key 0/1", "活动 Key 0", "停用 Key 1", "路由 · 自定义", "亲和 · 自定义"])
    let empty = NativeAdminPageModel.sanitizedProviderPoolSummary([:])
    XCTAssertEqual(NativeProviderPoolSummary(object: empty)?.badges.map(\.title), ["路由 · 智能", "亲和 · 自动保持"])
    let inconsistent = NativeAdminPageModel.sanitizedProviderPoolSummary([
      "keyList": [["on": false, "active": true], ["on": true, "active": true], ["on": true, "active": false]]
    ])
    let partial = NativeProviderPoolSummary(object: inconsistent)
    XCTAssertEqual(partial?.incomplete, true)
    XCTAssertEqual(partial?.keyCount, 1)
    XCTAssertEqual(partial?.keyOnCount, 1)
    XCTAssertEqual(partial?.keyActiveCount, 0)
    var contradictory = values
    contradictory["keyActiveCount"] = 2
    XCTAssertNil(NativeProviderPoolSummary(object: contradictory))
    contradictory = values
    contradictory["keyOffCount"] = 0
    XCTAssertNil(NativeProviderPoolSummary(object: contradictory))
  }

  @MainActor
  func testProviderPoolFiltersUseOnlyVisibleMetadataAndPreserveOrder() {
    let paused = NativeAdminRecord.provider(id: "z", title: "Atlas", values: NativeAdminPageModel.sanitizedProviderRecord([
      "chat": "https://editor.invalid", "agents": [["name": "Build", "current": true, "model": "Orion"]],
      "account": ["logins": [["offUntil": "2999-01-01T00:00:00Z"], ["lapsed": "hidden"]]],
      "keyList": [["on": true, "active": true], ["on": false, "active": false]]
    ]))
    let resting = NativeAdminRecord.provider(id: "a", title: "Relay", values: NativeAdminPageModel.sanitizedProviderRecord([
      "chat": "https://hidden.invalid", "agents": [["name": "Unused", "current": false]],
      "keyList": [["on": true, "active": true, "rest": ["error": "hidden"]], ["on": true, "active": false]]
    ]))
    let partial = NativeAdminRecord.provider(id: "b", title: "Atlas Backup", values: NativeAdminPageModel.sanitizedProviderRecord([
      "keyList": [["on": "yes", "active": false], ["on": true, "active": true]]
    ]))
    let missing = NativeAdminRecord.provider(id: "c", title: "Legacy", values: [:])
    let records = [paused, partial, resting, missing]
    func ids(_ filter: NativeProviderPoolFilter, _ query: String = "") -> [String] {
      NativeAdminRecord.matching(records, query: query, pool: filter).map(\.id)
    }
    XCTAssertEqual(paused.subtitle, "当前用于 Build · Orion")
    XCTAssertEqual(resting.subtitle, "")
    XCTAssertEqual(ids(.all, "  \n"), ["z", "b", "a", "c"])
    XCTAssertEqual(ids(.multipleLogins), ["z"])
    XCTAssertEqual(ids(.multipleKeys), ["z", "a"])
    XCTAssertEqual(ids(.multipleKeys, " atlas "), ["z"])
    XCTAssertEqual(ids(.lapsedLogins, "orion"), ["z"])
    XCTAssertEqual(ids(.pausedLogins), ["z"])
    XCTAssertEqual(ids(.disabledKeys), ["z"])
    XCTAssertEqual(ids(.restingKeys), ["a"])
    XCTAssertEqual(ids(.restingKeys, "atlas"), [])
    XCTAssertEqual(ids(.incomplete), ["b", "c"])
    XCTAssertEqual(partial.providerPool?.badges.last?.title, "摘要不完整")
    for text in ["editor.invalid", "hidden", "Unused", "keyCount"] {
      XCTAssertTrue(ids(.all, text).isEmpty)
    }
    let other = NativeAdminRecord(id: "s", title: "Session", subtitle: "Example", values: [:])
    XCTAssertEqual(NativeAdminRecord.matching([other], query: " example ").map(\.id), ["s"])
  }

  func testSessionTranscriptExplicitTypedResult() {
    let response: [String: Any] = ["parts": [["role": "user", "text": "body"]], "cut": true, "from": 20]
    let result = NativeSessionTranscript(object: response)
    XCTAssertEqual(result?.parts.first?.text, "body")
    XCTAssertTrue(result?.cut == true)
    XCTAssertEqual(result?.from, 20)
  }
}

extension NativeUsageSummaryTests {
  @MainActor
  func testSessionAndArtifactProjectionsDropPathsBodiesAndShareURLs() throws {
    let response: [String: Any] = [
      "agent": "claude", "recording": true,
      "sessions": [["id": "s1", "agent": "claude", "title": "Task", "deletable": true,
                     "path": "/private/transcript", "cwd": "/secret/project", "resume": "opaque"]],
      "trash": [["key": "t1", "title": "Old", "agent": "claude", "path": "/private/trash"]]
    ]
    let safe = NativeAdminPageModel.sanitizedSessionResponse(response) as? [String: Any]
    let session = (safe?["sessions"] as? [[String: Any]])?.first
    XCTAssertEqual(session?["deletable"] as? Bool, true)
    XCTAssertNil(session?["path"])
    XCTAssertNil(session?["cwd"])
    XCTAssertNil(session?["resume"])
    let artifact = NativeAdminPageModel.sanitizedArtifactResponse(["artifacts": [[
      "id": "aaaaaaaaaaaaaaaaaaaaaaaaaa", "title": "Demo", "description": "Safe listing metadata",
      "created": "2026-12-22T00:00:00Z", "updated": "2026-12-22T01:00:00+08:00",
      "shared": "https://example.invalid/owner-secret", "sharedVersion": 2,
      "url": "http://127.0.0.1/private", "path": "/private/artifacts/a1", "body": "artifact HTML body",
      "versions": [
        ["n": 1, "at": "2026-12-22T00:10:00Z", "label": "v1", "agent": "codex", "agentName": "Codex", "files": 2, "size": 4096,
         "url": "http://127.0.0.1/file", "path": "/private/file.html", "filesDir": "/private/files", "content": "artifact body"],
        ["n": 2, "files": ["/private/filename.html"], "size": "500", "cwd": "/private/project"]
      ]
    ], ["id": ["invalid"]]]]) as? [String: Any]
    let items = artifact?["artifacts"] as? [[String: Any]]
    let item = items?.first
    let versions = item?["versions"] as? [[String: Any]]
    XCTAssertEqual(items?.count, 1)
    XCTAssertEqual(item?["isShared"] as? Bool, true)
    XCTAssertEqual(item?["description"] as? String, "Safe listing metadata")
    XCTAssertEqual(item?["sharedVersion"] as? Int, 2)
    XCTAssertNil(item?["shared"])
    XCTAssertNil(item?["url"])
    XCTAssertNil(item?["path"])
    XCTAssertNil(item?["body"])
    XCTAssertEqual(versions?.count, 1)
    XCTAssertEqual(versions?.first?["files"] as? Int, 2)
    XCTAssertNil(versions?.first?["url"])
    XCTAssertNil(versions?.first?["path"])
    XCTAssertNil(versions?.first?["filesDir"])
    XCTAssertNil(versions?.first?["content"])
    let parsed = try XCTUnwrap(item.flatMap(NativeArtifact.init(object:)))
    XCTAssertEqual(parsed.id, "aaaaaaaaaaaaaaaaaaaaaaaaaa")
    XCTAssertEqual(parsed.versions.first?.number, 1)
    XCTAssertEqual(parsed.versions.first?.files, 2)
    XCTAssertEqual(parsed.versions.first?.size, 4096)
    let projected = try XCTUnwrap(artifact)
    let encoded = try JSONSerialization.data(withJSONObject: projected)
    let text = try XCTUnwrap(String(data: encoded, encoding: .utf8))
    XCTAssertFalse(text.contains("example.invalid"))
    XCTAssertFalse(text.contains("private"))
    XCTAssertFalse(text.contains("artifact body"))
  }

  @MainActor
  func testSessionPaginationMergesOnlySafeRowsAndRejectsMixedAgentPages() {
    let current = NativeAdminPageModel.sanitizedSessionResponse([
      "agent": "claude", "total": 4, "more": true,
      "sessions": [["id": "s1", "agent": "claude", "title": "first"],
                   ["id": "s2", "agent": "claude", "title": "second"]],
      "trash": [["key": "keep-this", "title": "current trash"]]
    ])
    let next = NativeAdminPageModel.sanitizedSessionResponse([
      "agent": "claude", "total": 4, "more": false,
      "sessions": [["id": "s2", "agent": "claude", "title": "duplicate", "path": "/secret"],
                   ["id": "s3", "agent": "claude", "title": "third", "path": "/private/third"]],
      "trash": [["key": "ignored", "title": "new page metadata"]]
    ])
    let merged = NativeAdminPageModel.appendingSessionPage(current: current, next: next)
    let root = merged as? [String: Any]
    let rows = root?["sessions"] as? [[String: Any]]
    XCTAssertEqual(rows?.compactMap { $0["id"] as? String }, ["s1", "s2", "s3"])
    XCTAssertEqual(rows?.last?["title"] as? String, "third")
    XCTAssertNil(rows?.last?["path"])
    XCTAssertEqual(root?["total"] as? Int, 4)
    XCTAssertEqual(root?["more"] as? Bool, false)
    XCTAssertEqual((root?["trash"] as? [[String: Any]])?.first?["key"] as? String, "keep-this")

    let missingMore = NativeAdminPageModel.sanitizedSessionResponse([
      "agent": "claude", "total": 4,
      "sessions": [["id": "s3", "agent": "claude"], ["id": "s4", "agent": "claude"]]
    ])
    let finalPage = NativeAdminPageModel.appendingSessionPage(current: current, next: missingMore) as? [String: Any]
    XCTAssertEqual((finalPage?["sessions"] as? [[String: Any]])?.count, 4)
    XCTAssertEqual(finalPage?["more"] as? Bool, false)

    let shrinkingTotal = NativeAdminPageModel.sanitizedSessionResponse([
      "agent": "claude", "total": 2, "more": false,
      "sessions": [["id": "s3", "agent": "claude"]]
    ])
    XCTAssertNil(NativeAdminPageModel.appendingSessionPage(current: current, next: shrinkingTotal))

    let wrongAgent = NativeAdminPageModel.sanitizedSessionResponse([
      "agent": "codex", "total": 3, "more": false,
      "sessions": [["id": "other-agent", "agent": "codex"]]
    ])
    XCTAssertNil(NativeAdminPageModel.appendingSessionPage(current: current, next: wrongAgent))
    let noProgress = NativeAdminPageModel.sanitizedSessionResponse([
      "agent": "claude", "total": 4, "more": true, "sessions": [["id": "s1", "agent": "claude"]]
    ])
    XCTAssertNil(NativeAdminPageModel.appendingSessionPage(current: current, next: noProgress))
    let oversizedPage = NativeAdminPageModel.sanitizedSessionResponse([
      "agent": "claude", "total": 200, "more": true,
      "sessions": (0..<51).map { ["id": "page-\($0)", "agent": "claude"] }
    ])
    XCTAssertNil(NativeAdminPageModel.appendingSessionPage(current: current, next: oversizedPage))
    let mixedRows = NativeAdminPageModel.sanitizedSessionResponse([
      "agent": "claude", "total": 4, "more": false,
      "sessions": [["id": "wrong-agent-row", "agent": "codex"]]
    ])
    XCTAssertNil(NativeAdminPageModel.appendingSessionPage(current: current, next: mixedRows))
    let malformedMore = NativeAdminPageModel.sanitizedSessionResponse([
      "agent": "claude", "total": 2, "more": 1, "sessions": [["id": "s1", "agent": "claude"]]
    ]) as? [String: Any]
    XCTAssertEqual(malformedMore?["more"] as? Bool, false)
  }

  @MainActor
  func testSessionProgressProjectionIsStrictAndDropsUnknownFields() throws {
    let raw: [String: Any] = [
      "indexing": true, "files": 120, "done": 37, "bytes": 10_485_760, "read": 3_145_728,
      "path": "/private/sessions", "agent": "secret-agent", "account": "private-account",
      "token": "secret-token", "body": "private transcript"
    ]
    let safe = try XCTUnwrap(NativeAdminPageModel.sanitizedSessionProgressResponse(raw) as? [String: Any])
    XCTAssertEqual(Set(safe.keys), Set(["indexing", "files", "done", "bytes", "read"]))
    XCTAssertEqual(safe["indexing"] as? Bool, true)
    XCTAssertEqual(safe["files"] as? Int, 120)
    XCTAssertEqual(safe["done"] as? Int, 37)
    XCTAssertEqual(safe["bytes"] as? Int, 10_485_760)
    XCTAssertEqual(safe["read"] as? Int, 3_145_728)
    XCTAssertFalse(String(describing: safe).contains("private"))
    let progress = try XCTUnwrap(NativeAdminPageModel.sessionProgress(from: raw))
    XCTAssertEqual(progress, NativeSessionProgress(indexing: true, files: 120, done: 37, bytes: 10_485_760, read: 3_145_728))
  }

  @MainActor
  func testSessionProgressProjectionRejectsMalformedAndImpossibleValues() {
    let valid: [String: Any] = ["indexing": false, "files": 10, "done": 10, "bytes": 100, "read": 100]
    XCTAssertEqual(NativeAdminPageModel.sessionProgress(from: valid), NativeSessionProgress(indexing: false, files: 10, done: 10, bytes: 100, read: 100))
    let missing = ["indexing": true, "files": 10, "done": 1, "bytes": 100] as [String: Any]
    XCTAssertNil(NativeAdminPageModel.sessionProgress(from: missing))
    for malformed in [
      ["indexing": 1, "files": 10, "done": 1, "bytes": 100, "read": 1],
      ["indexing": true, "files": true, "done": 1, "bytes": 100, "read": 1],
      ["indexing": true, "files": 10.5, "done": 1, "bytes": 100, "read": 1],
      ["indexing": true, "files": -1, "done": 0, "bytes": 100, "read": 1],
      ["indexing": true, "files": 10, "done": 11, "bytes": 100, "read": 1],
      ["indexing": true, "files": 10, "done": 1, "bytes": 100, "read": 101],
      ["indexing": true, "files": 9_007_199_254_740_992, "done": 1, "bytes": 100, "read": 1]
    ] as [[String: Any]] {
      XCTAssertNil(NativeAdminPageModel.sessionProgress(from: malformed))
      XCTAssertEqual(NativeAdminPageModel.sanitizedSessionProgressResponse(malformed) as? [String: Bool], ["invalid": true])
    }
    XCTAssertNil(NativeAdminPageModel.sessionProgress(from: ["indexing": "yes", "files": 1, "done": 0, "bytes": 1, "read": 0]))
  }

  @MainActor
  func testMalformedSessionProgressDoesNotChangeSessionProjection() {
    let sessions: [String: Any] = [
      "agent": "claude", "total": 1, "more": false,
      "sessions": [["id": "s1", "title": "safe session", "path": "/private/session"]]
    ]
    let safe = NativeAdminPageModel.sanitizedSessionResponse(sessions) as? [String: Any]
    XCTAssertEqual((safe?["sessions"] as? [[String: Any]])?.first?["id"] as? String, "s1")
    XCTAssertNil((safe?["sessions"] as? [[String: Any]])?.first?["path"])
    XCTAssertNil(NativeAdminPageModel.sessionProgress(from: ["indexing": "malformed"]))
  }

  @MainActor
  func testArtifactDTORejectsInvalidIDsDatesAndVersionNumbers() {
    let validID = "aaaaaaaaaaaaaaaaaaaaaaaaaa"
    XCTAssertTrue(NativeAdminPageModel.validArtifactIdentifier(validID))
    XCTAssertFalse(NativeAdminPageModel.validArtifactIdentifier("a1"))
    XCTAssertFalse(NativeAdminPageModel.validArtifactIdentifier("AAAAAAAAAAAAAAAAAAAAAAAAAA"))
    let date = "2026-12-22T00:00:00Z"
    let valid: [String: Any] = [
      "id": validID, "title": "Artifact", "created": date, "updated": date, "isShared": false,
      "versions": [
        ["n": 0, "at": date, "files": 0, "size": 0],
        ["n": true, "at": date, "files": 1, "size": 1],
        ["n": 9_007_199_254_740_992, "at": date, "files": 1, "size": 12],
        ["n": 2, "at": date, "files": true, "size": 0],
        ["n": 3, "at": date, "files": 1, "size": -1],
        ["n": 4, "at": "not-a-date", "files": 1, "size": 12],
        ["n": 5, "at": date, "files": 1, "size": 12]
      ]
    ]
    let safe = NativeAdminPageModel.sanitizedArtifactResponse(["artifacts": [valid]]) as? [String: Any]
    let item = (safe?["artifacts"] as? [[String: Any]])?.first
    XCTAssertEqual((item?["versions"] as? [[String: Any]])?.count, 2)
    XCTAssertNil(NativeArtifact(object: [
      "id": validID, "title": "Artifact", "created": "not-a-date", "updated": date, "isShared": false
    ]))
    let parsed = NativeArtifact(object: item ?? [:])
    XCTAssertEqual(parsed?.versions.count, 1)
    XCTAssertEqual(parsed?.versions.map(\.number), [5])
  }

  @MainActor
  func testArtifactMatchingCombinesSearchWithVisibilityWithoutChangingOrder() {
    let date = "2026-12-22T00:00:00Z"
    func item(_ letter: String, _ title: String, _ detail: String, shared: Bool) -> [String: Any] {
      ["id": String(repeating: letter, count: 26), "title": title, "description": detail,
       "created": date, "updated": date, "isShared": shared,
       "versions": [["n": 1, "at": date, "files": 1, "size": 10,
                     "agentName": "unsearched-agent", "label": "unsearched-label"]]]
    }
    let artifacts = [item("a", "Alpha", "first note", shared: true),
                     item("b", "Beta", "unshared note", shared: false),
                     item("c", "Gamma", "first archive", shared: true)]
      .compactMap { NativeArtifact(object: $0) }
    let original = artifacts
    XCTAssertEqual(artifacts.count, 3)
    func titles(_ filter: NativeArtifactVisibilityFilter, _ query: String = "") -> [String] {
      NativeArtifact.matching(artifacts, query: query, visibility: filter).map(\.title)
    }
    XCTAssertEqual(titles(.all, " \n"), ["Alpha", "Beta", "Gamma"])
    XCTAssertEqual(titles(.shared), ["Alpha", "Gamma"])
    XCTAssertEqual(titles(.unshared), ["Beta"])
    XCTAssertEqual(titles(.shared, " FiRsT "), ["Alpha", "Gamma"])
    XCTAssertEqual(titles(.all, "GAMMA"), ["Gamma"])
    XCTAssertEqual(titles(.shared, "aaaaaaaa"), ["Alpha"])
    XCTAssertTrue(titles(.shared, "unshared").isEmpty)
    XCTAssertTrue(titles(.all, "unsearched-agent").isEmpty)
    XCTAssertTrue(titles(.all, "unsearched-label").isEmpty)
    XCTAssertTrue(NativeArtifact.matching([], query: "", visibility: .unshared).isEmpty)
    XCTAssertEqual(NativeArtifact.matching(artifacts, query: ""), original)
    XCTAssertEqual(artifacts, original)
  }

  @MainActor
  func testArtifactVisibilityUsesSanitizedSharingFlagWithoutSearchingRawLinks() {
    let date = "2026-12-22T00:00:00Z"
    let id = String(repeating: "a", count: 26)
    let raw: [String: Any] = ["artifacts": [[
      "id": id, "title": "Demo", "description": "listing metadata",
      "created": date, "updated": date, "versions": [],
      "shared": "https://example.invalid/share-secret", "url": "https://example.invalid/view-secret",
      "path": "/private/path-secret", "body": "body-secret"
    ]]]
    let safe = NativeAdminPageModel.sanitizedArtifactResponse(raw)
    let artifacts = NativeAdminPageModel.projectedArtifacts(safe)
    XCTAssertEqual(NativeArtifact.matching(artifacts, query: "", visibility: .shared).map(\.id), [id])
    XCTAssertTrue(NativeArtifact.matching(artifacts, query: "", visibility: .unshared).isEmpty)
    for hidden in ["share-secret", "view-secret", "path-secret", "body-secret", "example.invalid"] {
      XCTAssertTrue(NativeArtifact.matching(artifacts, query: hidden).isEmpty)
    }
  }

  @MainActor
  func testArtifactProjectionBoundsAndDropsDuplicateVersions() {
    let id = "aaaaaaaaaaaaaaaaaaaaaaaaaa"
    let date = "2026-12-22T00:00:00Z"
    let version: [String: Any] = ["n": 1, "at": date, "files": 0, "size": 0]
    let duplicate: [String: Any] = [
      "id": id, "title": "Artifact", "created": date, "updated": date, "isShared": false,
      "versions": [version, version]
    ]
    func sanitizedItems(_ raw: Any) -> [[String: Any]]? {
      let response = NativeAdminPageModel.sanitizedArtifactResponse(raw) as? [String: Any]
      return response?["artifacts"] as? [[String: Any]]
    }
    let projected = NativeAdminPageModel.projectedArtifacts(["artifacts": [duplicate]])
    XCTAssertEqual(projected.count, 1)
    XCTAssertEqual(projected.first?.versions.map(\.number), [1])

    var tooManyVersions = duplicate
    tooManyVersions["versions"] = Array(repeating: version, count: 513)
    XCTAssertTrue(NativeAdminPageModel.projectedArtifacts(["artifacts": [tooManyVersions]]).isEmpty)
    XCTAssertTrue(sanitizedItems(["artifacts": [tooManyVersions]])?.isEmpty ?? false)
    let tooManyArtifacts = Array(repeating: duplicate, count: 4097)
    XCTAssertTrue(NativeAdminPageModel.projectedArtifacts(["artifacts": tooManyArtifacts]).isEmpty)
    XCTAssertTrue(sanitizedItems(["artifacts": tooManyArtifacts])?.isEmpty ?? false)
    let tooManyTotalVersions = Array(repeating: ["id": id, "versions": Array(repeating: version, count: 512)] as [String: Any], count: 17)
    XCTAssertTrue(NativeAdminPageModel.projectedArtifacts(["artifacts": tooManyTotalVersions]).isEmpty)
    XCTAssertTrue(sanitizedItems(["artifacts": tooManyTotalVersions])?.isEmpty ?? false)
  }
}

extension NativeUsageSummaryTests {
  @MainActor
  func testRoutingProjectionDropsCallerKeysBodiesAndErrors() {
    let response: [String: Any] = ["mine": true, "routes": [[
      "seq": 7, "agent": "claude", "model": "m1", "provider": "relay", "done": true,
      "status": 502, "tries": [["account": "secret-account", "error": "raw upstream credential"]],
      "callerKey": "secret-caller-key", "session": "private-session", "error": "sensitive response body"
    ]]]
    let safe = NativeAdminPageModel.sanitizedRoutingResponse(response) as? [String: Any]
    let route = (safe?["routes"] as? [[String: Any]])?.first
    XCTAssertEqual(route?["model"] as? String, "m1")
    XCTAssertEqual(route?["attemptCount"] as? Int, 1)
    XCTAssertEqual(safe?["routesIncomplete"] as? Bool, false)
    XCTAssertNil(route?["tries"])
    XCTAssertNil(route?["callerKey"])
    XCTAssertNil(route?["session"])
    XCTAssertNil(route?["error"])
    let event = NativeRoutingEvent(object: route ?? [:], index: 0)
    let next = NativeRoutingEvent(object: [
      "seq": 8, "agent": "openai", "model": "gpt-5.5", "provider": "openai", "done": false
    ], index: 1)
    XCTAssertEqual(NativeRoutingEvent.matching([event, next].compactMap { $0 }, query: "RELAY").map(\.id), ["7"])
    XCTAssertEqual(NativeRoutingEvent.matching([event, next].compactMap { $0 }, query: "502").map(\.id), ["7"])
    XCTAssertEqual(NativeRoutingEvent.matching([event, next].compactMap { $0 }, query: "secret-account").count, 0)
    XCTAssertEqual(NativeRoutingEvent.matching([event, next].compactMap { $0 }, query: "  ").count, 2)
    let malformed = NativeAdminPageModel.sanitizedRoutingResponse([
      "mine": "wrong", "routes": [
        ["seq": 9, "model": ["nested": "raw"], "tries": []],
        ["seq": 10, "model": "valid", "tries": Array(repeating: ["x": 1], count: 513)]
      ]
    ]) as? [String: Any]
    XCTAssertEqual((malformed?["routes"] as? [[String: Any]])?.count, 0)
    XCTAssertEqual(malformed?["routesIncomplete"] as? Bool, true)
  }

  @MainActor
  func testRoutingAnonymousDecisionSummaryRejectsUnknownMarksAndOutOfRangeCounts() {
    let response: [String: Any] = ["routes": [[
      "seq": 12, "done": true, "attemptCount": 3,
      "candidateCount": 4, "remainingCount": 1,
      "attemptMarks": ["rate": 1, "overloaded": 1],
      "decisionIncomplete": false
    ]]]
    let safe = NativeAdminPageModel.sanitizedRoutingResponse(response) as? [String: Any]
    let route = (safe?["routes"] as? [[String: Any]])?.first
    XCTAssertEqual(route?["candidateCount"] as? Int, 4)
    XCTAssertEqual(route?["remainingCount"] as? Int, 1)
    XCTAssertEqual(route?["attemptMarks"] as? [String: Int], ["rate": 1, "overloaded": 1])
    guard let event = route.flatMap({ NativeRoutingEvent(object: $0, index: 0) }) else {
      XCTFail("匿名路由事件未能解码")
      return
    }
    XCTAssertEqual(event.decision.countsText, "候选 4 项 · 尚未尝试 1 项")
    XCTAssertEqual(event.decision.marksText, "限流 1 次 · 服务过载 1 次")
    XCTAssertFalse(event.decision.incomplete)

    let bad = NativeAdminPageModel.sanitizedRoutingResponse(["routes": [[
      "seq": 13, "done": true, "status": 503, "ms": 41, "attemptCount": 1,
      "candidateCount": 513, "remainingCount": true,
      "attemptMarks": ["secret account": 1, "rate": true, "quota": 3],
      "decisionIncomplete": "unknown"
    ]]]) as? [String: Any]
    XCTAssertEqual(bad?["routesIncomplete"] as? Bool, false)
    let badRoute = (bad?["routes"] as? [[String: Any]])?.first
    XCTAssertEqual(badRoute?["seq"] as? Int, 13)
    XCTAssertEqual(badRoute?["ms"] as? Int, 41)
    XCTAssertNil(badRoute?["candidateCount"])
    XCTAssertNil(badRoute?["remainingCount"])
    XCTAssertNil(badRoute?["attemptMarks"])
    XCTAssertEqual(badRoute?["decisionIncomplete"] as? Bool, true)
    guard let badEvent = badRoute.flatMap({ NativeRoutingEvent(object: $0, index: 0) }) else {
      XCTFail("畸形路由仍应保留安全事件")
      return
    }
    XCTAssertTrue(badEvent.decision.incomplete)

    let mixed = NativeRoutingDecision([
      "candidateCount": 2, "remainingCount": NSNull(),
      "attemptMarks": ["rate": 1, "secret marker": 9], "decisionIncomplete": true
    ], attempts: 2)
    XCTAssertEqual(mixed.candidates, 2)
    XCTAssertNil(mixed.untried)
    XCTAssertEqual(mixed.marks, [.rate: 1])
    XCTAssertTrue(mixed.incomplete)
    XCTAssertFalse(String(reflecting: mixed).contains("secret marker"))
  }

  @MainActor
  func testRoutingDecisionBridgeCountsWithoutCrossingPrivateRows() async throws {
    let configuration = WKWebViewConfiguration()
    configuration.websiteDataStore = .nonPersistent()
    let web = WKWebView(frame: .zero, configuration: configuration)
    let ready = expectation(description: "路由摘要测试页就绪")
    let observer = UsagePageObserver(ready)
    web.navigationDelegate = observer
    web.loadHTMLString("<body class='web window'></body>", baseURL: URL(string: "http://127.0.0.1:8080/demo/"))
    await fulfillment(of: [ready], timeout: 45)
    withExtendedLifetime(observer) {}
    let script = """
    const fetch = async (url, options) => {
      if (url !== 'http://127.0.0.1:8080/demo/api/gateway/trace' || options.method !== 'GET' ||
          options.credentials !== 'same-origin' || options.redirect !== 'error') throw new Error('unexpected trace request')
      const fixture = {mine:true, cursor:'private-marker', routes:[{
        seq:12, time:'2026-12-27T10:00:00+08:00', agent:'agent', model:'model', provider:'provider',
        done:true, status:503, order:[{id:'candidate-secret-a',account:'private-marker'},
          {id:'candidate-secret-b',model:'private-marker'}], left:[{id:'remaining-secret',key:'private-marker'}],
        tries:[{id:'try-secret-a',fail:'quota',rest:{rate:true,by:'private-marker',error:'raw private error'}},
          {id:'try-secret-b',fail:'other',rest:{by:'overloaded',error:'raw upstream text'}},
          {id:'try-secret-c',fail:'private-account-id',error:'another raw error'}],
        callerKey:'private-marker', session:'private-marker', error:'raw response body', usage:[{providerKeyId:'private-marker'}]
      },{
        seq:13, time:'2026-12-27T10:01:00+08:00', agent:'agent', model:'model', provider:'provider',
        done:true, status:502, ms:70, order:[{id:'candidate-secret-c'}], tries:{id:'malformed-private-try'}
      }]}
      return {url, status:200, redirected:false, headers:new Headers({'Content-Type':'application/json'}),
        text:async () => JSON.stringify(fixture)}
    }
    \(NativeAdminAPI.sameOriginScript)
    """
    let raw = try await web.magpieScript(script, arguments: [
      "base":"http://127.0.0.1:8080/demo", "path":"/api/gateway/trace", "query":"",
      "method":"GET", "body":NSNull()
    ])
    let text = try XCTUnwrap(raw as? String)
    for privateText in ["private-marker", "candidate-secret-a", "candidate-secret-b", "candidate-secret-c", "remaining-secret",
                        "try-secret-a", "try-secret-b", "malformed-private-try", "private-account-id", "raw private error",
                        "raw upstream text", "raw response body", "callerKey", "session", "usage", "cursor"] {
      XCTAssertFalse(text.contains(privateText), privateText)
    }
    let envelope = try XCTUnwrap(try JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any])
    let body = try XCTUnwrap(envelope["body"] as? String)
    let projection = try XCTUnwrap(try JSONSerialization.jsonObject(with: Data(body.utf8)) as? [String: Any])
    XCTAssertEqual(projection["mine"] as? Bool, true)
    XCTAssertEqual(projection["routesIncomplete"] as? Bool, false)
    let rows = try XCTUnwrap(projection["routes"] as? [[String: Any]])
    let row = try XCTUnwrap(rows.first)
    XCTAssertEqual(row["candidateCount"] as? Int, 2)
    XCTAssertEqual(row["remainingCount"] as? Int, 1)
    XCTAssertEqual(row["attemptCount"] as? Int, 3)
    XCTAssertEqual(row["attemptMarks"] as? [String: Int], ["rate": 1, "overloaded": 1])
    XCTAssertEqual(row["decisionIncomplete"] as? Bool, true)
    let malformed = try XCTUnwrap(rows.dropFirst().first)
    XCTAssertEqual(malformed["seq"] as? Int, 13)
    XCTAssertEqual(malformed["candidateCount"] as? Int, 1)
    XCTAssertEqual(malformed["ms"] as? Int, 70)
    XCTAssertNil(malformed["attemptCount"])
    XCTAssertEqual(malformed["decisionIncomplete"] as? Bool, true)
    let safe = try XCTUnwrap(NativeAdminPageModel.sanitizedRoutingResponse(projection) as? [String: Any])
    let safeRows = try XCTUnwrap(safe["routes"] as? [[String: Any]])
    let safeRow = try XCTUnwrap(safeRows.first)
    let safeMalformed = try XCTUnwrap(safeRows.dropFirst().first)
    XCTAssertEqual(safeMalformed["seq"] as? Int, 13)
    XCTAssertEqual(safeMalformed["ms"] as? Int, 70)
    let event = try XCTUnwrap(NativeRoutingEvent(object: safeRow, index: 0))
    XCTAssertEqual(event.decision.countsText, "候选 2 项 · 尚未尝试 1 项")
    XCTAssertEqual(event.decision.marksText, "限流 1 次 · 服务过载 1 次")
    XCTAssertTrue(event.decision.incomplete)
  }

  @MainActor
  func testRoutingTimingsUseOnlyCompletedRouteMeasurements() {
    let rows: [[String: Any]] = [
      ["seq": 1, "done": true, "ms": 950, "ttft": 870, "queued": 350, "retried": 600,
       "firstText": 920, "error": "hidden", "tries": [["ms": 300, "account": "hidden"]]],
      ["seq": 2, "done": false, "ms": 120, "queued": 10],
      ["seq": 3, "done": true, "ttft": 0, "retried": 0, "tries": [["queued": 20], ["ms": 21]]],
      ["seq": 4, "done": true, "queued": 80]
    ]
    let safe = NativeAdminPageModel.sanitizedRoutingResponse(["routes": rows]) as? [String: Any]
    let routes = safe?["routes"] as? [[String: Any]] ?? []
    XCTAssertEqual(safe?["routesIncomplete"] as? Bool, false)
    XCTAssertEqual(routes.count, 4)
    XCTAssertNil(routes.first?["firstText"])
    XCTAssertNil(routes.first?["tries"])
    XCTAssertNil(routes.first?["error"])
    XCTAssertNil(routes.dropFirst().first?["ms"])
    let events = routes.enumerated().compactMap { NativeRoutingEvent(object: $0.element, index: $0.offset) }
    XCTAssertEqual(events.first?.timings, [.total: 950, .firstContent: 870, .queue: 350, .retry: 600])
    XCTAssertEqual(events.map { $0.timings.count }, [4, 0, 0, 1])
    XCTAssertEqual(events.last?.timings, [.queue: 80])
    XCTAssertTrue(NativeRoutingEvent.matching(events, query: "950").isEmpty)
  }

  @MainActor
  func testRoutingInvalidTimingsPreserveTheSafeEventAndOtherMeasurements() {
    let invalid: [Any] = [true, false, -1, 0.5, Double.infinity, Double.nan, 9_007_199_254_740_992,
                          "500", NSNull(), ["ms": 7], [3]]
    for key in ["ms", "ttft", "queued", "retried"] {
      for value in invalid {
        let row: [String: Any] = ["seq": 8, "done": true, key: value]
        let result = NativeAdminPageModel.sanitizedRoutingResponse(["routes": [row]]) as? [String: Any]
        let route = (result?["routes"] as? [[String: Any]])?.first
        XCTAssertEqual(result?["routesIncomplete"] as? Bool, true)
        XCTAssertEqual(route?["seq"] as? Int, 8)
        XCTAssertNil(route?[key])
      }
    }
    let inconsistent: [String: Any] = ["done": true, "ms": 40, "ttft": 41, "retried": 53, "queued": 40]
    let result = NativeRoutingEvent.measuredTimings(in: inconsistent)
    XCTAssertTrue(result.incomplete)
    XCTAssertEqual(result.values, [.total: 40, .queue: 40])
  }

  @MainActor
  func testRoutingTimingOrderAfterFilteringKeepsTiesAndMissingValuesNewestFirst() {
    let rows: [[String: Any]] = [
      ["seq": 8, "done": true, "status": 201, "ms": 70, "queued": 3],
      ["seq": 1, "done": true, "status": 404, "ms": 800, "ttft": 650],
      ["seq": 3, "done": true, "status": 200],
      ["seq": 5, "done": true, "status": 202, "ms": 70, "queued": 2],
      ["seq": 4, "done": true, "status": 200, "ms": 20, "retried": 9],
      ["seq": 2, "done": false]
    ]
    let events = rows.enumerated().compactMap { NativeRoutingEvent(object: $0.element, index: $0.offset) }
    func order(_ metric: NativeRoutingEvent.Timing?) -> [Int] {
      NativeRoutingEvent.presentation(events, by: metric).ordered.map(\.sequence)
    }
    XCTAssertEqual(order(nil), [2, 4, 5, 3, 1, 8])
    XCTAssertEqual(order(.total), [1, 5, 8, 4, 2, 3])
    XCTAssertEqual(order(.firstContent), [1, 2, 4, 5, 3, 8])
    XCTAssertEqual(order(.queue), [8, 5, 2, 4, 3, 1])
    XCTAssertEqual(order(.retry), [4, 2, 5, 3, 1, 8])
    let filtered = NativeRoutingEvent.matching(events, query: "HTTP", status: .http2xx)
    let result = NativeRoutingEvent.presentation(filtered, by: .total)
    XCTAssertEqual(result.ordered.map(\.sequence), [5, 8, 4, 3])
    XCTAssertEqual(result.summary, .init(count: 3, p50: 70, p95: 70))
    XCTAssertEqual(events.map(\.sequence), [8, 1, 3, 5, 4, 2])
  }

  @MainActor
  func testRoutingPercentilesExcludeUnmeasuredAndUnfinishedRoutes() {
    var rows: [[String: Any]] = (1...20).map { ["done": true, "ms": $0 * 10] }
    rows += [["done": true, "ms": 0], ["done": false, "ms": 1000], ["done": true, "queued": 18]]
    let events = rows.enumerated().compactMap { NativeRoutingEvent(object: $0.element, index: $0.offset) }
    XCTAssertEqual(NativeRoutingEvent.presentation(events, by: .total).summary, .init(count: 20, p50: 100, p95: 190))
    XCTAssertEqual(NativeRoutingEvent.presentation(events, by: .queue).summary, .init(count: 1, p50: 18, p95: 18))
    XCTAssertNil(NativeRoutingEvent.presentation(events, by: .retry).summary)
    XCTAssertNil(NativeRoutingEvent.presentation(events, by: nil).summary)
    XCTAssertNil(NativeRoutingEvent.presentation([], by: .total).summary)
  }

  @MainActor
  func testRoutingStatusFilterUsesLoadedEventsAndPreservesTheirOrder() {
    let fixtures: [(seq: Int, status: Int?, done: Bool)] = [
      (9, 200, false), (3, 200, true), (8, nil, true), (7, 299, true),
      (1, 400, true), (2, 499, true), (6, 599, true), (4, 302, true),
      (5, 600, true), (10, 503, false), (11, 0, true), (12, 199, true)
    ]
    let routes: [[String: Any]] = fixtures.map { item in
      var row: [String: Any] = ["seq": item.seq, "done": item.done,
                                "provider": item.seq == 1 ? "other" : "relay"]
      if let status = item.status { row["status"] = status }
      if item.seq == 2 { row["canceled"] = true }
      return row
    }
    let projection = NativeAdminPageModel.sanitizedRoutingResponse(["routes": routes]) as? [String: Any]
    let safeRoutes = projection?["routes"] as? [[String: Any]] ?? []
    let events = safeRoutes.enumerated().compactMap { NativeRoutingEvent(object: $0.element, index: $0.offset) }
    func sequences(_ filter: NativeRoutingStatusFilter, query: String = "") -> [Int] {
      NativeRoutingEvent.matching(events, query: query, status: filter).map(\.sequence)
    }

    XCTAssertEqual(projection?["routesIncomplete"] as? Bool, false)
    XCTAssertEqual(sequences(.all, query: " \n"), fixtures.map(\.seq))
    XCTAssertEqual(sequences(.processing), [9, 10])
    XCTAssertEqual(sequences(.http2xx), [3, 7])
    XCTAssertEqual(sequences(.http4xx5xx), [1, 2, 6])
    XCTAssertEqual(sequences(.otherFinished), [8, 4, 5, 11, 12])
    XCTAssertEqual(sequences(.http4xx5xx, query: " ReLaY "), [2, 6])
    XCTAssertEqual(sequences(.all, query: "HTTP 200"), [3])
    XCTAssertEqual(sequences(.otherFinished, query: "无状态码"), [8, 11])
    XCTAssertTrue(sequences(.http2xx, query: "other").isEmpty)
    XCTAssertTrue(NativeRoutingEvent.matching([], query: "relay", status: .processing).isEmpty)
    XCTAssertNil(safeRoutes.first { $0["seq"] as? Int == 2 }?["canceled"])
    XCTAssertEqual(events.first?.statusLabel, "处理中")
    XCTAssertEqual(events.first { $0.sequence == 5 }?.statusLabel, "状态码 600")
  }
}

extension NativeUsageSummaryTests {
  @MainActor
  func testBuiltinPluginProjectionDropsRawConfigAndLocksInUseState() {
    let raw: [[String: Any]] = [[
      "id": "otel", "name": "Observability", "sub": "Send traces", "on": true,
      "chosen": false, "inUse": 1, "use": "Sending to a collector", "state": "active",
      "schema": ["type": "object", "properties": ["endpoint": ["type": "string"]]],
      "config": ["endpoint": "http://user:secret@collector.example"],
      "why": "private runtime diagnostic", "parts": [["secret": "do not retain"]]
    ]]
    let safe = NativeAdminPageModel.sanitizedBuiltinResponse(raw)
    XCTAssertEqual(safe.count, 1)
    XCTAssertEqual(safe.first?["inUse"] as? Int, 1)
    XCTAssertEqual(safe.first?["hasSettings"] as? Bool, true)
    XCTAssertNil(safe.first?["config"])
    XCTAssertNil(safe.first?["schema"])
    XCTAssertNil(safe.first?["why"])
    XCTAssertNil(safe.first?["parts"])
    guard let plugin = NativeBuiltinPlugin(object: safe[0]) else {
      XCTFail("Expected an allowlisted plugin")
      return
    }
    XCTAssertFalse(plugin.canTurnOff)
    XCTAssertTrue(plugin.isOn)
    XCTAssertFalse(plugin.broken)
  }
}

extension NativeUsageSummaryTests {
  @MainActor
  func testBuiltinSchemaEditorUsesOrderedTypedFieldsAndOmitsSensitiveConfig() {
    let response: [[String: Any]] = [[
      "id": "gateway", "name": "Gateway", "on": true, "chosen": true, "inUse": 0,
      "schema": [
        "type": "object", "x-order": ["enabled", "pageSize", "mode", "endpoint", "apiToken"],
        "properties": [
          "enabled": ["type": "boolean", "title": "Enabled", "default": true],
          "pageSize": ["type": "integer", "title": "Page size", "minimum": 1, "maximum": 50, "default": 10],
          "mode": ["type": "string", "title": "Mode", "enum": ["auto", "safe"], "default": "auto"],
          "endpoint": ["type": "string", "title": "Collector endpoint"],
          "apiToken": ["type": "string", "title": "API token", "default": "private-token"]
        ]
      ],
      "config": ["enabled": false, "pageSize": 20, "mode": "safe", "endpoint": "https://user:private@collector.invalid/v1", "apiToken": "very-secret"]
    ]]
    guard let editor = NativeAdminPageModel.builtinEditor(from: response, id: "gateway") else {
      XCTFail("Expected schema editor projection")
      return
    }
    XCTAssertEqual(editor.fields.map(\.id), ["enabled", "pageSize", "mode"])
    XCTAssertEqual(editor.fields.map(\.type), ["boolean", "integer", "string"])
    XCTAssertEqual(editor.fields.map(\.value), ["false", "20", "safe"])
    XCTAssertEqual(editor.fields.last?.choices, ["auto", "safe"])
    XCTAssertTrue(editor.omittedSensitiveSettings)
  }
}

extension NativeUsageSummaryTests {
  @MainActor
  func testRemoteAgentsProjectionDropsAddressesKeysAndReportIdentifiers() {
    let raw: [String: Any] = [
      "agents": [[
        "agent": "claude", "name": "Claude Code", "device": "studio", "keyName": "team",
        "keyId": "private-key-id", "addr": "10.0.0.8", "fwd": "user@phone",
        "via": "internal-proxy", "reported": "private-report-hash", "model": "sonnet",
        "provider": "office", "calls": 12, "last": "2026-12-21T09:00:00Z", "readOnly": false
      ]],
      "devices": [[
        "id": "private-report-hash", "keyId": "private-key-id", "keyName": "team",
        "device": "studio", "user": "person@example.com", "os": "linux", "version": "2.0",
        "at": "2026-12-21T09:00:00Z", "agents": [[
          "agent": "claude", "name": "Claude Code", "model": "sonnet", "effort": "high", "remote": true
        ]]
      ]],
      "unknown": "could not read usage log", "devicesUnknown": "could not read reports"
    ]
    let safe = NativeAdminPageModel.sanitizedRemoteAgentsResponse(raw) as? [String: Any]
    XCTAssertEqual(safe?["unknown"] as? Bool, true)
    XCTAssertEqual(safe?["devicesUnknown"] as? Bool, true)
    XCTAssertEqual(NativeAdminPageModel.safeRemoteDeviceName("192.168.1.10"), "远程设备（网络地址已隐藏）")
    XCTAssertEqual(NativeAdminPageModel.safeRemoteDeviceName("2001:db8::1"), "远程设备（网络地址已隐藏）")
    let caller = (safe?["agents"] as? [[String: Any]])?.first
    XCTAssertEqual(caller?["device"] as? String, "studio")
    XCTAssertEqual(caller?["reportsDevice"] as? Bool, true)
    XCTAssertNil(caller?["keyId"])
    XCTAssertNil(caller?["addr"])
    XCTAssertNil(caller?["fwd"])
    XCTAssertNil(caller?["via"])
    XCTAssertNil(caller?["reported"])
    guard let caller, let remote = NativeRemoteAgentRecord(object: caller) else {
      XCTFail("Expected safe remote caller model")
      return
    }
    XCTAssertEqual(remote.name, "Claude Code")
    XCTAssertEqual(remote.keyName, "team")
    XCTAssertNotNil(remote.last)
    let device = (safe?["devices"] as? [[String: Any]])?.first
    XCTAssertNil(device?["id"])
    XCTAssertNil(device?["keyId"])
    XCTAssertNil(device?["keyName"])
    XCTAssertNil(device?["user"])
    XCTAssertEqual((device?["agents"] as? [[String: Any]])?.first?["name"] as? String, "Claude Code")
    guard let device, let reported = NativeReportedDevice(object: device, index: 0) else {
      XCTFail("Expected safe device report model")
      return
    }
    XCTAssertEqual(reported.name, "studio")
    XCTAssertEqual(reported.agents.first?.effort, "high")
    XCTAssertTrue(reported.agents.first?.isRemote ?? false)
  }

  @MainActor
  func testRemoteAgentsProjectionBoundsTextContainersAndNumbers() {
    XCTAssertEqual(NativeAdminPageModel.safeRemoteDeviceName(String(repeating: "x", count: 129)), "远程设备（名称不可用）")
    let oversizedModel = String(repeating: "m", count: 257)
    let safe = NativeAdminPageModel.sanitizedRemoteAgentsResponse([
      "agents": [
        ["name": "Caller", "calls": true, "readOnly": 1, "model": oversizedModel, "provider": "safe"],
        ["name": String(repeating: "x", count: 129), "calls": 5]
      ],
      "devices": [["device": "remote-box", "agents": "not-an-array", "os": String(repeating: "o", count: 65)]]
    ]) as? [String: Any]
    let callers = safe?["agents"] as? [[String: Any]]
    XCTAssertEqual(callers?.count, 1)
    XCTAssertTrue(safe?["unknown"] as? Bool == true)
    XCTAssertEqual(callers?.first?["calls"] as? Int, 0)
    XCTAssertEqual(callers?.first?["readOnly"] as? Bool, false)
    XCTAssertEqual(callers?.first?["model"] as? String, "")
    let devices = safe?["devices"] as? [[String: Any]]
    XCTAssertEqual(devices?.first?["os"] as? String, "")
    XCTAssertTrue(safe?["devicesUnknown"] as? Bool == true)
    let capped = NativeAdminPageModel.sanitizedRemoteAgentsResponse([
      "agents": (0..<4097).map { ["name": "caller-\($0)"] }
    ]) as? [String: Any]
    XCTAssertEqual((capped?["agents"] as? [[String: Any]])?.count, 4096)
    XCTAssertTrue(capped?["unknown"] as? Bool == true)
  }
}

extension NativeUsageSummaryTests {
  @MainActor
  func testSettingsProjectionUsesExplicitLowRiskWhitelistOnly() {
    let raw: [String: Any] = [
      "colorblind": true,
      "reduceMotion": false,
      "noBird": true,
      "noSavings": false,
      "chineseUnits": true,
      "inUncached": true,
      "noStats": true,
      "agentTelemetryOff": true,
      "onNetwork": true,
      "mtls": true,
      "requestArchive": true,
      "gatewayConversations": true
    ]
    let toggles = NativeAdminPageModel.safeSettingsToggles(raw)
    XCTAssertEqual(toggles.map(\.id), ["colorblind", "reduceMotion", "noBird", "chineseUnits", "inUncached"])
    XCTAssertEqual(toggles.map(\.value), [true, false, true, true, true])
    XCTAssertFalse(NativeAdminPageModel.safeSettingsKeys.contains("noSavings"))
    XCTAssertFalse(NativeAdminPageModel.safeSettingsKeys.contains("mtls"))
    XCTAssertFalse(NativeAdminPageModel.safeSettingsKeys.contains("requestArchive"))
  }

  @MainActor
  func testSettingsProjectionDropsWrongTypesAndUnknownBooleans() {
    let raw: [String: Any] = [
      "colorblind": "true",
      "noBird": false,
      "unknownFlag": true
    ]
    let toggles = NativeAdminPageModel.safeSettingsToggles(raw)
    XCTAssertEqual(toggles.map(\.id), ["reduceMotion", "noBird", "chineseUnits", "inUncached"])
    XCTAssertEqual(toggles.map(\.value), [false, false, false, false])
  }
}

extension NativeUsageSummaryTests {
  @MainActor
  func testSettingsPatchPreservesVisiblePreferencesAndDropsComputedState() {
    let current: [String: Any] = [
      "theme": "dark", "lang": "zh", "tray": "window", "currency": "cny",
      "colorblind": false, "reduceMotion": false, "noBird": false,
      "builtins": [["id": "gateway", "config": ["secret": "never send"]]],
      "proxy": "direct", "proxies": [["name": "work", "url": "http://alice:private@proxy.invalid"]],
      "onNetwork": true, "mtls": true, "publicURL": "https://private.invalid"
    ]
    guard let body = NativeAdminPageModel.settingsPatchBody(current: current, key: "reduceMotion", value: true) else {
      XCTFail("Expected a complete settings patch body")
      return
    }
    XCTAssertEqual(body["theme"] as? String, "dark")
    XCTAssertEqual(body["lang"] as? String, "zh")
    XCTAssertEqual(body["tray"] as? String, "window")
    XCTAssertEqual(body["currency"] as? String, "cny")
    XCTAssertEqual(body["proxy"] as? String, "direct")
    XCTAssertEqual(body["reduceMotion"] as? Bool, true)
    XCTAssertNil(body["builtins"])
    XCTAssertNil(body["proxies"])
    XCTAssertNil(body["onNetwork"])
    XCTAssertNil(body["mtls"])
    XCTAssertNil(body["publicURL"])
    XCTAssertNil(NativeAdminPageModel.settingsPatchBody(current: current, key: "mtls", value: false))
    let response = NativeAdminPageModel.sanitizedSettingsResponse([
      "theme": "dark", "reduceMotion": true, "noSavings": false,
      "onNetwork": true, "mtls": true, "gateway": "https://private.invalid",
      "builtins": [["id": "x", "config": ["secret": "never display"]]]
    ]) as? [String: Any]
    XCTAssertEqual(response?["reduceMotion"] as? Bool, true)
    XCTAssertNil(response?["theme"])
    XCTAssertNil(response?["noSavings"])
    XCTAssertNil(response?["onNetwork"])
    XCTAssertNil(response?["mtls"])
    XCTAssertNil(response?["gateway"])
    XCTAssertNil(response?["builtins"])
    XCTAssertNil(response?["mtls"])
    XCTAssertNil(response?["gateway"])
    XCTAssertNil(response?["builtins"])
  }
}

extension NativeUsageSummaryTests {
  @MainActor
  func testLibrarySkillProjectionKeepsMetadataAndDropsPathsTextAndErrors() {
    let raw: [String: Any] = [
      "skills": [[
        "name": "house-style", "description": "private instructions", "kind": "github",
        "source": "/Users/private/.agents/skills/house-style", "origin": "private/repo",
        "repo": "private/repo", "agents": ["claude", "codex"], "manual": true,
        "missing": false, "edited": true, "pending": true, "offHere": false,
        "note": "do not expose", "problems": ["claude": "secret path"],
        "check": ["status": "update", "url": "https://private.invalid", "error": "private error", "limited": ["token": true]]
      ], [
        "name": "broken", "source": "/private", "check": ["status": "not-an-allowed-status"]
      ], [
        "name": "/Users/private/.agents/skills/path", "kind": "path", "manual": true
      ]],
      "autoUpdateSkills": true, "home": "/Users/private", "dir": "/private/library"
    ]
    let safe = NativeAdminPageModel.sanitizedLibrarySkillsResponse(raw) as? [String: Any]
    XCTAssertEqual(safe?["autoUpdateSkills"] as? Bool, true)
    let skills = safe?["skills"] as? [[String: Any]]
    XCTAssertEqual(skills?.count, 2)
    XCTAssertEqual(skills?.first?["name"] as? String, "house-style")
    XCTAssertEqual(skills?.first?["kind"] as? String, "github")
    XCTAssertEqual(skills?.first?["agentsCount"] as? Int, 2)
    XCTAssertEqual(skills?.first?["checkStatus"] as? String, "update")
    XCTAssertEqual(skills?.first?["checkLimited"] as? Bool, true)
    XCTAssertNil(skills?.first?["source"])
    XCTAssertNil(skills?.first?["description"])
    XCTAssertNil(skills?.first?["repo"])
    XCTAssertNil(skills?.first?["note"])
    XCTAssertNil(skills?.first?["problems"])
    XCTAssertNil(skills?.first?["check"])
    XCTAssertEqual(skills?.last?["checkStatus"] as? String, "")
    XCTAssertEqual(skills?.last?["kind"] as? String, "")
    XCTAssertNil(safe?["home"])
    XCTAssertNil(safe?["dir"])
    XCTAssertNil(NativeAdminPageModel.safeLibrarySkillName("/Users/private/skills/key"))
    XCTAssertNil(NativeAdminPageModel.safeLibrarySkillName("bad\nname"))
  }
  @MainActor
  func testLibraryServerProjectionKeepsOnlySafeMetadata() throws {
    let secret = "mcp-secret-must-not-be-kept"
    let raw: [String: Any] = [
      "servers": [
        ["name": "local_helper", "transport": "stdio", "command": "/private/bin/helper",
         "args": ["--token", secret], "env": ["TOKEN": secret], "url": "https://user:\(secret)@private.invalid",
         "headers": ["Authorization": secret], "oauth": ["clientSecret": secret],
         "agents": ["claude", "codex"], "local": true, "hidden": false, "problems": ["claude": "/private"]],
        ["name": "remote-http", "transport": "http", "url": "https://private.invalid", "agents": ["pi"], "hidden": true],
        ["name": "unassigned", "transport": "sse", "url": "https://private.invalid"],
        ["name": "../path", "transport": "stdio", "agents": []],
        ["name": "bad-transport", "transport": "websocket", "agents": []],
        ["name": "bad-boolean", "transport": "sse", "agents": [], "local": 1]
      ],
      "home": "/Users/private", "account": ["email": "private@example.invalid"]
    ]
    let safe = NativeAdminPageModel.sanitizedLibraryServersResponse(raw) as? [String: Any]
    let servers = safe?["servers"] as? [[String: Any]]
    XCTAssertEqual(servers?.count, 3)
    XCTAssertEqual(safe?["invalid"] as? Bool, true)
    XCTAssertEqual(servers?.first?["name"] as? String, "local_helper")
    XCTAssertEqual(servers?.first?["transport"] as? String, "stdio")
    XCTAssertEqual(servers?.first?["agentCount"] as? Int, 2)
    XCTAssertEqual(servers?.first?["local"] as? Bool, true)
    XCTAssertEqual(servers?.last?["hidden"] as? Bool, false)
    XCTAssertEqual(servers?.last?["agentCount"] as? Int, 0)
    XCTAssertEqual(Set((servers?.first ?? [:]).keys), Set(["name", "transport", "agentCount", "local", "hidden"]))
    XCTAssertNil(safe?["home"])
    XCTAssertNil(safe?["account"])
    let encoded = try JSONSerialization.data(withJSONObject: safe ?? [:])
    let text = try XCTUnwrap(String(data: encoded, encoding: .utf8))
    XCTAssertFalse(text.contains(secret))
    XCTAssertFalse(text.contains("private.invalid"))
    XCTAssertFalse(text.contains("/private"))
    XCTAssertNil(NativeAdminPageModel.safeLibraryServerName("../path"))
    XCTAssertNil(NativeAdminPageModel.safeLibraryServerName("bad\nname"))
    let overLimit = NativeAdminPageModel.sanitizedLibraryServersResponse([
      "servers": (0..<513).map { ["name": "server-\($0)", "transport": "stdio", "agents": []] }
    ]) as? [String: Any]
    XCTAssertEqual(overLimit?["invalid"] as? Bool, true)
  }
}

extension NativeUsageSummaryTests {
  @MainActor
  func testLibraryRuleProjectionDropsBodiesPathsAndProblems() throws {
    let body = "private prompt body must not enter native state"
    let raw: [String: Any] = [
      "rules": [
        ["name": "project-style", "body": body, "paths": ["src/private/**"], "agents": ["claude", "codex"],
         "files": ["claude": "/Users/private/.claude/rules/project-style.md"], "problems": ["codex": body]],
        ["name": "general", "body": body, "agents": ["pi"]],
        ["name": "../path", "body": body, "paths": [], "agents": []],
        ["name": "too-many-paths", "body": body, "paths": Array(repeating: "*.txt", count: 51), "agents": []]
      ],
      "home": "/Users/private", "agents": [["name": "private account"]]
    ]
    let safe = NativeAdminPageModel.sanitizedLibraryRulesResponse(raw) as? [String: Any]
    let rules = safe?["rules"] as? [[String: Any]]
    XCTAssertEqual(rules?.count, 2)
    XCTAssertEqual(safe?["invalid"] as? Bool, true)
    XCTAssertEqual(rules?.first?["name"] as? String, "project-style")
    XCTAssertEqual(rules?.first?["agentsCount"] as? Int, 2)
    XCTAssertEqual(rules?.first?["fileScoped"] as? Bool, true)
    XCTAssertEqual(rules?.last?["fileScoped"] as? Bool, false)
    XCTAssertEqual(Set((rules?.first ?? [:]).keys), Set(["name", "agentsCount", "fileScoped"]))
    XCTAssertNil(safe?["home"])
    XCTAssertNil(safe?["agents"])
    let encoded = try JSONSerialization.data(withJSONObject: safe ?? [:])
    let text = try XCTUnwrap(String(data: encoded, encoding: .utf8))
    XCTAssertFalse(text.contains(body))
    XCTAssertFalse(text.contains("/Users/private"))
    XCTAssertFalse(text.contains("src/private"))
  }
}

extension NativeUsageSummaryTests {
  @MainActor
  func testLibraryHookProjectionDropsCommandsPathsAndMatchers() throws {
    let command = "node /private/hook.js --token secret"
    let raw: [String: Any] = [
      "hooks": [
        ["name": "notify", "event": "before-tool", "command": command,
         "matcher": "write_file", "timeout": 60, "agents": ["claude", "codex"],
         "files": ["claude": "/Users/private/.claude/settings.json"],
         "problems": ["codex": command], "native": ["claude": "PreToolUse"]],
        ["name": "custom-hook", "event": "claude:PrivateEvent", "command": command, "agents": []],
        ["name": "bad/name", "event": "prompt", "agents": ["claude"]]
      ],
      "hookAgents": [["id": "claude", "file": "/private/settings.json"]]
    ]
    let safe = NativeAdminPageModel.sanitizedLibraryHooksResponse(raw) as? [String: Any]
    let hooks = safe?["hooks"] as? [[String: Any]]
    XCTAssertEqual(hooks?.count, 2)
    XCTAssertEqual(safe?["invalid"] as? Bool, true)
    XCTAssertEqual(hooks?.first?["event"] as? String, "before-tool")
    XCTAssertEqual(hooks?.first?["agentCount"] as? Int, 2)
    XCTAssertEqual(hooks?.last?["event"] as? String, "custom")
    XCTAssertEqual(Set((hooks?.first ?? [:]).keys), Set(["name", "event", "agentCount"]))
    XCTAssertNil(safe?["hookAgents"])
    let encoded = try JSONSerialization.data(withJSONObject: safe ?? [:])
    let text = try XCTUnwrap(String(data: encoded, encoding: .utf8))
    XCTAssertFalse(text.contains(command))
    XCTAssertFalse(text.contains("write_file"))
    XCTAssertFalse(text.contains("/Users/private"))
  }
}

extension NativeUsageSummaryTests {
  @MainActor
  func testLibraryFoundServerProjectionDropsAgentConfig() throws {
    let secret = "found-mcp-secret-must-not-escape"
    let raw: [String: Any] = [
      "foundServers": [
        ["server": ["name": "local_mcp", "transport": "stdio", "command": "/private/mcp",
                     "args": [secret], "env": ["TOKEN": secret], "url": "https://private.invalid",
                     "headers": ["Authorization": secret], "agents": ["claude", "codex"]],
         "others": ["claude", "codex"], "own": false, "icon": "private-icon"],
        ["server": ["name": "remote_mcp", "transport": "http", "url": "https://private.invalid",
                     "headers": ["Authorization": secret], "agents": ["pi"]], "own": true],
        ["server": ["name": "bad/name", "transport": "stdio", "agents": []]],
        ["server": ["name": "bad-own", "transport": "stdio", "agents": []], "own": 1]
      ],
      "home": "/Users/private", "agents": [["id": "private-agent"]]
    ]
    let safe = NativeAdminPageModel.sanitizedLibraryFoundServersResponse(raw) as? [String: Any]
    let found = safe?["foundServers"] as? [[String: Any]]
    XCTAssertEqual(found?.count, 2)
    XCTAssertEqual(safe?["invalid"] as? Bool, true)
    XCTAssertEqual(found?.first?["name"] as? String, "local_mcp")
    XCTAssertEqual(found?.first?["agentCount"] as? Int, 2)
    XCTAssertEqual(found?.last?["appOwned"] as? Bool, true)
    XCTAssertEqual(Set((found?.first ?? [:]).keys), Set(["name", "transport", "agentCount", "appOwned"]))
    XCTAssertNil(safe?["home"])
    XCTAssertNil(safe?["agents"])
    let encoded = try JSONSerialization.data(withJSONObject: safe ?? [:])
    let text = try XCTUnwrap(String(data: encoded, encoding: .utf8))
    XCTAssertFalse(text.contains(secret))
    XCTAssertFalse(text.contains("private.invalid"))
    XCTAssertFalse(text.contains("/private"))
  }
}

extension NativeUsageSummaryTests {
  @MainActor
  func testLibraryFoundSkillProjectionDropsSourcesAndContent() throws {
    let body = "private skill instructions must not escape"
    let raw: [String: Any] = [
      "foundSkills": [
        ["name": "local-helper", "description": body, "agents": ["claude", "codex"],
         "others": ["pi"], "copies": ["gemini"], "link": "/Users/private/.claude/skills/local-helper",
         "source": "/private/source", "manual": true, "shared": "/private/shared", "library": "/private/library"],
        ["name": "manual-skill", "description": body, "agents": [], "manual": false],
        ["name": "bad/name", "agents": []],
        ["name": "wrong-agents", "agents": "not-array"]
      ],
      "home": "/Users/private", "skills": [["name": "private"]]
    ]
    let safe = NativeAdminPageModel.sanitizedLibraryFoundSkillsResponse(raw) as? [String: Any]
    let skills = safe?["foundSkills"] as? [[String: Any]]
    XCTAssertEqual(skills?.count, 2)
    XCTAssertEqual(safe?["invalid"] as? Bool, true)
    XCTAssertEqual(skills?.first?["name"] as? String, "local-helper")
    XCTAssertEqual(skills?.first?["agentCount"] as? Int, 2)
    XCTAssertEqual(skills?.first?["otherCount"] as? Int, 1)
    XCTAssertEqual(skills?.first?["copyCount"] as? Int, 1)
    XCTAssertEqual(skills?.first?["manual"] as? Bool, true)
    XCTAssertEqual(Set((skills?.first ?? [:]).keys), Set(["name", "agentCount", "otherCount", "copyCount", "manual"]))
    XCTAssertNil(safe?["home"])
    XCTAssertNil(safe?["skills"])
    let encoded = try JSONSerialization.data(withJSONObject: safe ?? [:])
    let text = try XCTUnwrap(String(data: encoded, encoding: .utf8))
    XCTAssertFalse(text.contains(body))
    XCTAssertFalse(text.contains("/Users/private"))
    XCTAssertFalse(text.contains("/private/source"))
  }
}

extension NativeUsageSummaryTests {
  @MainActor
  func testLibraryFoundHookProjectionDropsCommandsMatchersAndPaths() throws {
    let command = "node /private/hook.js --token secret"
    let raw: [String: Any] = [
      "foundHooks": [
        ["agent": "claude", "event": "PreToolUse", "matcher": "write_file", "commands": [command],
         "file": "/Users/private/.claude/settings.json", "key": "secret-key", "own": "rtk",
         "hook": ["name": "managed", "command": command]],
        ["agent": "codex", "event": "Notification", "commands": ["echo secret", "node /private/other.js"]],
        ["agent": "claude", "event": "PreToolUse", "matcher": "read_file", "commands": ["private alternate hook"]],
        ["agent": "claude", "event": "", "commands": []]
      ],
      "home": "/Users/private", "agents": [["id": "private"]]
    ]
    let safe = NativeAdminPageModel.sanitizedLibraryFoundHooksResponse(raw) as? [String: Any]
    let hooks = safe?["foundHooks"] as? [[String: Any]]
    XCTAssertEqual(hooks?.count, 3)
    XCTAssertEqual(hooks?.filter { $0["agent"] as? String == "claude" }.count, 2)
    XCTAssertEqual(safe?["invalid"] as? Bool, true)
    XCTAssertEqual(hooks?.first?["agent"] as? String, "claude")
    XCTAssertEqual(hooks?.first?["event"] as? String, "custom")
    XCTAssertEqual(hooks?.first?["commandCount"] as? Int, 1)
    XCTAssertEqual(hooks?.first?["hasMatcher"] as? Bool, true)
    XCTAssertEqual(hooks?.first?["hasLibraryHook"] as? Bool, true)
    XCTAssertNil(safe?["home"])
    XCTAssertNil(safe?["agents"])
    XCTAssertEqual(Set((hooks?.first ?? [:]).keys), Set(["agent", "event", "commandCount", "hasMatcher", "hasLibraryHook"]))
    let encoded = try JSONSerialization.data(withJSONObject: safe ?? [:])
    let text = try XCTUnwrap(String(data: encoded, encoding: .utf8))
    XCTAssertFalse(text.contains(command))
    XCTAssertFalse(text.contains("write_file"))
    XCTAssertFalse(text.contains("/Users/private"))
    XCTAssertFalse(text.contains("secret-key"))
  }
}

extension NativeUsageSummaryTests {
  @MainActor
  func testLibrarySubagentProjectionDropsPromptToolsAndSourcePaths() throws {
    let prompt = "private subagent instructions must not escape"
    let raw: [String: Any] = [
      "subagents": [
        ["name": "planner", "description": "private description", "prompt": prompt,
         "model": "secret-route-model", "effort": "high", "agents": ["claude", "codex"],
         "skills": ["private-skill"], "mcp": ["private-server"],
         "tools": [["name": "Bash", "server": "hidden", "tool": "x"]],
         "disallowedTools": [["name": "Write"]], "files": ["claude": "/Users/private/agent.md"],
         "path": "/private/subagents/planner.md", "problems": ["codex": prompt]],
        ["name": "minimal", "agents": ["pi"]],
        ["name": "bad/name", "agents": []],
        ["name": "bad-tools", "agents": ["codex"], "tools": "not-array"]
      ],
      "subagentAgents": [["id": "private-agent", "dir": "/private"]],
      "home": "/Users/private"
    ]
    let safe = NativeAdminPageModel.sanitizedLibrarySubagentsResponse(raw) as? [String: Any]
    let rows = safe?["subagents"] as? [[String: Any]]
    XCTAssertEqual(rows?.count, 2)
    XCTAssertEqual(safe?["invalid"] as? Bool, true)
    XCTAssertEqual(rows?.first?["name"] as? String, "planner")
    XCTAssertEqual(rows?.first?["agentCount"] as? Int, 2)
    XCTAssertEqual(rows?.first?["skillCount"] as? Int, 1)
    XCTAssertEqual(rows?.first?["mcpCount"] as? Int, 1)
    XCTAssertEqual(rows?.first?["hasCustomModel"] as? Bool, true)
    XCTAssertEqual(rows?.first?["hasCustomEffort"] as? Bool, true)
    XCTAssertEqual(rows?.first?["toolCount"] as? Int, 1)
    XCTAssertEqual(rows?.first?["disallowedToolCount"] as? Int, 1)
    XCTAssertEqual(rows?.last?["hasCustomModel"] as? Bool, false)
    XCTAssertEqual(Set((rows?.first ?? [:]).keys), Set(["name", "agentCount", "skillCount", "mcpCount", "hasCustomModel", "hasCustomEffort", "toolCount", "disallowedToolCount"]))
    XCTAssertNil(safe?["subagentAgents"])
    XCTAssertNil(safe?["home"])
    let encoded = try JSONSerialization.data(withJSONObject: safe ?? [:])
    let text = try XCTUnwrap(String(data: encoded, encoding: .utf8))
    XCTAssertFalse(text.contains(prompt))
    XCTAssertFalse(text.contains("private description"))
    XCTAssertFalse(text.contains("private-skill"))
    XCTAssertFalse(text.contains("private-server"))
    XCTAssertFalse(text.contains("/Users/private"))
    XCTAssertFalse(text.contains("secret-route-model"))
    XCTAssertFalse(text.contains("Bash"))
  }
}

extension NativeUsageSummaryTests {
  @MainActor
  func testLibraryEnvironmentProjectionHidesSensitiveNamesAndAllValues() throws {
    let secret = "environment-value-must-not-escape"
    let raw: [String: Any] = [
      "env": [
        ["name": "EDITOR_MODE", "value": "safe", "agents": ["claude", "codex"]],
        ["name": "SAFE_MODE", "value": "enabled", "agents": ["claude"]],
        ["name": "OPENAI_API_KEY", "value": secret, "agents": ["claude"]],
        ["name": "AUTHORIZATION", "value": secret, "agents": ["codex"]],
        ["name": "DATABASE_URL", "value": "postgres://private.invalid", "agents": ["codex"]],
        ["name": "openaiApiKey", "value": secret, "agents": ["claude"]],
        ["name": "CLIENTSECRET", "value": secret, "agents": ["claude"]],
        ["name": "bad-name", "value": "skip", "agents": []],
        ["name": "BAD_AGENTS", "value": "skip", "agents": "not-an-array"]
      ],
      "home": "/Users/private", "envAgents": [["file": "/private/settings"]]
    ]
    let safe = NativeAdminPageModel.sanitizedLibraryEnvResponse(raw) as? [String: Any]
    let variables = safe?["env"] as? [[String: Any]]
    XCTAssertEqual(variables?.count, 2)
    XCTAssertEqual(safe?["hiddenCount"] as? Int, 5)
    XCTAssertEqual(safe?["invalid"] as? Bool, true)
    XCTAssertEqual(variables?.first?["name"] as? String, "EDITOR_MODE")
    XCTAssertEqual(variables?.last?["name"] as? String, "SAFE_MODE")
    XCTAssertEqual(variables?.first?["isSet"] as? Bool, true)
    XCTAssertEqual(variables?.first?["agentCount"] as? Int, 2)
    XCTAssertEqual(Set((variables?.first ?? [:]).keys), Set(["name", "isSet", "agentCount"]))
    XCTAssertNil(safe?["home"])
    XCTAssertNil(safe?["envAgents"])
    let encoded = try JSONSerialization.data(withJSONObject: safe ?? [:])
    let text = try XCTUnwrap(String(data: encoded, encoding: .utf8))
    XCTAssertFalse(text.contains(secret))
    XCTAssertFalse(text.contains("OPENAI_API_KEY"))
    XCTAssertFalse(text.contains("openaiApiKey"))
    XCTAssertFalse(text.contains("CLIENTSECRET"))
    XCTAssertFalse(text.contains("AUTHORIZATION"))
    XCTAssertFalse(text.contains("DATABASE_URL"))
    XCTAssertTrue(text.contains("SAFE_MODE"))
    XCTAssertFalse(text.contains("private.invalid"))
    XCTAssertNil(NativeAdminPageModel.safeEnvironmentName("1INVALID"))
    XCTAssertNil(NativeAdminPageModel.safeEnvironmentName("TOO-LONG" + String(repeating: "X", count: 64)))
    let capped = NativeAdminPageModel.sanitizedLibraryEnvResponse([
      "env": (0..<513).map { ["name": "SAFE_\($0)", "value": "v", "agents": []] }
    ]) as? [String: Any]
    XCTAssertEqual(capped?["invalid"] as? Bool, true)
    XCTAssertEqual((capped?["env"] as? [[String: Any]])?.count, 0)
  }
}

extension NativeUsageSummaryTests {
  @MainActor
  func testLibraryProjectProjectionDropsPathsResourceNamesAndContents() throws {
    let body = "private project instructions must not escape"
    let raw: [String: Any] = [
      "projects": [
        ["dir": "/Users/private/work/client-a", "name": "client-a", "copy": true, "mainOnly": false,
         "missing": false, "trees": ["/Users/private/work/client-a-wt"], "instr": body,
         "skills": ["private-skill": ["claude", "codex"]],
         "servers": ["private-mcp": ["claude"]],
         "subagents": ["private-agent": ["codex"]], "hooks": ["private-hook": ["claude"]],
         "plugins": ["private-plugin": ["claude"]], "agentFiles": ["/private/agent.md"],
         "instrFiles": ["/private/CLAUDE.md"], "problems": ["private-skill": body]],
        ["dir": "/Users/private/work/missing", "copy": false, "missing": true,
         "skills": [String: [String]](), "servers": [String: [String]](),
         "subagents": [String: [String]](), "hooks": [String: [String]](), "plugins": [String: [String]]()]
      ],
      "home": "/Users/private"
    ]
    let safe = NativeAdminPageModel.sanitizedLibraryProjectsResponse(raw) as? [String: Any]
    let projects = safe?["projects"] as? [[String: Any]]
    XCTAssertEqual(projects?.count, 2)
    XCTAssertEqual(safe?["invalid"] as? Bool, false)
    XCTAssertEqual(projects?.first?["name"] as? String, "项目 1")
    XCTAssertEqual(projects?.first?["agentCount"] as? Int, 2)
    XCTAssertEqual(projects?.first?["skillCount"] as? Int, 1)
    XCTAssertEqual(projects?.first?["serverCount"] as? Int, 1)
    XCTAssertEqual(projects?.first?["subagentCount"] as? Int, 1)
    XCTAssertEqual(projects?.first?["hookCount"] as? Int, 1)
    XCTAssertEqual(projects?.first?["pluginCount"] as? Int, 1)
    XCTAssertEqual(projects?.first?["hasInstructions"] as? Bool, true)
    XCTAssertEqual(projects?.last?["missing"] as? Bool, true)
    let encoded = try JSONSerialization.data(withJSONObject: safe ?? [:])
    let text = try XCTUnwrap(String(data: encoded, encoding: .utf8))
    XCTAssertFalse(text.contains("client-a"))
    XCTAssertFalse(text.contains("private-skill"))
    XCTAssertFalse(text.contains("private-mcp"))
    XCTAssertFalse(text.contains("private project instructions"))
    XCTAssertFalse(text.contains("/Users/private"))
  }
}

extension NativeUsageSummaryTests {
  @MainActor
  func testLibraryCommandProjectionDropsPromptAndBoundsNames() throws {
    let prompt = "private command prompt content must not escape"
    let raw: [String: Any] = [
      "commands": [
        ["name": "review-code", "prompt": prompt, "description": "Private description", "agents": ["claude", "codex"], "taken": ["file": "/Users/private/command.md"]],
        ["name": "fix_bug", "prompt": "", "description": "", "agents": ["pi"]],
        ["name": "../unsafe", "prompt": prompt, "agents": []],
        ["name": "bad-agents", "prompt": prompt, "agents": ["claude", 7]]
      ],
      "home": "/Users/private", "commandAgents": [["dir": "/private/commands"]]
    ]
    let safe = NativeAdminPageModel.sanitizedLibraryCommandsResponse(raw) as? [String: Any]
    let rows = safe?["commands"] as? [[String: Any]]
    XCTAssertEqual(rows?.count, 2)
    XCTAssertEqual(safe?["invalid"] as? Bool, true)
    XCTAssertEqual(rows?.first?["name"] as? String, "review-code")
    XCTAssertEqual(rows?.first?["agentCount"] as? Int, 2)
    XCTAssertEqual(rows?.first?["hasPrompt"] as? Bool, true)
    XCTAssertEqual(rows?.first?["hasDescription"] as? Bool, true)
    XCTAssertEqual(rows?.last?["hasPrompt"] as? Bool, false)
    XCTAssertEqual(Set((rows?.first ?? [:]).keys), Set(["name", "agentCount", "hasPrompt", "hasDescription"]))
    XCTAssertNil(safe?["home"])
    XCTAssertNil(safe?["commandAgents"])
    XCTAssertNil(NativeAdminPageModel.safeLibraryCommandName("../unsafe"))
    XCTAssertNil(NativeAdminPageModel.safeLibraryCommandName("UpperCase"))
    let encoded = try JSONSerialization.data(withJSONObject: safe ?? [:])
    let text = try XCTUnwrap(String(data: encoded, encoding: .utf8))
    XCTAssertFalse(text.contains(prompt))
    XCTAssertFalse(text.contains("Private description"))
    XCTAssertFalse(text.contains("/Users/private"))
  }
}

extension NativeUsageSummaryTests {
  @MainActor
  func testLibraryPluginProjectionDropsSourcesChecksAndRawParts() throws {
    let source = "https://user:secret@private.invalid/plugin.git"
    let raw: [String: Any] = [
      "plugins": [
        ["name": "safe-plugin", "version": "1.2.3", "description": "private description", "source": source,
         "pick": "secret-selector", "agents": ["claude", "codex"], "skills": ["private-skill"],
         "mcp": ["private-mcp"], "hooks": ["private-hook"], "subagents": ["private-agent"],
         "extensions": ["/private/extension.js"], "commands": [["name": "private-command", "prompt": "private prompt"]],
         "off": true, "pending": false, "missing": ["skill private"] ,
         "dir": "/Users/private/plugin", "hash": "private-hash", "check": ["error": "private error"]],
        ["name": "minimal", "agents": ["pi"]],
        ["name": "../unsafe", "agents": []],
        ["name": "bad-flag", "agents": [], "off": 1],
        ["name": "bad-missing", "agents": [], "missing": "not-array"]
      ],
      "home": "/Users/private"
    ]
    let safe = NativeAdminPageModel.sanitizedLibraryPluginsResponse(raw) as? [String: Any]
    let plugins = safe?["plugins"] as? [[String: Any]]
    XCTAssertEqual(plugins?.count, 2)
    XCTAssertEqual(safe?["invalid"] as? Bool, true)
    XCTAssertEqual(plugins?.first?["name"] as? String, "safe-plugin")
    XCTAssertEqual(plugins?.first?["agentsCount"] as? Int, 2)
    XCTAssertEqual(plugins?.first?["skillsCount"] as? Int, 1)
    XCTAssertEqual(plugins?.first?["commandsCount"] as? Int, 1)
    XCTAssertEqual(plugins?.first?["off"] as? Bool, true)
    XCTAssertEqual(plugins?.last?["name"] as? String, "minimal")
    XCTAssertEqual(Set((plugins?.first ?? [:]).keys), Set(["name", "off", "pending", "missingCount", "agentsCount", "skillsCount", "mcpCount", "hooksCount", "subagentsCount", "extensionsCount", "commandsCount", "version"]))
    XCTAssertNil(safe?["home"])
    let encoded = try JSONSerialization.data(withJSONObject: safe ?? [:])
    let text = try XCTUnwrap(String(data: encoded, encoding: .utf8))
    XCTAssertFalse(text.contains(source))
    XCTAssertFalse(text.contains("private description"))
    XCTAssertFalse(text.contains("private-skill"))
    XCTAssertFalse(text.contains("private-command"))
    XCTAssertFalse(text.contains("/Users/private"))
  }
}

extension NativeUsageSummaryTests {
  @MainActor
  func testLibraryInstructionsProjectionDropsEveryTextAndFilePath() throws {
    let body = "private shared instructions must not escape"
    let raw: [String: Any] = [
      "shared": body,
      "sets": [
        ["id": "private-id", "name": "private-set-name", "text": body, "on": true,
         "agents": ["claude", "codex"], "file": "/Users/private/set.md", "picked": true],
        ["id": "private-off", "name": "private-off-name", "text": "", "on": false, "agents": []],
        ["id": "private-omitted", "name": "private-omitted-name", "text": body, "agents": []],
        ["text": body, "on": 1, "agents": []]
      ],
      "agents": [
        ["agent": "claude", "name": "Private Agent Name", "path": "/Users/private/CLAUDE.md", "on": true, "extra": body],
        ["agent": "codex", "name": "Private Codex", "path": "/private/AGENTS.md", "on": false, "override": "/private/override.md"]
      ]
    ]
    let safe = NativeAdminPageModel.sanitizedLibraryInstructionsResponse(raw) as? [String: Any]
    XCTAssertEqual(safe?["hasShared"] as? Bool, true)
    XCTAssertEqual(safe?["setCount"] as? Int, 3)
    XCTAssertEqual(safe?["enabledSetCount"] as? Int, 1)
    XCTAssertEqual(safe?["agentCount"] as? Int, 2)
    XCTAssertEqual(safe?["enabledAgentCount"] as? Int, 1)
    XCTAssertEqual(safe?["invalid"] as? Bool, true)
    let encoded = try JSONSerialization.data(withJSONObject: safe ?? [:])
    let text = try XCTUnwrap(String(data: encoded, encoding: .utf8))
    XCTAssertFalse(text.contains(body))
    XCTAssertFalse(text.contains("Private Agent Name"))
    XCTAssertFalse(text.contains("private-set-name"))
    XCTAssertFalse(text.contains("/Users/private"))
    XCTAssertFalse(text.contains("private-id"))
  }
}

extension NativeUsageSummaryTests {
  @MainActor
  func testLibrarySkillGroupsProjectionKeepsCountsOnly() throws {
    let raw: [String: Any] = [
      "skillGroups": [
        ["name": "private sensitive group", "skills": ["private-skill-a", "private-skill-b"]],
        ["name": "client-project", "skills": ["internal-name"]],
        ["name": "bad-control\n", "skills": ["ignored"]],
        ["name": "wrong-shape", "skills": "not-an-array"]
      ],
      "skills": [["name": "secret-skill"]], "home": "/Users/private"
    ]
    let safe = NativeAdminPageModel.sanitizedLibrarySkillGroupsResponse(raw) as? [String: Any]
    XCTAssertEqual(safe?["groupCount"] as? Int, 2)
    XCTAssertEqual(safe?["membershipCount"] as? Int, 3)
    XCTAssertEqual(safe?["invalid"] as? Bool, true)
    let encoded = try JSONSerialization.data(withJSONObject: safe ?? [:])
    let text = try XCTUnwrap(String(data: encoded, encoding: .utf8))
    XCTAssertFalse(text.contains("private sensitive group"))
    XCTAssertFalse(text.contains("private-skill-a"))
    XCTAssertFalse(text.contains("client-project"))
    XCTAssertFalse(text.contains("secret-skill"))
    XCTAssertFalse(text.contains("/Users/private"))
  }
}

extension NativeUsageSummaryTests {
  @MainActor
  func testLibrarySameNameSkillsProjectionKeepsAggregateCountsOnly() throws {
    let raw: [String: Any] = [
      "sameNameSkills": [
        ["name": "private-project-skill", "description": "private text", "path": "/Users/private/a/skill.md",
         "agents": ["claude", "codex"], "same": true, "manual": false],
        ["name": "client-internal", "link": "/private/link", "agents": ["pi"], "same": false, "manual": true],
        ["name": "private-project-skill", "agents": ["gemini"], "same": false],
        ["name": "bad/name", "agents": ["ignored"]],
        ["name": "bad-shape", "agents": ["claude", 1]]
      ],
      "home": "/Users/private"
    ]
    let safe = NativeAdminPageModel.sanitizedLibrarySameNameSkillsResponse(raw) as? [String: Any]
    XCTAssertEqual(safe?["entryCount"] as? Int, 3)
    XCTAssertEqual(safe?["skillCount"] as? Int, 2)
    XCTAssertEqual(safe?["agentCount"] as? Int, 4)
    XCTAssertEqual(safe?["sameCount"] as? Int, 1)
    XCTAssertEqual(safe?["manualCount"] as? Int, 1)
    XCTAssertEqual(safe?["invalid"] as? Bool, true)
    XCTAssertNil(safe?["home"])
    let encoded = try JSONSerialization.data(withJSONObject: safe ?? [:])
    let text = try XCTUnwrap(String(data: encoded, encoding: .utf8))
    XCTAssertFalse(text.contains("private-project-skill"))
    XCTAssertFalse(text.contains("client-internal"))
    XCTAssertFalse(text.contains("private text"))
    XCTAssertFalse(text.contains("/Users/private"))
  }
}

extension NativeUsageSummaryTests {
  @MainActor
  func testLibraryMemoryProjectionDropsAllTextNamesAndPaths() throws {
    let memoryText = "private memory facts, names, and project details"
    let raw: [String: Any] = [
      "memories": [
        ["id": "private-id", "text": memoryText, "kind": "profile", "status": "active", "scope": "global", "tags": ["private-tag"], "sources": [["dir": "/Users/private", "quote": memoryText]]],
        ["text": "private candidate", "kind": "fact", "status": "candidate", "scope": "project:/private/project"],
        ["text": "private archived", "kind": "rule", "status": "archived"],
        ["text": "private superseded", "kind": "episode", "status": "superseded"],
        ["text": "bad kind", "kind": "unknown", "status": "active"]
      ],
      "projects": ["/Users/private/project": ["key": "private-project", "roots": ["/private/root"]] as [String: Any]],
      "suggestions": [["text": memoryText, "project": "/private"] as [String: Any]],
      "digest": true, "agents": ["claude", "codex"]
    ]
    let safe = NativeAdminPageModel.sanitizedLibraryMemoryResponse(raw) as? [String: Any]
    XCTAssertEqual(safe?["memoryCount"] as? Int, 4)
    XCTAssertEqual(safe?["activeCount"] as? Int, 1)
    XCTAssertEqual(safe?["candidateCount"] as? Int, 1)
    XCTAssertEqual(safe?["archivedCount"] as? Int, 1)
    XCTAssertEqual(safe?["supersededCount"] as? Int, 1)
    XCTAssertEqual(safe?["projectCount"] as? Int, 1)
    XCTAssertEqual(safe?["suggestionCount"] as? Int, 1)
    XCTAssertEqual(safe?["digestEnabled"] as? Bool, true)
    XCTAssertEqual(safe?["digestAgentCount"] as? Int, 2)
    XCTAssertEqual(safe?["invalid"] as? Bool, true)
    let encoded = try JSONSerialization.data(withJSONObject: safe ?? [:])
    let text = try XCTUnwrap(String(data: encoded, encoding: .utf8))
    XCTAssertFalse(text.contains(memoryText))
    XCTAssertFalse(text.contains("private-id"))
    XCTAssertFalse(text.contains("private-tag"))
    XCTAssertFalse(text.contains("private-project"))
    XCTAssertFalse(text.contains("/Users/private"))
  }
}

extension NativeUsageSummaryTests {
  @MainActor
  func testLibraryMemoryStatsProjectionKeepsCountsOnly() throws {
    let raw: [String: Any] = [
      "days": [
        ["day": "2026-12-01", "created": ["user": 2, "agent": 1], "updated": 3,
         "cleaned": ["you": 1], "searches": 4, "found": 3, "recalled": 9, "recorded": true],
        ["day": "2026-12-02", "created": ["imported": 2], "updated": 1,
         "cleaned": ["tidy": 2, "expiry": 1], "searches": 2, "found": 0, "recalled": 0,
         "recorded": true, "backfilled": false]
      ],
      "since": "2026-12-01", "active": 4, "candidates": 2, "used": 3,
      "path": "/private/memory-stats", "body": "private memory data"
    ]
    let stats = try XCTUnwrap(NativeAdminPageModel.memoryStats(from: raw, expectedDays: 2))
    XCTAssertEqual(stats.daysCount, 2)
    XCTAssertEqual(stats.createdTotal, 5)
    XCTAssertEqual(stats.updatedTotal, 4)
    XCTAssertEqual(stats.cleanedTotal, 4)
    XCTAssertEqual(stats.searchTotal, 6)
    XCTAssertEqual(stats.foundTotal, 3)
    XCTAssertEqual(stats.recalledTotal, 9)
    XCTAssertEqual(stats.active, 4)
    XCTAssertEqual(stats.candidates, 2)
    XCTAssertEqual(stats.used, 3)
    let safe = try XCTUnwrap(NativeAdminPageModel.sanitizedLibraryMemoryStatsResponse(raw, expectedDays: 2) as? [String: Any])
    XCTAssertEqual(Set(safe.keys), Set(["daysCount", "createdTotal", "updatedTotal", "cleanedTotal", "searchTotal", "foundTotal", "recalledTotal", "active", "candidates", "used"]))
    XCTAssertEqual(safe["daysCount"] as? Int, 2)
    XCTAssertNil(safe["since"])
    let encoded = try JSONSerialization.data(withJSONObject: safe)
    let text = try XCTUnwrap(String(data: encoded, encoding: .utf8))
    XCTAssertFalse(text.contains("private"))
  }

  @MainActor
  func testLibraryMemoryStatsProjectionRejectsMalformedAndImpossibleValues() {
    let base: [String: Any] = [
      "days": [["day": "2026-12-01", "updated": 0, "searches": 0, "found": 0,
                "recalled": 0, "recorded": true]],
      "active": 1, "candidates": 0, "used": 0
    ]
    XCTAssertNotNil(NativeAdminPageModel.memoryStats(from: base, expectedDays: 1))
    let backfilled: [String: Any] = [
      "days": [["day": "2026-11-30", "created": ["imported": 2], "recorded": false, "backfilled": true]],
      "active": 1, "candidates": 0, "used": 0
    ]
    XCTAssertEqual(NativeAdminPageModel.memoryStats(from: backfilled, expectedDays: 1)?.createdTotal, 2)
    let malformed: [[String: Any]] = [
      ["day": "2026-13-01", "recorded": true],
      ["day": "2026-12-01", "recorded": 1],
      ["day": "2026-12-01", "created": ["unknown": 1], "recorded": true],
      ["day": "2026-12-01", "updated": -1, "recorded": true],
      ["day": "2026-12-01", "updated": 1.5, "recorded": true],
      ["day": "2026-12-01", "updated": Double.infinity, "recorded": true],
      ["day": "2026-12-01", "updated": 9_007_199_254_740_992, "recorded": true],
      ["day": "2026-12-01", "searches": true, "recorded": true],
      ["day": "2026-12-01", "searches": 1, "found": 2, "recorded": true],
      ["day": "2026-12-01", "created": ["user": 1], "recorded": false]
    ]
    for row in malformed {
      var response = base
      response["days"] = [row]
      XCTAssertNil(NativeAdminPageModel.memoryStats(from: response, expectedDays: 1))
      XCTAssertEqual(NativeAdminPageModel.sanitizedLibraryMemoryStatsResponse(response, expectedDays: 1) as? [String: Bool], ["invalid": true])
    }
    var missingCount = base
    missingCount.removeValue(forKey: "used")
    XCTAssertNil(NativeAdminPageModel.memoryStats(from: missingCount, expectedDays: 1))
    var wrongWindow = base
    let validDay: [String: Any] = ["day": "2026-12-01", "recorded": true]
    wrongWindow["days"] = [validDay, ["day": "2026-12-02", "recorded": true]]
    XCTAssertNil(NativeAdminPageModel.memoryStats(from: wrongWindow, expectedDays: 30))
    var duplicateDates = base
    duplicateDates["days"] = [validDay, validDay]
    XCTAssertNil(NativeAdminPageModel.memoryStats(from: duplicateDates, expectedDays: 2))
    var unorderedDates = base
    unorderedDates["days"] = [validDay, ["day": "2026-11-30", "recorded": true]]
    XCTAssertNil(NativeAdminPageModel.memoryStats(from: unorderedDates, expectedDays: 2))
    var overflowing = base
    overflowing["days"] = [
      ["day": "2026-12-01", "updated": 9_007_199_254_740_991, "recorded": true],
      ["day": "2026-12-02", "updated": 1, "recorded": true]
    ]
    XCTAssertNil(NativeAdminPageModel.memoryStats(from: overflowing, expectedDays: 2))
    var impossible = base
    impossible["used"] = 2
    XCTAssertNil(NativeAdminPageModel.memoryStats(from: impossible, expectedDays: 1))
  }
}

extension NativeUsageSummaryTests {
  @MainActor
  func testLibraryAgentProjectionDropsNamesPathsAndSharedResourceIdentifiers() throws {
    let raw: [String: Any] = [
      "agents": [
        ["id": "private-agent-id", "name": "Client Product Name", "icon": "secret-icon",
         "instructions": "/Users/private/AGENTS.md", "mcp": "/Users/private/mcp.json", "skills": "/Users/private/skills",
         "projectSkills": "/private/project/.agents/skills", "noRemote": true, "noSSE": false, "toolsOff": true,
         "sameSkills": ["private-shared-skill"], "sameMCP": ["private-server"], "note": "private instruction"],
        ["id": "claude", "name": "Claude Code", "instructions": "", "mcp": "", "skills": "/users/claude/skills",
         "noRemote": false, "noSSE": true, "toolsOff": false, "sameSkills": ["second"], "sameMCP": []],
        ["id": "bad-agent", "name": "Bad", "noRemote": "true", "skills": "wrong"]
      ],
      "servers": [["name": "private server"]], "skills": [["name": "private skill"]]
    ]
    let safe = NativeAdminPageModel.sanitizedLibraryAgentsResponse(raw) as? [String: Any]
    XCTAssertEqual(safe?["agentCount"] as? Int, 2)
    XCTAssertEqual(safe?["instructionsCount"] as? Int, 1)
    XCTAssertEqual(safe?["mcpCount"] as? Int, 1)
    XCTAssertEqual(safe?["skillsCount"] as? Int, 2)
    XCTAssertEqual(safe?["projectSkillsCount"] as? Int, 1)
    XCTAssertEqual(safe?["noRemoteCount"] as? Int, 1)
    XCTAssertEqual(safe?["noSSECount"] as? Int, 1)
    XCTAssertEqual(safe?["toolsOffCount"] as? Int, 1)
    XCTAssertEqual(safe?["sameSkillsCount"] as? Int, 2)
    XCTAssertEqual(safe?["sameMCPCount"] as? Int, 1)
    XCTAssertEqual(safe?["invalid"] as? Bool, true)
    let encoded = try JSONSerialization.data(withJSONObject: safe ?? [:])
    let text = try XCTUnwrap(String(data: encoded, encoding: .utf8))
    XCTAssertFalse(text.contains("private-agent-id"))
    XCTAssertFalse(text.contains("Client Product Name"))
    XCTAssertFalse(text.contains("/Users/private"))
    XCTAssertFalse(text.contains("private-shared-skill"))
    XCTAssertFalse(text.contains("private-server"))
  }
}

extension NativeUsageSummaryTests {
  @MainActor
  func testAdminUsageProjectionDropsIdentityCostAndRawGroups() {
    let raw: [String: Any] = [
      "period": "30d", "since": "2026-11-21", "calls": 17, "errors": 2,
      "retried": 3, "canceled": 1, "loops": 1, "cache_unknown_calls": 4,
      "input": 1200, "output": 800, "cache_read": 300, "cache_write": 200, "cache_write_1h": 75,
      "cache_unknown": 50, "reasoning": 90,
      "cache_prompt": 300, "cache_hit_rate": 1.0,
      "cost": 12.34, "credits": 9, "account": "person@example.com", "path": "/private/usage.json",
      "providers": [["name": "private provider", "account": "private@example.com"]],
      "models": [["name": "Private Claude", "calls": 17]],
      "series": [["label": "today", "calls": 17]],
      "requests": [["host": "https://private.invalid", "status": 200]]
    ]
    let safe = NativeAdminPageModel.sanitizedUsageResponse(raw) as? [String: Any]
    XCTAssertEqual(safe?["period"] as? String, "30d")
    XCTAssertEqual(safe?["calls"] as? Int, 17)
    XCTAssertEqual(safe?["retried"] as? Int, 3)
    XCTAssertEqual(safe?["canceled"] as? Int, 1)
    XCTAssertEqual(safe?["loops"] as? Int, 1)
    XCTAssertEqual(safe?["cache_unknown_calls"] as? Int, 4)
    XCTAssertEqual(safe?["cache_read"] as? Int, 300)
    XCTAssertEqual(safe?["cache_write"] as? Int, 200)
    XCTAssertEqual(safe?["cache_write_1h"] as? Int, 75)
    XCTAssertEqual(safe?["cache_prompt"] as? Int, 1650)
    XCTAssertNil(safe?["cache_hit_rate"])
    XCTAssertNil(safe?["cost"])
    XCTAssertNil(safe?["credits"])
    XCTAssertNil(safe?["account"])
    XCTAssertNil(safe?["path"])
    XCTAssertNil(safe?["providers"])
    XCTAssertNil(safe?["models"])
    XCTAssertNil(safe?["series"])
    XCTAssertNil(safe?["requests"])
  }

  @MainActor
  func testAdminUsageCacheHitRateExcludesUnknownTokensAndFormatsEndpoints() throws {
    let locale = Locale(identifier: "en_US")
    let cases: [(input: Int, read: Int, write: Int, unknown: Int, prompt: Int, text: String)] = [
      (1200, 300, 200, 50, 1650, "18.18%"),
      (0, 0, 0, 0, 0, "—"),
      (30, 0, 0, 30, 0, "—"),
      (30, 0, 0, 0, 30, "0.00%"),
      (30, 15, 0, 30, 15, "100.00%"),
      (99_999, 1, 0, 0, 100_000, "0.01%"),
      (1, 99_999, 0, 0, 100_000, "99.99%")
    ]
    for sample in cases {
      var response: [String: Any] = [
        "period": "7d", "calls": 5, "errors": 0, "input": sample.input, "output": 27,
        "cache_read": sample.read, "cache_write": sample.write, "cache_prompt": 42
      ]
      if sample.unknown > 0 {
        response["cache_unknown"] = sample.unknown
        response["cache_unknown_calls"] = 2
      }
      let safe = NativeAdminPageModel.sanitizedUsageResponse(response, expectedPeriod: "7d")
      let summary = try XCTUnwrap(NativeAdminPageModel.usageSummary(fromProjection: safe))
      XCTAssertEqual(summary.cachePrompt, sample.prompt)
      XCTAssertEqual(summary.formattedCacheHitRate(locale: locale), sample.text)
      if sample.prompt > 0 {
        XCTAssertEqual(try XCTUnwrap(summary.cacheHitRate), Double(sample.read) / Double(sample.prompt), accuracy: 1e-12)
      } else {
        XCTAssertNil(summary.cacheHitRate)
      }
    }
  }

  @MainActor
  func testAdminUsageRejectsInvalidCacheHitRateInputs() {
    let base: [String: Any] = [
      "period": "7d", "calls": 2, "errors": 0, "input": 10, "output": 0,
      "cache_read": 5, "cache_write": 2, "cache_unknown": 3, "cache_unknown_calls": 1
    ]
    let invalid: [(String, Any)] = [
      ("cache_unknown", 18), ("cache_unknown", 13), ("cache_unknown_calls", 3),
      ("cache_unknown_calls", true), ("cache_unknown", 1.5), ("input", 9_007_199_254_740_991)
    ]
    for (key, value) in invalid {
      var response = base
      response[key] = value
      let safe = NativeAdminPageModel.sanitizedUsageResponse(response)
      XCTAssertEqual((safe as? [String: Any])?["invalid"] as? Bool, true)
      XCTAssertNil(NativeAdminPageModel.usageSummary(fromProjection: safe))
    }
  }

  @MainActor
  func testAdminUsageProjectionRejectsWrongTypesNegativeCountsAndInvalidPeriod() {
    XCTAssertNil(NativeAdminPageModel.safeUsageCount(true))
    XCTAssertNil(NativeAdminPageModel.safeUsageCount(-1))
    XCTAssertNil(NativeAdminPageModel.safeUsageCount(1.5))
    XCTAssertNil(NativeAdminPageModel.safeUsageCount(9_007_199_254_740_992.0))
    for period in NativeAdminPageModel.usagePeriods {
      XCTAssertEqual(NativeAdminPageModel.usageEndpoint(period: period), "/api/usage?period=\(period)")
      let safe = NativeAdminPageModel.sanitizedUsageResponse([
        "period": period, "calls": 0, "errors": 0, "input": 0, "output": 0,
        "cache_read": 0, "cache_write": 0
      ], expectedPeriod: period) as? [String: Any]
      XCTAssertEqual(safe?["period"] as? String, period)
      XCTAssertEqual(safe?["retried"] as? Int, 0)
      XCTAssertEqual(safe?["canceled"] as? Int, 0)
      XCTAssertEqual(safe?["loops"] as? Int, 0)
      XCTAssertEqual(safe?["cache_unknown_calls"] as? Int, 0)
    }
    XCTAssertNil(NativeAdminPageModel.usageEndpoint(period: "month"))
    let mismatchedPeriod = NativeAdminPageModel.sanitizedUsageResponse([
      "period": "7d", "calls": 0, "errors": 0, "input": 0, "output": 0,
      "cache_read": 0, "cache_write": 0
    ], expectedPeriod: "30d") as? [String: Any]
    XCTAssertEqual(mismatchedPeriod?["invalid"] as? Bool, true)
    let badCount = NativeAdminPageModel.sanitizedUsageResponse([
      "period": "30d", "calls": true, "errors": 0, "input": 0, "output": 0,
      "cache_read": 0, "cache_write": 0
    ]) as? [String: Any]
    XCTAssertEqual(badCount?["invalid"] as? Bool, true)
    let badPeriod = NativeAdminPageModel.sanitizedUsageResponse([
      "period": "month", "calls": 0, "errors": 0, "input": 0, "output": 0,
      "cache_read": 0, "cache_write": 0
    ]) as? [String: Any]
    XCTAssertEqual(badPeriod?["invalid"] as? Bool, true)
    let badOptional = NativeAdminPageModel.sanitizedUsageResponse([
      "period": "30d", "calls": 0, "errors": 0, "input": 0, "output": 0,
      "cache_read": 0, "cache_write": 0, "cache_unknown": false
    ]) as? [String: Any]
    XCTAssertEqual(badOptional?["invalid"] as? Bool, true)
    let impossibleErrors = NativeAdminPageModel.sanitizedUsageResponse([
      "period": "30d", "calls": 1, "errors": 2, "input": 0, "output": 0,
      "cache_read": 0, "cache_write": 0
    ]) as? [String: Any]
    XCTAssertEqual(impossibleErrors?["invalid"] as? Bool, true)
    let impossibleOutcomes = NativeAdminPageModel.sanitizedUsageResponse([
      "period": "30d", "calls": 3, "errors": 1, "retried": 2, "canceled": 1,
      "input": 0, "output": 0, "cache_read": 0, "cache_write": 0
    ]) as? [String: Any]
    XCTAssertEqual(impossibleOutcomes?["invalid"] as? Bool, true)
    let impossibleLoops = NativeAdminPageModel.sanitizedUsageResponse([
      "period": "30d", "calls": 5, "errors": 1, "loops": 2,
      "input": 0, "output": 0, "cache_read": 0, "cache_write": 0
    ]) as? [String: Any]
    XCTAssertEqual(impossibleLoops?["invalid"] as? Bool, true)
    let malformedOutcome = NativeAdminPageModel.sanitizedUsageResponse([
      "period": "30d", "calls": 2, "errors": 0, "retried": true,
      "input": 0, "output": 0, "cache_read": 0, "cache_write": 0
    ]) as? [String: Any]
    XCTAssertEqual(malformedOutcome?["invalid"] as? Bool, true)
    let impossibleCacheWriteTTL = NativeAdminPageModel.sanitizedUsageResponse([
      "period": "30d", "calls": 1, "errors": 0, "input": 0, "output": 0,
      "cache_read": 0, "cache_write": 5, "cache_write_1h": 6
    ]) as? [String: Any]
    XCTAssertEqual(impossibleCacheWriteTTL?["invalid"] as? Bool, true)
    let malformedCacheWriteTTL = NativeAdminPageModel.sanitizedUsageResponse([
      "period": "30d", "calls": 1, "errors": 0, "input": 0, "output": 0,
      "cache_read": 0, "cache_write": 5, "cache_write_1h": false
    ]) as? [String: Any]
    XCTAssertEqual(malformedCacheWriteTTL?["invalid"] as? Bool, true)
  }
}

extension NativeUsageSummaryTests {
  @MainActor
  func testUsageTrendProjectionKeepsOnlySafeBucketMetrics() throws {
    let raw: [String: Any] = [
      "period": "30d", "bucket": "day", "calls": 4, "errors": 1, "input": 300, "output": 50,
      "cache_read": 70, "cache_write": 30, "cache_write_1h": 10,
      "series": [
        ["label": "Dec 1", "time": "2026-12-01T00:00:00Z", "calls": 2, "errors": 1,
         "input": 100, "output": 20, "cache_read": 30, "cache_write": 10, "cache_write_1h": 4, "cost": 2.5, "model": "private-model", "host": "private-host"],
        ["label": "Dec 2", "time": "2026-12-02T00:00:00Z", "calls": 2, "errors": 0,
         "input": 200, "output": 30, "cache_read": 40, "cache_write": 20, "cache_write_1h": 6, "provider": "private-provider", "account": "private-account", "body": "private text"]
      ],
      "cost": 12.5, "path": "/private/usage", "accounts": ["private-account"]
    ]
    let trend = try XCTUnwrap(NativeAdminPageModel.usageTrend(from: raw, expectedPeriod: "30d"))
    XCTAssertEqual(trend.bucket, "day")
    XCTAssertEqual(trend.points.map(\.label), ["Dec 1", "Dec 2"])
    XCTAssertEqual(trend.totalCalls, 4)
    XCTAssertEqual(trend.totalErrors, 1)
    XCTAssertEqual(trend.totalInput, 300)
    XCTAssertEqual(trend.totalOutput, 50)
    XCTAssertEqual(trend.totalCacheRead, 70)
    XCTAssertEqual(trend.totalCacheWrite, 30)
    XCTAssertEqual(trend.totalCacheWrite1h, 10)
    XCTAssertEqual(trend.peakCalls, 2)
    XCTAssertEqual(trend.peakCacheRead, 40)
    XCTAssertEqual(trend.peakCacheWriteFiveMinute, 14)
    XCTAssertEqual(trend.peakCacheWrite1h, 6)
    let summary = try XCTUnwrap(NativeAdminPageModel.usageSummary(fromProjection:
      NativeAdminPageModel.sanitizedUsageResponse(raw, expectedPeriod: "30d")))
    XCTAssertEqual(summary.tokenTotal(includingCache: false), 350)
    XCTAssertEqual(summary.tokenTotal(includingCache: true), 450)
    let plain = try XCTUnwrap(NativeUsageTokenSeries(trend: trend, includingCache: false, expectedTotal: 350))
    let cached = try XCTUnwrap(NativeUsageTokenSeries(trend: trend, includingCache: true, expectedTotal: 450))
    XCTAssertEqual(plain.bars.map(\.total), [120, 230])
    XCTAssertEqual(plain.bars.map(\.prompt), [100, 200])
    XCTAssertEqual(plain.peak, 230)
    XCTAssertEqual(cached.bars.map(\.total), [160, 290])
    XCTAssertEqual(cached.bars.map(\.prompt), [140, 260])
    XCTAssertEqual(cached.peak, 290)
    XCTAssertNil(NativeUsageTokenSeries(trend: trend, includingCache: true, expectedTotal: 350))
    XCTAssertEqual(trend.points[0].cacheWriteFiveMinute, 6)
    let safe = try XCTUnwrap(NativeAdminPageModel.sanitizedUsageTrendResponse(raw, expectedPeriod: "30d") as? [String: Any])
    XCTAssertEqual(Set(safe.keys), Set(["period", "bucket", "series"]))
    let first = try XCTUnwrap((safe["series"] as? [[String: Any]])?.first)
    XCTAssertEqual(Set(first.keys), Set(["label", "calls", "errors", "input", "output", "cache_read", "cache_write", "cache_write_1h"]))
    XCTAssertEqual(first["input"] as? Int, 100)
    XCTAssertEqual(first["output"] as? Int, 20)
    XCTAssertEqual(first["cache_read"] as? Int, 30)
    XCTAssertEqual(first["cache_write"] as? Int, 10)
    XCTAssertEqual(first["cache_write_1h"] as? Int, 4)
    let encoded = try JSONSerialization.data(withJSONObject: safe)
    let text = try XCTUnwrap(String(data: encoded, encoding: .utf8))
    XCTAssertFalse(text.contains("private"))
    XCTAssertFalse(text.contains("2026-12-01"))
  }

  @MainActor
  func testUsageTokenTotalsDistinguishEmptyFromUnsafeSums() throws {
    let maximum = 9_007_199_254_740_991
    let cases: [(input: Int, output: Int, read: Int, write: Int, plain: Int?, cached: Int?)] = [
      (0, 0, 0, 0, 0, 0),
      (0, 0, 2, 3, 0, 5),
      (3, 4, 2, 3, 7, 12),
      (maximum - 2, 1, 1, 0, maximum - 1, maximum),
      (maximum - 1, 1, 1, 0, maximum, nil),
      (maximum, 1, 0, 0, nil, nil)
    ]
    for sample in cases {
      let point: [String: Any] = [
        "label": "13", "calls": 2, "errors": 0, "input": sample.input, "output": sample.output,
        "cache_read": sample.read, "cache_write": sample.write, "cache_write_1h": sample.write,
        "reasoning": sample.output, "tokens": 999
      ]
      var response = point
      response["period"] = "today"
      response["bucket"] = "hour"
      response["series"] = [point]
      let safe = NativeAdminPageModel.sanitizedUsageResponse(response, expectedPeriod: "today")
      let summary = try XCTUnwrap(NativeAdminPageModel.usageSummary(fromProjection: safe))
      let trend = try XCTUnwrap(NativeAdminPageModel.usageTrend(from: response, expectedPeriod: "today"))
      for (includingCache, expected) in [(false, sample.plain), (true, sample.cached)] {
        XCTAssertEqual(summary.tokenTotal(includingCache: includingCache), expected)
        XCTAssertEqual(trend.points[0].tokenTotal(includingCache: includingCache), expected)
        let series = NativeUsageTokenSeries(trend: trend, includingCache: includingCache, expectedTotal: expected ?? 0)
        XCTAssertEqual(series?.peak, expected)
      }
    }
  }

  @MainActor
  func testUsageTrendProjectionRejectsMismatchesAndMalformedRows() {
    let valid: [String: Any] = [
      "period": "7d", "bucket": "day", "calls": 2, "errors": 0, "input": 3, "output": 0,
      "cache_read": 4, "cache_write": 5, "cache_write_1h": 2,
      "series": [
        ["label": "Dec 1", "calls": 1, "errors": 0, "input": 1, "output": 0,
         "cache_read": 1, "cache_write": 2, "cache_write_1h": 1],
        ["label": "Dec 2", "calls": 1, "errors": 0, "input": 2, "output": 0,
         "cache_read": 3, "cache_write": 3, "cache_write_1h": 1]
      ]
    ]
    XCTAssertNotNil(NativeAdminPageModel.usageTrend(from: valid, expectedPeriod: "7d"))
    var legacy = valid
    legacy.removeValue(forKey: "cache_write_1h")
    if var legacyRows = legacy["series"] as? [[String: Any]] {
      legacyRows = legacyRows.map { row in
        var copy = row
        copy.removeValue(forKey: "cache_write_1h")
        return copy
      }
      legacy["series"] = legacyRows
    }
    XCTAssertNotNil(NativeAdminPageModel.usageTrend(from: legacy, expectedPeriod: "7d"))
    XCTAssertNil(NativeAdminPageModel.usageTrend(from: valid, expectedPeriod: "30d"))
    var mismatch = valid
    mismatch["calls"] = 3
    XCTAssertNil(NativeAdminPageModel.usageTrend(from: mismatch))
    var mismatchInput = valid
    mismatchInput["input"] = 4
    XCTAssertNil(NativeAdminPageModel.usageTrend(from: mismatchInput))
    var mismatchCacheWrite = valid
    mismatchCacheWrite["cache_write"] = 6
    XCTAssertNil(NativeAdminPageModel.usageTrend(from: mismatchCacheWrite))
    var impossibleCacheWrite = valid
    impossibleCacheWrite["cache_write_1h"] = 6
    XCTAssertNil(NativeAdminPageModel.usageTrend(from: impossibleCacheWrite))
    var malformedCacheWrite = valid
    malformedCacheWrite["series"] = [[
      "label": "Dec 1", "calls": 2, "errors": 0, "input": 3, "output": 0,
      "cache_read": 4, "cache_write": 5, "cache_write_1h": false
    ]]
    XCTAssertNil(NativeAdminPageModel.usageTrend(from: malformedCacheWrite))
    for row: [String: Any] in [
      ["label": "Dec 1", "calls": 1, "errors": 2, "input": 1, "output": 0],
      ["label": "bad\nlabel", "calls": 1, "errors": 0, "input": 1, "output": 0],
      ["label": "Dec 1", "calls": true, "errors": 0, "input": 1, "output": 0],
      ["label": "Dec 1", "calls": 1.5, "errors": 0, "input": 1, "output": 0],
      ["label": "Dec 1", "calls": 1, "errors": 0, "input": true, "output": 0],
      ["label": "Dec 1", "calls": 1, "errors": 0, "input": 1, "output": 0.5]
    ] {
      var malformed = valid
      malformed["calls"] = 1
      malformed["errors"] = 0
      malformed["input"] = 1
      malformed["output"] = 0
      malformed["series"] = [row.merging(["cache_read": 4, "cache_write": 5, "cache_write_1h": 2]) { original, _ in original }]
      XCTAssertNil(NativeAdminPageModel.usageTrend(from: malformed))
    }
    var impossibleBucket = valid
    impossibleBucket["bucket"] = "hour"
    XCTAssertNil(NativeAdminPageModel.usageTrend(from: impossibleBucket))
    let empty = ["period": "7d", "bucket": "day", "calls": 0, "errors": 0,
      "input": 0, "output": 0, "series": []] as [String: Any]
    XCTAssertNil(NativeAdminPageModel.usageTrend(from: empty))
  }
}

extension NativeUsageSummaryTests {
  @MainActor
  func testMaskingProjectionKeepsOnlyAggregateCounts() {
    let raw: [String: Any] = [
      "days": [["day": "2026-12-20", "requests": 4, "n": 6, "distinct": 3]],
      "requests": 17, "n": 24, "distinct": 9, "warned": 2, "unread": 1,
      "blocked": 3, "putBack": 8, "notPutBack": 1,
      "values": [["p": "<secret-1>", "head": "sk-", "kind": "token", "n": 4]],
      "agents": [["name": "private-agent", "n": 9]],
      "providers": [["name": "private-provider", "n": 9]],
      "checked": [["name": "private-agent", "looked": 10]],
      "since": "/private/masking.log", "unknownFuture": "do not display"
    ]
    let safe = NativeAdminPageModel.sanitizedMaskingResponse(raw) as? [String: Any]
    XCTAssertEqual(safe?["requests"] as? Int, 17)
    XCTAssertEqual(safe?["n"] as? Int, 24)
    XCTAssertEqual(safe?["distinct"] as? Int, 9)
    XCTAssertEqual(safe?["warned"] as? Int, 2)
    XCTAssertEqual(safe?["unread"] as? Int, 1)
    XCTAssertEqual(safe?["blocked"] as? Int, 3)
    XCTAssertEqual(safe?["putBack"] as? Int, 8)
    XCTAssertEqual(safe?["notPutBack"] as? Int, 1)
    XCTAssertNil(safe?["days"])
    XCTAssertNil(safe?["values"])
    XCTAssertNil(safe?["agents"])
    XCTAssertNil(safe?["providers"])
    XCTAssertNil(safe?["checked"])
    XCTAssertNil(safe?["since"])
    XCTAssertNil(safe?["unknownFuture"])
  }

  @MainActor
  func testMaskingProjectionRejectsWrongAndNegativeCounts() {
    let wrongType = NativeAdminPageModel.sanitizedMaskingResponse([
      "requests": "17", "n": 0, "distinct": 0, "putBack": 0, "notPutBack": 0
    ]) as? [String: Any]
    XCTAssertEqual(wrongType?["invalid"] as? Bool, true)
    let negative = NativeAdminPageModel.sanitizedMaskingResponse([
      "requests": -1, "n": 0, "distinct": 0, "putBack": 0, "notPutBack": 0
    ]) as? [String: Any]
    XCTAssertEqual(negative?["invalid"] as? Bool, true)
    let optionalWrongType = NativeAdminPageModel.sanitizedMaskingResponse([
      "requests": 0, "n": 0, "distinct": 0, "putBack": 0, "notPutBack": 0,
      "blocked": false
    ]) as? [String: Any]
    XCTAssertEqual(optionalWrongType?["invalid"] as? Bool, true)
  }
}

extension NativeUsageSummaryTests {
  @MainActor
  func testGroupsProjectionDropsMembersAccountsRulesAndCatalogs() {
    let raw: [String: Any] = [
      "groups": [[
        "id": "internal-private-id", "name": "team", "ready": true,
        "members": ["vendor/private-account/model-a", "group/private-id"],
        "routing": "order", "affinity": "session", "rules": [
          ["intent": "private text", "agents": ["private-agent"], "folders": ["/secret/private"],
           "where": [["field": "message", "op": "contains", "value": "secret words"]]],
          ["pause": true, "time": ["from": "08:00", "to": "18:00"]]
        ],
        "match": ["re:private"], "off": ["vendor/private-account/model-a"], "holds": ["group/private-id"],
        "classifier": "private-provider/private-model",
        "auto": true, "hidden": false,
        "memberInfo": [["provider": "private-provider", "name": "private-member", "model": "secret-model"]],
        "accounts": [["email": "person@example.com"]], "note": "private note",
        "listedAs": "private-listing"
      ], [
        "id": "bad", "name": "bad\nname", "ready": false, "members": ["one"]
      ]],
      "models": [["name": "private-model", "providerKeyId": "key-id"]],
      "accounts": [["user": "person@example.com"]], "gatewayKeys": [["id": "secret-id"]],
      "sharing": ["token": "never-copy"]
    ]
    let safe = NativeAdminPageModel.sanitizedGroupsResponse(raw) as? [String: Any]
    let groups = safe?["groups"] as? [[String: Any]]
    XCTAssertEqual(groups?.count, 2)
    XCTAssertEqual(groups?.first?["id"] as? String, "group-0")
    XCTAssertEqual(groups?.first?["name"] as? String, "team")
    XCTAssertEqual(groups?.first?["ready"] as? Bool, true)
    XCTAssertEqual(groups?.first?["memberCount"] as? Int, 2)
    XCTAssertEqual(groups?.first?["routingMode"] as? String, "order")
    XCTAssertEqual(groups?.first?["affinityMode"] as? String, "session")
    XCTAssertEqual(groups?.first?["ruleCount"] as? Int, 2)
    XCTAssertEqual(groups?.first?["intentRuleCount"] as? Int, 1)
    XCTAssertEqual(groups?.first?["pauseRuleCount"] as? Int, 1)
    XCTAssertEqual(groups?.first?["agentRuleCount"] as? Int, 1)
    XCTAssertEqual(groups?.first?["folderRuleCount"] as? Int, 1)
    XCTAssertEqual(groups?.first?["timeRuleCount"] as? Int, 1)
    XCTAssertEqual(groups?.first?["conditionRuleCount"] as? Int, 1)
    XCTAssertEqual(groups?.first?["textConditionCount"] as? Int, 1)
    XCTAssertEqual(groups?.first?["tokenConditionCount"] as? Int, 0)
    XCTAssertEqual(groups?.first?["effortConditionCount"] as? Int, 0)
    XCTAssertEqual(groups?.first?["patternCount"] as? Int, 1)
    XCTAssertEqual(groups?.first?["offMemberCount"] as? Int, 1)
    XCTAssertEqual(groups?.first?["holdsCount"] as? Int, 1)
    XCTAssertEqual(groups?.first?["classifierConfigured"] as? Bool, true)
    XCTAssertEqual(groups?.first?["isAuto"] as? Bool, true)
    XCTAssertEqual(groups?.first?["isHidden"] as? Bool, false)
    XCTAssertEqual(safe?["groupsIncomplete"] as? Bool, false)
    XCTAssertEqual(groups?.last?["name"] as? String, "路由组 2")
    XCTAssertEqual(groups?.last?["ruleCount"] as? Int, 0)
    XCTAssertEqual(groups?.last?["imageRuleCount"] as? Int, 0)
    XCTAssertEqual(groups?.last?["subagentConditionCount"] as? Int, 0)
    XCTAssertNil(groups?.first?["rules"])
    XCTAssertNil(groups?.first?["members"])
    XCTAssertNil(groups?.first?["memberInfo"])
    XCTAssertNil(groups?.first?["accounts"])
    XCTAssertNil(groups?.first?["note"])
    XCTAssertNil(groups?.first?["match"])
    XCTAssertNil(safe?["models"])
    XCTAssertNil(safe?["accounts"])
    XCTAssertNil(safe?["gatewayKeys"])
    XCTAssertNil(safe?["sharing"])
  }

  @MainActor
  func testGroupsProjectionCountsWhereEntriesSeparatelyFromImageRules() throws {
    let text = String(repeating: "图", count: 498) + "\n🧪"
    let conditions: [[String: Any]] = [
      ["field": "tokens", "op": "gte", "value": "1234567"],
      ["field": "tokens", "op": "lt", "value": "2345678"],
      ["field": "effort", "op": "not", "value": "xhigh"],
      ["field": "agent", "op": "is", "value": "private-agent-condition"],
      ["field": "subagent", "op": "not"],
      ["field": "message", "op": "contains", "value": text],
      ["field": "system", "op": "starts", "value": "private-system-fragment"],
      ["field": "last", "op": "matches", "value": "private-pattern.*"]
    ]
    let rules: [[String: Any]] = [
      ["where": conditions, "images": true],
      ["images": true],
      ["images": false, "tokens": 3456789, "effort": "medium", "where": []],
      ["where": [["field": "subagent", "op": "is", "value": ""]]]
    ]
    let raw: [String: Any] = ["groups": [["name": "mixed", "ready": true, "rules": rules]]]
    let json = try JSONSerialization.jsonObject(with: JSONSerialization.data(withJSONObject: raw))
    let safe = NativeAdminPageModel.sanitizedGroupsResponse(json) as? [String: Any]
    let row = (safe?["groups"] as? [[String: Any]])?.first
    XCTAssertEqual(safe?["groupsIncomplete"] as? Bool, false)
    XCTAssertEqual(row?["ruleCount"] as? Int, 4)
    XCTAssertEqual(row?["imageRuleCount"] as? Int, 2)
    XCTAssertEqual(row?["conditionRuleCount"] as? Int, 2)
    XCTAssertEqual(row?["tokenConditionCount"] as? Int, 2)
    XCTAssertEqual(row?["effortConditionCount"] as? Int, 1)
    XCTAssertEqual(row?["agentConditionCount"] as? Int, 1)
    XCTAssertEqual(row?["subagentConditionCount"] as? Int, 2)
    XCTAssertEqual(row?["textConditionCount"] as? Int, 3)
    let projectedJSON = String(decoding: try JSONSerialization.data(withJSONObject: safe ?? [:]), as: UTF8.self)
    for privateFragment in ["\"where\"", "\"value\"", "\"op\"", "1234567", "2345678", "3456789", "xhigh", "private-", "🧪"] {
      XCTAssertFalse(projectedJSON.contains(privateFragment))
    }
  }

  @MainActor
  func testGroupsProjectionSkipsMalformedConditionsWithoutDroppingValidGroups() {
    let valid = ["field": "subagent", "op": "is"]
    let malformed: [[String: Any]] = [
      ["where": "not an array"],
      ["where": ["not an object"]],
      ["where": Array(repeating: valid, count: 513)],
      ["where": [["field": "images", "op": "is", "value": "present"]]],
      ["where": [["field": "tokens", "op": "contains", "value": "3"]]],
      ["where": [["field": "tokens", "op": "gte"]]],
      ["where": [["field": "tokens", "op": "gte", "value": 3]]],
      ["where": [["field": "agent", "value": "agent"]]],
      ["where": [["field": "message", "op": "contains", "value": ""]]],
      ["where": [["field": "message", "op": "contains", "value": String(repeating: "图", count: 501)]]],
      ["where": [["field": "subagent", "op": "not", "value": "private-value"]]],
      ["where": [["field": "subagent", "op": "not", "value": NSNull()]]],
      ["images": NSNumber(value: 1)]
    ]
    for invalid in malformed {
      let raw: [String: Any] = ["groups": [
        ["name": "invalid", "ready": true, "rules": [invalid]],
        ["name": "valid", "ready": true, "rules": [["where": Array(repeating: valid, count: 512)]]]
      ]]
      let safe = NativeAdminPageModel.sanitizedGroupsResponse(raw) as? [String: Any]
      let groups = safe?["groups"] as? [[String: Any]]
      XCTAssertEqual(safe?["groupsIncomplete"] as? Bool, true)
      XCTAssertEqual(groups?.map { $0["name"] as? String ?? "" }, ["valid"])
      XCTAssertEqual(groups?.first?["conditionRuleCount"] as? Int, 1)
      XCTAssertEqual(groups?.first?["subagentConditionCount"] as? Int, 512)
    }
  }

  @MainActor
  func testGroupsProjectionFailsClosedOnInvalidContainerOrReadyType() {
    XCTAssertEqual(NativeAdminPageModel.sanitizedGroupsResponse(["groups": "not-array"] as [String: Any]) as? [String: Bool], ["invalid": true])
    for ready in ["true" as Any, NSNumber(value: 1)] {
      let invalid = NativeAdminPageModel.sanitizedGroupsResponse([
        "groups": [["name": "group", "ready": ready, "members": ["private"]]]
      ]) as? [String: Any]
      XCTAssertEqual(invalid?["groupsIncomplete"] as? Bool, true)
      XCTAssertTrue((invalid?["groups"] as? [[String: Any]])?.isEmpty ?? false)
    }
    let custom = NativeAdminPageModel.sanitizedGroupsResponse([
      "groups": [[
        "name": "custom", "ready": true, "members": ["p/m"],
        "routing": "private-plugin-mode", "affinity": "private-affinity",
        "rules": [["text": "secret rule"]], "accounts": ["person@example.com"]
      ]]
    ]) as? [String: Any]
    let customRow = (custom?["groups"] as? [[String: Any]])?.first
    XCTAssertEqual(customRow?["routingMode"] as? String, "custom")
    XCTAssertEqual(customRow?["affinityMode"] as? String, "custom")
    XCTAssertNil(customRow?["routing"])
    XCTAssertNil(customRow?["accounts"])
    XCTAssertEqual(customRow?["ruleCount"] as? Int, 1)
    let malformedMembers = NativeAdminPageModel.sanitizedGroupsResponse([
      "groups": [["name": "bad", "ready": true, "members": ["ok", 7]]]
    ]) as? [String: Any]
    XCTAssertEqual(malformedMembers?["groupsIncomplete"] as? Bool, true)
    XCTAssertTrue((malformedMembers?["groups"] as? [[String: Any]])?.isEmpty ?? false)
  }
}

extension NativeUsageSummaryTests {
  @MainActor
  func testUsageBreakdownStableOrdersAndFilter() throws {
    let rows: [[String: Any]] = [
      ["label": "23", "calls": 2, "errors": 1, "input": 3, "output": 5, "cache_read": 0, "cache_write": 0],
      ["label": "00", "calls": 4, "errors": 1, "input": 0, "output": 0, "cache_read": 8, "cache_write": 4, "cache_write_1h": 3],
      ["label": "01", "calls": 4, "errors": 2, "input": 6, "output": 2, "cache_read": 0, "cache_write": 0],
      ["label": "01", "calls": 0, "errors": 0, "input": 0, "output": 0, "cache_read": 0, "cache_write": 0]
    ]
    let raw: [String: Any] = ["period": "today", "bucket": "hour", "series": rows, "calls": 10, "errors": 4,
      "input": 9, "output": 7, "reasoning": 5, "cache_read": 8, "cache_write": 4, "cache_write_1h": 3]
    let trend = try XCTUnwrap(NativeUsageTrend(object: raw))
    let summary = try XCTUnwrap(NativeAdminPageModel.usageSummary(fromProjection: NativeAdminPageModel.sanitizedUsageResponse(raw)))
    let original = trend.points
    XCTAssertEqual(trend.breakdown(summary: summary, includingCache: false)?.map(\.total), [8, 0, 8, 0])
    XCTAssertEqual(trend.breakdown(summary: summary, includingCache: true)?.map(\.total), [8, 12, 8, 0])
    func ids(_ order: NativeUsageOrder, cached: Bool = false, errors: Bool = false) -> [Int]? {
      trend.breakdown(summary: summary, includingCache: cached, order: order, errorsOnly: errors)?.map(\.id)
    }
    XCTAssertEqual(ids(.calls), [1, 2, 0, 3])
    XCTAssertEqual(ids(.errors), [2, 0, 1, 3])
    XCTAssertEqual(ids(.tokens), [0, 2, 1, 3])
    XCTAssertEqual(ids(.tokens, cached: true), [1, 0, 2, 3])
    XCTAssertEqual(ids(.tokens, cached: true, errors: true), [1, 0, 2])
    XCTAssertEqual(ids(.time, errors: true), [0, 1, 2])
    XCTAssertEqual(ids(.time), [0, 1, 2, 3])
    XCTAssertEqual(trend.points, original)
    XCTAssertEqual(trend.intervalTitle(original[1]), "00 时")
  }

  @MainActor
  func testUsageBreakdownEmptyAndSafeLimit() throws {
    let maximum = 9_007_199_254_740_991
    for n in [0, maximum] {
      let row: [String: Any] = ["label": "Dec 7", "calls": 1, "errors": 0, "input": 0, "output": n,
                                "cache_read": n == 0 ? 0 : 1, "cache_write": 0]
      var raw = row
      raw["series"] = [row]
      raw["bucket"] = "week"
      raw["period"] = "all"
      let trend = try XCTUnwrap(NativeUsageTrend(object: raw))
      let summary = try XCTUnwrap(NativeAdminPageModel.usageSummary(fromProjection: NativeAdminPageModel.sanitizedUsageResponse(raw)))
      XCTAssertEqual(trend.intervalTitle(trend.points[0]), "Dec 7 起的一周")
      XCTAssertEqual(trend.breakdown(summary: summary, includingCache: false)?.first?.total, n)
      for order in NativeUsageOrder.allCases {
        XCTAssertEqual(trend.breakdown(summary: summary, includingCache: false, order: order, errorsOnly: true)?.count, 0)
        XCTAssertEqual(trend.breakdown(summary: summary, includingCache: true, order: order, errorsOnly: true)?.count, n == 0 ? 0 : nil)
      }
      raw["input"] = 1
      let changed = try XCTUnwrap(NativeAdminPageModel.usageSummary(fromProjection: NativeAdminPageModel.sanitizedUsageResponse(raw)))
      XCTAssertNil(trend.breakdown(summary: changed, includingCache: false))
      raw["input"] = 0
      raw["period"] = "7d"
      let stale = try XCTUnwrap(NativeAdminPageModel.usageSummary(fromProjection: NativeAdminPageModel.sanitizedUsageResponse(raw)))
      XCTAssertNil(trend.breakdown(summary: stale, includingCache: false))
    }
  }
}

extension NativeUsageSummaryTests {
  @MainActor
  func testUsageBreakdownBucketLimitAndRepeatedDates() throws {
    let row: [String: Any] = ["label": "Jan 2", "calls": 0, "errors": 0, "input": 0,
                              "output": 0, "cache_read": 0, "cache_write": 0]
    var raw = row
    raw["period"] = "all"
    raw["bucket"] = "week"
    raw["series"] = Array(repeating: row, count: 512)
    let trend = try XCTUnwrap(NativeUsageTrend(object: raw))
    let summary = try XCTUnwrap(NativeAdminPageModel.usageSummary(fromProjection: NativeAdminPageModel.sanitizedUsageResponse(raw)))
    for order in NativeUsageOrder.allCases {
      let rows = try XCTUnwrap(trend.breakdown(summary: summary, includingCache: true, order: order))
      XCTAssertEqual(rows.map(\.id), Array(0..<512))
    }
    raw["series"] = Array(repeating: row, count: 513)
    XCTAssertNil(NativeUsageTrend(object: raw))
    raw["series"] = [row]
    raw["bucket"] = "day"
    let days = try XCTUnwrap(NativeUsageTrend(object: raw))
    XCTAssertEqual(days.intervalTitle(days.points[0]), "Jan 2")
  }
}

@MainActor
extension NativeUsageSummaryTests {
  private func rankGroup(_ n: Int = 0) -> [String: Any] {
    ["id": "fixture-id", "name": "fixture-name", "provider": "fixture-provider", "model": "fixture-model",
     "calls": n, "errors": 0, "input": n, "output": 0, "cache_read": 0, "cache_write": 0]
  }

  func testRankingMetricsAndNumericTies() throws {
    var a = rankGroup(4), b = rankGroup(1)
    a["name"] = "OpenAI"
    b["name"] = "gpt-4o"
    b["output"] = 1
    b["cache_read"] = 2
    b["cache_write"] = 3
    b["cache_write_1h"] = 2
    let r = try XCTUnwrap(NativeUsageRanking(response: ["period": "7d", "providers": [a,b], "models": [b,a]], expectedPeriod: "7d"))
    XCTAssertEqual(r.providers?.first?.label, "供应商 1 · OpenAI")
    XCTAssertEqual(r.models?.first?.label, "模型 1 · GPT-4o")
    XCTAssertEqual(r.models?.first?.tokensIncludingCache, 7)
    for d in NativeUsageRankDimension.allCases {
      let order = d == .providers ? [0,1] : [1,0]
      XCTAssertEqual(r.rows(d, includingCache: false, sort: .tokens)?.map(\.id), order)
      XCTAssertEqual(r.rows(d, includingCache: true, sort: .tokens)?.map(\.id), Array(order.reversed()))
      XCTAssertEqual(r.rows(d, includingCache: true, sort: .calls)?.map(\.id), order)
    }
    var minimal = rankGroup()
    minimal.removeValue(forKey: "provider")
    minimal.removeValue(forKey: "model")
    let tied = Array(repeating: minimal, count: 12)
    let t = try XCTUnwrap(NativeUsageRanking(response: ["period": "all", "models": tied], expectedPeriod: "all"))
    for sort in NativeUsageRankSort.allCases {
      XCTAssertEqual(t.rows(.models, includingCache: true, sort: sort)?.map(\.id), Array(0..<12))
    }
    XCTAssertNil(NativeUsageRanking.relativeShare(value: 0, leader: 0))
    XCTAssertEqual(NativeUsageRanking.relativeShare(value: 1, leader: 4), 0.25)
  }

  func testRankingEmptyAndPeriod() throws {
    var raw = rankGroup()
    raw["period"] = "today"
    XCTAssertNil(NativeUsageRanking(response: raw, expectedPeriod: "30d"))
    for value: Any? in [nil, NSNull(), [Any]()] {
      raw["providers"] = value
      raw["models"] = value
      let r = try XCTUnwrap(NativeUsageRanking(response: raw, expectedPeriod: "today"))
      XCTAssertEqual(r.providers, [])
      XCTAssertEqual(r.models, [])
    }
    raw["calls"] = 5
    raw["models"] = NSNull()
    let r = try XCTUnwrap(NativeUsageRanking(response: raw, expectedPeriod: "today"))
    XCTAssertEqual(r.providers, [])
    XCTAssertNil(r.models)
  }

  func testRankingRejectsOnlyBadDimension() throws {
    let ok = rankGroup(2)
    var raw = rankGroup(3)
    raw["period"] = "30d"
    raw["models"] = [ok]
    let maxSafe = 9_007_199_254_740_991
    let invalid: [(String, Any?)] = [("id", nil), ("name", 0), ("model", false), ("calls", true),
      ("errors", 3), ("input", -1), ("output", 0.5), ("cache_read", "1"), ("cache_write", NSNull()),
      ("cache_write_1h", 1), ("input", maxSafe + 1), ("output", maxSafe), ("retried", 3), ("loops", 1),
      ("cache_unknown", 3), ("cache_unknown_calls", 3), ("canceled", 3), ("reasoning", false),
      ("input", NSDecimalNumber(string: "1.000000000000000001"))]
    var bad: [Any] = ["invalid", [false], [rankGroup(maxSafe),ok], Array(repeating: ok, count: 513)]
    for (key, value) in invalid {
      var g = ok
      g[key] = value
      bad.append([ok,g])
    }
    for group in bad {
      raw["providers"] = group
      let r = try XCTUnwrap(NativeUsageRanking(response: raw, expectedPeriod: "30d"))
      XCTAssertNil(r.providers)
      XCTAssertEqual(r.models?.first?.calls, 2)
      let safe = NativeAdminPageModel.sanitizedUsageResponse(raw)
      XCTAssertEqual(NativeAdminPageModel.usageSummary(fromProjection: safe)?.calls, 3)
    }
    raw["providers"] = Array(repeating: ok, count: 512)
    raw["models"] = [rankGroup(maxSafe),ok]
    let r = try XCTUnwrap(NativeUsageRanking(response: raw, expectedPeriod: "30d"))
    XCTAssertEqual(r.providers?.count, 512)
    XCTAssertNil(r.models)
  }

  func testRankingPrivacy() throws {
    var g = rankGroup(1)
    for key in ["host","sub","account","asked","icon","body","agent","callerKey"] { g[key] = "fixture-" + key }
    g["cost"] = 76543.21
    var raw = rankGroup(1)
    raw["period"] = "today"
    raw["providers"] = [g]
    raw["models"] = [g]
    let r = try XCTUnwrap(NativeUsageRanking(response: raw, expectedPeriod: "today"))
    XCTAssertEqual(r.providers?.first?.label, "供应商 1")
    XCTAssertEqual(r.models?.first?.label, "模型 1")
    let safe = try XCTUnwrap(NativeAdminPageModel.sanitizedUsageResponse(raw) as? [String: Any])
    XCTAssertNil(safe["providers"])
    XCTAssertNil(safe["models"])
    for text in [String(reflecting: r), String(reflecting: safe)] {
      XCTAssertEqual(text.contains("fixture-"), false)
      XCTAssertEqual(text.contains("76543"), false)
    }
  }
}

extension NativeUsageSummaryTests {
  func testUsageChartWindowCoversEveryValidatedCountExactlyOnce() {
    let width = NativeUsageChartWindow.width
    XCTAssertEqual(width, 5)
    for count in 1...512 {
      var window = NativeUsageChartWindow()
      var visited: [Int] = []
      for start in stride(from: 0, to: count, by: width) {
        window.show(start, count: count)
        let range = window.range(count: count)
        XCTAssertEqual(range, start..<min(count, start + width))
        XCTAssertNil(window.selectedIndex)
        visited.append(contentsOf: range)
        window.toggle(start, count: count)
        XCTAssertEqual(window.selectedIndex, start)
      }
      XCTAssertEqual(visited, Array(0..<count))
    }
  }

  func testUsageChartWindowRejectsHiddenSelectionsAndInvalidMoves() {
    var window = NativeUsageChartWindow()
    XCTAssertTrue(window.range(count: 0).isEmpty)
    window.show(5, count: 7)
    window.toggle(6, count: 7)
    for bad in [-5, 1, 5, 7, 10] { window.show(bad, count: 7) }
    for hidden in [-1, 4, 7] { window.toggle(hidden, count: 7) }
    XCTAssertEqual(window.range(count: 7), 5..<7)
    XCTAssertEqual(window.selectedIndex, 6)
    window.toggle(6, count: 7)
    XCTAssertNil(window.selectedIndex)
    window.toggle(5, count: 7)
    window.show(0, count: 7)
    XCTAssertNil(window.selectedIndex)
    XCTAssertEqual(window.range(count: 7), 0..<5)
  }
}
