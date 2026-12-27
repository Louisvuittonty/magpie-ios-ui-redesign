import Foundation
import Combine
import CoreFoundation
import SwiftUI

enum NativeAdminRoute: Hashable {
  case page(NativePageCommand)
  case magpieSettings
}

@MainActor
final class NativeAdminAPI {
  private weak var model: NativeHostModel?
  private weak var page: NativePageSession?

  init(model: NativeHostModel, page: NativePageSession) {
    self.model = model
    self.page = page
  }

  var activeDocumentID: UUID? {
    guard let page, !page.pageIsLoading else { return nil }
    return page.documentID
  }

  func request(_ path: String, method: String = "GET", body: [String: Any]? = nil,
               groupPatternIndex: Int? = nil) async throws -> Data {
    guard let model, let page, let web = page.controls.webView,
          page.owns(web), !page.pageIsLoading,
          let document = page.documentID, let endpoint = NativeUsageEndpoint(page.pageURL),
          endpoint == NativeUsageEndpoint(web.url) else { throw NativeAdminAPIError.unavailable }
    if !page.pageIsRemote {
      guard model.localState == .running else { throw NativeAdminAPIError.unavailable }
    }
    guard let route = URLComponents(string: path), route.scheme == nil,
          route.path.hasPrefix("/api/"), !route.path.contains(".."), !route.path.contains("\\"),
          method == "GET" || method == "POST" else { throw NativeAdminAPIError.invalidEndpoint }
    let bodyText: String?
    if let body {
      let data = try JSONSerialization.data(withJSONObject: body, options: [.fragmentsAllowed, .sortedKeys])
      guard data.count <= 1_048_576, let value = String(data: data, encoding: .utf8) else {
        throw NativeAdminAPIError.responseTooLarge
      }
      bodyText = value
    } else { bodyText = nil }
    let ownerStore = page.pageDataStoreIdentifier
    let ownerRevision = page.pageReloadRevision
    let ownerGeneration = page.generation
    let arguments: [String: Any] = [
      "base": endpoint.base, "path": route.path,
      "query": route.percentEncodedQuery ?? "", "method": method,
      "body": bodyText as Any? ?? NSNull(),
      "groupPatternIndex": groupPatternIndex.map { $0 as Any } ?? NSNull()
    ]
    let raw = try await web.magpieScript(Self.sameOriginScript, arguments: arguments)
    guard page.owns(web), !page.pageIsLoading, page.documentID == document,
          page.pageDataStoreIdentifier == ownerStore, page.pageReloadRevision == ownerRevision,
          page.generation == ownerGeneration, NativeUsageEndpoint(page.pageURL) == endpoint else {
      throw NativeAdminAPIError.stale
    }
    guard let text = raw as? String,
          let envelope = try JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any],
          let status = envelope["status"] as? Int else { throw NativeAdminAPIError.invalidResponse }
    guard (200...299).contains(status) else { throw NativeAdminAPIError.http(status) }
    guard envelope["json"] as? Bool == true, let response = envelope["body"] as? String else {
      throw NativeAdminAPIError.invalidResponse
    }
    return Data(response.utf8)
  }

  func groupPatterns(at index: Int) async throws -> [String] {
    guard index >= 0 else { throw NativeAdminAPIError.invalidEndpoint }
    let data = try await request("/api/groups", method: "GET", groupPatternIndex: index)
    guard let root = try JSONSerialization.jsonObject(with: data) as? [String: Any],
          let patterns = root["patterns"] as? [String], patterns.count <= 64,
          NativeProviderPicks.validList(patterns),
          root["unsupported"] as? Bool == false,
          Set(root.keys) == Set(["patterns", "unsupported"]) else {
      throw NativeAdminAPIError.invalidResponse
    }
    return patterns
  }

  static let sameOriginScript = """
  const target = new URL(base)
  const prefix = target.pathname === '/' ? '' : (target.pathname.endsWith('/') ? target.pathname.slice(0, -1) : target.pathname)
  const current = () => location.origin === target.origin &&
    (location.pathname === prefix || location.pathname === prefix + '/') &&
    document.body?.matches('body.web.window')
  if (!current() || !path.startsWith('/api/') || path.includes('..') ||
      !['GET', 'POST'].includes(method)) return null
  const heatmap = path === '/api/usage/heatmap'
  const traffic = path === '/api/usage/traffic'
  const recap = path === '/api/usage/recap'
  if (recap && (method !== 'GET' || body !== null || typeof query !== 'string' ||
      query.length !== 9 || !/^year=[1-9][0-9]{3}$/.test(query))) return null
  const trace = path === '/api/gateway/trace'
  if ((heatmap || traffic || trace) && (method !== 'GET' || query !== '' || body !== null)) return null
  const overview = path === '/api/sessions/overview'
  if (overview && (method !== 'GET' || !['days=1', 'days=7', 'days=30', 'days=90'].includes(query))) return null
  const selectedGroupIndex = typeof groupPatternIndex === 'undefined' ? null : groupPatternIndex
  const groupPatternSnapshot = selectedGroupIndex !== null
  if (groupPatternSnapshot && (!Number.isSafeInteger(selectedGroupIndex) || selectedGroupIndex < 0 ||
      path !== '/api/groups' || method !== 'GET' || query !== '' || body !== null)) return null
  const groupPatternEndpoint = path === '/api/groups/patterns'
  let groupPatternAsk = null
  let groupPatternCountProjection = false
  if (groupPatternEndpoint) {
    if (method !== 'POST' || query !== '' || typeof body !== 'string') return null
    try { groupPatternAsk = JSON.parse(body) } catch { return null }
    if (!groupPatternAsk || typeof groupPatternAsk !== 'object' || Array.isArray(groupPatternAsk)) return null
    if (typeof groupPatternAsk.provider === 'string' && groupPatternAsk.provider !== '') {
      groupPatternAsk = null // Existing provider preview needs its catalog IDs in Swift.
    } else {
      if (Object.keys(groupPatternAsk).some(key => key !== 'patterns') || !Array.isArray(groupPatternAsk.patterns) ||
          groupPatternAsk.patterns.length < 1 || groupPatternAsk.patterns.length > 64 ||
          !groupPatternAsk.patterns.every(p => typeof p === 'string' && p.length > 0 && p.length <= 512) ||
          new Set(groupPatternAsk.patterns).size !== groupPatternAsk.patterns.length) return null
      groupPatternCountProjection = true
    }
  }
  target.pathname = prefix + path
  target.search = query ? '?' + query : ''
  const controller = new AbortController()
  const timer = setTimeout(() => controller.abort(), traffic ? 5000 : 25000)
  try {
    const options = {method, mode: 'same-origin', credentials: 'same-origin',
      redirect: 'error', cache: 'no-store', referrerPolicy: 'no-referrer',
      headers: {Accept: 'application/json'}, signal: controller.signal}
    if (method === 'POST') {
      options.headers['Content-Type'] = 'application/json'
      if (body !== null) options.body = body
    }
    const response = await fetch(target.href, options)
    if (!current() || response.redirected || response.url !== target.href) return null
    const type = (response.headers.get('Content-Type') || '').toLowerCase()
    if (!type.startsWith('application/json')) return null
    const length = Number(response.headers.get('Content-Length') || 0)
    const maximum = traffic ? 4096 : (heatmap || recap) ? 1048576 :
      (groupPatternSnapshot || groupPatternCountProjection) ? 1048576 : 33554432
    if (length > maximum) return null
    if ((overview || heatmap || traffic || recap || trace || groupPatternSnapshot || groupPatternCountProjection) &&
        (!Number.isInteger(response.status) || response.status < 200 || response.status > 299)) return null
    if ((recap || trace || groupPatternSnapshot || groupPatternCountProjection) && type.split(';', 1)[0].trim() !== 'application/json') return null
    const text = await response.text()
    if (!current() || text.length > maximum) return null
    if (groupPatternSnapshot) {
      let source
      try { source = JSON.parse(text) } catch { return null }
      const record = value => value !== null && typeof value === 'object' && !Array.isArray(value)
      if (!record(source) || !Array.isArray(source.groups) || selectedGroupIndex >= source.groups.length) return null
      const group = source.groups[selectedGroupIndex]
      if (!record(group)) return null
      const patterns = group.match == null ? [] : group.match
      const safe = {patterns: [], unsupported: false}
      if (!Array.isArray(patterns) || patterns.length > 64 ||
          !patterns.every(p => typeof p === 'string' && p.length > 0 && p.length <= 512) ||
          new Set(patterns).size !== patterns.length) {
        safe.unsupported = true
      } else safe.patterns = patterns
      return JSON.stringify({status: response.status, json: true, body: JSON.stringify(safe)})
    }
    if (groupPatternCountProjection) {
      let source
      try { source = JSON.parse(text) } catch { return null }
      const record = value => value !== null && typeof value === 'object' && !Array.isArray(value)
      const invalid = () => JSON.stringify({status: response.status, json: true, body: JSON.stringify({invalid: true})})
      if (!record(source) || !Array.isArray(source.patterns) || source.patterns.length !== groupPatternAsk.patterns.length) return invalid()
      const results = []
      for (let index = 0; index < groupPatternAsk.patterns.length; index++) {
        const row = source.patterns[index], pattern = groupPatternAsk.patterns[index]
        if (!record(row) || row.pattern !== pattern) return invalid()
        if (row.refused === 'id' || row.refused === 'regexp') {
          results.push({index, state: row.refused})
          continue
        }
        if (row.refused !== undefined || row.error !== undefined || row.clean !== pattern || !Array.isArray(row.models) ||
            row.models.length > 1000000 || !row.models.every(id => typeof id === 'string') ||
            new Set(row.models).size !== row.models.length) return invalid()
        results.push({index, state: 'matched', count: row.models.length})
      }
      return JSON.stringify({status: response.status, json: true, body: JSON.stringify({results})})
    }
    if (trace) {
      // Do not pass a trace, candidate or try object through WebKit. A route's
      // own fail may refer to an earlier try; count only individual try marks.
      let root
      try { root = JSON.parse(text) } catch { return null }
      const record = x => x !== null && typeof x === 'object' && !Array.isArray(x)
      if (!record(root) || !Array.isArray(root.routes)) return null
      const allowed = new Set(['rate', 'quota', 'credit', 'overloaded', 'auth', 'verify', 'restricted',
        'suspended', 'offline', 'proxy', 'unreached', 'slow', 'overflow', 'room', 'floor', 'shape',
        'sight', 'toolimages', 'prompt', 'refused', 'effort', 'update', 'foreign', 'loop', 'cut', 'other', 'canceled'])
      const safe = {routes: [], mine: root.mine === true, routesIncomplete: root.routes.length > 4096}
      for (const row of root.routes.slice(0, 4096)) {
        if (!record(row)) { safe.routesIncomplete = true; continue }
        const out = {}
        // Preserve invalid scalar types as null for Swift's field-level checks.
        for (const key of ['seq', 'status', 'ms', 'ttft', 'queued', 'retried']) {
          if (key in row) out[key] = Number.isSafeInteger(row[key]) ? row[key] : null
        }
        if ('done' in row) out.done = typeof row.done === 'boolean' ? row.done : null
        for (const key of ['agent', 'model', 'provider', 'kind', 'time']) {
          if (key in row) out[key] = typeof row[key] === 'string' && row[key].length <= 1024 ? row[key] : null
        }
        if (!('order' in row)) out.decisionIncomplete = true
        for (const [field, count] of [['order', 'candidateCount'], ['left', 'remainingCount']]) {
          if (!(field in row)) continue
          const entries = row[field]
          if (Array.isArray(entries) && entries.length <= 512 && entries.every(x => record(x) && typeof x.id === 'string')) {
            out[count] = entries.length
          } else out.decisionIncomplete = true
        }
        if (!('tries' in row)) out.decisionIncomplete = true
        const tries = 'tries' in row ? row.tries : []
        if (!Array.isArray(tries) || tries.length > 512 || !tries.every(record)) {
          out.decisionIncomplete = true
          safe.routes.push(out)
          continue
        }
        out.attemptCount = tries.length
        const marks = Object.create(null)
        for (const attempt of tries) {
          let code = attempt.fail
          if (code === undefined || code === '') continue
          if (!allowed.has(code)) { out.decisionIncomplete = true; continue }
          // See routing/client.js failWord. Do not retain the rest details.
          if ((code === 'quota' || code === 'other') && 'rest' in attempt) {
            const rest = attempt.rest
            if (!record(rest)) { out.decisionIncomplete = true; continue }
            if (code === 'quota' && 'rate' in rest) {
              if (typeof rest.rate !== 'boolean') { out.decisionIncomplete = true; continue }
              if (rest.rate) code = 'rate'
            } else if (code === 'other' && 'by' in rest) {
              if (typeof rest.by !== 'string') { out.decisionIncomplete = true; continue }
              if (rest.by === 'overloaded') code = 'overloaded'
            }
          }
          marks[code] = (marks[code] || 0) + 1
        }
        if (Object.keys(marks).length) out.attemptMarks = marks
        safe.routes.push(out)
      }
      return JSON.stringify({status: response.status, json: true, body: JSON.stringify(safe)})
    }
    if (recap) {
      // RecapOf also embeds named rankings, costs and identifiers. Only the
      // requested year's civil dates and anonymous counters leave this scope.
      let source
      try { source = JSON.parse(text) } catch { return null }
      const year = Number(query.slice(5))
      const count = n => Number.isSafeInteger(n) && n >= 0
      const date = s => typeof s === 'string' && s.length === 10 &&
        s.startsWith(year + '-') && /^[0-9]{4}-[0-9]{2}-[0-9]{2}$/.test(s)
      if (!source || source.year !== year || !Array.isArray(source.years) ||
          source.years.length < 1 || source.years.length > 2 || !source.years.includes(year) ||
          !source.years.every((y, i) => count(y) && y >= 1000 && y <= 9999 && y === source.years[0] - i) ||
          !date(source.to)) return null
      const safe = {year, years: source.years, to: source.to}
      for (const key of ['calls', 'days', 'input', 'output', 'cache_read', 'cache_write']) {
        if (!count(source[key])) return null
        safe[key] = source[key]
      }
      if (safe.calls === 0) {
        if (source.from !== '' || source.busiest !== undefined || safe.days !== 0) return null
      } else {
        const peak = source.busiest
        if (!date(source.from) || !peak || !date(peak.date) || !count(peak.calls)) return null
        safe.busiest = {date: peak.date, calls: peak.calls}
      }
      safe.from = source.from
      return JSON.stringify({status: response.status, json: true, body: JSON.stringify(safe)})
    }
    if (traffic) {
      if (type.split(';', 1)[0].trim() !== 'application/json') return null
      let row
      try { row = JSON.parse(text) } catch { return null }
      if (!row || typeof row !== 'object' || Array.isArray(row)) return null
      const safe = {}
      if (Object.keys(row).length) {
        for (const key of ['up', 'down', 'requests', 'sampled_ms']) {
          if (!Number.isSafeInteger(row[key]) || row[key] < 0) return null
          safe[key] = row[key]
        }
        if (!safe.sampled_ms) return null
      }
      return JSON.stringify({status: response.status, json: true, body: JSON.stringify(safe)})
    }
    if (heatmap) {
      // The server also returns costs. Pass only civil dates and workload counts.
      let root
      try { root = JSON.parse(text) } catch { return null }
      const count = x => Number.isSafeInteger(x) && x >= 0
      const date = x => typeof x === 'string' && x.length === 10 && /^[0-9]{4}-[0-9]{2}-[0-9]{2}$/.test(x)
      if (!root || !date(root.from) || !date(root.to) || !Array.isArray(root.days) || root.days.length > 371) return null
      const days = []
      for (const row of root.days) {
        if (!row || !date(row.date) || !count(row.calls) || !count(row.tokens)) return null
        days.push({date:row.date, calls:row.calls, tokens:row.tokens})
      }
      const body = JSON.stringify({from:root.from, to:root.to, days})
      return JSON.stringify({status: response.status, json: true, body})
    }
    if (overview) {
      // Never return top-session summaries, tool/skill names, or raw errors to Swift.
      let root
      try { root = JSON.parse(text) } catch { return null }
      const count = x => Number.isSafeInteger(x) && x >= 0
      const vector = (x, n) => Array.isArray(x) && x.length === n && x.every(count)
      const length = Number(query.slice(5))
      if (!root || !count(root.count) || !count(root.median) || !count(root.p90) ||
          !vector(root.days, length) || !vector(root.messages, length) || !vector(root.output, length)) return null
      const shape = {}
      for (const key of ['messages', 'minutes', 'autonomy']) {
        const row = root.shape?.[key]
        if (row && vector(row.edges, 6) && vector(row.counts, 6) && count(row.total)) {
          shape[key] = {edges: row.edges, counts: row.counts, total: row.total}
        }
      }
      const safe = {count: root.count, median: root.median, p90: root.p90,
        days: root.days, messages: root.messages, output: root.output, shape}
      return JSON.stringify({status: response.status, json: true, body: JSON.stringify(safe)})
    }
    return JSON.stringify({status: response.status, json: true, body: text})
  } finally { clearTimeout(timer) }
  """

  static let usageRequestsProjectionScript = #"""
  const target = new URL(base)
  const prefix = target.pathname === '/' ? '' : (target.pathname.endsWith('/') ? target.pathname.slice(0, -1) : target.pathname)
  const current = () => location.origin === target.origin &&
    (location.pathname === prefix || location.pathname === prefix + '/') &&
    document.body?.matches('body.web.window')
  const integer = value => typeof value === 'number' && Number.isSafeInteger(value) && value >= 0
  const timestamp = value => {
    if (typeof value !== 'string' || value.length > 35) return false
    const parts = /^([0-9]{4})-(0[1-9]|1[0-2])-(0[1-9]|[12][0-9]|3[01])T(?:[01][0-9]|2[0-3]):[0-5][0-9]:[0-5][0-9](?:\.[0-9]{1,9})?(?:Z|[+-](?:[01][0-9]|2[0-3]):[0-5][0-9])$/.exec(value)
    if (!parts || parts[0] !== value) return false
    const [, y, m, d] = parts.map(Number)
    const leap = y % 4 === 0 && (y % 100 !== 0 || y % 400 === 0)
    return d <= [31, leap ? 29 : 28, 31, 30, 31, 30, 31, 31, 30, 31, 30, 31][m - 1]
  }
  const day = typeof period === 'string' ? period.slice(0, 10) : ''
  const singleDay = day.length === 10 && period === day + '..' + day &&
    !day.startsWith('0000-') && timestamp(day + 'T00:00:00Z')
  if (!current() || (!singleDay && !['today', '7d', '30d', 'all'].includes(period)) ||
      !integer(offset) || !integer(limit) || limit < 1 || limit > 100) return null
  const scope = typeof ledgerStatus === 'undefined' ? 'all' : ledgerStatus
  if (!['all', 'failed', 'retried'].includes(scope)) return null
  target.pathname = prefix + '/api/usage/requests'
  target.search = `period=${period}&offset=${offset}&limit=${limit}` +
    (scope === 'failed' ? '&failed=1' : scope === 'retried' ? '&retried=1' : '')
  const controller = new AbortController()
  const timer = setTimeout(() => controller.abort(), 25000)
  try {
    const response = await fetch(target.href, {method: 'GET', mode: 'same-origin',
      credentials: 'same-origin', redirect: 'error', cache: 'no-store',
      referrerPolicy: 'no-referrer', headers: {Accept: 'application/json'}, signal: controller.signal})
    if (!current() || response.redirected || response.url !== target.href ||
        !integer(response.status) || response.status < 100 || response.status > 599) return null
    if (response.status < 200 || response.status > 299) return JSON.stringify({status: response.status, json: false})
    const type = (response.headers.get('Content-Type') || '').split(';', 1)[0].trim().toLowerCase()
    if (type !== 'application/json') return null
    const length = Number(response.headers.get('Content-Length') || 0)
    if (length > 33554432) return null
    const text = await response.text()
    if (!current() || text.length > 33554432) return null
    const source = JSON.parse(text)
    if (!source || source.period !== period || !integer(source.total) ||
        source.offset !== Math.min(offset, source.total) || !Array.isArray(source.rows) ||
        source.rows.length !== Math.min(limit, source.total - source.offset)) return null
    const rows = []
    for (const row of source.rows) {
      if (!row || typeof row !== 'object' || Array.isArray(row) ||
          !integer(row.status) || (row.status !== 0 && (row.status < 100 || row.status > 599)) ||
          !integer(row['in']) || !integer(row.out) || !integer(row.cache_read) || !integer(row.cache_write) ||
          !timestamp(row.t) || (row.err !== undefined && typeof row.err !== 'string') ||
          (row.err_type !== undefined && typeof row.err_type !== 'string') ||
          (row.canceled !== undefined && typeof row.canceled !== 'boolean') ||
          (row.tries !== undefined && !integer(row.tries)) ||
          (row.handed_on !== undefined && typeof row.handed_on !== 'boolean') ||
          (row.canceled === true && row.status !== 499)) return null
      const canceled = row.status === 499 && (row.canceled === true ||
        row.err_type === 'agent_canceled' || row.err === 'the agent canceled the request')
      // FailedTry includes answered retries. Handed-on rows are not final outcomes.
      const failed = !canceled && (row.status >= 400 || !!row.err)
      const retried = !canceled && !failed && !row.handed_on && row.tries > 1
      if ((scope === 'failed' && !failed && !retried) || (scope === 'retried' && !retried)) return null
      const result = canceled ? 'canceled' : failed ? (row.handed_on ? 'handedOn' : 'failed') :
        retried ? 'retried' : 'completed'
      rows.push({t: row.t, status: row.status, result, 'in': row['in'], out: row.out,
        cache_read: row.cache_read, cache_write: row.cache_write})
    }
    // Embedded usage.Totals covers the whole filtered ledger, not a page.
    // Go omits zero counts. Explicit nulls or invalid values are not zero.
    const body = {period, offset: source.offset, total: source.total, rows}
    const {up_bytes: up = 0, down_bytes: down = 0, image_files_saved: saved = 0} = source
    if (source.total > 0 && integer(up) && integer(down) && integer(saved) && (up > 0 || down > 0)) {
      body.volume = {up, down, saved}
    }
    // The server computes medians over the whole filter, before pagination.
    // Number the (router, model) pairs and providers locally in this response.
    // Only those ordinals, constant product codes and numbers may cross.
    if (source.total > 0 && source.speed_min === 100) {
      const groupKeys = new Map(), vendors = new Map()
      const products = new Map([['GPT-4o', 1], ['gpt-4o', 1], ['GPT-4.1', 2], ['gpt-4.1', 2],
        ['Claude Sonnet 4', 3], ['claude-sonnet-4', 3], ['Gemini 2.5 Pro', 4], ['gemini-2.5-pro', 4]])
      const short = s => typeof s === 'string' && s.length <= 512
      const number = (map, key) => {
        if (!map.has(key)) map.set(key, map.size + 1)
        return map.get(key)
      }
      const projectSpeeds = (list, split) => {
        if (!Array.isArray(list) || !list.length || list.length > 512) return null
        const seen = new Set(), groups = new Map(groupKeys), result = []
        let remaining = source.total
        for (const item of list) {
          if (!item || !short(item.model) || !short(item.name) ||
              (item.asked !== undefined && !short(item.asked))) return null
          const {requests, tps: rate = 0, tps_n: measured = 0, ttft_ms: first = 0, ms: duration = 0} = item
          if (!integer(requests) || !integer(measured) || measured > requests ||
              !Number.isFinite(rate) || rate < 0 || rate > 10100 || (rate > 0) !== (measured > 0) ||
              !integer(first) || !integer(duration) || (requests === 0 && (first || duration))) return null
          const group = number(groups, JSON.stringify([item.asked || '', item.model]))
          const product = item.asked ? 0 : (products.get(item.name) || 0)
          const safe = {group, product, requests, rate, measured, first, duration}
          if (split) {
            const {tries, failed = 0, swapped = 0} = item
            if (!short(item.provider) || !integer(tries) || !tries || !integer(failed) || !integer(swapped) ||
                failed > tries || swapped > tries - failed || requests > tries - failed) return null
            safe.vendor = number(vendors, item.provider)
            safe.attempts = tries
            safe.failures = failed
            safe.switched = swapped
          } else if (!requests) return null
          const key = group + ':' + (safe.vendor || 0)
          remaining -= split ? safe.attempts : requests
          if (seen.has(key) || remaining < 0) return null
          seen.add(key)
          result.push(safe)
        }
        if (!split) groups.forEach((value, key) => groupKeys.set(key, value))
        return result
      }
      const combined = projectSpeeds(source.speeds, false)
      const separate = projectSpeeds(source.provider_speeds, true)
      if (combined || separate) body.board = {combined, separate}
    }
    if (!current()) return null
    return JSON.stringify({status: response.status, json: true, body})
  } catch { return null } finally { clearTimeout(timer) }
  """#

  func usageRequestPage(period: String, offset: Int, limit: Int,
                        filter: NativeUsageRequestFilter) async throws -> NativeUsageRequestPage {
    guard let model, let page, let web = page.controls.webView,
          page.owns(web), !page.pageIsLoading,
          let document = page.documentID, let endpoint = NativeUsageEndpoint(page.pageURL),
          endpoint == NativeUsageEndpoint(web.url),
          NativeUsageRequestPage.supports(period),
          (0...9_007_199_254_740_991).contains(offset),
          (1...NativeUsageRequestPage.maximumPageSize).contains(limit) else {
      throw NativeAdminAPIError.unavailable
    }
    if !page.pageIsRemote {
      guard model.localState == .running else { throw NativeAdminAPIError.unavailable }
    }
    let ownerStore = page.pageDataStoreIdentifier
    let ownerRevision = page.pageReloadRevision
    let ownerGeneration = page.generation
    let raw = try await web.magpieScript(Self.usageRequestsProjectionScript, arguments: [
      "base": endpoint.base, "period": period, "offset": offset, "limit": limit, "ledgerStatus": filter.rawValue
    ])
    guard page.owns(web), !page.pageIsLoading, page.documentID == document,
          page.pageDataStoreIdentifier == ownerStore, page.pageReloadRevision == ownerRevision,
          page.generation == ownerGeneration, NativeUsageEndpoint(page.pageURL) == endpoint,
          NativeUsageEndpoint(web.url) == endpoint else {
      throw NativeAdminAPIError.stale
    }
    guard let text = raw as? String,
          let envelope = try JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any],
          let status = NativeAdminPageModel.safeUsageCount(envelope["status"]),
          (100...599).contains(status) else { throw NativeAdminAPIError.invalidResponse }
    guard (200...299).contains(status) else { throw NativeAdminAPIError.http(status) }
    guard NativeAdminPageModel.safeUsageBoolean(envelope["json"]) == true,
          let projection = envelope["body"],
          let result = NativeUsageRequestPage(projection: projection, expectedPeriod: period,
                                              expectedOffset: offset, limit: limit, filter: filter) else {
      throw NativeAdminAPIError.invalidResponse
    }
    return result
  }

  func json(_ path: String, method: String = "GET", body: [String: Any]? = nil) async throws -> Any {
    let data = try await request(path, method: method, body: body)
    return try JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed])
  }
}

private enum NativeAdminAPIError: Error, LocalizedError {
  case unavailable, invalidEndpoint, invalidResponse, responseTooLarge, stale, http(Int)
  var errorDescription: String? {
    switch self {
    case .unavailable: return "当前 Magpie 实例尚未就绪，或管理会话已失效。"
    case .invalidEndpoint: return "管理 API 地址无效。"
    case .invalidResponse: return "管理 API 返回了无效响应。"
    case .responseTooLarge: return "响应超过 32 MiB 安全上限。"
    case .stale: return "实例或页面已切换，请刷新后重试。"
    case .http(let code): return code == 401 ? "管理会话已失效，请重新连接此实例。" : "管理请求失败（HTTP \(code)）。"
    }
  }
}

struct NativeAdminRecord: Identifiable {
  let id: String
  let title: String
  let subtitle: String
  let values: [String: Any]
  var providerPool: NativeProviderPoolSummary?

  // A provider also has editor fields. Never build a searchable subtitle from their dictionary.
  static func provider(id: String, title: String, values: [String: Any]) -> Self {
    let uses = values["currentAgentUses"] as? [[String: Any]] ?? []
    let labels = uses.prefix(3).compactMap { use -> String? in
      guard let name = use["name"] as? String else { return nil }
      let detail = [use["group"] as? String, use["model"] as? String].compactMap { $0 }.filter { !$0.isEmpty }
      return detail.isEmpty ? name : "\(name) · \(detail.joined(separator: "/"))"
    }
    let subtitle = labels.isEmpty ? "" : "当前用于 \(labels.joined(separator: "、"))"
    return Self(id: id, title: title, subtitle: subtitle, values: values,
                providerPool: NativeProviderPoolSummary(object: values))
  }

  static func matching(_ records: [Self], query: String, pool: NativeProviderPoolFilter = .all) -> [Self] {
    let text = query.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !text.isEmpty || pool != .all else { return records }
    return records.filter { record in
      pool.includes(record.providerPool) && (text.isEmpty || record.title.localizedCaseInsensitiveContains(text)
        || record.subtitle.localizedCaseInsensitiveContains(text))
    }
  }
}

struct NativeArtifactVersion: Identifiable, Equatable {
  let number: Int
  let date: Date
  let label: String
  let agentName: String
  let files: Int
  let size: Int
  var id: Int { number }

  init?(object: [String: Any]) {
    guard let number = NativeAdminPageModel.safeUsageCount(object["n"]), number > 0,
          let files = NativeAdminPageModel.safeUsageCount(object["files"]),
          let size = NativeAdminPageModel.safeUsageCount(object["size"]),
          let date = Self.parseDate(object["at"]) else { return nil }
    self.number = number
    self.date = date
    label = Self.text(object["label"], limit: 60)
    agentName = Self.text(object["agentName"] ?? object["agent"], limit: 128)
    self.files = files
    self.size = size
  }

  private static func text(_ value: Any?, limit: Int) -> String {
    guard let text = value as? String, text.count <= limit else { return "" }
    return text
  }

  static func parseDate(_ value: Any?) -> Date? {
    guard let text = value as? String, text.count <= 64 else { return nil }
    let fractional = ISO8601DateFormatter()
    fractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
    if let date = fractional.date(from: text) { return date }
    let plain = ISO8601DateFormatter()
    plain.formatOptions = [.withInternetDateTime]
    return plain.date(from: text)
  }
}

enum NativeArtifactVisibilityFilter: CaseIterable, Hashable {
  case all, shared, unshared

  var title: String {
    switch self {
    case .all: return "全部制品"
    case .shared: return "已公开"
    case .unshared: return "未公开"
    }
  }
}

struct NativeArtifact: Identifiable, Equatable {
  let id: String
  let title: String
  let description: String
  let created: Date
  let updated: Date
  let isShared: Bool
  let sharedVersion: Int?
  let versions: [NativeArtifactVersion]

  init?(object: [String: Any]) {
    guard let identifier = object["id"] as? String, NativeAdminPageModel.validArtifactIdentifier(identifier),
          let created = NativeArtifactVersion.parseDate(object["created"]),
          let updated = NativeArtifactVersion.parseDate(object["updated"]),
          let title = object["title"] as? String, title.count <= 200,
          let isShared = object["isShared"] as? Bool,
          let rows = object["versions"] as? [[String: Any]], rows.count <= 512 else { return nil }
    id = identifier
    self.title = title.isEmpty ? "未命名制品" : title
    if let text = object["description"] as? String, text.count <= 1000 { description = text } else { description = "" }
    self.created = created
    self.updated = updated
    self.isShared = isShared
    sharedVersion = NativeAdminPageModel.safeUsageCount(object["sharedVersion"])
    var seenVersions = Set<Int>()
    var projectedVersions: [NativeArtifactVersion] = []
    for row in rows {
      guard let version = NativeArtifactVersion(object: row) else { continue }
      if seenVersions.insert(version.number).inserted { projectedVersions.append(version) }
    }
    versions = projectedVersions
  }

  static func matching(_ artifacts: [NativeArtifact], query: String,
                       visibility: NativeArtifactVisibilityFilter = .all) -> [NativeArtifact] {
    let text = query.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !text.isEmpty || visibility != .all else { return artifacts }
    return artifacts.filter { artifact in
      switch visibility {
      case .all: break
      case .shared: guard artifact.isShared else { return false }
      case .unshared: guard !artifact.isShared else { return false }
      }
      guard !text.isEmpty else { return true }
      return [artifact.title, artifact.id, artifact.description]
        .contains { $0.localizedCaseInsensitiveContains(text) }
    }
  }
}

struct NativeGatewayKey: Identifiable {
  let id: String
  let name: String
  let masked: String
  let off: Bool
  let lan: Bool
  let readOnly: Bool
  let browser: Bool
  let expires: String
  let modelScope: String
  let modelScopeCount: Int
  let accountScopeCount: Int
  let mcpScope: String
  let mcpScopeCount: Int
  let aliasCount: Int
  let limitCount: Int
  let quotas: Bool
  let admin: Bool
  let memory: Bool
  let library: Bool
  let issues: Bool
  let kinds: Bool
  let concurrencyLimited: Bool
  let sessionsLimited: Bool
  let noQueue: Bool
  let serviceTierConfigured: Bool
  let redactConfigured: Bool
  let routingConfigured: Bool

  init?(object: [String: Any]) {
    guard let identifier = object["id"] as? String, !identifier.isEmpty else { return nil }
    id = identifier
    name = object["name"] as? String ?? "未命名密钥"
    masked = object["masked"] as? String ?? ""
    off = object["off"] as? Bool ?? false
    lan = object["lan"] as? Bool ?? false
    readOnly = object["readOnly"] as? Bool ?? false
    browser = object["browser"] as? Bool ?? false
    expires = object["expires"] as? String ?? ""
    modelScope = object["modelScope"] as? String ?? "all"
    modelScopeCount = NativeAdminPageModel.safeUsageCount(object["modelScopeCount"]) ?? 0
    accountScopeCount = NativeAdminPageModel.safeUsageCount(object["accountScopeCount"]) ?? 0
    mcpScope = object["mcpScope"] as? String ?? "all"
    mcpScopeCount = NativeAdminPageModel.safeUsageCount(object["mcpScopeCount"]) ?? 0
    aliasCount = NativeAdminPageModel.safeUsageCount(object["aliasCount"]) ?? 0
    limitCount = NativeAdminPageModel.safeUsageCount(object["limitCount"]) ?? 0
    quotas = object["quotas"] as? Bool ?? false
    admin = object["admin"] as? Bool ?? false
    memory = object["memory"] as? Bool ?? false
    library = object["library"] as? Bool ?? false
    issues = object["issues"] as? Bool ?? false
    kinds = object["kinds"] as? Bool ?? false
    concurrencyLimited = object["concurrencyLimited"] as? Bool ?? false
    sessionsLimited = object["sessionsLimited"] as? Bool ?? false
    noQueue = object["noQueue"] as? Bool ?? false
    serviceTierConfigured = object["serviceTierConfigured"] as? Bool ?? false
    redactConfigured = object["redactConfigured"] as? Bool ?? false
    routingConfigured = object["routingConfigured"] as? Bool ?? false
  }
}

struct NativeGatewayAccountGroupSummary {
  let groupCount: Int
  let memberCount: Int
  let invalid: Bool

  init?(object: [String: Any]) {
    guard let groups = NativeAdminPageModel.safeUsageCount(object["accountGroupCount"]), groups >= 0,
          let members = NativeAdminPageModel.safeUsageCount(object["accountGroupMemberCount"]), members >= 0,
          let invalid = object["accountGroupsInvalid"] as? Bool else { return nil }
    groupCount = groups
    memberCount = members
    self.invalid = invalid
  }
}

struct NativeGatewaySettings {
  let address: String
  let port: Int?
  let lan: Bool
  let https: Bool
  let mtls: Bool
  let corsOriginCount: Int
  let allowIPCount: Int
  let addressOverridden: Bool
  let allowIPsOverridden: Bool
  let onNetwork: Bool
  let inContainer: Bool

  init(object: [String: Any]) {
    let rawAddress = object["gateway"] as? String ?? ""
    if var components = URLComponents(string: rawAddress) {
      components.user = nil
      components.password = nil
      components.query = nil
      components.fragment = nil
      address = components.string ?? ""
    } else {
      address = ""
    }
    port = object["port"] as? Int
    lan = object["lan"] as? Bool ?? false
    https = object["https"] as? Bool ?? false
    mtls = object["mtls"] as? Bool ?? false
    corsOriginCount = (object["corsOrigins"] as? [Any])?.count ?? 0
    let envAllowIPs = object["allowIPsFromEnv"] as? [Any] ?? []
    let hasEnvAllowList = !(object["allowIPsEnv"] as? String ?? "").isEmpty
    allowIPCount = hasEnvAllowList ? envAllowIPs.count : ((object["allowIPs"] as? [Any])?.count ?? 0)
    addressOverridden = !(object["addrEnv"] as? String ?? "").isEmpty
    allowIPsOverridden = hasEnvAllowList
    onNetwork = object["onNetwork"] as? Bool ?? false
    inContainer = object["inContainer"] as? Bool ?? false
  }
}

struct NativeSessionTrashRecord: Identifiable {
  let key: String
  let title: String
  let agent: String
  let deleted: String
  let size: Int
  let gateway: Bool
  var id: String { key }

  init?(object: [String: Any]) {
    guard let key = object["key"] as? String, !key.isEmpty else { return nil }
    self.key = key
    title = object["title"] as? String ?? "无标题会话"
    agent = object["name"] as? String ?? object["agent"] as? String ?? "智能体"
    deleted = object["deleted"] as? String ?? ""
    size = object["size"] as? Int ?? 0
    gateway = object["gateway"] as? Bool ?? false
  }
}

struct NativeSessionSearchHit: Identifiable {
  let id = UUID()
  let sessionID: String
  let role: String
  let kind: String
  let before: String
  let match: String
  let after: String

  init?(object: [String: Any]) {
    guard let sessionID = object["id"] as? String, !sessionID.isEmpty else { return nil }
    self.sessionID = sessionID
    role = object["role"] as? String ?? ""
    kind = object["kind"] as? String ?? ""
    before = object["before"] as? String ?? ""
    match = object["match"] as? String ?? ""
    after = object["after"] as? String ?? ""
  }
}

struct NativeSessionTranscriptPart: Identifiable {
  let id = UUID()
  let role: String
  let kind: String
  let text: String
  let name: String
  let model: String

  init(object: [String: Any]) {
    role = object["role"] as? String ?? "assistant"
    kind = object["kind"] as? String ?? "text"
    text = object["text"] as? String ?? ""
    name = object["name"] as? String ?? ""
    model = object["model"] as? String ?? ""
  }
}

struct NativeSessionTranscript {
  let parts: [NativeSessionTranscriptPart]
  let cut: Bool
  let from: Int
  let source: String

  init?(object: [String: Any]) {
    guard let rows = object["parts"] as? [[String: Any]] else { return nil }
    parts = rows.map { NativeSessionTranscriptPart(object: $0) }
    cut = object["cut"] as? Bool ?? false
    from = object["from"] as? Int ?? 0
    source = object["source"] as? String ?? ""
  }
}

struct NativeSessionProgress: Equatable {
  let indexing: Bool
  let files: Int
  let done: Int
  let bytes: Int
  let read: Int

  init(indexing: Bool, files: Int, done: Int, bytes: Int, read: Int) {
    self.indexing = indexing
    self.files = files
    self.done = done
    self.bytes = bytes
    self.read = read
  }

  init?(object: [String: Any]) {
    guard let indexing = NativeAdminPageModel.safeUsageBoolean(object["indexing"]),
          let files = NativeAdminPageModel.safeUsageCount(object["files"]),
          let done = NativeAdminPageModel.safeUsageCount(object["done"]),
          let bytes = NativeAdminPageModel.safeUsageCount(object["bytes"]),
          let read = NativeAdminPageModel.safeUsageCount(object["read"]),
          done <= files, read <= bytes else { return nil }
    self.indexing = indexing
    self.files = files
    self.done = done
    self.bytes = bytes
    self.read = read
  }
}

struct NativeMemoryStatsDay: Equatable, Identifiable {
  let date: String
  let created: Int
  let updated: Int
  let cleaned: Int
  let searches: Int
  let found: Int
  let recalled: Int
  let recorded: Bool
  let backfilled: Bool

  var id: String { date }

  init?(object: [String: Any]) {
    guard let date = object["day"] as? String,
          NativeMemoryStats.validDate(date),
          let recorded = NativeAdminPageModel.safeUsageBoolean(object["recorded"]),
          let created = NativeAdminPageModel.safeMemoryCountMap(object["created"], allowedKeys: NativeMemoryStats.createdOrigins),
          let updated = NativeMemoryStats.count(object["updated"]),
          let cleaned = NativeAdminPageModel.safeMemoryCountMap(object["cleaned"], allowedKeys: NativeMemoryStats.cleanedOrigins),
          let searches = NativeMemoryStats.count(object["searches"]),
          let found = NativeMemoryStats.count(object["found"]),
          let recalled = NativeMemoryStats.count(object["recalled"]),
          found <= searches, searches > 0 || recalled == 0 else { return nil }
    let backfilled: Bool
    if let raw = object["backfilled"] {
      guard let value = NativeAdminPageModel.safeUsageBoolean(raw) else { return nil }
      backfilled = value
    } else {
      backfilled = false
    }
    guard backfilled == (!recorded && created > 0),
          recorded || (updated == 0 && cleaned == 0 && searches == 0 && found == 0 && recalled == 0) else { return nil }
    self.date = date
    self.created = created
    self.updated = updated
    self.cleaned = cleaned
    self.searches = searches
    self.found = found
    self.recalled = recalled
    self.recorded = recorded
    self.backfilled = backfilled
  }
}

struct NativeMemoryStats: Equatable {
  static let createdOrigins: Set<String> = ["user", "agent", "inferred", "imported"]
  static let cleanedOrigins: Set<String> = ["tidy", "expiry", "you", "agent"]

  let daysCount: Int
  let recordedDays: Int
  let backfilledDays: Int
  let createdTotal: Int
  let updatedTotal: Int
  let cleanedTotal: Int
  let searchTotal: Int
  let foundTotal: Int
  let recalledTotal: Int
  let active: Int
  let candidates: Int
  let used: Int

  init?(object: [String: Any], expectedDays: Int? = nil) {
    guard let rows = object["days"] as? [[String: Any]],
          !rows.isEmpty, rows.count <= 400,
          expectedDays == nil || rows.count == expectedDays else { return nil }
    // Server-local day labels must cover a continuous window, even across DST.
    let since = object["since"] as? String
    if object["since"] != nil {
      guard let since, Self.validDate(since) else { return nil }
    }
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = TimeZone(secondsFromGMT: 0)!
    var previous: Date?
    var parsed: [NativeMemoryStatsDay] = []
    for row in rows {
      guard let day = NativeMemoryStatsDay(object: row) else { return nil }
      let parts = day.date.split(separator: "-").compactMap { Int($0) }
      guard parts.count == 3,
            let date = calendar.date(from: DateComponents(year: parts[0], month: parts[1], day: parts[2])) else { return nil }
      if let previous, calendar.date(byAdding: .day, value: 1, to: previous) != date { return nil }
      if let since, day.recorded != (day.date >= since) { return nil }
      guard parsed.last?.recorded != true || day.recorded else { return nil }
      parsed.append(day)
      previous = date
    }
    guard let createdTotal = Self.safeTotal(parsed.map(\.created)),
          let updatedTotal = Self.safeTotal(parsed.map(\.updated)),
          let cleanedTotal = Self.safeTotal(parsed.map(\.cleaned)),
          let searchTotal = Self.safeTotal(parsed.map(\.searches)),
          let foundTotal = Self.safeTotal(parsed.map(\.found)),
          let recalledTotal = Self.safeTotal(parsed.map(\.recalled)),
          let active = NativeAdminPageModel.safeUsageCount(object["active"]),
          let candidates = NativeAdminPageModel.safeUsageCount(object["candidates"]),
          let used = NativeAdminPageModel.safeUsageCount(object["used"]),
          used <= active else { return nil }
    daysCount = parsed.count
    recordedDays = parsed.filter(\.recorded).count
    backfilledDays = parsed.filter(\.backfilled).count
    self.createdTotal = createdTotal
    self.updatedTotal = updatedTotal
    self.cleanedTotal = cleanedTotal
    self.searchTotal = searchTotal
    self.foundTotal = foundTotal
    self.recalledTotal = recalledTotal
    self.active = active
    self.candidates = candidates
    self.used = used
  }

  static func count(_ value: Any?) -> Int? {
    value == nil ? 0 : NativeAdminPageModel.safeUsageCount(value)
  }

  static func safeTotal(_ values: [Int]) -> Int? {
    var total = 0
    let maximum = 9_007_199_254_740_991
    for value in values {
      let (next, overflow) = total.addingReportingOverflow(value)
      guard !overflow, next <= maximum else { return nil }
      total = next
    }
    return total
  }

  static func validDate(_ value: String) -> Bool {
    let bytes = Array(value.utf8)
    guard bytes.count == 10,
          bytes[4] == 45, bytes[7] == 45,
          bytes[0...3].allSatisfy({ $0 >= 48 && $0 <= 57 }),
          bytes[5...6].allSatisfy({ $0 >= 48 && $0 <= 57 }),
          bytes[8...9].allSatisfy({ $0 >= 48 && $0 <= 57 }) else { return false }
    let year = Int(bytes[0] - 48) * 1000 + Int(bytes[1] - 48) * 100 + Int(bytes[2] - 48) * 10 + Int(bytes[3] - 48)
    let month = Int(bytes[5] - 48) * 10 + Int(bytes[6] - 48)
    let day = Int(bytes[8] - 48) * 10 + Int(bytes[9] - 48)
    guard year > 0, (1...12).contains(month), day > 0 else { return false }
    let leap = year % 4 == 0 && (year % 100 != 0 || year % 400 == 0)
    let limits = [31, leap ? 29 : 28, 31, 30, 31, 30, 31, 31, 30, 31, 30, 31]
    return day <= limits[month - 1]
  }
}

enum NativeRoutingStatusFilter: CaseIterable, Hashable {
  case all, processing, http2xx, http4xx5xx, otherFinished

  var title: String {
    switch self {
    case .all: return "全部状态"
    case .processing: return "处理中"
    case .http2xx: return "已结束 · 2xx"
    case .http4xx5xx: return "已结束 · 4xx/5xx"
    case .otherFinished: return "已结束 · 其他或无状态码"
    }
  }
}

struct NativeRoutingEvent: Identifiable {
  let id: String
  let sequence: Int
  let time: String
  let agent: String
  let model: String
  let provider: String
  let kind: String
  let status: Int
  let done: Bool
  let attempts: Int
  let decision: NativeRoutingDecision
  let timings: [Timing: Int]

  enum Timing: String, CaseIterable {
    case total = "ms", firstContent = "ttft", queue = "queued", retry = "retried"

    var title: String {
      switch self {
      case .total: return "总耗时"
      case .firstContent: return "首个内容"
      case .queue: return "排队耗时"
      case .retry: return "重试耗时"
      }
    }
  }

  // Route-level durations are in milliseconds. Missing and zero are not measured samples.
  static func measuredTimings(in route: [String: Any]) -> (values: [Timing: Int], incomplete: Bool) {
    guard NativeAdminPageModel.safeUsageBoolean(route["done"]) == true else { return ([:], false) }
    var values: [Timing: Int] = [:]
    var incomplete = false
    for metric in Timing.allCases {
      guard let raw = route[metric.rawValue] else { continue }
      guard let value = NativeAdminPageModel.safeUsageCount(raw) else { incomplete = true; continue }
      if value > 0 { values[metric] = value }
    }
    if let total = values[.total] {
      for metric in Timing.allCases where (values[metric] ?? 0) > total {
        values.removeValue(forKey: metric)
        incomplete = true
      }
    }
    return (values, incomplete)
  }

  struct TimingSummary: Equatable {
    let count: Int
    let p50: Int
    let p95: Int
  }

  static func presentation(_ events: [Self], by metric: Timing?) -> (ordered: [Self], summary: TimingSummary?) {
    let newestFirst = events.reversed()
    guard let metric else { return (Array(newestFirst), nil) }
    // Swift's stable sort preserves the original newest-first order for ties and missing values.
    let ordered = newestFirst.sorted { ($0.timings[metric] ?? -1) > ($1.timings[metric] ?? -1) }
    // Nearest rank on the measured prefix; index from the end because the list is descending.
    let count = ordered.firstIndex { $0.timings[metric] == nil } ?? ordered.count
    guard count > 0,
          let p50 = ordered[count - (count * 50 + 99) / 100].timings[metric],
          let p95 = ordered[count - (count * 95 + 99) / 100].timings[metric] else { return (ordered, nil) }
    return (ordered, TimingSummary(count: count, p50: p50, p95: p95))
  }

  var statusCategory: NativeRoutingStatusFilter {
    guard done else { return .processing }
    switch status {
    case 200...299: return .http2xx
    case 400...599: return .http4xx5xx
    default: return .otherFinished
    }
  }

  var statusLabel: String {
    guard done else { return "处理中" }
    if status == 0 { return "已结束 · 无状态码" }
    return (100...599).contains(status) ? "HTTP \(status)" : "状态码 \(status)"
  }

  static func matching(_ events: [NativeRoutingEvent], query: String,
                       status: NativeRoutingStatusFilter = .all) -> [NativeRoutingEvent] {
    let text = query.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !text.isEmpty || status != .all else { return events }
    return events.filter { event in
      guard status == .all || event.statusCategory == status else { return false }
      guard !text.isEmpty else { return true }
      return [event.agent, event.model, event.provider, event.kind, String(event.sequence),
              event.status > 0 ? String(event.status) : "", event.statusLabel,
              event.done ? "已完成" : "", event.done ? "已结束" : ""]
        .contains { $0.localizedCaseInsensitiveContains(text) }
    }
  }

  init?(object: [String: Any], index: Int) {
    let number = object["seq"] as? NSNumber
    sequence = number?.intValue ?? index
    id = number?.stringValue ?? "route-\(index)"
    time = object["time"] as? String ?? ""
    agent = object["agent"] as? String ?? "未知智能体"
    model = object["model"] as? String ?? "未知模型"
    provider = object["provider"] as? String ?? ""
    kind = object["kind"] as? String ?? ""
    status = object["status"] as? Int ?? 0
    done = object["done"] as? Bool ?? false
    attempts = object["attemptCount"] as? Int ?? 0
    decision = NativeRoutingDecision(object, attempts: attempts)
    timings = Self.measuredTimings(in: object).values
  }
}

struct NativeBuiltinPlugin: Identifiable {
  let id: String
  let name: String
  let subtitle: String
  let isOn: Bool
  let chosen: Bool
  let inUse: Int
  let hasSettings: Bool
  let broken: Bool
  let runtime: Runtime?
  let source: Source?

  init?(object: [String: Any]) {
    guard let id = object["id"] as? String, !id.isEmpty,
          let name = object["name"] as? String, !name.isEmpty else { return nil }
    self.id = id
    self.name = name
    subtitle = object["sub"] as? String ?? ""
    isOn = object["on"] as? Bool ?? false
    chosen = object["chosen"] as? Bool ?? false
    inUse = object["inUse"] as? Int ?? 0
    hasSettings = object["hasSettings"] as? Bool ?? false
    broken = object["broken"] as? Bool ?? false
    let state = (object["state"] as? String).flatMap(Runtime.init(rawValue:))
    runtime = (state == .active) == isOn ? state : nil
    source = broken ? nil : (object["source"] as? String).flatMap(Source.init(rawValue:))
  }

  var canTurnOff: Bool { isOn && inUse == 0 && !broken }
}

private func nativeAdminDate(_ value: String) -> Date? {
  guard !value.isEmpty else { return nil }
  let format = Date.ISO8601FormatStyle(includingFractionalSeconds: value.contains("."))
  return try? format.parse(value)
}

struct NativeRemoteAgentRecord: Identifiable {
  let id: String
  let name: String
  let agent: String
  let device: String
  let keyName: String
  let model: String
  let provider: String
  let calls: Int
  let last: Date?
  let readOnly: Bool
  let reportsDevice: Bool
  let typeKnown: Bool

  init?(object: [String: Any], index: Int = 0) {
    guard let name = object["name"] as? String, !name.isEmpty else { return nil }
    self.name = name
    agent = object["agent"] as? String ?? ""
    device = object["device"] as? String ?? "未知设备"
    keyName = object["keyName"] as? String ?? ""
    model = object["model"] as? String ?? ""
    provider = object["provider"] as? String ?? ""
    calls = object["calls"] as? Int ?? 0
    readOnly = object["readOnly"] as? Bool ?? false
    reportsDevice = object["reportsDevice"] as? Bool ?? false
    let dateText = object["last"] as? String ?? ""
    last = nativeAdminDate(dateText)
    typeKnown = object["typeKnown"] as? Bool ?? true
    id = "caller-\(index)"
  }
}

struct NativeReportedRemoteAgent: Identifiable {
  let id: String
  let name: String
  let model: String
  let effort: String
  let isRemote: Bool

  init?(object: [String: Any], deviceID: String, index: Int) {
    guard let name = object["name"] as? String, !name.isEmpty else { return nil }
    self.name = name
    model = object["model"] as? String ?? ""
    effort = object["effort"] as? String ?? ""
    isRemote = object["remote"] as? Bool ?? false
    id = "\(deviceID)-agent-\(index)"
  }
}

struct NativeReportedDevice: Identifiable {
  let id: String
  let name: String
  let os: String
  let version: String
  let reportedAt: Date?
  let agents: [NativeReportedRemoteAgent]

  init?(object: [String: Any], index: Int) {
    guard let name = object["device"] as? String, !name.isEmpty else { return nil }
    self.name = name
    os = object["os"] as? String ?? ""
    version = object["version"] as? String ?? ""
    let dateText = object["at"] as? String ?? ""
    reportedAt = nativeAdminDate(dateText)
    let deviceID = "device-\(index)"
    id = deviceID
    agents = (object["agents"] as? [[String: Any]] ?? []).enumerated().compactMap {
      NativeReportedRemoteAgent(object: $0.element, deviceID: deviceID, index: $0.offset)
    }
  }
}

struct NativeBuiltinSettingField: Identifiable {
  let id: String
  let title: String
  let type: String
  let description: String
  let value: String
  let choices: [String]
  let minimum: Double?
  let maximum: Double?
}

struct NativeBuiltinPluginEditorData {
  let plugin: NativeBuiltinPlugin
  let fields: [NativeBuiltinSettingField]
  let omittedSensitiveSettings: Bool
}

struct NativeAdminPreset: Identifiable {
  let id: String
  let title: String
}

struct NativeAdminField: Identifiable {
  let id: String
  let value: String
}

struct NativeAdminSection: Identifiable {
  let id: String
  let title: String
}

struct NativeGroupSummary: Identifiable {
  let id: String
  let sourceIndex: Int
  let name: String
  let ready: Bool
  let memberCount: Int
  let routingMode: String
  let affinityMode: String
  let ruleCount: Int
  let patternCount: Int
  let offMemberCount: Int
  let holdsCount: Int
  let intentRuleCount: Int
  let pauseRuleCount: Int
  let agentRuleCount: Int
  let folderRuleCount: Int
  let timeRuleCount: Int
  let conditionRuleCount: Int
  let imageRuleCount: Int
  let tokenConditionCount: Int
  let effortConditionCount: Int
  let agentConditionCount: Int
  let subagentConditionCount: Int
  let textConditionCount: Int
  let classifierConfigured: Bool
  let isAuto: Bool
  let isHidden: Bool

  var routingLabel: String {
    switch routingMode {
    case "smart": return "智能"
    case "manual": return "手动"
    case "order": return "顺序"
    case "rotate": return "轮换"
    case "usage": return "低用量优先"
    case "pace": return "额度节奏"
    case "weight": return "权重"
    case "free": return "免费优先"
    case "fast": return "速度优先"
    case "cheap": return "低价优先"
    case "drain": return "耗尽后切换"
    case "pace-drain": return "节奏耗尽"
    case "expiring": return "即将到期优先"
    default: return "自定义"
    }
  }

  var affinityLabel: String {
    switch affinityMode {
    case "auto": return "自动保持"
    case "session": return "会话保持"
    case "turn": return "单轮保持"
    case "off": return "不保持"
    case "strict": return "严格保持"
    default: return "自定义"
    }
  }

  var needsAttention: Bool { !ready || isHidden || offMemberCount >= memberCount && memberCount > 0 }

  static func matching(_ groups: [NativeGroupSummary], query: String,
                       filter: NativeGroupFilter = .all) -> [NativeGroupSummary] {
    let text = query.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !text.isEmpty || filter != .all else { return groups }
    return groups.filter { group in
      guard filter.includes(group) else { return false }
      guard !text.isEmpty else { return true }
      return [group.name, group.routingLabel, group.affinityLabel,
              group.ready ? "可用" : "未就绪", group.isAuto ? "自动发现" : "",
              group.isHidden ? "已隐藏" : "", String(group.ruleCount), String(group.patternCount)]
        .contains { $0.localizedCaseInsensitiveContains(text) }
    }
  }
}

enum NativeGroupFilter: String, CaseIterable, Identifiable {
  case all, ready, attention

  var id: String { rawValue }

  var title: String {
    switch self {
    case .all: return "全部"
    case .ready: return "可用"
    case .attention: return "需处理"
    }
  }

  func includes(_ group: NativeGroupSummary) -> Bool {
    switch self {
    case .all: return true
    case .ready: return group.ready
    case .attention: return group.needsAttention
    }
  }
}

enum NativeProviderPoolFilter: CaseIterable, Hashable {
  case all, multipleLogins, multipleKeys, lapsedLogins, pausedLogins, vendorDisabledLogins, restingLogins, loginNotices
  case disabledKeys, restingKeys, keyNotices, modelNotices, heldKeys
  case budgeted, budgetExhausted, budgetUnreadable, incomplete

  enum Group: String, CaseIterable {
    case logins = "登录状态", keys = "Key 状态", budget = "供应商预算"
  }

  var group: Group? {
    switch self {
    case .all, .multipleLogins, .multipleKeys, .modelNotices, .incomplete: return nil
    case .lapsedLogins, .pausedLogins, .vendorDisabledLogins, .restingLogins, .loginNotices: return .logins
    case .disabledKeys, .restingKeys, .keyNotices, .heldKeys: return .keys
    case .budgeted, .budgetExhausted, .budgetUnreadable: return .budget
    }
  }

  var title: String {
    switch self {
    case .all: return "全部供应商"
    case .multipleLogins: return "多条登录记录"
    case .multipleKeys: return "多个 Key"
    case .lapsedLogins: return "有失效登录"
    case .pausedLogins: return "有暂停登录"
    case .vendorDisabledLogins: return "有厂商停用的登录"
    case .restingLogins: return "有休息中登录"
    case .loginNotices: return "有登录限制提醒"
    case .disabledKeys: return "有停用 Key"
    case .restingKeys: return "有休息中 Key"
    case .keyNotices: return "有 Key 限制提醒"
    case .modelNotices: return "有模型级限制"
    case .heldKeys: return "有 Key 达到上限"
    case .budgeted: return "已设供应商预算"
    case .budgetExhausted: return "供应商预算已用尽"
    case .budgetUnreadable: return "预算用量不可读"
    case .incomplete: return "摘要不完整"
    }
  }

  func includes(_ pool: NativeProviderPoolSummary?) -> Bool {
    switch self {
    case .all: return true
    case .multipleLogins: return (pool?.savedLoginCount ?? 0) > 1
    case .multipleKeys: return (pool?.keyCount ?? 0) > 1
    case .lapsedLogins: return (pool?.loginLapsedCount ?? 0) > 0
    case .pausedLogins: return (pool?.loginPausedCount ?? 0) > 0
    case .vendorDisabledLogins: return (pool?.loginVendorDisabledCount ?? 0) > 0
    case .restingLogins: return (pool?.loginRestCount ?? 0) > 0
    case .loginNotices: return (pool?.loginNoticeCount ?? 0) > 0
    case .disabledKeys: return (pool?.keyOffCount ?? 0) > 0
    case .restingKeys: return (pool?.keyRestCount ?? 0) > 0
    case .keyNotices: return (pool?.keyNoticeCount ?? 0) > 0
    case .modelNotices: return (pool?.loginModelNoticeCount ?? 0) > 0 || (pool?.keyModelNoticeCount ?? 0) > 0
    case .heldKeys: return (pool?.keyHeldCount ?? 0) > 0
    case .budgeted: return (pool?.budgetCount ?? 0) > 0
    case .budgetExhausted: return (pool?.budgetExhaustedCount ?? 0) > 0
    case .budgetUnreadable: return (pool?.budgetUnreadableCount ?? 0) > 0
    case .incomplete: return pool?.incomplete ?? true
    }
  }
}

struct NativeProviderPoolSummary {
  let budgetCount: Int
  let budgetExhaustedCount: Int
  let budgetUnreadableCount: Int
  let accountConfigured: Bool
  let savedLoginCount: Int
  let keyCount: Int
  let keyOnCount: Int
  let keyActiveCount: Int
  let keyOffCount: Int
  let keyRestCount: Int
  let keyNoticeCount: Int
  let keyModelNoticeCount: Int
  let keyHeldCount: Int
  let loginsTruncated: Bool
  let keysTruncated: Bool
  let loginLapsedCount: Int
  let loginPausedCount: Int
  let loginVendorDisabledCount: Int
  let loginRestCount: Int
  let loginNoticeCount: Int
  let loginModelNoticeCount: Int
  let routingMode: String
  let affinityMode: String
  let incomplete: Bool

  init?(object: [String: Any]) {
    guard let accountConfigured = NativeAdminPageModel.safeUsageBoolean(object["accountConfigured"]),
          let budgetCount = NativeAdminPageModel.safeUsageCount(object["budgetCount"] ?? 0),
          let budgetExhaustedCount = NativeAdminPageModel.safeUsageCount(object["budgetExhaustedCount"] ?? 0),
          let budgetUnreadableCount = NativeAdminPageModel.safeUsageCount(object["budgetUnreadableCount"] ?? 0),
          budgetCount <= NativeProviderBudget.Period.allCases.count, !accountConfigured || budgetCount == 0,
          budgetExhaustedCount <= budgetCount, budgetUnreadableCount <= budgetCount - budgetExhaustedCount,
          let savedLoginCount = NativeAdminPageModel.safeUsageCount(object["savedLoginCount"]),
          let keyCount = NativeAdminPageModel.safeUsageCount(object["keyCount"]),
          let keyOnCount = NativeAdminPageModel.safeUsageCount(object["keyOnCount"]),
          let keyActiveCount = NativeAdminPageModel.safeUsageCount(object["keyActiveCount"]),
          let keyOffCount = NativeAdminPageModel.safeUsageCount(object["keyOffCount"]),
          let keyRestCount = NativeAdminPageModel.safeUsageCount(object["keyRestCount"]),
          let keyNoticeCount = NativeAdminPageModel.safeUsageCount(object["keyNoticeCount"] ?? 0),
          keyRestCount <= keyCount, keyNoticeCount <= keyCount - keyRestCount,
          let keyHeldCount = NativeAdminPageModel.safeUsageCount(object["keyHeldCount"] ?? 0),
          let keyModelNoticeCount = NativeAdminPageModel.safeUsageCount(object["keyModelNoticeCount"] ?? 0),
          keyModelNoticeCount <= keyCount, keyHeldCount <= keyCount,
          let loginLapsedCount = NativeAdminPageModel.safeUsageCount(object["loginLapsedCount"]),
          let loginPausedCount = NativeAdminPageModel.safeUsageCount(object["loginPausedCount"]),
          let loginRestCount = NativeAdminPageModel.safeUsageCount(object["loginRestCount"] ?? 0),
          let loginNoticeCount = NativeAdminPageModel.safeUsageCount(object["loginNoticeCount"] ?? 0),
          let loginModelNoticeCount = NativeAdminPageModel.safeUsageCount(object["loginModelNoticeCount"] ?? 0),
          let loginVendorDisabledCount = NativeAdminPageModel.safeUsageCount(object["loginVendorDisabledCount"] ?? 0),
          loginRestCount <= savedLoginCount, loginNoticeCount <= savedLoginCount - loginRestCount,
          loginVendorDisabledCount <= savedLoginCount - loginRestCount - loginNoticeCount,
          loginModelNoticeCount <= savedLoginCount, savedLoginCount == 0 || accountConfigured,
          let routingMode = object["routingMode"] as? String,
          let affinityMode = object["affinityMode"] as? String,
          let incomplete = NativeAdminPageModel.safeUsageBoolean(object["poolSummaryIncomplete"]),
          let loginsTruncated = NativeAdminPageModel.safeUsageBoolean(object["loginsTruncated"] ?? false),
          let keysTruncated = NativeAdminPageModel.safeUsageBoolean(object["keysTruncated"] ?? false),
          incomplete || (!loginsTruncated && !keysTruncated),
          !loginsTruncated || accountConfigured,
          savedLoginCount <= NativeProviderPoolDetails.limit, keyCount <= NativeProviderPoolDetails.limit,
          keyOnCount <= keyCount, keyActiveCount <= min(1, keyOnCount),
          keyOffCount == keyCount - keyOnCount,
          loginLapsedCount <= savedLoginCount, loginPausedCount <= savedLoginCount else { return nil }
    self.budgetCount = budgetCount
    self.budgetExhaustedCount = budgetExhaustedCount
    self.budgetUnreadableCount = budgetUnreadableCount
    self.accountConfigured = accountConfigured
    self.savedLoginCount = savedLoginCount
    self.keyCount = keyCount
    self.keyOnCount = keyOnCount
    self.keyActiveCount = keyActiveCount
    self.keyOffCount = keyOffCount
    self.keyRestCount = keyRestCount
    self.keyNoticeCount = keyNoticeCount
    self.keyHeldCount = keyHeldCount
    self.loginsTruncated = loginsTruncated
    self.keysTruncated = keysTruncated
    self.keyModelNoticeCount = keyModelNoticeCount
    self.loginLapsedCount = loginLapsedCount
    self.loginPausedCount = loginPausedCount
    self.loginVendorDisabledCount = loginVendorDisabledCount
    self.loginRestCount = loginRestCount
    self.loginNoticeCount = loginNoticeCount
    self.loginModelNoticeCount = loginModelNoticeCount
    self.routingMode = routingMode
    self.affinityMode = affinityMode
    self.incomplete = incomplete
  }

  struct Badge {
    let title: String
    let symbol: String
  }

  var badges: [Badge] {
    var items: [Badge] = []
    if budgetCount > 0 {
      items.append(Badge(title: "供应商预算 · \(budgetCount) 个周期", symbol: "chart.bar"))
      if budgetExhaustedCount > 0 { items.append(Badge(title: "预算已用尽 · \(budgetExhaustedCount) 个周期", symbol: "pause.circle")) }
      if budgetUnreadableCount > 0 { items.append(Badge(title: "用量不可读 · \(budgetUnreadableCount) 个周期", symbol: "exclamationmark.triangle")) }
    }
    if loginsTruncated { items.append(Badge(title: "登录仅统计前 \(NativeProviderPoolDetails.limit) 条", symbol: "info.circle")) }
    if accountConfigured {
      items.append(Badge(title: savedLoginCount > 0 ? "登录记录 \(savedLoginCount)" : "已配置账户", symbol: "person.crop.circle"))
    }
    if loginLapsedCount > 0 { items.append(Badge(title: "失效登录 \(loginLapsedCount)", symbol: "exclamationmark.lock")) }
    if loginPausedCount > 0 { items.append(Badge(title: "暂停登录 \(loginPausedCount)", symbol: "pause.circle")) }
    if loginVendorDisabledCount > 0 { items.append(Badge(title: "厂商停用登录 \(loginVendorDisabledCount)", symbol: "exclamationmark.octagon")) }
    if loginRestCount > 0 { items.append(Badge(title: "休息中登录 \(loginRestCount)", symbol: "clock")) }
    if loginNoticeCount > 0 { items.append(Badge(title: "登录限制提醒 \(loginNoticeCount)", symbol: "bell")) }
    if loginModelNoticeCount > 0 { items.append(Badge(title: "模型限制涉及 \(loginModelNoticeCount) 条登录", symbol: "bell")) }
    if keysTruncated { items.append(Badge(title: "Key 仅统计前 \(NativeProviderPoolDetails.limit) 条", symbol: "info.circle")) }
    if keyCount > 0 {
      // `on` includes standby keys. `active` marks the first key, not live traffic.
      items.append(Badge(title: "启用 Key \(keyOnCount)/\(keyCount)", symbol: "key.horizontal"))
      items.append(Badge(title: "活动 Key \(keyActiveCount)", symbol: "checkmark.circle"))
      if keyOffCount > 0 { items.append(Badge(title: "停用 Key \(keyOffCount)", symbol: "pause.circle")) }
      if keyRestCount > 0 { items.append(Badge(title: "休息中 Key \(keyRestCount)", symbol: "clock")) }
      if keyNoticeCount > 0 { items.append(Badge(title: "Key 限制提醒 \(keyNoticeCount)", symbol: "bell")) }
      if keyModelNoticeCount > 0 { items.append(Badge(title: "模型限制涉及 \(keyModelNoticeCount) 个 Key", symbol: "bell")) }
      if keyHeldCount > 0 { items.append(Badge(title: "达到上限 Key \(keyHeldCount)", symbol: "gauge")) }
    }
    items.append(Badge(title: "路由 · \(routingLabel)", symbol: "arrow.triangle.branch"))
    items.append(Badge(title: "亲和 · \(affinityLabel)", symbol: "link"))
    if incomplete { items.append(Badge(title: "摘要不完整", symbol: "exclamationmark.triangle")) }
    return items
  }

  var routingLabel: String {
    switch routingMode {
    case "smart": return "智能"
    case "order": return "顺序"
    case "rotate": return "轮换"
    case "usage": return "低用量优先"
    case "pace": return "额度节奏"
    case "weight": return "权重"
    case "free": return "免费优先"
    case "fast": return "速度优先"
    case "cheap": return "低价优先"
    case "drain": return "耗尽后切换"
    case "pace-drain": return "节奏耗尽"
    case "expiring": return "即将到期优先"
    default: return routingMode == "manual" ? "手动" : "自定义"
    }
  }

  var affinityLabel: String {
    switch affinityMode {
    case "auto": return "自动保持"
    case "session": return "会话保持"
    case "turn": return "单轮保持"
    case "off": return "不保持"
    case "strict": return "严格保持"
    default: return "自定义"
    }
  }
}
struct NativeMaskingSummary {
  let requests: Int
  let values: Int
  let distinct: Int
  let warned: Int
  let unread: Int
  let blocked: Int
  let putBack: Int
  let notPutBack: Int
}

struct NativeUsageAdminSummary {
  let period: String
  let calls: Int
  let errors: Int
  let retried: Int
  let canceled: Int
  let loops: Int
  let cacheUnknownCalls: Int
  let input: Int
  let output: Int
  let cacheRead: Int
  let cacheWrite: Int
  let cacheWrite1h: Int
  let cacheUnknown: Int
  let cachePrompt: Int
  let reasoning: Int

  var cacheWriteFiveMinute: Int { cacheWrite - cacheWrite1h }
  var cacheHitRate: Double? {
    guard cachePrompt > 0, cacheRead >= 0, cacheRead <= cachePrompt else { return nil }
    return Double(cacheRead) / Double(cachePrompt)
  }

  func formattedCacheHitRate(locale: Locale = .autoupdatingCurrent) -> String {
    guard let rate = cacheHitRate else { return "—" }
    // Like the upstream hitPct, reserve 0.00% and 100.00% for exact endpoints.
    let display = rate == 0 || rate == 1 ? rate : min(0.9999, max(0.0001, rate))
    return display.formatted(.percent.precision(.fractionLength(2)).locale(locale))
  }
}

struct NativeUsageTrendPoint: Equatable, Identifiable {
  let index: Int
  let label: String
  let calls: Int
  let errors: Int
  let input: Int
  let output: Int
  let cacheRead: Int
  let cacheWrite: Int
  let cacheWrite1h: Int

  var cacheWriteFiveMinute: Int { cacheWrite - cacheWrite1h }
  var id: Int { index }
}

struct NativeUsageTrend: Equatable {
  let period: String
  let bucket: String
  let points: [NativeUsageTrendPoint]

  var totalCalls: Int { points.reduce(0) { $0 + $1.calls } }
  var totalErrors: Int { points.reduce(0) { $0 + $1.errors } }
  var totalInput: Int { points.reduce(0) { $0 + $1.input } }
  var totalOutput: Int { points.reduce(0) { $0 + $1.output } }
  var totalCacheRead: Int { points.reduce(0) { $0 + $1.cacheRead } }
  var totalCacheWrite: Int { points.reduce(0) { $0 + $1.cacheWrite } }
  var totalCacheWrite1h: Int { points.reduce(0) { $0 + $1.cacheWrite1h } }
  let peakCalls: Int
  let peakCacheRead: Int
  let peakCacheWriteFiveMinute: Int
  let peakCacheWrite1h: Int

  init?(object: [String: Any], expectedPeriod: String? = nil) {
    guard let period = object["period"] as? String,
          ["today", "7d", "30d", "all"].contains(period),
          expectedPeriod == nil || period == expectedPeriod,
          let bucket = object["bucket"] as? String,
          let rows = object["series"] as? [[String: Any]],
          !rows.isEmpty, rows.count <= 512 else { return nil }
    let allowedBucket: Bool
    switch period {
    case "today": allowedBucket = bucket == "hour" && rows.count <= 48
    case "7d", "30d": allowedBucket = bucket == "day" && rows.count <= 40
    case "all": allowedBucket = ["hour", "day", "week"].contains(bucket)
    default: allowedBucket = false
    }
    guard allowedBucket else { return nil }
    let points = rows.enumerated().compactMap { index, row -> NativeUsageTrendPoint? in
      let cacheWrite1h: Int
      if let rawCacheWrite1h = row["cache_write_1h"] {
        guard let value = NativeAdminPageModel.safeUsageCount(rawCacheWrite1h) else { return nil }
        cacheWrite1h = value
      } else {
        cacheWrite1h = 0
      }
      guard let label = row["label"] as? String, Self.validLabel(label, bucket: bucket),
            let calls = NativeAdminPageModel.safeUsageCount(row["calls"]),
            let errors = NativeAdminPageModel.safeUsageCount(row["errors"]),
            let input = NativeAdminPageModel.safeUsageCount(row["input"]),
            let output = NativeAdminPageModel.safeUsageCount(row["output"]),
            let cacheRead = NativeAdminPageModel.safeUsageCount(row["cache_read"]),
            let cacheWrite = NativeAdminPageModel.safeUsageCount(row["cache_write"]),
            errors <= calls, cacheWrite1h <= cacheWrite else { return nil }
      return NativeUsageTrendPoint(index: index, label: label, calls: calls, errors: errors,
        input: input, output: output, cacheRead: cacheRead, cacheWrite: cacheWrite,
        cacheWrite1h: cacheWrite1h)
    }
    let cacheWrite1h: Int
    if let rawCacheWrite1h = object["cache_write_1h"] {
      guard let value = NativeAdminPageModel.safeUsageCount(rawCacheWrite1h) else { return nil }
      cacheWrite1h = value
    } else {
      cacheWrite1h = 0
    }
    guard points.count == rows.count,
          let calls = NativeAdminPageModel.safeUsageCount(object["calls"]),
          let errors = NativeAdminPageModel.safeUsageCount(object["errors"]),
          let input = NativeAdminPageModel.safeUsageCount(object["input"]),
          let output = NativeAdminPageModel.safeUsageCount(object["output"]),
          let cacheRead = NativeAdminPageModel.safeUsageCount(object["cache_read"]),
          let cacheWrite = NativeAdminPageModel.safeUsageCount(object["cache_write"]),
          let seriesCalls = Self.safeTotal(points.map(\.calls)),
          let seriesErrors = Self.safeTotal(points.map(\.errors)),
          let seriesInput = Self.safeTotal(points.map(\.input)),
          let seriesOutput = Self.safeTotal(points.map(\.output)),
          let seriesCacheRead = Self.safeTotal(points.map(\.cacheRead)),
          let seriesCacheWrite = Self.safeTotal(points.map(\.cacheWrite)),
          let seriesCacheWrite1h = Self.safeTotal(points.map(\.cacheWrite1h)),
          calls == seriesCalls, errors == seriesErrors,
          input == seriesInput, output == seriesOutput,
          cacheRead == seriesCacheRead, cacheWrite == seriesCacheWrite,
          cacheWrite1h == seriesCacheWrite1h else { return nil }
    self.period = period
    self.bucket = bucket
    self.points = points
    peakCalls = points.lazy.map(\.calls).max() ?? 0
    peakCacheRead = points.lazy.map(\.cacheRead).max() ?? 0
    peakCacheWriteFiveMinute = points.lazy.map(\.cacheWriteFiveMinute).max() ?? 0
    peakCacheWrite1h = points.lazy.map(\.cacheWrite1h).max() ?? 0
  }

  static func validLabel(_ label: String, bucket: String) -> Bool {
    let bytes = Array(label.utf8)
    guard bytes.count <= 32,
          label.rangeOfCharacter(from: .controlCharacters) == nil else { return false }
    if bucket == "hour" {
      guard bytes.count == 2,
            bytes.allSatisfy({ $0 >= 48 && $0 <= 57 }),
            let hour = Int(label) else { return false }
      return (0...23).contains(hour)
    }
    let parts = label.split(separator: " ", omittingEmptySubsequences: false)
    guard parts.count == 2,
          ["Jan", "Feb", "Mar", "Apr", "May", "Jun", "Jul", "Aug", "Sep", "Oct", "Nov", "Dec"].contains(String(parts[0])),
          let day = Int(parts[1]), (1...31).contains(day), String(day) == String(parts[1]) else { return false }
    return true
  }

  static func safeTotal(_ values: [Int]) -> Int? {
    var total = 0
    let maximum = 9_007_199_254_740_991
    for value in values {
      let (next, overflow) = total.addingReportingOverflow(value)
      guard !overflow, next <= maximum else { return nil }
      total = next
    }
    return total
  }
}

struct NativeSettingsToggle: Identifiable {
  let id: String
  let title: String
  let subtitle: String
  let value: Bool
}

struct NativeSettingsToggleDefinition: Identifiable {
  let id: String
  let title: String
  let subtitle: String
}

@MainActor
final class NativeAdminPageModel: ObservableObject {
  @Published private(set) var value: Any = NSNull()
  @Published private(set) var isLoading = false
  @Published private(set) var error: String?
  @Published private(set) var notice: String?
  let page: NativePageCommand
  @Published var librarySection = "skills"
  @Published private(set) var gatewaySettings: NativeGatewaySettings?
  @Published private(set) var routingEvents: [NativeRoutingEvent] = []
  @Published private(set) var groupPatternPreviews: [String: NativeGroupPatternPreviewState] = [:]
  @Published private(set) var artifactsSnapshot: [NativeArtifact] = []
  @Published private(set) var isLoadingMoreSessions = false
  @Published private(set) var sessionPageError: String?
  @Published private(set) var sessionProgress: NativeSessionProgress?
  @Published private(set) var memoryActivity = NativeMemoryActivity()
  @Published private(set) var maskingPeriod: NativeMaskingPeriod = .thirtyDays
  @Published private(set) var maskingActivity: NativeMaskingActivity?
  @Published private(set) var usageTrendSnapshot: NativeUsageTrend?
  @Published private(set) var usageRanking: NativeUsageRanking?
  @Published private(set) var usageRequests = NativeUsageRequestPagination()
  private var usageSummaryDocumentID: UUID?
  private var adminDocumentObservation: AnyCancellable?
  private var sessionListDocumentID: UUID?
  @Published var usageCalendarOwner: NativeUsageCalendarOwner? {
    didSet { if oldValue != usageCalendarOwner { usageDayRequest = nil } }
  }
  @Published var usageDayRequest: NativeUsageDayRequest? {
    didSet { if oldValue != usageDayRequest { usageRequests = NativeUsageRequestPagination() } }
  }
  @Published var sessionOverviewOwner: NativeSessionOverviewOwner?
  @Published private(set) var usagePeriod = "30d"
  @Published private(set) var settingsAppearance: NativeWebAppearance?
  @Published private(set) var settingsQuotaLeft = false
  @Published private(set) var isSavingSettings = false
  private var settingsDocumentID: UUID?
  var settingsReadyForEditing: Bool { settingsDocumentID != nil && !isLoading && error == nil }
  @Published var showingUsageBreakdown = false
  @Published var showingUsageRanking = false
  @Published var showingUsageRequests = false
  @Published var usageTokenTrendSelection: Int?
  private var providerDocument: UUID?
  private(set) var providerInventory: NativeProviderInventory?
  private var savingProvider = false
  var providerGeneration: UUID? {
    guard page == .providers, !isLoading, let providerDocument, providerDocument == api.activeDocumentID else { return nil }
    return loadGeneration
  }
  private let api: NativeAdminAPI
  private var loadGeneration = UUID()

  init(model: NativeHostModel, session: NativePageSession, page: NativePageCommand) {
    self.page = page
    api = NativeAdminAPI(model: model, page: session)
    if page == .usage || page == .sessions || page == .agents || page == .providers || page == .groups {
      adminDocumentObservation = session.$documentID.removeDuplicates().dropFirst().sink { [weak self] _ in
        if page == .usage {
          self?.usageCalendarOwner = nil
          self?.invalidateUsageRequests()
        } else if page == .agents || page == .providers {
          self?.providerInventory = nil
          self?.providerDocument = nil
          self?.value = NSNull()
        } else if page == .groups {
          self?.groupPatternPreviews = [:]
          self?.value = NSNull()
        } else {
          self?.sessionOverviewOwner = nil
          self?.sessionListDocumentID = nil
        }
      }
    }
  }

  static let sessionPageSize = 50
  static let usagePeriods = ["today", "7d", "30d", "all"]

  static func usageEndpoint(period: String) -> String? {
    guard usagePeriods.contains(period) else { return nil }
    return "/api/usage?period=\(period)"
  }

  static let safeSettingsDefinitions: [NativeSettingsToggleDefinition] = [
    NativeSettingsToggleDefinition(id: "colorblind", title: "色盲友好图表", subtitle: "使用更易区分的图表色板。"),
    NativeSettingsToggleDefinition(id: "reduceMotion", title: "减少动效", subtitle: "减少 Magpie 管理页面中的动画。"),
    NativeSettingsToggleDefinition(id: "noBird", title: "隐藏 Magpie 鸟图标", subtitle: "隐藏加载骨架和插件说明中的鸟图标。"),
    NativeSettingsToggleDefinition(id: "chineseUnits", title: "使用中文计数单位", subtitle: "中文界面中使用万、亿等单位显示用量。"),
    NativeSettingsToggleDefinition(id: "inUncached", title: "输入列仅显示未缓存部分", subtitle: "原版请求明细的 In 列不含缓存读取和写入，不改变用量采集。")
  ]

  static let safeSettingsKeys = Set(safeSettingsDefinitions.map(\.id))

  private static let settingsAPIKeys: Set<String> = [
    "theme", "contrast", "accent", "colorblind", "reduceMotion", "noBird", "noSavings", "lang",
    "uiFont", "codeFont", "fallbackFont", "tray", "dock", "dockWindow", "dockNever", "lightweight",
    "gpuRendering", "keepAwake", "keepAwakeDisplay", "noWSLAgents", "sessionTerminal", "signInLinkOnly",
    "quitNoAsk", "restoreOnQuit", "name", "trayUsages", "trayUsage", "trayUsageEvery", "trayNoLogos",
    "trayAnthropicMark", "trayNoBird", "trayNoNumber", "trayPace", "trayNoCost", "trayWindows", "currency",
    "totalCurrency", "trayCurrency", "chineseUnits", "inUncached", "cardHide", "dayStart", "timeZone",
    "usageAlert", "balanceAlert", "resetReminder", "turnDoneAlert", "maskAlert", "proxy", "pluginProxy",
    "updateProxy", "syncProxy", "updateSource", "redact", "redactPersonal", "redactKinds", "redactWords",
    "redactWordsAnyCase", "redactWordsWhole", "redactShape", "redactImagesOff", "redactImagesStrict",
    "hideRequestText", "showRequestText", "noStats", "noUsageStats", "otel", "gatewayKeepDays",
    "gatewayKeepMB", "skillCheckOff", "codexWarmup", "claudeWarmup", "codexWarmAt", "claudeWarmAt",
    "codexWarmAts", "claudeWarmAts", "workbuddyCheckin", "traeCheckin", "minimaxCheckin", "qoderCheckin",
    "checkinAt", "replyModel", "conciseOutput", "noLoopGuard", "claudeLeanPrompt", "claudeNoExtraUsage",
    "claudeRegionHold", "claudeWaysOut", "claudePrintMode", "refusalRetries", "retryAfterCap", "keepHeldAfter",
    "retryCount", "retryCodes", "passCodes", "vision", "visionEffort", "imageGen", "videoGen", "speechToText",
    "textToSpeech", "imageTimeout", "imageResolution", "classifyTimeout", "translate", "translateOK", "groupDraft",
    "groupSink", "groupFirstToken", "groupPatience", "fallback", "searcher", "searcherThen", "searcherEffort",
    "searchFirst", "noUpdatePill", "whatsNew", "noWhatsNew", "noAutoUpdate", "updateEvery", "noAutoDownload",
    "autoRestart", "updateChannel"
  ]

  enum SettingsEdit {
    case toggle(key: String, value: Bool)
    case appearance(from: NativeWebAppearance, to: NativeWebAppearance)
    case quotaLeft(from: Bool, to: Bool)
  }

  static func sanitizedSettingsResponse(_ response: Any) -> Any {
    guard let root = response as? [String: Any] else { return NSNull() }
    var flags: [String: Bool] = [:]
    for key in safeSettingsKeys {
      guard let raw = root[key] else { continue }
      guard let flag = safeUsageBoolean(raw) else { return NSNull() }
      flags[key] = flag
    }
    return flags
  }

  // Sparse POST resets fields on the pinned server. Only build a body from a
  // fresh, compatible snapshot; never use dashboard metadata or a displayed DTO.
  static func quotaLeftValue(_ root: [String: Any]) -> Bool? {
    guard let value = root["quotaLeft"] else { return false }
    return safeUsageBoolean(value)
  }

  static func settingsSnapshotIsCompatible(_ root: [String: Any]) -> Bool {
    guard NativeWebAppearance(root) != nil,
          let lang = root["lang"] as? String, ["system", "en", "zh", "zh-TW", "ja", "de", "ko"].contains(lang),
          let tray = root["tray"] as? String, ["panel", "window"].contains(tray),
          let currency = root["currency"] as? String, ["usd", "cny", "provider"].contains(currency),
          !(sanitizedSettingsResponse(root) is NSNull),
          quotaLeftValue(root) != nil else { return false }
    return true
  }

  static func settingsPatchBody(current: Any, key: String, value: Bool) -> [String: Any]? {
    settingsPatchBody(current: current, edit: .toggle(key: key, value: value))
  }

  static func settingsPatchBody(current: Any, edit: SettingsEdit) -> [String: Any]? {
    guard let root = current as? [String: Any], settingsSnapshotIsCompatible(root) else { return nil }
    // Sending noSavings=false also clears independent hidden-card preferences.
    var body = root.filter { settingsAPIKeys.contains($0.key) && $0.key != "noSavings" }
    switch edit {
    case let .toggle(key, value):
      guard safeSettingsKeys.contains(key) else { return nil }
      body[key] = value
    case let .appearance(original, next):
      guard NativeWebAppearance(root) == original, next != original,
            NativeWebAppearance.isValidAccent(next.accent) else { return nil }
      if next.theme != original.theme { body["theme"] = next.theme.rawValue }
      if next.contrast != original.contrast { body["contrast"] = next.contrast.rawValue }
      if next.language != original.language { body["lang"] = next.language.rawValue }
      if next.accent != original.accent { body["accent"] = next.accent.lowercased() }
    case .quotaLeft:
      return nil
    }
    return body
  }

  static func quotaLeftRequestBody(current: Any, from: Bool, to: Bool) -> [String: Any]? {
    guard let root = current as? [String: Any], settingsSnapshotIsCompatible(root),
          from != to,
          quotaLeftValue(root) == from else { return nil }
    return ["on": to]
  }

  static func settingsEditConfirmed(_ edit: SettingsEdit, by response: Any) -> Bool {
    guard let root = response as? [String: Any], settingsSnapshotIsCompatible(root) else { return false }
    switch edit {
    case let .toggle(key, value):
      return safeSettingsToggles(root).first(where: { $0.id == key })?.value == value
    case let .appearance(_, next):
      return NativeWebAppearance(root) == next
    case let .quotaLeft(_, next):
      return quotaLeftValue(root) == next
    }
  }

  static func safeSettingsToggles(_ response: Any) -> [NativeSettingsToggle] {
    guard let root = response as? [String: Any] else { return [] }
    return safeSettingsDefinitions.compactMap { definition in
      if let raw = root[definition.id] {
        guard let value = safeUsageBoolean(raw) else { return nil }
        return NativeSettingsToggle(id: definition.id, title: definition.title, subtitle: definition.subtitle, value: value)
      }
      // Settings uses omitempty for booleans; an absent saved value is false.
      return NativeSettingsToggle(id: definition.id, title: definition.title, subtitle: definition.subtitle, value: false)
    }
  }

  var settingsToggles: [NativeSettingsToggle] {
    page == .settings ? Self.safeSettingsToggles(value) : []
  }

  private static let librarySectionTitles: [NativeAdminSection] = [
    NativeAdminSection(id: "agents", title: "智能体"), NativeAdminSection(id: "skills", title: "技能"), NativeAdminSection(id: "servers", title: "MCP 服务"),
    NativeAdminSection(id: "rules", title: "规则"), NativeAdminSection(id: "hooks", title: "钩子"),
    NativeAdminSection(id: "skillGroups", title: "技能分组"),
    NativeAdminSection(id: "env", title: "环境变量"), NativeAdminSection(id: "subagents", title: "子智能体"),
    NativeAdminSection(id: "commands", title: "斜杠命令"), NativeAdminSection(id: "plugins", title: "插件"),
    NativeAdminSection(id: "projects", title: "项目"), NativeAdminSection(id: "foundSkills", title: "发现技能"),
    NativeAdminSection(id: "foundServers", title: "发现服务"), NativeAdminSection(id: "foundHooks", title: "发现钩子"),
    NativeAdminSection(id: "sameNameSkills", title: "重名技能"),
    NativeAdminSection(id: "instructions", title: "指令"), NativeAdminSection(id: "memory", title: "记忆")
  ]

  var librarySectionTitle: String {
    Self.librarySectionTitles.first(where: { $0.id == librarySection })?.title ?? "资源库"
  }

  var librarySections: [NativeAdminSection] { Self.librarySectionTitles }

  var libraryServersIncomplete: Bool {
    page == .library && librarySection == "servers" && (value as? [String: Any])?["invalid"] as? Bool == true
  }

  var libraryFoundHooksIncomplete: Bool {
    page == .library && librarySection == "foundHooks" && (value as? [String: Any])?["invalid"] as? Bool == true
  }

  var libraryEnvHiddenCount: Int {
    guard page == .library, librarySection == "env",
          let root = value as? [String: Any] else { return 0 }
    return Self.safeUsageCount(root["hiddenCount"]) ?? 0
  }

  func selectMemoryPeriod(_ selected: NativeMemoryActivity.Period?) async {
    guard page == .library, librarySection == "memory", !isLoading,
          let request = memoryActivity.select(selected, document: api.activeDocumentID) else { return }
    await loadMemoryStats(request)
  }

  var libraryEnvIncomplete: Bool {
    page == .library && librarySection == "env" && (value as? [String: Any])?["invalid"] as? Bool == true
  }

  var endpoint: String {
    switch page {
    case .providers: return "/api/providers"
    case .routing: return "/api/gateway/trace"
    case .groups: return "/api/groups"
    case .gateway: return "/api/caller-keys"
    case .usage: return Self.usageEndpoint(period: usagePeriod) ?? "/api/usage?period=30d"
    case .masking: return maskingPeriod.endpoint
    case .sessions: return "/api/sessions/manage?limit=\(Self.sessionPageSize)"
    case .library:
      if librarySection == "memory" { return "/api/memory" }
      return "/api/library?glance=1"
    case .artifacts: return "/api/artifacts"
    case .plugins: return "/api/plugins/builtin"
    case .agents: return "/api/agents/remote"
    case .settings: return "/api/settings"
    default: return "/api/state"
    }
  }

  func load() async {
    guard !isSavingSettings else { return }
    if page == .settings {
      settingsAppearance = nil
      settingsQuotaLeft = false
      settingsDocumentID = nil
      value = NSNull()
    }
    let generation = UUID()
    loadGeneration = generation
    if page == .groups { groupPatternPreviews = [:] }
    isLoading = true
    error = nil
    sessionPageError = nil
    isLoadingMoreSessions = false
    let providerOwner = page == .providers ? api.activeDocumentID : nil
    if page == .providers {
      providerDocument = nil
      providerInventory = nil
    }
    let agentsDocument = page == .agents ? api.activeDocumentID : nil
    if page == .agents { value = NSNull() }
    let sessionDocument = page == .sessions ? api.activeDocumentID : nil
    if page == .sessions {
      sessionProgress = nil
      sessionListDocumentID = nil
      sessionOverviewOwner = nil
    }
    let memoryDocument = page == .library && librarySection == "memory" ? api.activeDocumentID : nil
    if page == .library { memoryActivity.invalidate() }
    if page == .usage {
      usageTokenTrendSelection = nil
      showingUsageBreakdown = false
      showingUsageRanking = false
      usageCalendarOwner = nil
      usageSummaryDocumentID = nil
      invalidateUsageRequests()
      usageTrendSnapshot = nil
      usageRanking = nil
      value = NSNull()
    }
    if page == .artifacts { artifactsSnapshot = [] }
    if page == .masking {
      maskingActivity = nil
      value = NSNull()
    }
    let requestedMaskingPeriod = maskingPeriod
    let requestedUsagePeriod = usagePeriod
    let summaryDocument = page == .usage || page == .masking ? api.activeDocumentID : nil
    do {
      let response = try await api.json(endpoint)
      let loadedUsageTrend = page == .usage ? Self.usageTrend(from: response, expectedPeriod: requestedUsagePeriod) : nil
      let loadedUsageRanking = page == .usage ? NativeUsageRanking(response: response, expectedPeriod: requestedUsagePeriod) : nil
      let loadedProviders = page == .providers ? NativeProviderInventory(response) : nil
      let displayResponse: Any
      switch page {
      case .providers: displayResponse = Self.sanitizedProviderResponse(response, inventory: loadedProviders)
      case .sessions: displayResponse = Self.sanitizedSessionResponse(response)
      case .artifacts: displayResponse = Self.sanitizedArtifactResponse(response)
      case .routing: displayResponse = Self.sanitizedRoutingResponse(response)
      case .gateway: displayResponse = Self.sanitizedGatewayResponse(response)
      case .groups: displayResponse = Self.sanitizedGroupsResponse(response)
      case .settings: displayResponse = Self.sanitizedSettingsResponse(response)
      case .plugins: displayResponse = Self.sanitizedBuiltinResponse(response)
      case .agents:
        displayResponse = NativeRemoteClientSnapshot(projection: Self.sanitizedRemoteAgentsResponse(response))
      case .usage: displayResponse = Self.sanitizedUsageResponse(response, expectedPeriod: requestedUsagePeriod)
      case .masking: displayResponse = NSNull() // Only the validated activity snapshot is retained.
      case .library:
        if librarySection == "skills" {
          displayResponse = Self.sanitizedLibrarySkillsResponse(response)
        } else if librarySection == "servers" {
          displayResponse = Self.sanitizedLibraryServersResponse(response)
        } else if librarySection == "rules" {
          displayResponse = Self.sanitizedLibraryRulesResponse(response)
        } else if librarySection == "hooks" {
          displayResponse = Self.sanitizedLibraryHooksResponse(response)
        } else if librarySection == "foundServers" {
          displayResponse = Self.sanitizedLibraryFoundServersResponse(response)
        } else if librarySection == "foundSkills" {
          displayResponse = Self.sanitizedLibraryFoundSkillsResponse(response)
        } else if librarySection == "foundHooks" {
          displayResponse = Self.sanitizedLibraryFoundHooksResponse(response)
        } else if librarySection == "env" {
          displayResponse = Self.sanitizedLibraryEnvResponse(response)
        } else if librarySection == "subagents" {
          displayResponse = Self.sanitizedLibrarySubagentsResponse(response)
        } else if librarySection == "projects" {
          displayResponse = Self.sanitizedLibraryProjectsResponse(response)
        } else if librarySection == "commands" {
          displayResponse = Self.sanitizedLibraryCommandsResponse(response)
        } else if librarySection == "plugins" {
          displayResponse = Self.sanitizedLibraryPluginsResponse(response)
        } else if librarySection == "instructions" {
          displayResponse = Self.sanitizedLibraryInstructionsResponse(response)
        } else if librarySection == "skillGroups" {
          displayResponse = Self.sanitizedLibrarySkillGroupsResponse(response)
        } else if librarySection == "sameNameSkills" {
          displayResponse = Self.sanitizedLibrarySameNameSkillsResponse(response)
        } else if librarySection == "memory" {
          displayResponse = Self.sanitizedLibraryMemoryResponse(response)
        } else if librarySection == "agents" {
          displayResponse = Self.sanitizedLibraryAgentsResponse(response)
        } else {
          displayResponse = ["unsupported": true]
        }
      default: displayResponse = response
      }
      var loadedGatewaySettings: NativeGatewaySettings?
      if page == .gateway {
        do {
          let settingsResponse = try await api.json("/api/settings")
          if let settings = settingsResponse as? [String: Any] {
            loadedGatewaySettings = NativeGatewaySettings(object: settings)
          }
        } catch {
          // The keys remain useful on an older/incompatible remote server.
        }
      }
      guard loadGeneration == generation else { return }
      if page == .providers {
        guard let providerOwner, api.activeDocumentID == providerOwner else { throw NativeAdminAPIError.stale }
        providerDocument = providerOwner
        providerInventory = loadedProviders
      }
      if page == .agents {
        guard let agentsDocument, api.activeDocumentID == agentsDocument else { throw NativeAdminAPIError.stale }
      }
      if page == .sessions {
        guard let sessionDocument, api.activeDocumentID == sessionDocument else { throw NativeAdminAPIError.stale }
        sessionListDocumentID = sessionDocument
      }
      if page == .library, librarySection == "memory" {
        guard let memoryDocument, api.activeDocumentID == memoryDocument else { throw NativeAdminAPIError.stale }
      }
      if page == .usage {
        guard let usageDocument = summaryDocument, api.activeDocumentID == usageDocument,
              usagePeriod == requestedUsagePeriod else { throw NativeAdminAPIError.stale }
        usageSummaryDocumentID = usageDocument
      }
      if page == .masking {
        guard let summaryDocument, api.activeDocumentID == summaryDocument,
              maskingPeriod == requestedMaskingPeriod else { throw NativeAdminAPIError.stale }
        maskingActivity = NativeMaskingActivity(response: response, period: requestedMaskingPeriod)
      }
      if page == .settings {
        guard let root = response as? [String: Any], Self.settingsSnapshotIsCompatible(root),
              let document = api.activeDocumentID else { throw NativeAdminAPIError.invalidResponse }
        settingsAppearance = NativeWebAppearance(root)
        settingsQuotaLeft = Self.quotaLeftValue(root) ?? false
        settingsDocumentID = document
      }
      if page == .artifacts {
        artifactsSnapshot = Self.projectedArtifacts(displayResponse)
        value = NSNull()
      } else {
        value = displayResponse
      }
      if page == .usage {
        usageTrendSnapshot = loadedUsageTrend
        usageRanking = loadedUsageRanking
      }
      if page == .sessions {
        sessionProgress = nil
        Task { await loadSessionProgress(generation: generation) }
      }
      if page == .library, librarySection == "memory",
         let memoryDocument, api.activeDocumentID == memoryDocument {
        let request = memoryActivity.open(document: memoryDocument)
        Task { await loadMemoryStats(request) }
      }
      if page == .gateway { gatewaySettings = loadedGatewaySettings }
      if page == .routing {
        let routes = ((displayResponse as? [String: Any])?["routes"] as? [[String: Any]]) ?? []
        routingEvents = routes.enumerated().compactMap { NativeRoutingEvent(object: $0.element, index: $0.offset) }
      }
    } catch {
      guard loadGeneration == generation else { return }
      self.error = error.localizedDescription
    }
    if loadGeneration == generation { isLoading = false }
  }

  var canOpenUsageRequests: Bool {
    guard page == .usage, !isLoading, let document = api.activeDocumentID else { return false }
    return document == usageSummaryDocumentID && usageSummary?.period == usagePeriod
  }

  func openUsageCalendar(_ kind: NativeUsageCalendarOwner.Kind) {
    guard canOpenUsageRequests, let document = usageSummaryDocumentID,
          usageCalendarOwner == nil, !showingUsageRequests else { return }
    usageCalendarOwner = NativeUsageCalendarOwner(document: document, generation: loadGeneration, kind: kind)
  }

  private func ownsCalendar(_ owner: NativeUsageCalendarOwner) -> Bool {
    !Task.isCancelled && canOpenUsageRequests && !showingUsageRequests && usageCalendarOwner == owner &&
      api.activeDocumentID == owner.document && loadGeneration == owner.generation
  }

  func usageRecap(year: Int, for owner: NativeUsageCalendarOwner) async -> NativeUsageRecap? {
    guard owner.kind == .recap, ownsCalendar(owner), let path = NativeUsageRecap.endpoint(year: year),
          let projected = try? await api.json(path), ownsCalendar(owner) else { return nil }
    return NativeUsageRecap(projection: projected, expectedYear: year)
  }

  func usageHeatmap(for owner: NativeUsageCalendarOwner) async -> NativeUsageHeatmap? {
    guard owner.kind == .heatmap, ownsCalendar(owner),
          let projected = try? await api.json(NativeUsageHeatmap.endpoint), ownsCalendar(owner) else { return nil }
    return NativeUsageHeatmap(projection: projected)
  }

  private var trafficPresentation = UUID()

  func invalidateUsageRequests() {
    trafficPresentation = UUID()
    showingUsageRequests = false
    usageRequests = NativeUsageRequestPagination()
  }

  func openDayRequests(_ day: NativeUsageHeatmap.Day, calendar: NativeUsageCalendarOwner) {
    guard calendar.kind == .heatmap, ownsCalendar(calendar), usageDayRequest == nil,
          NativeMemoryStats.validDate(day.date) else { return }
    usageDayRequest = NativeUsageDayRequest(calendar: calendar, date: day.date)
  }

  func openBusiestDay(_ report: NativeUsageRecap, calendar: NativeUsageCalendarOwner) {
    guard ownsCalendar(calendar), usageDayRequest == nil else { return }
    usageDayRequest = report.dayRequest(for: calendar)
  }

  private func requestOwner(day: NativeUsageDayRequest?, filter: NativeUsageRequestFilter) -> NativeUsageRequestOwner? {
    guard canOpenUsageRequests, let document = api.activeDocumentID, usageDayRequest == day else { return nil }
    if let day {
      guard !showingUsageRequests, usageCalendarOwner == day.calendar,
            day.calendar.document == document, day.calendar.generation == loadGeneration else { return nil }
    } else {
      guard showingUsageRequests, usageCalendarOwner == nil else { return nil }
    }
    return NativeUsageRequestOwner(document: document, generation: loadGeneration,
                                   period: day?.period ?? usagePeriod, filter: filter)
  }

  private var trafficReading = false

  func usageTraffic(day: NativeUsageDayRequest?) async -> NativeUsageTraffic? {
    // Even a cancelled WebKit read can still be completing when the sheet
    // reappears. Do not start a second read against the same document.
    guard !Task.isCancelled, let owner = requestOwner(day: day, filter: .all) else { return nil }
    let presentation = trafficPresentation
    func stillOpen() -> Bool {
      !Task.isCancelled && presentation == trafficPresentation && requestOwner(day: day, filter: .all) == owner
    }
    while trafficReading {
      do { try await Task.sleep(for: .milliseconds(100)) } catch { return nil }
      guard stillOpen() else { return nil }
    }
    trafficReading = true
    defer { trafficReading = false }
    let raw = try? await api.json(NativeUsageTraffic.endpoint)
    guard stillOpen(), let raw else { return nil }
    return NativeUsageTraffic(projection: raw)
  }

  func loadUsageRequests(_ action: NativeUsageRequestPagination.Action = .first,
                         day: NativeUsageDayRequest? = nil, selecting filter: NativeUsageRequestFilter? = nil) async {
    let status = filter ?? usageRequests.filter
    guard !Task.isCancelled, let owner = requestOwner(day: day, filter: status),
          let load = usageRequests.begin(action, owner: owner) else { return }
    let received = try? await api.usageRequestPage(period: owner.period, offset: load.offset,
                                                   limit: NativeUsageRequestPage.maximumPageSize, filter: status)
    guard requestOwner(day: day, filter: usageRequests.filter) == owner else { return }
    usageRequests.finish(load, with: Task.isCancelled ? nil : received)
  }

  var canOpenSessionOverview: Bool {
    guard page == .sessions, !isLoading, error == nil, let document = api.activeDocumentID else { return false }
    return document == sessionListDocumentID
  }

  func openSessionOverview() {
    guard canOpenSessionOverview, let document = sessionListDocumentID, sessionOverviewOwner == nil else { return }
    sessionOverviewOwner = NativeSessionOverviewOwner(document: document, generation: loadGeneration)
  }

  func sessionOverview(for owner: NativeSessionOverviewOwner,
                       period: NativeSessionOverview.Period) async -> NativeSessionOverview? {
    guard !Task.isCancelled, canOpenSessionOverview, sessionOverviewOwner == owner,
          owner.generation == loadGeneration, api.activeDocumentID == owner.document else { return nil }
    let response = try? await api.json(period.endpoint)
    guard !Task.isCancelled, let response, sessionOverviewOwner == owner,
          owner.generation == loadGeneration, api.activeDocumentID == owner.document else { return nil }
    return NativeSessionOverview(projection: response, period: period)
  }

  private func loadSessionProgress(generation: UUID) async {
    guard page == .sessions, loadGeneration == generation else { return }
    do {
      let response = try await api.json("/api/sessions/progress")
      guard page == .sessions, loadGeneration == generation else { return }
      sessionProgress = Self.sessionProgress(from: response)
    } catch {
      guard page == .sessions, loadGeneration == generation else { return }
      sessionProgress = nil
    }
  }

  private func loadMemoryStats(_ request: NativeMemoryActivity.Request) async {
    guard page == .library, librarySection == "memory", memoryActivity.pending == request else { return }
    guard api.activeDocumentID == request.document else { memoryActivity.invalidate(); return }
    let raw = try? await api.json(request.period.endpoint)
    guard page == .library, librarySection == "memory", memoryActivity.pending == request else { return }
    let stats = raw.flatMap { Self.memoryStats(from: $0, expectedDays: request.period.rawValue) }
    memoryActivity.finish(request, document: api.activeDocumentID, stats: stats)
  }

  func selectUsagePeriod(_ period: String) async {
    guard page == .usage, Self.usageEndpoint(period: period) != nil,
          period != usagePeriod, !isLoading else { return }
    let previousPeriod = usagePeriod
    usagePeriod = period
    await load()
    guard usagePeriod == period else { return }
    if error != nil {
      usagePeriod = previousPeriod
    } else if usageSummary?.period != period {
      usagePeriod = previousPeriod
      await load()
    }
  }

  func perform(_ path: String, body: [String: Any], success: String) async -> Bool {
    do {
      _ = try await api.json(path, method: "POST", body: body)
      notice = success
      await load()
      if error != nil { notice = nil }
      return true
    } catch {
      self.error = error.localizedDescription
      return false
    }
  }


  func loadBuiltinEditor(for plugin: NativeBuiltinPlugin) async -> NativeBuiltinPluginEditorData? {
    guard page == .plugins else { return nil }
    do {
      let response = try await api.json("/api/plugins/builtin")
      guard let editor = Self.builtinEditor(from: response, id: plugin.id),
            editor.plugin.isOn, editor.plugin.hasSettings, !editor.plugin.broken else {
        error = "该插件未启用、没有可编辑 schema，或实例配置不兼容。"
        return nil
      }
      error = nil
      return editor
    } catch {
      self.error = error.localizedDescription
      return nil
    }
  }

  func saveBuiltinConfig(_ editor: NativeBuiltinPluginEditorData, values: [String: String]) async -> Bool {
    guard page == .plugins, editor.plugin.isOn, !editor.plugin.broken else { return false }
    var safe: [String: Any] = [:]
    for field in editor.fields {
      let raw = values[field.id] ?? field.value
      switch field.type {
      case "boolean":
        guard ["true", "false"].contains(raw) else { error = "\(field.title) 必须是开关值。"; return false }
        safe[field.id] = raw == "true"
      case "integer":
        guard let number = Int(raw),
              field.minimum.map({ Double(number) >= $0 }) ?? true,
              field.maximum.map({ Double(number) <= $0 }) ?? true else {
          error = "\(field.title) 必须是范围内的整数。"
          return false
        }
        if !field.choices.isEmpty && !field.choices.contains(String(number)) {
          error = "\(field.title) 不在允许的选项中。"
          return false
        }
        safe[field.id] = number
      case "number":
        guard let number = Double(raw), number.isFinite,
              field.minimum.map({ number >= $0 }) ?? true,
              field.maximum.map({ number <= $0 }) ?? true else {
          error = "\(field.title) 必须是范围内的数字。"
          return false
        }
        if !field.choices.isEmpty && !field.choices.contains(raw) {
          error = "\(field.title) 不在允许的选项中。"
          return false
        }
        safe[field.id] = number
      case "string":
        if !field.choices.isEmpty && !field.choices.contains(raw) {
          error = "\(field.title) 不在允许的选项中。"
          return false
        }
        safe[field.id] = raw
      default:
        error = "此版本不支持 \(field.title) 的设置类型。"
        return false
      }
    }
    guard !safe.isEmpty else {
      error = "没有可保存的安全设置项。"
      return false
    }
    do {
      let response = try await api.json("/api/plugins/builtin", method: "POST", body: ["id": editor.plugin.id, "config": safe])
      value = Self.sanitizedBuiltinResponse(response)
      notice = "已保存\(editor.plugin.name)设置。"
      return true
    } catch {
      self.error = error.localizedDescription
      return false
    }
  }

  func setBuiltin(_ plugin: NativeBuiltinPlugin, on: Bool) async -> Bool {
    guard page == .plugins else { return false }
    guard !plugin.broken else {
      error = "此实例的内置插件配置损坏，原版服务已禁止修改。"
      return false
    }
    guard on || plugin.inUse == 0 else {
      error = "此插件仍在使用中，Magpie 会拒绝停用。"
      return false
    }
    error = nil
    notice = nil
    isLoading = true
    do {
      let response = try await api.json("/api/plugins/builtin", method: "POST", body: ["id": plugin.id, "on": on])
      value = Self.sanitizedBuiltinResponse(response)
      notice = on ? "已启用\(plugin.name)。" : "已停用\(plugin.name)。"
      isLoading = false
      return true
    } catch {
      self.error = error.localizedDescription
      isLoading = false
      return false
    }
  }

  static func builtinEditor(from response: Any, id: String) -> NativeBuiltinPluginEditorData? {
    guard let list = response as? [[String: Any]],
          let object = list.first(where: { $0["id"] as? String == id }),
          let pluginID = object["id"] as? String, !pluginID.isEmpty,
          let pluginName = object["name"] as? String, !pluginName.isEmpty,
          let schema = object["schema"] as? [String: Any],
          let properties = schema["properties"] as? [String: [String: Any]] else { return nil }
    let pluginRecord: [String: Any] = [
      "id": pluginID, "name": pluginName,
      "sub": object["sub"] as? String ?? "",
      "on": object["on"] as? Bool ?? false,
      "chosen": object["chosen"] as? Bool ?? false,
      "inUse": object["inUse"] as? Int ?? 0,
      "hasSettings": true,
      "broken": !((object["broken"] as? String) ?? "").isEmpty
    ]
    guard let plugin = NativeBuiltinPlugin(object: pluginRecord) else { return nil }
    let config = object["config"] as? [String: Any] ?? [:]
    let order = schema["x-order"] as? [String] ?? []
    let names = order + properties.keys.filter { !order.contains($0) }.sorted()
    var fields: [NativeBuiltinSettingField] = []
    var omitted = false
    for key in names {
      guard let setting = properties[key], let type = setting["type"] as? String,
            let raw = config[key] ?? setting["default"] else { omitted = true; continue }
      let title = (setting["title"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? key
      let marker = (key + " " + title + " " + (setting["description"] as? String ?? "")).lowercased().replacingOccurrences(of: "_", with: "")
      let markedSensitive = ["secret", "token", "password", "apikey", "authorization", "credential", "privatekey", "cookie", "bearer"].contains(where: marker.contains)
        || (setting["writeOnly"] as? Bool == true)
        || ["key", "auth"].contains(key.lowercased())
      if markedSensitive { omitted = true; continue }
      let value: String
      switch type {
      case "boolean": guard let n = raw as? NSNumber else { omitted = true; continue }; value = n.boolValue ? "true" : "false"
      case "integer", "number": guard let n = raw as? NSNumber else { omitted = true; continue }; value = n.stringValue
      case "string":
        guard let text = raw as? String else { omitted = true; continue }
        if containsEmbeddedURLCredential(text) { omitted = true; continue }
        value = text
      default: omitted = true; continue
      }
      fields.append(NativeBuiltinSettingField(id: key, title: title, type: type,
        description: setting["description"] as? String ?? "", value: value,
        choices: (setting["enum"] as? [Any] ?? []).map { String(describing: $0) },
        minimum: (setting["minimum"] as? NSNumber)?.doubleValue,
        maximum: (setting["maximum"] as? NSNumber)?.doubleValue))
    }
    return NativeBuiltinPluginEditorData(plugin: plugin, fields: fields, omittedSensitiveSettings: omitted)
  }

  nonisolated static func safeUsageCount(_ value: Any?) -> Int? {
    guard let number = value as? NSNumber,
          CFGetTypeID(number) != CFBooleanGetTypeID() else { return nil }
    let double = number.doubleValue
    let maxSafe = 9_007_199_254_740_991.0
    guard double.isFinite, double >= 0, double.rounded() == double, double <= maxSafe else { return nil }
    return number.intValue
  }

  nonisolated static func safeMemoryCountMap(_ value: Any?, allowedKeys: Set<String>) -> Int? {
    guard let raw = value else { return 0 }
    guard let map = raw as? [String: Any], map.count <= 8 else { return nil }
    var total = 0
    for (key, value) in map {
      guard allowedKeys.contains(key), let count = safeUsageCount(value) else { return nil }
      let (next, overflow) = total.addingReportingOverflow(count)
      guard !overflow else { return nil }
      total = next
    }
    return total
  }

  nonisolated static func safeUsageBoolean(_ value: Any?) -> Bool? {
    guard let number = value as? NSNumber, CFGetTypeID(number) == CFBooleanGetTypeID() else { return nil }
    return number.boolValue
  }

  private static func safeSessionInteger(_ value: Any?) -> Int? {
    guard let number = value as? NSNumber,
          CFGetTypeID(number) != CFBooleanGetTypeID() else { return nil }
    let double = number.doubleValue
    let maxSafe = 9_007_199_254_740_991.0
    guard double.isFinite, double.rounded() == double, abs(double) <= maxSafe else { return nil }
    return number.intValue
  }

  static func sanitizedUsageResponse(_ response: Any, expectedPeriod: String? = nil) -> Any {
    guard let root = response as? [String: Any],
          let period = root["period"] as? String,
          usagePeriods.contains(period), expectedPeriod == nil || expectedPeriod == period else {
      return ["invalid": true]
    }
    let required = ["calls", "errors", "input", "output", "cache_read", "cache_write"]
    var counts: [String: Int] = [:]
    for key in required {
      guard let count = safeUsageCount(root[key]) else { return ["invalid": true] }
      counts[key] = count
    }
    guard counts["errors", default: 0] <= counts["calls", default: 0] else { return ["invalid": true] }
    let optional = ["cache_unknown", "cache_unknown_calls", "cache_write_1h", "reasoning", "retried", "canceled", "loops"]
    for key in optional {
      if let raw = root[key] {
        guard let count = safeUsageCount(raw) else { return ["invalid": true] }
        counts[key] = count
      }
    }
    let retried = counts["retried"] ?? 0
    let canceled = counts["canceled"] ?? 0
    let loops = counts["loops"] ?? 0
    let cacheWrite1h = counts["cache_write_1h"] ?? 0
    let cacheUnknown = counts["cache_unknown"] ?? 0
    let cacheUnknownCalls = counts["cache_unknown_calls"] ?? 0
    let cacheRead = counts["cache_read", default: 0]
    guard let promptIncludingUnknown = NativeUsageTrend.safeTotal([
            counts["input", default: 0], cacheRead, counts["cache_write", default: 0]
          ]),
          cacheUnknown <= promptIncludingUnknown else { return ["invalid": true] }
    // Match usage.Totals.HitRate: exclude unknown prompt tokens, not calls.
    let cachePrompt = promptIncludingUnknown - cacheUnknown
    guard cacheRead <= cachePrompt,
          cacheUnknownCalls <= counts["calls", default: 0],
          cacheWrite1h <= counts["cache_write", default: 0],
          let outcomes = NativeUsageTrend.safeTotal([counts["errors"] ?? 0, retried, canceled]),
          outcomes <= counts["calls", default: 0], loops <= counts["errors", default: 0] else {
      return ["invalid": true]
    }
    var safe: [String: Any] = ["period": period]
    for (key, count) in counts { safe[key] = count }
    safe["cache_unknown"] = cacheUnknown
    safe["cache_unknown_calls"] = cacheUnknownCalls
    safe["cache_prompt"] = cachePrompt
    safe["cache_write_1h"] = cacheWrite1h
    safe["reasoning"] = counts["reasoning"] ?? 0
    safe["retried"] = retried
    safe["canceled"] = canceled
    safe["loops"] = loops
    return safe
  }

  var usageSummary: NativeUsageAdminSummary? {
    guard page == .usage else { return nil }
    return Self.usageSummary(fromProjection: value)
  }

  static func usageSummary(fromProjection projection: Any) -> NativeUsageAdminSummary? {
    guard let root = projection as? [String: Any], (root["invalid"] as? Bool) != true,
          let period = root["period"] as? String,
          let calls = Self.safeUsageCount(root["calls"]),
          let errors = Self.safeUsageCount(root["errors"]),
          let input = Self.safeUsageCount(root["input"]),
          let output = Self.safeUsageCount(root["output"]),
          let cacheRead = Self.safeUsageCount(root["cache_read"]),
          let cacheWrite = Self.safeUsageCount(root["cache_write"]),
          let cachePrompt = Self.safeUsageCount(root["cache_prompt"]) else { return nil }
    return NativeUsageAdminSummary(period: period, calls: calls, errors: errors,
      retried: Self.safeUsageCount(root["retried"]) ?? 0,
      canceled: Self.safeUsageCount(root["canceled"]) ?? 0,
      loops: Self.safeUsageCount(root["loops"]) ?? 0,
      cacheUnknownCalls: Self.safeUsageCount(root["cache_unknown_calls"]) ?? 0,
      input: input, output: output, cacheRead: cacheRead, cacheWrite: cacheWrite,
      cacheWrite1h: Self.safeUsageCount(root["cache_write_1h"]) ?? 0,
      cacheUnknown: Self.safeUsageCount(root["cache_unknown"]) ?? 0,
      cachePrompt: cachePrompt,
      reasoning: Self.safeUsageCount(root["reasoning"]) ?? 0)
  }

  var usageTrend: NativeUsageTrend? {
    guard page == .usage else { return nil }
    return usageTrendSnapshot
  }

  static func usageTrend(from response: Any, expectedPeriod: String? = nil) -> NativeUsageTrend? {
    guard let root = response as? [String: Any] else { return nil }
    return NativeUsageTrend(object: root, expectedPeriod: expectedPeriod)
  }

  static func sanitizedUsageTrendResponse(_ response: Any, expectedPeriod: String? = nil) -> Any {
    guard let trend = usageTrend(from: response, expectedPeriod: expectedPeriod) else { return ["invalid": true] }
    return [
      "period": trend.period,
      "bucket": trend.bucket,
      "series": trend.points.map { [
        "label": $0.label, "calls": $0.calls, "errors": $0.errors,
        "input": $0.input, "output": $0.output,
        "cache_read": $0.cacheRead, "cache_write": $0.cacheWrite,
        "cache_write_1h": $0.cacheWrite1h
      ] as [String: Any] }
    ]
  }

  static func sanitizedGatewayResponse(_ response: Any) -> Any {
    guard let root = response as? [String: Any],
          let rows = root["keys"] as? [[String: Any]], rows.count <= 4096 else { return ["keys": []] }
    func safeStrings(_ field: String, in row: [String: Any]) -> [String]? {
      guard let raw = row[field] else { return [] }
      guard let values = raw as? [Any], values.count <= 512,
            values.allSatisfy({
              guard let value = $0 as? String else { return false }
              return !value.isEmpty && value.count <= 256 && value.rangeOfCharacter(from: .controlCharacters) == nil
            }) else { return nil }
      return values.compactMap { $0 as? String }
    }
    func safeFlag(_ field: String, in row: [String: Any]) -> Bool? {
      guard let raw = row[field] else { return false }
      return safeUsageBoolean(raw)
    }
    func safeConfiguredPositiveInt(_ field: String, in row: [String: Any]) -> Bool? {
      guard let raw = row[field], !(raw is NSNull) else { return false }
      guard let value = safeUsageCount(raw) else { return nil }
      return value > 0
    }
    func safeConfiguredText(_ field: String, in row: [String: Any]) -> Bool? {
      guard let raw = row[field], !(raw is NSNull) else { return false }
      guard let value = raw as? String, value.count <= 64,
            value.rangeOfCharacter(from: .controlCharacters) == nil else { return nil }
      return !value.isEmpty
    }
    var usageHidden = false
    var usageHiddenInvalid = false
    if let rawUsageHidden = root["usageHidden"] {
      if let value = safeUsageBoolean(rawUsageHidden) {
        usageHidden = value
      } else {
        usageHiddenInvalid = true
      }
    }
    var accountGroupCount = 0
    var accountGroupMemberCount = 0
    var accountGroupsInvalid = false
    if let rawGroups = root["accountGroups"] {
      if let groups = rawGroups as? [[String: Any]], groups.count <= 200 {
        for group in groups {
          guard let id = group["id"] as? String, !id.isEmpty, id.count <= 128,
                id.rangeOfCharacter(from: .controlCharacters) == nil,
                let name = group["name"] as? String, !name.isEmpty, name.count <= 128,
                name.rangeOfCharacter(from: .controlCharacters) == nil,
                let accounts = group["accounts"] as? [Any], accounts.count <= 500,
                accounts.allSatisfy({
                  guard let account = $0 as? String else { return false }
                  return !account.isEmpty && account.count <= 300 && account.rangeOfCharacter(from: .controlCharacters) == nil
                }) else {
            accountGroupsInvalid = true
            continue
          }
          accountGroupCount += 1
          accountGroupMemberCount += accounts.count
        }
        accountGroupsInvalid = accountGroupsInvalid || accountGroupCount < groups.count
      } else {
        accountGroupsInvalid = true
      }
    }
    var seen = Set<String>()
    let keys = rows.compactMap { row -> [String: Any]? in
      guard let id = row["id"] as? String, !id.isEmpty, id.count <= 128,
            id.rangeOfCharacter(from: .controlCharacters) == nil,
            let name = row["name"] as? String, name.count <= 128,
            name.rangeOfCharacter(from: .controlCharacters) == nil else { return nil }
      guard let models = safeStrings("models", in: row),
            let accounts = safeStrings("accounts", in: row),
            let mcp = safeStrings("mcp", in: row),
            !(models.contains("-") && models.count > 1),
            !(mcp.contains("-") && mcp.count > 1) else { return nil }
      let rawAliases = row["aliases"]
      let aliasCount: Int
      if rawAliases == nil || rawAliases is NSNull {
        aliasCount = 0
      } else if let aliases = rawAliases as? [String: String], aliases.count <= 512,
                aliases.allSatisfy({ !$0.key.isEmpty && $0.key.count <= 128 && $0.value.count <= 256 }) {
        aliasCount = aliases.count
      } else { return nil }
      let rawMore = row["moreLimits"]
      let moreCount: Int
      if rawMore == nil || rawMore is NSNull {
        moreCount = 0
      } else if let limits = rawMore as? [[String: Any]], limits.count <= 64 {
        moreCount = limits.count
      } else { return nil }
      if let rawLimit = row["limit"], !(rawLimit is NSNull), !(rawLimit is [String: Any]) { return nil }
      let rawModelCount = models.filter { $0 != "-" }.count
      let modelScope: String
      if models == ["-"] {
        modelScope = "none"
      } else if rawModelCount > 0 && !accounts.isEmpty {
        modelScope = "models+accounts"
      } else if rawModelCount > 0 {
        modelScope = "limited"
      } else if !accounts.isEmpty {
        modelScope = "accounts"
      } else {
        modelScope = "all"
      }
      let mcpScope = mcp == ["-"] ? "none" : (mcp.isEmpty ? "all" : "limited")
      func permissionLevel(_ field: String) -> String? {
        guard let raw = row[field], !(raw is NSNull) else { return "" }
        guard let level = raw as? String, ["local", "any"].contains(level),
              level.rangeOfCharacter(from: .controlCharacters) == nil else { return nil }
        return level
      }
      guard let adminText = permissionLevel("admin"), let libraryText = permissionLevel("library"),
            let concurrencyLimited = safeConfiguredPositiveInt("maxConcurrency", in: row),
            let sessionsLimited = safeConfiguredPositiveInt("maxSessions", in: row),
            let noQueue = safeFlag("noQueue", in: row),
            let serviceTierConfigured = safeConfiguredText("serviceTier", in: row),
            let redactConfigured = safeConfiguredText("redact", in: row),
            let routingConfigured = safeConfiguredText("routing", in: row),
            let off = safeFlag("off", in: row), let lan = safeFlag("lan", in: row),
            let readOnly = safeFlag("readOnly", in: row), let browser = safeFlag("browser", in: row),
            let quotas = safeFlag("quotas", in: row), let memory = safeFlag("memory", in: row),
            let issues = safeFlag("issues", in: row), let kinds = safeFlag("kinds", in: row),
            seen.insert(id).inserted else { return nil }
      let hasLimit = !(row["limit"] == nil || row["limit"] is NSNull)
      let explicitLimits = moreCount + (hasLimit ? 1 : 0)
      var safe: [String: Any] = [
        "id": id, "name": name, "off": off, "lan": lan,
        "readOnly": readOnly, "browser": browser,
        "masked": (row["masked"] as? String).flatMap { $0.count <= 128 ? $0 : nil } ?? "",
        "modelScope": modelScope, "modelScopeCount": rawModelCount,
        "accountScopeCount": accounts.count, "mcpScope": mcpScope, "mcpScopeCount": mcp.filter { $0 != "-" }.count,
        "aliasCount": aliasCount, "limitCount": explicitLimits,
        "quotas": quotas, "admin": !adminText.isEmpty, "memory": memory, "library": !libraryText.isEmpty,
        "issues": issues, "kinds": kinds,
        "concurrencyLimited": concurrencyLimited, "sessionsLimited": sessionsLimited,
        "noQueue": noQueue, "serviceTierConfigured": serviceTierConfigured,
        "redactConfigured": redactConfigured, "routingConfigured": routingConfigured
      ]
      if let expires = row["expires"] as? String, expires.count <= 64,
         expires.rangeOfCharacter(from: .controlCharacters) == nil { safe["expires"] = expires }
      return safe
    }
    return ["keys": keys,
            "usageHidden": usageHidden,
            "usageHiddenInvalid": usageHiddenInvalid,
            "accountGroupCount": accountGroupCount,
            "accountGroupMemberCount": accountGroupMemberCount,
            "accountGroupsInvalid": accountGroupsInvalid]
  }

  static func safeGroupDisplayName(_ raw: String?) -> String? {
    guard let raw else { return nil }
    let name = raw.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !name.isEmpty, name.utf8.count <= 128,
          name.rangeOfCharacter(from: .controlCharacters) == nil else { return nil }
    return name
  }

  static func sanitizedGroupsResponse(_ response: Any) -> Any {
    guard let root = response as? [String: Any], let rawGroups = root["groups"] as? [[String: Any]] else {
      return ["invalid": true]
    }
    let candidates = Array(rawGroups.prefix(256))
    var incomplete = rawGroups.count > candidates.count
    let routingModes: Set<String> = ["", "manual", "order", "rotate", "usage", "pace", "weight", "free", "fast", "cheap", "drain", "pace-drain", "expiring"]
    let affinityModes: Set<String> = ["", "session", "turn", "off", "strict"]
    func safeMode(_ raw: Any?, allowed: Set<String>, fallback: String) -> String? {
      guard let raw else { return fallback }
      guard let value = raw as? String, value.utf8.count <= 64,
            value.rangeOfCharacter(from: .controlCharacters) == nil else { return nil }
      if allowed.contains(value) { return value.isEmpty ? fallback : value }
      // Plugin and future modes are represented only as an opaque bucket.
      return "custom"
    }
    func safeStringArrayCount(_ raw: Any?) -> Int? {
      guard let raw else { return 0 }
      guard let values = raw as? [Any], values.count <= 512 else { return nil }
      guard values.allSatisfy({
        guard let value = $0 as? String else { return false }
        return value.utf8.count <= 512 && value.rangeOfCharacter(from: .controlCharacters) == nil
      }) else { return nil }
      return values.count
    }
    // Match the pinned upstream CondOps. Validate shape without evaluating conditions.
    let textOps: Set<String> = ["contains", "excludes", "starts", "matches"]
    let conditionKinds: [String: (bucket: String, ops: Set<String>)] = [
      "tokens": ("tokens", ["gte", "gt", "lt", "lte"]),
      "effort": ("effort", ["is", "not", "gte", "lte"]),
      "agent": ("agentCondition", ["is", "not"]),
      "subagent": ("subagent", ["is", "not"]),
      "message": ("text", textOps), "system": ("text", textOps), "last": ("text", textOps)
    ]
    func ruleCategoryCounts(_ raw: Any?) -> (total: Int, categories: [String: Int])? {
      guard let raw else { return (0, [:]) }
      guard let rules = raw as? [[String: Any]], rules.count <= 512 else { return nil }
      var counts: [String: Int] = [:]
      for rule in rules {
        if let rawIntent = rule["intent"] {
          guard let intent = rawIntent as? String, intent.utf8.count <= 512,
                intent.rangeOfCharacter(from: .controlCharacters) == nil else { return nil }
          if !intent.isEmpty { counts["intent", default: 0] += 1 }
        }
        if let rawPause = rule["pause"] {
          guard let pause = safeUsageBoolean(rawPause) else { return nil }
          if pause { counts["pause", default: 0] += 1 }
        }
        if let rawImages = rule["images"] {
          guard let images = safeUsageBoolean(rawImages) else { return nil }
          if images { counts["image", default: 0] += 1 }
        }
        guard let agents = safeStringArrayCount(rule["agents"]),
              let folders = safeStringArrayCount(rule["folders"]),
              let exceptFolders = safeStringArrayCount(rule["exceptFolders"]) else { return nil }
        if agents > 0 { counts["agent", default: 0] += 1 }
        if folders > 0 || exceptFolders > 0 { counts["folder", default: 0] += 1 }
        if let rawWhere = rule["where"] {
          guard let conditions = rawWhere as? [[String: Any]], conditions.count <= 512 else { return nil }
          if !conditions.isEmpty { counts["condition", default: 0] += 1 }
          for condition in conditions {
            guard let field = condition["field"] as? String, field.utf8.count <= 32,
                  let kind = conditionKinds[field],
                  let op = condition["op"] as? String, op.utf8.count <= 16,
                  kind.ops.contains(op) else { return nil }
            if field == "subagent" {
              if let rawValue = condition["value"], (rawValue as? String) != "" { return nil }
            } else {
              guard let value = condition["value"] as? String, !value.isEmpty else { return nil }
              if kind.bucket == "text" {
                // Upstream limits text by Unicode scalars (Go runes), not UTF-8 bytes.
                guard value.utf8.count <= 2_000, value.unicodeScalars.count <= 500 else { return nil }
              } else if value.utf8.count > 512 {
                return nil
              }
            }
            counts[kind.bucket, default: 0] += 1
          }
        }
        if let rawTime = rule["time"], !(rawTime is NSNull) {
          guard let time = rawTime as? [String: Any],
                let from = time["from"] as? String, from.utf8.count <= 16,
                let to = time["to"] as? String, to.utf8.count <= 16 else { return nil }
          if let days = time["days"] {
            guard let dayCount = safeStringArrayCount(days), dayCount <= 7 else { return nil }
          }
          counts["time", default: 0] += 1
        }
      }
      return (rules.count, counts)
    }
    let groups = candidates.enumerated().compactMap { index, row -> [String: Any]? in
      guard let ready = safeUsageBoolean(row["ready"]),
            let memberCount = safeStringArrayCount(row["members"]),
            let patternCount = safeStringArrayCount(row["match"]),
            let offMemberCount = safeStringArrayCount(row["off"]),
            let holdsCount = safeStringArrayCount(row["holds"]),
            let ruleSummary = ruleCategoryCounts(row["rules"]),
            let routingMode = safeMode(row["routing"], allowed: routingModes, fallback: "smart"),
            let affinityMode = safeMode(row["affinity"], allowed: affinityModes, fallback: "auto") else {
        return nil
      }
      let ruleCategories = ruleSummary.categories
      func optionalFlag(_ key: String) -> Bool? {
        guard let raw = row[key] else { return false }
        return safeUsageBoolean(raw)
      }
      guard let isAuto = optionalFlag("auto"),
            let isHidden = optionalFlag("hidden") else { return nil }
      if let raw = row["classifier"] {
        guard let classifier = raw as? String, classifier.utf8.count <= 512,
              classifier.rangeOfCharacter(from: .controlCharacters) == nil else { return nil }
      }
      let name = safeGroupDisplayName(row["name"] as? String) ?? "路由组 \(index + 1)"
      return [
        "id": "group-\(index)",
        "name": name,
        "ready": ready,
        "memberCount": memberCount,
        "routingMode": routingMode,
        "affinityMode": affinityMode,
        "ruleCount": ruleSummary.total,
        "intentRuleCount": ruleCategories["intent"] ?? 0,
        "pauseRuleCount": ruleCategories["pause"] ?? 0,
        "agentRuleCount": ruleCategories["agent"] ?? 0,
        "folderRuleCount": ruleCategories["folder"] ?? 0,
        "timeRuleCount": ruleCategories["time"] ?? 0,
        "conditionRuleCount": ruleCategories["condition"] ?? 0,
        "imageRuleCount": ruleCategories["image"] ?? 0,
        "tokenConditionCount": ruleCategories["tokens"] ?? 0,
        "effortConditionCount": ruleCategories["effort"] ?? 0,
        "agentConditionCount": ruleCategories["agentCondition"] ?? 0,
        "subagentConditionCount": ruleCategories["subagent"] ?? 0,
        "textConditionCount": ruleCategories["text"] ?? 0,
        "patternCount": patternCount,
        "offMemberCount": offMemberCount,
        "holdsCount": holdsCount,
        "classifierConfigured": ((row["classifier"] as? String)?.isEmpty == false),
        "isAuto": isAuto,
        "isHidden": isHidden
      ]
    }
    incomplete = incomplete || groups.count < candidates.count
    return ["groups": groups, "groupsIncomplete": incomplete]
  }

  var groupSummaries: [NativeGroupSummary] {
    guard page == .groups,
          let root = value as? [String: Any],
          let rows = root["groups"] as? [[String: Any]] else { return [] }
    return rows.compactMap { row in
      guard let id = row["id"] as? String, id.hasPrefix("group-"),
            let sourceIndex = Int(id.dropFirst("group-".count)), sourceIndex >= 0,
            let name = row["name"] as? String,
            let ready = row["ready"] as? Bool,
            let memberCount = Self.safeUsageCount(row["memberCount"]),
            let ruleCount = Self.safeUsageCount(row["ruleCount"]),
            let patternCount = Self.safeUsageCount(row["patternCount"]),
            let offMemberCount = Self.safeUsageCount(row["offMemberCount"]),
            let holdsCount = Self.safeUsageCount(row["holdsCount"]),
            let intentRuleCount = Self.safeUsageCount(row["intentRuleCount"]),
            let pauseRuleCount = Self.safeUsageCount(row["pauseRuleCount"]),
            let agentRuleCount = Self.safeUsageCount(row["agentRuleCount"]),
            let folderRuleCount = Self.safeUsageCount(row["folderRuleCount"]),
            let timeRuleCount = Self.safeUsageCount(row["timeRuleCount"]),
            let conditionRuleCount = Self.safeUsageCount(row["conditionRuleCount"]),
            let imageRuleCount = Self.safeUsageCount(row["imageRuleCount"]),
            let tokenConditionCount = Self.safeUsageCount(row["tokenConditionCount"]),
            let effortConditionCount = Self.safeUsageCount(row["effortConditionCount"]),
            let agentConditionCount = Self.safeUsageCount(row["agentConditionCount"]),
            let subagentConditionCount = Self.safeUsageCount(row["subagentConditionCount"]),
            let textConditionCount = Self.safeUsageCount(row["textConditionCount"]),
            let routingMode = row["routingMode"] as? String,
            let affinityMode = row["affinityMode"] as? String,
            let classifierConfigured = row["classifierConfigured"] as? Bool,
            let isAuto = row["isAuto"] as? Bool,
            let isHidden = row["isHidden"] as? Bool else { return nil }
      return NativeGroupSummary(id: id, sourceIndex: sourceIndex, name: name, ready: ready, memberCount: memberCount,
        routingMode: routingMode, affinityMode: affinityMode, ruleCount: ruleCount,
        patternCount: patternCount, offMemberCount: offMemberCount, holdsCount: holdsCount,
        intentRuleCount: intentRuleCount, pauseRuleCount: pauseRuleCount,
        agentRuleCount: agentRuleCount, folderRuleCount: folderRuleCount,
        timeRuleCount: timeRuleCount, conditionRuleCount: conditionRuleCount,
        imageRuleCount: imageRuleCount, tokenConditionCount: tokenConditionCount, effortConditionCount: effortConditionCount,
        agentConditionCount: agentConditionCount, subagentConditionCount: subagentConditionCount,
        textConditionCount: textConditionCount,
        classifierConfigured: classifierConfigured, isAuto: isAuto, isHidden: isHidden)
    }
  }

  func previewGroupPatterns(_ group: NativeGroupSummary) async {
    guard page == .groups, !isLoading, group.patternCount > 0,
          groupPatternPreviews[group.id] != .loading,
          let document = api.activeDocumentID,
          let currentGroup = groupSummaries.first(where: { $0.id == group.id }),
          currentGroup.sourceIndex == group.sourceIndex, currentGroup.patternCount == group.patternCount else { return }
    let generation = loadGeneration
    groupPatternPreviews[group.id] = .loading
    let current = { [weak self] in
      guard let self else { return false }
      return !Task.isCancelled && self.page == .groups && !self.isLoading && self.loadGeneration == generation &&
        self.api.activeDocumentID == document &&
        self.groupSummaries.contains(where: {
          $0.id == group.id && $0.sourceIndex == group.sourceIndex && $0.patternCount == group.patternCount
        })
    }
    do {
      let rules = try await api.groupPatterns(at: group.sourceIndex)
      guard current() else {
        if loadGeneration == generation, groupPatternPreviews[group.id] == .loading { groupPatternPreviews[group.id] = .stale }
        return
      }
      guard rules.count == group.patternCount else {
        groupPatternPreviews[group.id] = .unavailable
        return
      }
      let outcome = await NativeGroupPatternPreview.check(expectedRuleCount: rules.count, current: current) {
        try await self.api.json("/api/groups/patterns", method: "POST", body: ["patterns": rules])
      }
      guard current() else {
        if loadGeneration == generation, groupPatternPreviews[group.id] == .loading { groupPatternPreviews[group.id] = .stale }
        return
      }
      switch outcome {
      case .checked(let counts): groupPatternPreviews[group.id] = .ready(counts)
      case .refused(let message): groupPatternPreviews[group.id] = .refused(message)
      case .unavailable: groupPatternPreviews[group.id] = .unavailable
      case .stale: groupPatternPreviews[group.id] = .stale
      }
    } catch {
      guard loadGeneration == generation, groupPatternPreviews[group.id] == .loading else { return }
      groupPatternPreviews[group.id] = current() ? .unavailable : .stale
    }
  }

  var providerPoolSummary: NativeProviderPoolSummary? {
    guard page == .providers else { return nil }
    return NativeProviderPoolSummary(object: value as? [String: Any] ?? [:])
  }

  var groupSummaryInvalid: Bool {
    page == .groups && (value as? [String: Any])?["invalid"] as? Bool == true
  }

  var groupSummaryIncomplete: Bool {
    page == .groups && (value as? [String: Any])?["groupsIncomplete"] as? Bool == true
  }

  static func sanitizedMaskingResponse(_ response: Any) -> Any {
    guard let root = response as? [String: Any],
          let requests = safeUsageCount(root["requests"]),
          let values = safeUsageCount(root["n"]),
          let distinct = safeUsageCount(root["distinct"]),
          let putBack = safeUsageCount(root["putBack"]),
          let notPutBack = safeUsageCount(root["notPutBack"]) else { return ["invalid": true] }
    var optional: [String: Int] = [:]
    for key in ["warned", "unread", "blocked"] {
      if let raw = root[key] {
        guard let count = safeUsageCount(raw) else { return ["invalid": true] }
        optional[key] = count
      }
    }
    return [
      "requests": requests,
      "n": values,
      "distinct": distinct,
      "warned": optional["warned"] ?? 0,
      "unread": optional["unread"] ?? 0,
      "blocked": optional["blocked"] ?? 0,
      "putBack": putBack,
      "notPutBack": notPutBack
    ]
  }

  func selectMaskingPeriod(_ period: NativeMaskingPeriod) async {
    guard page == .masking, !isLoading, period != maskingPeriod else { return }
    maskingPeriod = period
    await load()
  }

  nonisolated static func safeLibrarySkillName(_ raw: String?) -> String? {
    guard let raw else { return nil }
    let name = raw.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !name.isEmpty, name.utf8.count <= 128,
          name != ".", name != "..",
          !name.contains("/"), !name.contains("\\"),
          name.rangeOfCharacter(from: .controlCharacters) == nil else { return nil }
    return name
  }

  static func safeLibraryServerName(_ raw: String?) -> String? {
    guard let raw else { return nil }
    let bytes = Array(raw.utf8)
    guard !bytes.isEmpty, bytes.count <= 64 else { return nil }
    func letterOrDigit(_ byte: UInt8) -> Bool {
      (65...90).contains(byte) || (97...122).contains(byte) || (48...57).contains(byte)
    }
    guard let first = bytes.first, letterOrDigit(first) else { return nil }
    guard bytes.dropFirst().allSatisfy({ letterOrDigit($0) || $0 == 45 || $0 == 95 }) else { return nil }
    return raw
  }

  static func sanitizedLibraryServersResponse(_ response: Any) -> Any {
    guard let root = response as? [String: Any],
          let rawServers = root["servers"] as? [[String: Any]], rawServers.count <= 512 else {
      return ["servers": [], "invalid": true]
    }
    var seen = Set<String>()
    let servers = rawServers.compactMap { row -> [String: Any]? in
      guard let name = safeLibraryServerName(row["name"] as? String),
            let transport = row["transport"] as? String,
            ["stdio", "http", "sse"].contains(transport) else { return nil }
      let rawAgents = row["agents"]
      let agents: [Any]
      if rawAgents == nil || rawAgents is NSNull {
        agents = []
      } else if let items = rawAgents as? [Any], items.count <= 2048 {
        agents = items
      } else {
        return nil
      }
      func flag(_ key: String) -> Bool? {
        guard let value = row[key] else { return false }
        return safeUsageBoolean(value)
      }
      guard let local = flag("local"), let hidden = flag("hidden"), seen.insert(name).inserted else { return nil }
      return ["name": name, "transport": transport, "agentCount": agents.count, "local": local, "hidden": hidden]
    }
    return ["servers": servers, "invalid": servers.count < rawServers.count]
  }

  static func sanitizedLibraryFoundServersResponse(_ response: Any) -> Any {
    guard let root = response as? [String: Any],
          let rawServers = root["foundServers"] as? [[String: Any]], rawServers.count <= 512 else {
      return ["foundServers": [], "invalid": true]
    }
    var seen = Set<String>()
    let servers = rawServers.compactMap { row -> [String: Any]? in
      guard let server = row["server"] as? [String: Any],
            let name = safeLibraryServerName(server["name"] as? String),
            let transport = server["transport"] as? String,
            ["stdio", "http", "sse"].contains(transport) else { return nil }
      let rawAgents = server["agents"]
      let agents: [Any]
      if rawAgents == nil || rawAgents is NSNull {
        agents = []
      } else if let items = rawAgents as? [Any], items.count <= 2048 {
        agents = items
      } else {
        return nil
      }
      let own: Bool
      if let rawOwn = row["own"] {
        guard let validOwn = safeUsageBoolean(rawOwn) else { return nil }
        own = validOwn
      } else {
        own = false
      }
      guard seen.insert(name).inserted else { return nil }
      return ["name": name, "transport": transport, "agentCount": agents.count, "appOwned": own]
    }
    return ["foundServers": servers, "invalid": servers.count < rawServers.count]
  }

  static func sanitizedLibrarySkillGroupsResponse(_ response: Any) -> Any {
    guard let root = response as? [String: Any],
          let groups = root["skillGroups"] as? [[String: Any]], groups.count <= 128 else {
      return ["groupCount": 0, "membershipCount": 0, "invalid": true]
    }
    var membershipCount = 0
    var groupCount = 0
    var invalid = false
    for group in groups {
      guard let name = group["name"] as? String, !name.isEmpty, name.count <= 128,
            name.rangeOfCharacter(from: .controlCharacters) == nil,
            let skills = group["skills"] as? [Any], skills.count <= 512,
            skills.allSatisfy({
              guard let skill = $0 as? String else { return false }
              return !skill.isEmpty && skill.count <= 128 && skill.rangeOfCharacter(from: .controlCharacters) == nil
            }), membershipCount <= 8192 - skills.count else {
        invalid = true
        continue
      }
      membershipCount += skills.count
      groupCount += 1
    }
    return ["groupCount": groupCount, "membershipCount": membershipCount,
            "invalid": invalid || groupCount < groups.count]
  }

  static func sanitizedLibraryAgentsResponse(_ response: Any) -> Any {
    guard let root = response as? [String: Any],
          let rows = root["agents"] as? [[String: Any]], rows.count <= 512 else {
      return ["agentCount": 0, "instructionsCount": 0, "mcpCount": 0,
              "skillsCount": 0, "projectSkillsCount": 0, "noRemoteCount": 0,
              "noSSECount": 0, "toolsOffCount": 0, "sameSkillsCount": 0,
              "sameMCPCount": 0, "invalid": true]
    }
    var counts = [String: Int]()
    var valid = 0
    var invalid = false
    for row in rows {
      guard let id = safeRemoteText(row["id"], maximumLength: 128), !id.isEmpty,
            safeRemoteText(row["name"], maximumLength: 128) != nil else {
        invalid = true
        continue
      }
      var booleans: [String: Bool] = [:]
      var rowInvalid = false
      for key in ["noRemote", "noSSE", "toolsOff"] {
        if row[key] == nil || row[key] is NSNull {
          booleans[key] = false
        } else if let value = safeUsageBoolean(row[key]) {
          booleans[key] = value
        } else {
          rowInvalid = true
        }
      }
      func configuredPath(_ key: String) -> Bool? {
        guard let value = row[key], !(value is NSNull) else { return false }
        guard let text = value as? String, text.utf8.count <= 2048,
              text.rangeOfCharacter(from: .controlCharacters) == nil else { return nil }
        return !text.isEmpty
      }
      guard !rowInvalid,
            let instructions = configuredPath("instructions"),
            let mcp = configuredPath("mcp"), let skills = configuredPath("skills"),
            let projectSkills = configuredPath("projectSkills") else {
        invalid = true
        continue
      }
      func countNames(_ key: String) -> Int? {
        guard let raw = row[key], !(raw is NSNull) else { return 0 }
        guard let names = raw as? [Any], names.count <= 512,
              names.allSatisfy({
                guard let name = $0 as? String else { return false }
                return !name.isEmpty && name.count <= 128 && name.rangeOfCharacter(from: .controlCharacters) == nil
              }) else { return nil }
        return names.count
      }
      guard let sameSkills = countNames("sameSkills"),
            let sameMCP = countNames("sameMCP"), valid < 512 else {
        invalid = true
        continue
      }
      valid += 1
      counts["instructions", default: 0] += instructions ? 1 : 0
      counts["mcp", default: 0] += mcp ? 1 : 0
      counts["skills", default: 0] += skills ? 1 : 0
      counts["projectSkills", default: 0] += projectSkills ? 1 : 0
      counts["noRemote", default: 0] += booleans["noRemote"] == true ? 1 : 0
      counts["noSSE", default: 0] += booleans["noSSE"] == true ? 1 : 0
      counts["toolsOff", default: 0] += booleans["toolsOff"] == true ? 1 : 0
      counts["sameSkills", default: 0] += sameSkills
      counts["sameMCP", default: 0] += sameMCP
    }
    return ["agentCount": valid, "instructionsCount": counts["instructions", default: 0],
            "mcpCount": counts["mcp", default: 0], "skillsCount": counts["skills", default: 0],
            "projectSkillsCount": counts["projectSkills", default: 0],
            "noRemoteCount": counts["noRemote", default: 0], "noSSECount": counts["noSSE", default: 0],
            "toolsOffCount": counts["toolsOff", default: 0],
            "sameSkillsCount": counts["sameSkills", default: 0], "sameMCPCount": counts["sameMCP", default: 0],
            "invalid": invalid || valid < rows.count]
  }

  static func memoryStats(from response: Any, expectedDays: Int? = nil) -> NativeMemoryStats? {
    guard let root = response as? [String: Any] else { return nil }
    return NativeMemoryStats(object: root, expectedDays: expectedDays)
  }

  static func sanitizedLibraryMemoryStatsResponse(_ response: Any, expectedDays: Int? = nil) -> Any {
    guard let stats = memoryStats(from: response, expectedDays: expectedDays) else { return ["invalid": true] }
    return [
      "daysCount": stats.daysCount,
      "createdTotal": stats.createdTotal,
      "updatedTotal": stats.updatedTotal,
      "cleanedTotal": stats.cleanedTotal,
      "searchTotal": stats.searchTotal,
      "foundTotal": stats.foundTotal,
      "recalledTotal": stats.recalledTotal,
      "active": stats.active, "candidates": stats.candidates, "used": stats.used
    ]
  }

  static func sanitizedLibraryMemoryResponse(_ response: Any) -> Any {
    guard let root = response as? [String: Any],
          let memories = root["memories"] as? [[String: Any]], memories.count <= 4096,
          let projects = root["projects"] as? [String: Any], projects.count <= 256,
          projects.values.allSatisfy({ $0 is [String: Any] }),
          let suggestions = root["suggestions"] as? [Any], suggestions.count <= 512,
          suggestions.allSatisfy({ $0 is [String: Any] }),
          let digest = safeUsageBoolean(root["digest"]),
          let agents = root["agents"] as? [Any], agents.count <= 512,
          agents.allSatisfy({ ($0 as? String).map { !$0.isEmpty && $0.count <= 128 && $0.rangeOfCharacter(from: .controlCharacters) == nil } == true }) else {
      return ["memoryCount": 0, "activeCount": 0, "candidateCount": 0,
              "archivedCount": 0, "supersededCount": 0, "projectCount": 0,
              "suggestionCount": 0, "digestEnabled": false, "digestAgentCount": 0,
              "invalid": true]
    }
    let kinds: Set<String> = ["profile", "preference", "rule", "fact", "reference", "procedure", "episode"]
    let statuses: Set<String> = ["active", "candidate", "archived", "superseded"]
    var invalid = false
    var active = 0
    var candidate = 0
    var archived = 0
    var superseded = 0
    for row in memories {
      guard let kind = row["kind"] as? String, kinds.contains(kind),
            let status = row["status"] as? String, statuses.contains(status),
            row["text"] is String,
            let pinned = row["pinned"] == nil ? false : safeUsageBoolean(row["pinned"]) else {
        invalid = true
        continue
      }
      _ = pinned
      switch status {
      case "active": active += 1
      case "candidate": candidate += 1
      case "archived": archived += 1
      case "superseded": superseded += 1
      default: break
      }
    }
    return ["memoryCount": active + candidate + archived + superseded,
            "activeCount": active, "candidateCount": candidate,
            "archivedCount": archived, "supersededCount": superseded,
            "projectCount": projects.count, "suggestionCount": suggestions.count,
            "digestEnabled": digest, "digestAgentCount": digest ? agents.count : 0,
            "invalid": invalid]
  }

  static func sanitizedLibrarySameNameSkillsResponse(_ response: Any) -> Any {
    guard let root = response as? [String: Any] else {
      return ["entryCount": 0, "skillCount": 0, "agentCount": 0,
              "sameCount": 0, "manualCount": 0, "invalid": true]
    }
    let raw = root["sameNameSkills"] as? [[String: Any]] ?? []
    guard raw.count <= 2048 else {
      return ["entryCount": 0, "skillCount": 0, "agentCount": 0,
              "sameCount": 0, "manualCount": 0, "invalid": true]
    }
    var names = Set<String>()
    var agents = Set<String>()
    var sameCount = 0
    var manualCount = 0
    var validCount = 0
    var invalid = root["sameNameSkills"] != nil && (root["sameNameSkills"] as? [[String: Any]]) == nil
    for row in raw {
      guard let name = safeLibrarySkillName(row["name"] as? String), name.utf8.count <= 128,
            let rawAgents = row["agents"] as? [Any], rawAgents.count <= 512,
            rawAgents.allSatisfy({
              guard let agent = $0 as? String else { return false }
              return !agent.isEmpty && agent.count <= 128 && agent.rangeOfCharacter(from: .controlCharacters) == nil
            }) else {
        invalid = true
        continue
      }
      func optionalFlag(_ key: String) -> Bool? {
        guard let rawValue = row[key] else { return false }
        return safeUsageBoolean(rawValue)
      }
      guard let same = optionalFlag("same"), let manual = optionalFlag("manual") else {
        invalid = true
        continue
      }
      validCount += 1
      names.insert(name)
      for agent in rawAgents.compactMap({ $0 as? String }) { agents.insert(agent) }
      if same { sameCount += 1 }
      if manual { manualCount += 1 }
    }
    return ["entryCount": validCount, "skillCount": names.count, "agentCount": agents.count,
            "sameCount": sameCount, "manualCount": manualCount,
            "invalid": invalid || validCount < raw.count]
  }

  static func sanitizedLibraryInstructionsResponse(_ response: Any) -> Any {
    guard let root = response as? [String: Any],
          let shared = root["shared"] as? String,
          let rawSets = root["sets"] as? [[String: Any]], rawSets.count <= 128,
          let rawAgents = root["agents"] as? [[String: Any]], rawAgents.count <= 512 else {
      return ["hasShared": false, "setCount": 0, "enabledSetCount": 0,
              "agentCount": 0, "enabledAgentCount": 0, "invalid": true]
    }
    var enabledSets = 0
    var validSets = 0
    var invalid = false
    for row in rawSets {
      guard row["text"] is String,
            let on = row["on"] == nil ? false : safeUsageBoolean(row["on"]),
            let agents = row["agents"] == nil ? [] as [Any] : row["agents"] as? [Any],
            agents.count <= 512,
            agents.allSatisfy({
              guard let agent = $0 as? String else { return false }
              return !agent.isEmpty && agent.count <= 128 && agent.rangeOfCharacter(from: .controlCharacters) == nil
            }) else { invalid = true; continue }
      validSets += 1
      if on { enabledSets += 1 }
    }
    var enabledAgents = 0
    var validAgents = 0
    for row in rawAgents {
      guard let agent = safeRemoteText(row["agent"], maximumLength: 128), !agent.isEmpty,
            let rawOn = row["on"], let on = safeUsageBoolean(rawOn) else { invalid = true; continue }
      validAgents += 1
      if on { enabledAgents += 1 }
    }
    return ["hasShared": !shared.isEmpty, "setCount": validSets,
            "enabledSetCount": enabledSets, "agentCount": validAgents,
            "enabledAgentCount": enabledAgents,
            "invalid": invalid || validSets < rawSets.count || validAgents < rawAgents.count]
  }

  static func sanitizedLibraryPluginsResponse(_ response: Any) -> Any {
    guard let root = response as? [String: Any],
          let rawPlugins = root["plugins"] as? [[String: Any]], rawPlugins.count <= 256 else {
      return ["plugins": [], "invalid": true]
    }
    let collectionFields = ["agents", "skills", "mcp", "hooks", "subagents", "extensions", "commands"]
    var seen = Set<String>()
    var invalid = false
    var plugins: [[String: Any]] = []
    for row in rawPlugins {
      guard let name = safeLibrarySkillName(row["name"] as? String), name.utf8.count <= 128 else {
        invalid = true
        continue
      }
      var counts: [String: Int] = [:]
      var malformed = false
      for field in collectionFields {
        guard let value = row[field] else { counts[field] = 0; continue }
        guard let values = value as? [Any], values.count <= 512 else { malformed = true; break }
        counts[field] = values.count
      }
      guard !malformed else { invalid = true; continue }
      func flag(_ key: String) -> Bool? {
        guard let value = row[key] else { return false }
        return safeUsageBoolean(value)
      }
      let rawMissing = row["missing"]
      let missing: Int
      if rawMissing == nil || rawMissing is NSNull {
        missing = 0
      } else if let items = rawMissing as? [Any], items.count <= 512 {
        missing = items.count
      } else {
        invalid = true
        continue
      }
      guard let off = flag("off"), let pending = flag("pending"), seen.insert(name).inserted else {
        invalid = true
        continue
      }
      var safe: [String: Any] = ["name": name, "off": off, "pending": pending, "missingCount": missing]
      for field in collectionFields { safe["\(field)Count"] = counts[field] ?? 0 }
      if let version = safeRemoteText(row["version"], maximumLength: 64) { safe["version"] = version }
      plugins.append(safe)
    }
    return ["plugins": plugins, "invalid": invalid || plugins.count < rawPlugins.count]
  }

  static func sanitizedLibraryProjectsResponse(_ response: Any) -> Any {
    guard let root = response as? [String: Any],
          let rawProjects = root["projects"] as? [[String: Any]], rawProjects.count <= 256 else {
      return ["projects": [], "invalid": true]
    }
    func flag(_ value: Any?) -> Bool? {
      guard let value else { return false }
      return safeUsageBoolean(value)
    }
    func resourceCount(_ raw: Any?, agentSet: inout Set<String>) -> Int? {
      guard let raw, !(raw is NSNull) else { return 0 }
      guard let map = raw as? [String: Any], map.count <= 512 else { return nil }
      for (name, value) in map {
        guard safeLibrarySkillName(name) != nil,
              let agents = value as? [Any], agents.count <= 512,
              agents.allSatisfy({
                guard let agent = $0 as? String else { return false }
                return !agent.isEmpty && agent.count <= 128 && agent.rangeOfCharacter(from: .controlCharacters) == nil
              }) else { return nil }
        for agent in agents.compactMap({ $0 as? String }) { agentSet.insert(agent) }
      }
      return map.count
    }
    func boundedArrayCount(_ raw: Any?, maximum: Int) -> Int? {
      guard let raw, !(raw is NSNull) else { return 0 }
      guard let array = raw as? [Any], array.count <= maximum else { return nil }
      guard array.allSatisfy({
        guard let text = $0 as? String else { return false }
        return text.count <= 512 && text.rangeOfCharacter(from: .controlCharacters) == nil
      }) else { return nil }
      return array.count
    }
    var invalid = false
    var projects: [[String: Any]] = []
    for (index, row) in rawProjects.enumerated() {
      var agents = Set<String>()
      guard let skills = resourceCount(row["skills"], agentSet: &agents),
            let servers = resourceCount(row["servers"], agentSet: &agents),
            let subagents = resourceCount(row["subagents"], agentSet: &agents),
            let hooks = resourceCount(row["hooks"], agentSet: &agents),
            let plugins = resourceCount(row["plugins"], agentSet: &agents),
            let trees = boundedArrayCount(row["trees"], maximum: 128),
            let copy = flag(row["copy"]), let mainOnly = flag(row["mainOnly"]),
            let missing = flag(row["missing"]) else {
        invalid = true
        continue
      }
      let hasInstructions = (row["instr"] as? String).map { !$0.isEmpty } ?? false
      projects.append([
        "id": "project-\(index + 1)", "name": "项目 \(index + 1)",
        "agentCount": agents.count, "skillCount": skills, "serverCount": servers,
        "subagentCount": subagents, "hookCount": hooks, "pluginCount": plugins,
        "treeCount": trees, "hasInstructions": hasInstructions,
        "copy": copy, "mainOnly": mainOnly, "missing": missing
      ])
    }
    return ["projects": projects, "invalid": invalid || projects.count < rawProjects.count]
  }

  static func safeLibraryCommandName(_ raw: String?) -> String? {
    guard let raw else { return nil }
    let bytes = Array(raw.utf8)
    guard !bytes.isEmpty, bytes.count <= 64 else { return nil }
    func lowerOrDigit(_ byte: UInt8) -> Bool { (97...122).contains(byte) || (48...57).contains(byte) }
    guard let first = bytes.first, lowerOrDigit(first) else { return nil }
    if bytes.count == 1 { return raw }
    guard let last = bytes.last, lowerOrDigit(last),
          bytes.dropFirst().dropLast().allSatisfy({ lowerOrDigit($0) || $0 == 45 || $0 == 95 }) else { return nil }
    return raw
  }

  static func sanitizedLibraryCommandsResponse(_ response: Any) -> Any {
    guard let root = response as? [String: Any],
          let rawCommands = root["commands"] as? [[String: Any]], rawCommands.count <= 512 else {
      return ["commands": [], "invalid": true]
    }
    var seen = Set<String>()
    let commands = rawCommands.compactMap { row -> [String: Any]? in
      guard let name = safeLibraryCommandName(row["name"] as? String),
            let prompt = safeRemoteText(row["prompt"], maximumLength: 100_000),
            let description = safeRemoteText(row["description"], maximumLength: 1_000),
            let rawAgents = row["agents"] as? [Any], rawAgents.count <= 512,
            rawAgents.allSatisfy({
              guard let agent = $0 as? String else { return false }
              return !agent.isEmpty && agent.count <= 128 && agent.rangeOfCharacter(from: .controlCharacters) == nil
            }), seen.insert(name).inserted else { return nil }
      return ["name": name, "agentCount": rawAgents.count,
              "hasPrompt": !prompt.isEmpty, "hasDescription": !description.isEmpty]
    }
    return ["commands": commands, "invalid": commands.count < rawCommands.count]
  }

  static func safeEnvironmentName(_ raw: String) -> String? {
    let bytes = Array(raw.utf8)
    guard !bytes.isEmpty, bytes.count <= 64 else { return nil }
    func alpha(_ byte: UInt8) -> Bool { (65...90).contains(byte) || (97...122).contains(byte) }
    func digit(_ byte: UInt8) -> Bool { (48...57).contains(byte) }
    guard let first = bytes.first, alpha(first) || first == 95,
          bytes.dropFirst().allSatisfy({ alpha($0) || digit($0) || $0 == 95 }) else { return nil }
    return raw
  }

  private static func environmentNameTokens(_ name: String) -> [String] {
    let characters = Array(name)
    var tokens: [String] = []
    var token = ""
    for index in characters.indices {
      let character = characters[index]
      if character == "_" {
        if !token.isEmpty { tokens.append(token.uppercased()); token = "" }
        continue
      }
      let previous = index > 0 ? characters[index - 1] : nil
      let next = index + 1 < characters.count ? characters[index + 1] : nil
      let startsWord = character.isUppercase && previous.map { $0.isLowercase || $0.isNumber || ($0.isUppercase && next?.isLowercase == true) } == true
      if startsWord && !token.isEmpty {
        tokens.append(token.uppercased())
        token = ""
      }
      token.append(character)
    }
    if !token.isEmpty { tokens.append(token.uppercased()) }
    return tokens
  }

  private static func sensitiveEnvironmentName(_ name: String) -> Bool {
    let markers: Set<String> = [
      "KEY", "KEYS", "TOKEN", "TOKENS", "SECRET", "SECRETS", "PASS", "PASSWORD", "PASSWD",
      "CREDENTIAL", "CREDENTIALS", "AUTH", "AUTHORIZATION", "BEARER", "PAT", "PRIVATE",
      "COOKIE", "SESSION", "ACCOUNT", "EMAIL", "USER", "USERNAME", "JWT", "JWK", "CERT",
      "CERTIFICATE", "SIGNING", "ENCRYPTION", "HOME", "PATH", "PROXY", "URL", "ENDPOINT", "DATABASE", "DSN"
    ]
    let tokens = environmentNameTokens(name)
    if tokens.contains(where: markers.contains) { return true }
    let compounds: Set<String> = ["APIKEY", "APITOKEN", "ACCESSKEY", "ACCESSTOKEN", "REFRESHTOKEN", "IDTOKEN", "PRIVATEKEY", "SECRETKEY", "CLIENTSECRET", "CONNECTIONSTRING", "DATABASEURL"]
    let joined = tokens.joined()
    return compounds.contains { joined.contains($0) }
  }

  static func sanitizedLibraryEnvResponse(_ response: Any) -> Any {
    guard let root = response as? [String: Any],
          let rawVars = root["env"] as? [[String: Any]], rawVars.count <= 512 else {
      return ["env": [], "hiddenCount": 0, "invalid": true]
    }
    var seen = Set<String>()
    var hidden = 0
    var invalid = false
    var safe: [[String: Any]] = []
    for row in rawVars {
      guard let rawName = row["name"] as? String,
            let value = row["value"] as? String,
            let rawAgents = row["agents"] as? [Any], rawAgents.count <= 512,
            rawAgents.allSatisfy({ ($0 as? String).map { !$0.isEmpty && $0.count <= 128 && $0.rangeOfCharacter(from: .controlCharacters) == nil } == true }),
            let name = safeEnvironmentName(rawName), seen.insert(name).inserted else {
        invalid = true
        continue
      }
      if sensitiveEnvironmentName(name) {
        hidden += 1
        continue
      }
      safe.append(["name": name, "isSet": !value.isEmpty, "agentCount": rawAgents.count])
    }
    return ["env": safe, "hiddenCount": hidden, "invalid": invalid]
  }

  static func sanitizedLibrarySubagentsResponse(_ response: Any) -> Any {
    guard let root = response as? [String: Any],
          let rawSubagents = root["subagents"] as? [[String: Any]], rawSubagents.count <= 512 else {
      return ["subagents": [], "invalid": true]
    }
    func count(_ value: Any?, maximum: Int, requireStrings: Bool) -> Int? {
      guard let value else { return 0 }
      guard let items = value as? [Any], items.count <= maximum else { return nil }
      if requireStrings && !items.allSatisfy({
        guard let text = $0 as? String else { return false }
        return !text.isEmpty && text.count <= 128 && text.rangeOfCharacter(from: .controlCharacters) == nil
      }) { return nil }
      if !requireStrings && !items.allSatisfy({ $0 is [String: Any] }) { return nil }
      return items.count
    }
    var seen = Set<String>()
    let subagents = rawSubagents.compactMap { row -> [String: Any]? in
      guard let name = safeLibrarySkillName(row["name"] as? String), name.utf8.count <= 128,
            let agentCount = count(row["agents"], maximum: 512, requireStrings: true),
            let skillCount = count(row["skills"], maximum: 512, requireStrings: true),
            let mcpCount = count(row["mcp"], maximum: 512, requireStrings: true),
            let toolCount = count(row["tools"], maximum: 128, requireStrings: false),
            let disallowedCount = count(row["disallowedTools"], maximum: 128, requireStrings: false),
            seen.insert(name).inserted else { return nil }
      let hasModel = safeRemoteText(row["model"], maximumLength: 200).map { !$0.isEmpty } ?? false
      let hasEffort = safeRemoteText(row["effort"], maximumLength: 32).map { !$0.isEmpty } ?? false
      return ["name": name, "agentCount": agentCount, "skillCount": skillCount,
              "mcpCount": mcpCount, "hasCustomModel": hasModel, "hasCustomEffort": hasEffort,
              "toolCount": toolCount, "disallowedToolCount": disallowedCount]
    }
    return ["subagents": subagents, "invalid": subagents.count < rawSubagents.count]
  }

  static func sanitizedLibraryFoundHooksResponse(_ response: Any) -> Any {
    guard let root = response as? [String: Any],
          let rawHooks = root["foundHooks"] as? [[String: Any]], rawHooks.count <= 512 else {
      return ["foundHooks": [], "invalid": true]
    }
    let categories: Set<String> = ["turn-end", "after-tool", "before-tool", "prompt", "session-start"]
    var invalid = false
    let hooks = rawHooks.compactMap { row -> [String: Any]? in
      // Native event names and command strings are not portable identifiers;
      // keep only a known category, a bounded agent label and counts/flags.
      guard row["own"] == nil || row["own"] is String,
            let agent = safeRemoteText(row["agent"], maximumLength: 128), !agent.isEmpty,
            !agent.contains("/"), !agent.contains("\\"),
            let event = safeRemoteText(row["event"], maximumLength: 128), !event.isEmpty,
            let commands = row["commands"] as? [Any], commands.count <= 64,
            commands.allSatisfy({ $0 is String }),
            row["matcher"] == nil || row["matcher"] is String,
            row["hook"] == nil || row["hook"] is [String: Any] else {
        invalid = true
        return nil
      }
      let hook = row["hook"] as? [String: Any]
      let category = (hook?["event"] as? String) ?? event
      // Entries with the same agent, event and command count may be distinct.
      return ["agent": agent, "event": categories.contains(category) ? category : "custom",
              "commandCount": commands.count, "hasMatcher": !(row["matcher"] as? String ?? "").isEmpty,
              "hasLibraryHook": hook != nil]
    }
    return ["foundHooks": hooks, "invalid": invalid]
  }

  static func sanitizedLibraryFoundSkillsResponse(_ response: Any) -> Any {
    guard let root = response as? [String: Any],
          let rawSkills = root["foundSkills"] as? [[String: Any]], rawSkills.count <= 512 else {
      return ["foundSkills": [], "invalid": true]
    }
    var seen = Set<String>()
    let skills = rawSkills.compactMap { row -> [String: Any]? in
      guard let name = safeLibrarySkillName(row["name"] as? String) else { return nil }
      func arrayCount(_ key: String) -> Int? {
        guard let value = row[key] else { return 0 }
        guard let items = value as? [Any], items.count <= 512 else { return nil }
        return items.count
      }
      guard let agents = arrayCount("agents"), let others = arrayCount("others"),
            let copies = arrayCount("copies"),
            let manual = row["manual"] == nil ? true : safeUsageBoolean(row["manual"]),
            seen.insert(name).inserted else { return nil }
      return ["name": name, "agentCount": agents, "otherCount": others,
              "copyCount": copies, "manual": manual]
    }
    return ["foundSkills": skills, "invalid": skills.count < rawSkills.count]
  }

  static func sanitizedLibraryHooksResponse(_ response: Any) -> Any {
    guard let root = response as? [String: Any],
          let rawHooks = root["hooks"] as? [[String: Any]], rawHooks.count <= 512 else {
      return ["hooks": [], "invalid": true]
    }
    let portableEvents = Set(["turn-end", "after-tool", "before-tool", "prompt", "session-start"])
    var seen = Set<String>()
    let hooks = rawHooks.compactMap { row -> [String: Any]? in
      guard let name = safeLibraryServerName(row["name"] as? String),
            let rawEvent = safeRemoteText(row["event"], maximumLength: 128), !rawEvent.isEmpty else { return nil }
      let rawAgents = row["agents"]
      let agents: [Any]
      if rawAgents == nil || rawAgents is NSNull {
        agents = []
      } else if let items = rawAgents as? [Any], items.count <= 512 {
        agents = items
      } else {
        return nil
      }
      guard seen.insert(name).inserted else { return nil }
      return ["name": name,
              "event": portableEvents.contains(rawEvent) ? rawEvent : "custom",
              "agentCount": agents.count]
    }
    return ["hooks": hooks, "invalid": hooks.count < rawHooks.count]
  }

  static func sanitizedLibraryRulesResponse(_ response: Any) -> Any {
    guard let root = response as? [String: Any],
          let rawRules = root["rules"] as? [[String: Any]], rawRules.count <= 512 else {
      return ["rules": [], "invalid": true]
    }
    var seen = Set<String>()
    let rules = rawRules.compactMap { row -> [String: Any]? in
      guard let name = safeLibrarySkillName(row["name"] as? String) else { return nil }
      let rawAgents = row["agents"]
      let agents: [Any]
      if rawAgents == nil || rawAgents is NSNull {
        agents = []
      } else if let items = rawAgents as? [Any], items.count <= 512 {
        agents = items
      } else {
        return nil
      }
      let rawPaths = row["paths"]
      let pathCount: Int
      if rawPaths == nil || rawPaths is NSNull {
        pathCount = 0
      } else if let items = rawPaths as? [Any], items.count <= 50 {
        pathCount = items.count
      } else {
        return nil
      }
      guard seen.insert(name).inserted else { return nil }
      return ["name": name, "agentsCount": agents.count, "fileScoped": pathCount > 0]
    }
    return ["rules": rules, "invalid": rules.count < rawRules.count]
  }

  static func sanitizedLibrarySkillsResponse(_ response: Any) -> Any {
    guard let root = response as? [String: Any] else {
      return ["skills": [], "autoUpdateSkills": false]
    }
    let allowedStatuses = Set(["current", "update", "gone", "unknown"])
    let skills = (root["skills"] as? [[String: Any]] ?? []).prefix(512).compactMap { row -> [String: Any]? in
      guard let rawName = row["name"] as? String,
            let name = safeLibrarySkillName(rawName) else { return nil }
      let rawKind = row["kind"] as? String ?? ""
      let kind = ["", "github", "git", "folder"].contains(rawKind) ? rawKind : ""
      let check = row["check"] as? [String: Any] ?? [:]
      let status = check["status"] as? String
      return [
        "name": name,
        "kind": kind,
        "agentsCount": (row["agents"] as? [Any] ?? []).count,
        "manual": row["manual"] as? Bool ?? false,
        "missing": row["missing"] as? Bool ?? false,
        "edited": row["edited"] as? Bool ?? false,
        "pending": row["pending"] as? Bool ?? false,
        "offHere": row["offHere"] as? Bool ?? false,
        "checkStatus": status.flatMap { allowedStatuses.contains($0) ? $0 : nil } ?? "",
        "checkLimited": check["limited"] != nil
      ]
    }
    return [
      "skills": skills,
      "autoUpdateSkills": root["autoUpdateSkills"] as? Bool ?? false
    ]
  }

  private static func safeRemoteText(_ value: Any?, maximumLength: Int) -> String? {
    guard let text = value as? String, text.count <= maximumLength,
          text.rangeOfCharacter(from: .controlCharacters) == nil else { return nil }
    return text
  }

  static func safeRemoteDeviceName(_ raw: String) -> String {
    guard raw.count <= 128, raw.rangeOfCharacter(from: .controlCharacters) == nil else {
      return "远程设备（名称不可用）"
    }
    let value = raw.trimmingCharacters(in: .whitespacesAndNewlines)
    if value.contains(":") { return "远程设备（网络地址已隐藏）" }
    let octets = value.split(separator: ".")
    if octets.count == 4 && octets.allSatisfy({ part in
      guard let number = Int(part) else { return false }
      return (0...255).contains(number)
    }) {
      return "远程设备（网络地址已隐藏）"
    }
    return value.isEmpty ? "远程设备" : value
  }

  static func sanitizedRemoteAgentsResponse(_ response: Any) -> Any {
    guard let root = response as? [String: Any] else {
      return ["agents": [], "devices": [], "unknown": true, "devicesUnknown": true]
    }
    let rawCallers = root["agents"] as? [Any] ?? []
    let rawDevices = root["devices"] as? [Any] ?? []
    let callerContainerInvalid = !(root["agents"] is [Any])
    let deviceContainerInvalid = !(root["devices"] is [Any])
    var badCallerData = false
    let callersTruncated = rawCallers.count > 4096
    let devicesTruncated = rawDevices.count > 512
    let callerCandidates = rawCallers.prefix(4096)
    let callers = callerCandidates.compactMap { raw -> [String: Any]? in
      guard let row = raw as? [String: Any],
            let name = safeRemoteText(row["name"], maximumLength: 128), !name.isEmpty else { return nil }
      let typeKnown = row["readOnly"] == nil || safeUsageBoolean(row["readOnly"]) != nil
      if !typeKnown || (row["calls"] != nil && safeUsageCount(row["calls"]) == nil) { badCallerData = true }
      return [
        "typeKnown": typeKnown,
        "name": name,
        "agent": safeRemoteText(row["agent"], maximumLength: 128) ?? "",
        "device": safeRemoteDeviceName(safeRemoteText(row["device"], maximumLength: 128) ?? ""),
        "keyName": safeRemoteText(row["keyName"], maximumLength: 128) ?? "",
        "model": safeRemoteText(row["model"], maximumLength: 256) ?? "",
        "provider": safeRemoteText(row["provider"], maximumLength: 128) ?? "",
        "calls": safeUsageCount(row["calls"]) ?? 0,
        "last": safeRemoteText(row["last"], maximumLength: 64) ?? "",
        "readOnly": safeUsageBoolean(row["readOnly"]) ?? false,
        "reportsDevice": !((row["reported"] as? String) ?? "").isEmpty
      ]
    }
    let callersIncomplete = badCallerData || callerContainerInvalid || callersTruncated || callers.count < callerCandidates.count
    var badDeviceData = deviceContainerInvalid || devicesTruncated
    let deviceCandidates = rawDevices.prefix(512)
    let devices = deviceCandidates.compactMap { raw -> [String: Any]? in
      guard let row = raw as? [String: Any],
            let rawName = safeRemoteText(row["device"], maximumLength: 128), !rawName.isEmpty else {
        badDeviceData = true
        return nil
      }
      let rawAgents = row["agents"] as? [Any] ?? []
      if !(row["agents"] is [Any]) || rawAgents.count > 128 { badDeviceData = true }
      let agentCandidates = rawAgents.prefix(128)
      let agents = agentCandidates.compactMap { rawAgent -> [String: Any]? in
        guard let agent = rawAgent as? [String: Any],
              let agentName = safeRemoteText(agent["name"], maximumLength: 128), !agentName.isEmpty else { return nil }
        return [
          "name": agentName,
          "model": safeRemoteText(agent["model"], maximumLength: 256) ?? "",
          "effort": safeRemoteText(agent["effort"], maximumLength: 64) ?? "",
          "remote": safeUsageBoolean(agent["remote"]) ?? false
        ]
      }
      if agents.count < agentCandidates.count { badDeviceData = true }
      return [
        "device": safeRemoteDeviceName(rawName),
        "os": safeRemoteText(row["os"], maximumLength: 64) ?? "",
        "version": safeRemoteText(row["version"], maximumLength: 64) ?? "",
        "at": safeRemoteText(row["at"], maximumLength: 64) ?? "",
        "agents": agents
      ]
    }
    let reportedUnknown = root["unknown"] != nil && !((root["unknown"] as? String) ?? "").isEmpty
    let reportedDevicesUnknown = root["devicesUnknown"] != nil && !((root["devicesUnknown"] as? String) ?? "").isEmpty
    return [
      "agents": callers,
      "devices": devices,
      "callersUnavailable": reportedUnknown || callerContainerInvalid,
      "devicesUnavailable": reportedDevicesUnknown || deviceContainerInvalid,
      "unknown": reportedUnknown || callersIncomplete,
      "devicesUnknown": reportedDevicesUnknown || badDeviceData || devices.count < deviceCandidates.count
    ]
  }

  static func containsEmbeddedURLCredential(_ value: String) -> Bool {
    guard let scheme = value.range(of: "://") else { return false }
    let authority = value[scheme.upperBound...]
    let end = authority.firstIndex(where: { "/?#".contains($0) }) ?? authority.endIndex
    return authority[..<end].contains("@")
  }

  static func sanitizedBuiltinResponse(_ response: Any) -> [[String: Any]] {
    guard let list = response as? [Any] else { return [] }
    return list.compactMap { raw in
      guard let item = raw as? [String: Any],
            let id = item["id"] as? String, !id.isEmpty,
            let name = item["name"] as? String, !name.isEmpty,
            let on = safeUsageBoolean(item["on"]), let inUse = safeUsageCount(item["inUse"]) else { return nil }
      let state = (item["state"] as? String).flatMap(NativeBuiltinPlugin.Runtime.init(rawValue:))
      let source = (item["source"] as? String).flatMap(NativeBuiltinPlugin.Source.init(rawValue:))
      return [
        "id": id,
        "name": name,
        "sub": item["sub"] as? String ?? "",
        "on": on,
        "chosen": safeUsageBoolean(item["chosen"]) ?? false,
        "inUse": inUse,
        "state": state?.rawValue ?? "",
        "source": source?.rawValue ?? "",
        "hasSettings": item["schema"] is [String: Any],
        "broken": item["broken"] != nil && (item["broken"] as? String) != ""
      ]
    }
  }

  static func providerHeaderSnapshots(_ response: Any) -> [String: [String: String]] {
    guard let root = response as? [String: Any],
          let providers = root["providers"] as? [[String: Any]] else { return [:] }
    var result: [String: [String: String]] = [:], seen = Set<String>()
    for object in providers {
      guard let id = object["id"] as? String else { continue }
      guard seen.insert(id).inserted else { result[id] = nil; continue }
      if let fields = object["headers"] as? [String: String], !fields.isEmpty { result[id] = fields }
    }
    return result
  }

  static func sanitizedProviderResponse(_ response: Any, inventory: NativeProviderInventory? = nil) -> Any {
    guard let root = response as? [String: Any] else { return NSNull() }
    let presets = (root["presets"] as? [[String: Any]] ?? []).compactMap { item -> [String: String]? in
      guard let id = item["id"] as? String, let name = item["name"] as? String else { return nil }
      return ["id": id, "name": name]
    }
    let providers = root["providers"] as? [[String: Any]] ?? []
    let records = providers.map { row in
      let id = row["id"] as? String
      return sanitizedProviderRecord(row, pool: id.flatMap { inventory?.pool(for: $0) },
                                     budget: id.flatMap { inventory?.budget(for: $0) })
    }
    return ["providers": records, "presets": presets] as [String: Any]
  }

  static func sanitizedProviderPoolSummary(_ object: [String: Any], pool: NativeProviderPoolDetails? = nil,
                                           budget: NativeProviderBudget? = nil) -> [String: Any] {
    let routingModes: Set<String> = ["", "manual", "order", "rotate", "usage", "pace", "weight", "free", "fast", "cheap", "drain", "pace-drain", "expiring"]
    let affinityModes: Set<String> = ["", "session", "turn", "off", "strict"]
    func mode(_ raw: Any?, allowed: Set<String>, fallback: String) -> String {
      guard let raw else { return fallback }
      guard let value = raw as? String, value.utf8.count <= 64,
            value.rangeOfCharacter(from: .controlCharacters) == nil else { return "custom" }
      if allowed.contains(value) { return value.isEmpty ? fallback : value }
      return "custom"
    }
    let snapshot = pool ?? NativeProviderPoolDetails(object)
    let limits = budget ?? NativeProviderBudget(object)
    var incomplete = snapshot.malformedList || snapshot.truncated || limits.incomplete
    let accountConfigured = object["account"] != nil && !(object["account"] is NSNull)
    var savedLoginCount = 0, loginLapsedCount = 0, loginPausedCount = 0
    var loginVendorDisabledCount = 0, loginRestCount = 0, loginNoticeCount = 0, loginModelNoticeCount = 0
    var keyCount = 0, keyOnCount = 0, keyActiveCount = 0
    var keyRestCount = 0, keyNoticeCount = 0, keyModelNoticeCount = 0, keyHeldCount = 0
    for item in snapshot.members {
      if item.invalidSummary { incomplete = true }
      switch item.kind {
      case .login:
        // Keep health-only legacy logins but don't count malformed row placeholders.
        guard !item.placeholder else { continue }
        savedLoginCount += 1
        if item.lapsed { loginLapsedCount += 1 }
        if item.paused || item.timed { loginPausedCount += 1 }
        if item.restriction == .vendorDisabled { loginVendorDisabledCount += 1 }
        if item.restriction == .resting { loginRestCount += 1 }
        if item.restriction == .notice { loginNoticeCount += 1 }
        if item.modelNotices > 0 { loginModelNoticeCount += 1 }
      case .key:
        guard item.role != .unknown else { continue }
        keyCount += 1
        if item.role != .off { keyOnCount += 1 }
        if item.role == .active { keyActiveCount += 1 }
        if item.restriction == .resting { keyRestCount += 1 }
        if item.restriction == .notice { keyNoticeCount += 1 }
        if item.modelNotices > 0 { keyModelNoticeCount += 1 }
        if item.usageHeld || item.spendHeld { keyHeldCount += 1 }
      }
    }
    return [
      "budgetCount": limits.windows.count,
      "budgetExhaustedCount": limits.exhaustedCount,
      "budgetUnreadableCount": limits.unreadableCount,
      "accountConfigured": accountConfigured,
      "savedLoginCount": savedLoginCount,
      "keyCount": keyCount,
      "keyOnCount": keyOnCount,
      "keyActiveCount": keyActiveCount,
      "keyOffCount": keyCount - keyOnCount,
      "keyRestCount": keyRestCount,
      "keyNoticeCount": keyNoticeCount,
      "keyModelNoticeCount": keyModelNoticeCount,
      "keyHeldCount": keyHeldCount,
      "loginLapsedCount": loginLapsedCount,
      "loginPausedCount": loginPausedCount,
      "loginVendorDisabledCount": loginVendorDisabledCount,
      "loginRestCount": loginRestCount,
      "loginNoticeCount": loginNoticeCount,
      "loginModelNoticeCount": loginModelNoticeCount,
      "routingMode": mode(object["routing"], allowed: routingModes, fallback: "smart"),
      "affinityMode": mode(object["affinity"], allowed: affinityModes, fallback: "auto"),
      "loginsTruncated": snapshot.truncatedTotals[.login] != nil,
      "keysTruncated": snapshot.truncatedTotals[.key] != nil,
      "poolSummaryIncomplete": incomplete
    ]
  }

  static func sanitizedProviderRecord(_ object: [String: Any], pool: NativeProviderPoolDetails? = nil,
                                      budget: NativeProviderBudget? = nil) -> [String: Any] {
    var safe = object.filter { field, value in
      guard NativeProviderDraft.config.contains(field) else { return false }
      if ["chosen", "match", "fallback"].contains(field) { return value is [String] }
      return value is String || safeUsageBoolean(value) != nil
    }
    for (key, value) in sanitizedProviderPoolSummary(object, pool: pool, budget: budget) {
      safe[key] = value
    }
    let key = object["key"] as? [String: Any] ?? [:]
    safe["key"] = ["set": key["set"] as? Bool ?? false,
                    "masked": key["masked"] as? String ?? "",
                    "optional": key["optional"] as? Bool ?? false]
    safe["headersConfigured"] = !((object["headers"] as? [String: String] ?? [:]).isEmpty)
    safe["proxyConfigured"] = !(object["proxy"] as? String ?? "").isEmpty
    safe["currentAgentUses"] = Self.sanitizedProviderAgentUses(object["agents"])
    return safe
  }

  private static func sanitizedProviderAgentUses(_ value: Any?) -> [[String: Any]] {
    guard let rows = value as? [[String: Any]], rows.count <= 256 else { return [] }
    return rows.prefix(64).compactMap { row -> [String: Any]? in
      guard safeUsageBoolean(row["current"]) == true,
            let name = row["name"] as? String, !name.isEmpty, name.count <= 128 else { return nil }
      var safe: [String: Any] = ["name": name, "current": true]
      for key in ["group", "model"] {
        if let text = row[key] as? String, !text.isEmpty, text.count <= 256 { safe[key] = text }
      }
      return safe
    }.prefix(16).map { $0 }
  }

  var sessionRecording: Bool {
    page == .sessions && (value as? [String: Any])?["recording"] as? Bool == true
  }

  var sessionRecorded: Bool {
    page == .sessions && (value as? [String: Any])?["recorded"] as? Bool == true
  }

  var sessionTotal: Int {
    guard page == .sessions,
          let root = value as? [String: Any],
          let total = Self.safeUsageCount(root["total"]) else { return records.count }
    return total
  }

  var sessionHasMore: Bool {
    page == .sessions && (value as? [String: Any])?["more"] as? Bool == true
  }

  var sessionTrash: [NativeSessionTrashRecord] {
    guard page == .sessions,
          let root = value as? [String: Any],
          let items = root["trash"] as? [[String: Any]] else { return [] }
    return items.compactMap { NativeSessionTrashRecord(object: $0) }
  }

  static func appendingSessionPage(current: Any, next: Any) -> [String: Any]? {
    guard let currentRoot = sanitizedSessionResponse(current) as? [String: Any],
          let nextRoot = sanitizedSessionResponse(next) as? [String: Any],
          let agent = currentRoot["agent"] as? String, !agent.isEmpty, agent.count <= 128,
          nextRoot["agent"] as? String == agent,
          currentRoot["more"] as? Bool == true,
          let currentRows = currentRoot["sessions"] as? [[String: Any]],
          let currentTotal = safeUsageCount(currentRoot["total"]),
          currentRows.count < currentTotal,
          let nextRows = nextRoot["sessions"] as? [[String: Any]],
          !nextRows.isEmpty, nextRows.count <= sessionPageSize,
          let total = safeUsageCount(nextRoot["total"]), total <= 1_000_000,
          total >= currentRows.count,
          let more = nextRoot["more"] as? Bool else { return nil }
    var merged = currentRoot
    var rows = currentRows
    var seen = Set(currentRows.compactMap { row -> String? in
      guard let id = row["id"] as? String, !id.isEmpty, id.count <= 4096 else { return nil }
      return id
    })
    for row in nextRows {
      guard (row["agent"] as? String ?? agent) == agent,
            let id = row["id"] as? String, !id.isEmpty, id.count <= 4096 else { return nil }
      if seen.insert(id).inserted { rows.append(row) }
    }
    guard rows.count > currentRows.count, rows.count <= total else { return nil }
    merged["sessions"] = rows
    merged["total"] = total
    merged["more"] = more && rows.count < total
    if let agents = nextRoot["agents"] as? [[String: Any]] { merged["agents"] = agents }
    return merged
  }

  func loadMoreSessions() async {
    guard page == .sessions, !isLoading, !isLoadingMoreSessions,
          let root = value as? [String: Any],
          let agent = root["agent"] as? String, !agent.isEmpty,
          root["more"] as? Bool == true,
          let rows = root["sessions"] as? [[String: Any]],
          let total = Self.safeUsageCount(root["total"]), rows.count < total else { return }
    var components = URLComponents()
    components.path = "/api/sessions/manage"
    components.queryItems = [
      URLQueryItem(name: "agent", value: agent),
      URLQueryItem(name: "offset", value: String(rows.count)),
      URLQueryItem(name: "limit", value: String(Self.sessionPageSize))
    ]
    guard let path = components.string else {
      sessionPageError = "无法编码会话分页参数。"
      return
    }
    let generation = loadGeneration
    isLoadingMoreSessions = true
    sessionPageError = nil
    defer {
      if loadGeneration == generation { isLoadingMoreSessions = false }
    }
    do {
      let response = try await api.json(path)
      guard loadGeneration == generation else { return }
      let projected = Self.sanitizedSessionResponse(response)
      guard let updated = Self.appendingSessionPage(current: root, next: projected) else {
        sessionPageError = "Magpie 未返回一致的下一页会话；请刷新后重试。"
        return
      }
      value = updated
    } catch {
      guard loadGeneration == generation else { return }
      sessionPageError = error.localizedDescription
    }
  }

  func searchSessions(_ query: String, onlyTyped: Bool) async -> [NativeSessionSearchHit]? {
    guard page == .sessions else { return nil }
    let cleaned = query.trimmingCharacters(in: .whitespacesAndNewlines)
    guard cleaned.count >= 2,
          let root = value as? [String: Any],
          let agent = root["agent"] as? String, !agent.isEmpty else {
      error = "请输入至少两个字符，并确认当前智能体会话已可读取。"
      return nil
    }
    var components = URLComponents()
    components.path = "/api/sessions/search"
    components.queryItems = [
      URLQueryItem(name: "agent", value: agent),
      URLQueryItem(name: "q", value: cleaned),
      URLQueryItem(name: "only", value: onlyTyped ? "typed" : "all")
    ]
    guard let path = components.string else {
      error = "无法编码会话搜索条件。"
      return nil
    }
    error = nil
    do {
      let response = try await api.json(path)
      return ((response as? [String: Any])?["hits"] as? [[String: Any]] ?? []).compactMap {
        NativeSessionSearchHit(object: $0)
      }
    } catch {
      self.error = error.localizedDescription
      return nil
    }
  }

  func loadSessionTranscript(agent: String, id: String) async -> (NativeSessionTranscript?, String?) {
    guard page == .sessions, !agent.isEmpty, !id.isEmpty else { return (nil, "会话标识无效。") }
    var components = URLComponents()
    components.path = "/api/sessions/transcript"
    components.queryItems = [URLQueryItem(name: "agent", value: agent), URLQueryItem(name: "id", value: id)]
    guard let path = components.string else { return (nil, "无法编码会话标识。") }
    do {
      let response = try await api.json(path)
      guard let object = response as? [String: Any], let transcript = NativeSessionTranscript(object: object) else {
        return (nil, "Magpie 未返回可读取的会话正文。")
      }
      return (transcript, nil)
    } catch {
      return (nil, error.localizedDescription)
    }
  }

  func setSessionRecording(_ enabled: Bool, clear: Bool = false) async {
    guard page == .sessions else { return }
    do {
      _ = try await api.json("/api/sessions/recording", method: "POST", body: ["on": enabled, "clear": clear])
      notice = clear ? "已停止录制并清除已保存的网关会话文本。" : (enabled ? "网关会话录制已开启。" : "网关会话录制已停止。")
      await load()
      if error != nil { notice = nil }
    } catch { self.error = error.localizedDescription }
  }

  func deleteSession(_ record: NativeAdminRecord) async {
    guard page == .sessions,
          let id = record.values["id"] as? String, !id.isEmpty,
          let agent = record.values["agent"] as? String, !agent.isEmpty else { return }
    do {
      let response = try await api.json("/api/sessions/delete", method: "POST", body: ["agent": agent, "ids": [id]])
      let refused = ((response as? [String: Any])?["refused"] as? [[String: Any]])?.isEmpty == false
      await load()
      if refused {
        error = "该会话当前不可删除，可能仍在写入或受智能体限制。"
      } else if error == nil {
        notice = (record.values["forget"] as? Bool == true) ? "会话已从 Magpie 列表隐藏。" : "会话删除请求已完成。"
      } else {
        notice = nil
      }
    } catch { self.error = error.localizedDescription }
  }

  func restoreSession(_ record: NativeSessionTrashRecord) async {
    guard page == .sessions else { return }
    do {
      _ = try await api.json("/api/sessions/restore", method: "POST", body: ["key": record.key])
      notice = "会话已恢复。"
      await load()
      if error != nil { notice = nil }
    } catch { self.error = error.localizedDescription }
  }

  func purgeSession(_ record: NativeSessionTrashRecord) async {
    guard page == .sessions else { return }
    do {
      let response = try await api.json("/api/sessions/purge", method: "POST", body: ["keys": [record.key]])
      let refused = ((response as? [String: Any])?["refused"] as? [[String: Any]])?.isEmpty == false
      await load()
      if refused {
        error = "回收站未能清除该会话。"
      } else if error == nil {
        notice = "已永久清除该回收站项目。"
      } else {
        notice = nil
      }
    } catch { self.error = error.localizedDescription }
  }

  static func sanitizedRoutingResponse(_ response: Any) -> Any {
    guard let root = response as? [String: Any] else { return NSNull() }
    let rawRoutes = root["routes"] as? [[String: Any]] ?? []
    var incomplete = safeUsageBoolean(root["routesIncomplete"]) == true ||
      (root["routes"] != nil && !(root["routes"] is [[String: Any]]))
    let candidates = rawRoutes.prefix(4096)
    incomplete = incomplete || rawRoutes.count > candidates.count
    let routes = candidates.compactMap { route -> [String: Any]? in
      var safe: [String: Any] = [:]
      func text(_ key: String, maximumLength: Int) -> Bool {
        guard let raw = route[key] else { return true }
        guard let value = raw as? String, value.count <= maximumLength,
              value.rangeOfCharacter(from: .controlCharacters) == nil else { return false }
        safe[key] = value
        return true
      }
      if let raw = route["seq"] {
        guard let value = safeUsageCount(raw) else { return nil }
        safe["seq"] = value
      }
      if let raw = route["status"] {
        guard let value = safeUsageCount(raw), value <= 999 else { return nil }
        safe["status"] = value
      }
      if let raw = route["done"] {
        guard let value = safeUsageBoolean(raw) else { return nil }
        safe["done"] = value
      }
      guard text("time", maximumLength: 64),
            text("agent", maximumLength: 128),
            text("model", maximumLength: 256),
            text("provider", maximumLength: 128),
            text("kind", maximumLength: 64) else { return nil }
      var decisionIncomplete = false
      if let raw = route["candidateCount"] {
        if let value = safeUsageCount(raw), value <= 512 {
          safe["candidateCount"] = value
        } else { decisionIncomplete = true }
      }
      if let raw = route["remainingCount"] {
        if let value = safeUsageCount(raw), value <= 512 {
          safe["remainingCount"] = value
        } else { decisionIncomplete = true }
      }
      if let raw = route["decisionIncomplete"] {
        if let value = safeUsageBoolean(raw) {
          decisionIncomplete = decisionIncomplete || value
        } else { decisionIncomplete = true }
      }
      let timings = NativeRoutingEvent.measuredTimings(in: route)
      for (metric, value) in timings.values { safe[metric.rawValue] = value }
      if timings.incomplete { incomplete = true }
      let attempts: Int
      if let rawTries = route["tries"] {
        guard let tries = rawTries as? [Any], tries.count <= 512 else { return nil }
        attempts = tries.count
      } else if let raw = route["attemptCount"] {
        guard let count = safeUsageCount(raw), count <= 512 else { return nil }
        attempts = count
      } else {
        attempts = 0
      }
      safe["attemptCount"] = attempts
      if let raw = route["attemptMarks"] {
        if let marks = raw as? [String: Any], marks.count <= NativeRoutingDecision.Mark.allCases.count {
          var retained: [String: Int] = [:]
          for (key, rawCount) in marks {
            guard NativeRoutingDecision.Mark(rawValue: key) != nil,
                  let count = safeUsageCount(rawCount), (1...512).contains(count) else {
              decisionIncomplete = true
              continue
            }
            retained[key] = count
          }
          if retained.values.reduce(0, +) > attempts {
            retained.removeAll()
            decisionIncomplete = true
          }
          if !retained.isEmpty { safe["attemptMarks"] = retained }
        } else { decisionIncomplete = true }
      }
      if decisionIncomplete { safe["decisionIncomplete"] = true }
      return safe
    }
    incomplete = incomplete || routes.count < candidates.count
    return ["routes": routes,
            "mine": safeUsageBoolean(root["mine"]) ?? false,
            "routesIncomplete": incomplete]
  }

  static func sessionProgress(from response: Any) -> NativeSessionProgress? {
    guard let root = response as? [String: Any] else { return nil }
    return NativeSessionProgress(object: root)
  }

  static func sanitizedSessionProgressResponse(_ response: Any) -> Any {
    guard let progress = sessionProgress(from: response) else { return ["invalid": true] }
    return [
      "indexing": progress.indexing,
      "files": progress.files,
      "done": progress.done,
      "bytes": progress.bytes,
      "read": progress.read
    ]
  }

  static func sanitizedSessionResponse(_ response: Any) -> Any {
    guard let root = response as? [String: Any] else { return NSNull() }
    let sessionFields: Set<String> = [
      "agent", "id", "title", "start", "last", "models", "input", "output", "cache_read",
      "cache_write", "cache_write_1h", "cost", "unpriced", "size", "messages", "files",
      "deletable", "forget", "permanent", "undeletable", "pending", "provider", "uses_provider",
      "transcript", "gateway", "subagents", "whole", "app", "wsl"
    ]
    let trashFields: Set<String> = ["key", "agent", "id", "title", "last", "deleted", "size", "gateway", "forgot", "name", "icon"]
    let agentFields: Set<String> = ["agent", "count", "deletable", "name", "icon"]
    var safe: [String: Any] = [:]
    if let agent = root["agent"] as? String, !agent.isEmpty, agent.count <= 128 { safe["agent"] = agent }
    for key in ["terminal", "recording", "recorded"] {
      if let value = safeUsageBoolean(root[key]) { safe[key] = value }
    }
    for key in ["keepDays", "keepMB"] {
      if let value = safeSessionInteger(root[key]) { safe[key] = value }
    }
    if let total = safeUsageCount(root["total"]), total <= 1_000_000 {
      safe["total"] = total
      let loaded = (root["sessions"] as? [[String: Any]])?.count ?? 0
      safe["more"] = safeUsageBoolean(root["more"]) == true && loaded < total
    }
    safe["sessions"] = (root["sessions"] as? [[String: Any]] ?? []).map { row in
      row.filter { sessionFields.contains($0.key) }
    }
    safe["trash"] = (root["trash"] as? [[String: Any]] ?? []).map { row in
      row.filter { trashFields.contains($0.key) }
    }
    safe["agents"] = (root["agents"] as? [[String: Any]] ?? []).map { row in
      row.filter { agentFields.contains($0.key) }
    }
    return safe
  }

  nonisolated static func validArtifactIdentifier(_ id: String) -> Bool {
    let bytes = id.utf8
    guard bytes.count == 26 else { return false }
    return bytes.allSatisfy { (97...122).contains($0) || (50...55).contains($0) }
  }

  // /api/artifacts also returns URLs for executable pages and file paths.
  // Keep only typed listing metadata; never retain those links or payloads.
  static func sanitizedArtifactResponse(_ response: Any) -> Any {
    guard let root = response as? [String: Any] else { return ["artifacts": []] }
    let rows = root["artifacts"] as? [[String: Any]] ?? []
    guard rows.count <= 4096 else { return ["artifacts": []] }
    let versionCount = rows.reduce(0) { $0 + (($1["versions"] as? [[String: Any]])?.count ?? 0) }
    guard versionCount <= 8192 else { return ["artifacts": []] }
    let items = rows.compactMap { row -> [String: Any]? in
      let versions = row["versions"] as? [[String: Any]] ?? []
      guard let id = row["id"] as? String, validArtifactIdentifier(id), versions.count <= 512 else { return nil }
      var safe: [String: Any] = ["id": id, "isShared": !((row["shared"] as? String) ?? "").isEmpty]
      for (key, limit) in [("title", 200), ("description", 1000), ("created", 64), ("updated", 64)] {
        if let text = artifactText(row[key], maximumLength: limit) { safe[key] = text }
      }
      if let version = safeUsageCount(row["sharedVersion"]) { safe["sharedVersion"] = version }
      safe["versions"] = versions.compactMap { version -> [String: Any]? in
        guard let number = safeUsageCount(version["n"]), number > 0,
              let files = safeUsageCount(version["files"]), let size = safeUsageCount(version["size"]) else { return nil }
        var metadata: [String: Any] = ["n": number, "files": files, "size": size]
        for (key, limit) in [("at", 64), ("label", 60), ("agent", 128), ("agentName", 128)] {
          if let text = artifactText(version[key], maximumLength: limit) { metadata[key] = text }
        }
        return metadata
      }
      return safe
    }
    return ["artifacts": items]
  }

  private static func artifactText(_ value: Any?, maximumLength: Int) -> String? {
    guard let text = value as? String, text.count <= maximumLength else { return nil }
    return text
  }

  nonisolated static func projectedArtifacts(_ response: Any) -> [NativeArtifact] {
    guard let root = response as? [String: Any],
          let rows = root["artifacts"] as? [[String: Any]], rows.count <= 4096,
          rows.reduce(0, { $0 + (($1["versions"] as? [[String: Any]])?.count ?? 0) }) <= 8192 else { return [] }
    var seen = Set<String>()
    return rows.compactMap { row in
      guard let artifact = NativeArtifact(object: row),
            ((row["versions"] as? [[String: Any]])?.count ?? 0) <= 512,
            seen.insert(artifact.id).inserted else { return nil }
      return artifact
    }
  }

  var artifacts: [NativeArtifact] {
    guard page == .artifacts else { return [] }
    return artifactsSnapshot
  }

  var builtinPluginRows: [NativeBuiltinPlugin] {
    guard page == .plugins, let rows = value as? [[String: Any]] else { return [] }
    return rows.compactMap { NativeBuiltinPlugin(object: $0) }
  }

  var routingIncomplete: Bool {
    page == .routing && (value as? [String: Any])?["routesIncomplete"] as? Bool == true
  }

  var gatewayKeys: [NativeGatewayKey] {
    guard page == .gateway,
          let root = value as? [String: Any],
          let values = root["keys"] as? [[String: Any]] else { return [] }
    return values.compactMap { NativeGatewayKey(object: $0) }
  }

  var gatewayUsageHidden: (hidden: Bool, invalid: Bool)? {
    guard page == .gateway, let root = value as? [String: Any],
          let hidden = root["usageHidden"] as? Bool,
          let invalid = root["usageHiddenInvalid"] as? Bool else { return nil }
    return (hidden, invalid)
  }

  var gatewayAccountGroupSummary: NativeGatewayAccountGroupSummary? {
    guard page == .gateway, let root = value as? [String: Any] else { return nil }
    return NativeGatewayAccountGroupSummary(object: root)
  }

  var records: [NativeAdminRecord] {
    let root = value as? [String: Any]
    let candidates: [String]
    switch page {
    case .providers: candidates = ["providers"]
    case .routing: candidates = ["routes", "trace", "calls", "items"]
    case .groups: candidates = []
    case .gateway: candidates = ["providers", "models", "keys", "callers", "items"]
    case .usage: candidates = ["requests", "items", "records", "providers", "models"]
    case .masking: candidates = []
    case .sessions: candidates = ["sessions", "items", "records"]
    case .library: candidates = [librarySection == "memory" ? "memories" : librarySection]
    case .artifacts: candidates = []
    case .plugins: candidates = ["plugins", "items"]
    case .agents: candidates = ["agents", "items"]
    default: candidates = []
    }
    var raw: [Any] = []
    if let array = value as? [Any] { raw = array }
    else if let root {
      for key in candidates {
        if let list = root[key] as? [Any], !list.isEmpty { raw = list; break }
      }
    }
    if raw.isEmpty, page == .library, let root {
      switch librarySection {
      case "instructions":
        if root["hasShared"] != nil { raw = [root] }
      case "skillGroups":
        if root["groupCount"] != nil { raw = [root] }
      case "sameNameSkills":
        if root["entryCount"] != nil { raw = [root] }
      case "memory":
        if root["memoryCount"] != nil { raw = [root] }
      default: break
      }
    }
    return raw.enumerated().map { itemIndex, item in
      let object = item as? [String: Any] ?? ["value": item]
      var identifier = Self.firstText(object, ["id", "ref", "name", "path"]) ?? "item-\(itemIndex)"
      var title = Self.firstText(object, ["name", "title", "label", "model", "id"]) ?? "条目 \(itemIndex + 1)"
      if page == .providers {
        return NativeAdminRecord.provider(id: identifier + "-\(itemIndex)", title: title, values: object)
      }
      var subtitle = Self.summary(object, excluding: Set(["name", "title", "label", "id", "key", "token", "secret", "password", "authorization", "apiKey"]))
      if page == .library, librarySection == "instructions", itemIndex == 0 {
        title = "指令集合摘要"
        subtitle = "共享指令：\(object["hasShared"] as? Bool == true ? "已配置" : "无")　·　集合：\(Self.safeUsageCount(object["setCount"]) ?? 0)（已启用 \(Self.safeUsageCount(object["enabledSetCount"]) ?? 0)）　·　Agent：\(Self.safeUsageCount(object["agentCount"]) ?? 0)（已启用 \(Self.safeUsageCount(object["enabledAgentCount"]) ?? 0)）"
        identifier = "instructions-summary"
      } else if page == .library, librarySection == "skillGroups", itemIndex == 0 {
        title = "技能分组统计"
        subtitle = "分组：\(Self.safeUsageCount(object["groupCount"]) ?? 0)　·　技能分配：\(Self.safeUsageCount(object["membershipCount"]) ?? 0)"
        identifier = "skill-groups-summary"
      } else if page == .library, librarySection == "sameNameSkills", itemIndex == 0 {
        title = "重名技能统计"
        subtitle = "条目：\(Self.safeUsageCount(object["entryCount"]) ?? 0)　·　技能：\(Self.safeUsageCount(object["skillCount"]) ?? 0)　·　Agent：\(Self.safeUsageCount(object["agentCount"]) ?? 0)　·　一致：\(Self.safeUsageCount(object["sameCount"]) ?? 0)　·　手动：\(Self.safeUsageCount(object["manualCount"]) ?? 0)"
        identifier = "same-name-skills-summary"
      } else if page == .library, librarySection == "memory", itemIndex == 0 {
        title = "记忆条目统计"
        subtitle = "记忆：\(Self.safeUsageCount(object["memoryCount"]) ?? 0)　·　启用：\(Self.safeUsageCount(object["activeCount"]) ?? 0)　·　候选：\(Self.safeUsageCount(object["candidateCount"]) ?? 0)　·　归档：\(Self.safeUsageCount(object["archivedCount"]) ?? 0)　·　项目：\(Self.safeUsageCount(object["projectCount"]) ?? 0)　·　建议：\(Self.safeUsageCount(object["suggestionCount"]) ?? 0)　·　摘要分发：\(object["digestEnabled"] as? Bool == true ? "开启" : "关闭")"
        identifier = "memory-summary"
      }
      return NativeAdminRecord(id: identifier + "-\(itemIndex)", title: title, subtitle: subtitle, values: object)
    }
  }

  var metrics: [(String, String)] {
    guard page != .settings, page != .agents, page != .library, page != .masking, page != .groups,
          let root = value as? [String: Any] else { return [] }
    return root.keys.sorted().compactMap { key in
      guard !Self.isSensitive(key), let value = root[key], !(value is [String: Any]), !(value is [Any]), !(value is NSNull) else { return nil }
      let text = Self.text(value)
      return text.isEmpty ? nil : (Self.label(key), text)
    }.prefix(6).map { $0 }
  }

  var canAdd: Bool { page == .providers }
  func updateSetting(_ key: String, value: Bool) async {
    if let failure = await saveSettings(.toggle(key: key, value: value)) {
      error = failure
    } else {
      notice = "设置已保存。"
    }
  }

  func updateQuotaLeft(_ value: Bool) async {
    guard value != settingsQuotaLeft else { return }
    if let failure = await saveSettings(.quotaLeft(from: settingsQuotaLeft, to: value)) {
      error = failure
    } else {
      notice = "额度显示已保存。"
    }
  }

  func saveSettings(_ edit: SettingsEdit) async -> String? {
    guard page == .settings, !isLoading, !isSavingSettings,
          let document = settingsDocumentID, api.activeDocumentID == document else {
      return "管理页面已切换或正在更新，请刷新后再试。"
    }
    isSavingSettings = true
    defer { isSavingSettings = false }
    notice = nil
    error = nil
    do {
      let current = try await api.json("/api/settings")
      guard !Task.isCancelled, api.activeDocumentID == document,
            let root = current as? [String: Any], Self.settingsSnapshotIsCompatible(root) else {
        return "配置已变化或不完整，未提交修改。请取消并刷新设置。"
      }
      let saved: Any
      switch edit {
      case let .quotaLeft(from, to):
        guard let body = Self.quotaLeftRequestBody(current: root, from: from, to: to) else {
          return "额度显示已变化或设置不完整，未提交修改。请刷新设置后重试。"
        }
        saved = try await api.json("/api/settings/quota-left", method: "POST", body: body)
      default:
        guard let body = Self.settingsPatchBody(current: root, edit: edit) else {
          return "配置已变化或不完整，未提交修改。请取消并刷新设置。"
        }
        saved = try await api.json("/api/settings", method: "POST", body: body)
      }
      guard api.activeDocumentID == document, Self.settingsEditConfirmed(edit, by: saved) else {
        return "未能确认保存结果，请刷新设置后核对。"
      }
      value = Self.sanitizedSettingsResponse(saved)
      settingsAppearance = NativeWebAppearance(saved)
      if let root = saved as? [String: Any] {
        settingsQuotaLeft = Self.quotaLeftValue(root) ?? settingsQuotaLeft
      }
      return nil
    } catch {
      return "\(error.localizedDescription) 请刷新设置后核对。"
    }
  }

  func createGatewayKey(name: String) async -> String? {
    guard page == .gateway else { return nil }
    let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty else {
      error = "请填写调用密钥名称。"
      return nil
    }
    error = nil
    notice = nil
    do {
      let response = try await api.json("/api/caller-keys/add-key", method: "POST", body: ["name": trimmed])
      guard let object = response as? [String: Any], let secret = object["secret"] as? String, !secret.isEmpty else {
        error = "Magpie 未返回新密钥。"
        return nil
      }
      notice = nil
      Task { await load() }
      return secret
    } catch {
      self.error = error.localizedDescription
      return nil
    }
  }

  func updateGatewayKey(action: String, id: String, name: String? = nil) async -> Bool {
    guard page == .gateway,
          ["rename-key", "on-key", "off-key", "remove-key"].contains(action) else { return false }
    var body: [String: Any] = ["key": id]
    if action == "rename-key" {
      let trimmed = (name ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
      guard !trimmed.isEmpty else {
        error = "密钥名称不能为空。"
        return false
      }
      body["name"] = trimmed
    }
    let message: String
    switch action {
    case "rename-key": message = "密钥名称已更新。"
    case "on-key": message = "调用密钥已启用。"
    case "off-key": message = "调用密钥已停用。"
    default: message = "调用密钥已删除。"
    }
    do {
      _ = try await api.json("/api/caller-keys/\(action)", method: "POST", body: body)
      notice = message
      await load()
      if error != nil { notice = nil }
      return true
    } catch {
      self.error = error.localizedDescription
      return false
    }
  }

  func createArtifactLink(action: String, id: String) async -> String? {
    guard page == .artifacts, ["share", "owner-link"].contains(action), Self.validArtifactIdentifier(id) else { return nil }
    error = nil
    do {
      let response = try await api.json("/api/artifacts/\(action)", method: "POST", body: ["id": id])
      guard let link = (response as? [String: Any])?["url"] as? String,
            let components = URLComponents(string: link),
            ["https", "http"].contains(components.scheme?.lowercased() ?? ""),
            components.host != nil, components.user == nil, components.password == nil else {
        error = "Magpie 未返回有效链接。"
        return nil
      }
      return link
    } catch {
      self.error = error.localizedDescription
      return nil
    }
  }

  func unshareArtifact(id: String) async {
    guard page == .artifacts, Self.validArtifactIdentifier(id) else { return }
    await perform("/api/artifacts/unshare", body: ["id": id], success: "已取消公开分享。")
  }

  func deleteArtifact(id: String) async {
    guard page == .artifacts, Self.validArtifactIdentifier(id) else { return }
    await perform("/api/artifacts/delete", body: ["id": id], success: "制品及其全部版本已删除。")
  }

  func addProvider(preset: String, key: String, name: String) async -> Bool {
    var body: [String: Any] = ["id": preset, "preset": preset, "key": key, "new": true]
    if !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { body["name"] = name }
    return await perform("/api/provider/save", body: body, success: "供应商已提交到 Magpie。")
  }

  func providerPool(id: String, generation: UUID) -> NativeProviderPoolDetails? {
    guard generation == providerGeneration else { return nil }
    return providerInventory?.pool(for: id)
  }

  func providerRequestLimits(id: String, generation: UUID) -> NativeProviderRequestLimits? {
    guard generation == providerGeneration else { return nil }
    return providerInventory?.limits(for: id)
  }

  func providerPricing(id: String, generation: UUID) -> NativeProviderPricing? {
    guard generation == providerGeneration else { return nil }
    return providerInventory?.priceSnapshot(for: id)
  }

  func providerBilling(id: String, generation: UUID) -> NativeProviderBilling? {
    guard generation == providerGeneration else { return nil }
    return providerInventory?.billing(for: id)
  }

  func providerKeyPriceSummary(id: String, generation: UUID) -> NativeProviderKeyPriceSummary? {
    guard generation == providerGeneration else { return nil }
    return providerInventory?.keyPriceSummary(for: id)
  }

  func providerEndpointPriceSummary(id: String, generation: UUID) -> NativeProviderEndpointPriceSummary? {
    guard generation == providerGeneration else { return nil }
    return providerInventory?.endpointPriceSummary(for: id)
  }

  func providerKeyRateFactorSummary(id: String, generation: UUID) -> NativeProviderKeyRateFactorSummary? {
    guard generation == providerGeneration else { return nil }
    return providerInventory?.keyRateFactorSummary(for: id)
  }

  func providerBudget(id: String, generation: UUID) -> NativeProviderBudget? {
    guard generation == providerGeneration else { return nil }
    return providerInventory?.budget(for: id)
  }

  func previewProviderPatterns(_ rules: [String], id: String, generation: UUID) async -> NativeProviderPatternPreview.Outcome {
    guard let inventory = providerInventory else { return .stale }
    return await NativeProviderPatternPreview.check(provider: id, rules: rules, in: inventory, current: {
      self.providerGeneration == generation && !self.savingProvider
    }, send: { body in
      try await self.api.json("/api/groups/patterns", method: "POST", body: body)
    })
  }

  func commitProvider(_ draft: NativeProviderDraft, generation: UUID,
                      operation: NativeProviderInventory.Operation) async -> NativeProviderInventory.Result {
    guard !savingProvider, providerGeneration == generation, let inventory = providerInventory else { return .stale }
    savingProvider = true
    defer { savingProvider = false }
    let outcome = await inventory.commit(draft, operation: operation, current: {
      self.providerGeneration == generation
    }, read: {
      try await self.api.json("/api/providers")
    }, write: { mutation in
      try await self.api.json(mutation.path, method: "POST", body: mutation.body)
    })
    guard providerGeneration == generation else { return .stale }
    switch outcome {
    case .confirmed(let success):
      await load()
      if error == nil { notice = success }
    case .uncertain:
      providerDocument = nil
      providerInventory = nil
    default: break
    }
    return outcome
  }

  func remove(_ record: NativeAdminRecord) async {
    switch page {
    case .providers:
      await perform("/api/providers/delete", body: ["ids": [record.values["id"] as? String ?? ""]], success: "供应商已删除。")
    case .artifacts:
      await deleteArtifact(id: record.values["id"] as? String ?? "")
    case .plugins:
      await perform("/api/plugins/remove", body: ["spec": record.values["spec"] as? String ?? record.values["id"] as? String ?? ""], success: "插件移除请求已提交。")
    default: break
    }
  }

  private static func firstText(_ object: [String: Any], _ keys: [String]) -> String? {
    for key in keys { if let text = object[key] as? String, !text.isEmpty { return text } }
    return nil
  }

  private static func summary(_ object: [String: Any], excluding: Set<String>) -> String {
    object.keys.sorted().filter { !excluding.contains($0) && !isSensitive($0) }.prefix(3).compactMap { key in
      guard let value = object[key], !(value is NSNull), !(value is [String: Any]), !(value is [Any]) else { return nil }
      let item = text(value)
      return item.isEmpty ? nil : "\(label(key)): \(item)"
    }.joined(separator: "　·　")
  }

  static func isSensitive(_ key: String) -> Bool {
    let lower = key.lowercased()
    return ["key", "token", "secret", "password", "authorization", "credential", "cookie", "private", "header", "proxy", "path", "cwd", "transcript", "content", "body", "text", "snip", "excerpt", "preview", "match", "url", "uri", "share"].contains(where: { lower.contains($0) })
  }

  private static func label(_ key: String) -> String {
    let labels = ["id":"ID", "name":"名称", "model":"模型", "status":"状态", "count":"数量", "total":"总计", "enabled":"已启用", "on":"已开启", "off":"已关闭", "pending":"待处理", "isSet":"已设置", "hasPrompt":"含提示", "hasDescription":"含说明", "version":"版本", "missingCount":"缺失组件", "agentsCount":"Agent 数量", "skillsCount":"技能数量", "mcpCount":"MCP 数量", "hooksCount":"Hook 数量", "subagentsCount":"子智能体数量", "extensionsCount":"扩展数量", "commandsCount":"命令数量", "toolCount":"工具条目数量", "disallowedToolCount":"禁用工具条目数量", "provider":"供应商", "date":"日期", "type":"类型", "path":"路径", "kind":"类型", "updated":"更新", "transport":"传输方式", "event":"事件类别", "agentCount":"Agent 数量", "local":"本机服务", "hidden":"库中隐藏", "fileScoped":"按文件匹配"]
    return labels[key] ?? key
  }

  private static func text(_ value: Any) -> String {
    if let string = value as? String { return string }
    if let number = value as? NSNumber {
      if CFGetTypeID(number) == CFBooleanGetTypeID() { return number.boolValue ? "是" : "否" }
      return number.stringValue
    }
    return "[复杂配置]"
  }
}

private enum NativeSessionAction {
  case delete(NativeAdminRecord)
  case restore(NativeSessionTrashRecord)
  case purge(NativeSessionTrashRecord)
  case clearRecordings

  var title: String {
    switch self {
    case .delete(let record): return record.values["permanent"] as? Bool == true ? "永久删除此会话？" : "删除此会话？"
    case .restore: return "恢复此会话？"
    case .purge: return "永久清除回收站项目？"
    case .clearRecordings: return "停止录制并清除会话文本？"
    }
  }
  var label: String {
    switch self {
    case .delete(let record): return record.values["forget"] as? Bool == true ? "从列表隐藏" : "删除会话"
    case .restore: return "恢复"
    case .purge: return "永久清除"
    case .clearRecordings: return "停止并清除"
    }
  }
  var message: String {
    switch self {
    case .delete(let record):
      if record.values["permanent"] as? Bool == true { return "此智能体的删除可能无法恢复。" }
      if record.values["forget"] as? Bool == true { return "会话仅从 Magpie 列表隐藏，原智能体文件不会删除。" }
      return "会话将移入 Magpie 回收站；仍在写入的会话可能被服务器拒绝。"
    case .restore: return "将该项目移回原位置；若原路径已占用，恢复会失败。"
    case .purge: return "此操作不可恢复，只清除此回收站项目。"
    case .clearRecordings: return "将关闭后续网关会话录制，并删除所有已保存文本，包括回收站中的网关会话记录。"
    }
  }
  var destructive: Bool {
    switch self {
    case .delete, .purge, .clearRecordings: return true
    case .restore: return false
    }
  }
}

private struct NativeSessionActionRequest: Identifiable {
  let id = UUID()
  let action: NativeSessionAction
}

private enum NativeArtifactAction: Equatable {
  case share, unshare, ownerLink, delete

  var label: String {
    switch self {
    case .share: return "公开分享"
    case .unshare: return "取消分享"
    case .ownerLink: return "生成所有者链接"
    case .delete: return "删除制品"
    }
  }
  var explanation: String {
    switch self {
    case .share: return "将最新版本上传并创建可公开访问的分享链接。"
    case .unshare: return "公开分享链接将失效，但本机制品会保留。"
    case .ownerLink: return "生成短期所有者访问链接；请只发给可信对象。"
    case .delete: return "制品及其全部版本都会从此 Magpie 实例删除。"
    }
  }
}

private struct NativeArtifactActionRequest: Identifiable {
  let id = UUID()
  let action: NativeArtifactAction
  let artifactID: String
}

struct NativeAdminPageScreen: View {
  @StateObject private var page: NativeAdminPageModel
  @State private var addProvider = false
  @State private var editingWebAppearance = false
  @State private var deleteTarget: NativeAdminRecord?
  @State private var showingDelete = false
  @State private var search = ""
  @State private var builtinSearch = ""
  @State private var builtinFilter: NativeBuiltinPluginFilter = .all
  @State private var providerPoolFilter: NativeProviderPoolFilter = .all
  @State private var routingSearch = ""
  @State private var routingStatusFilter: NativeRoutingStatusFilter = .all
  @State private var maskingMetric: NativeMaskingActivity.Metric = .requests
  @State private var routingSort: NativeRoutingEvent.Timing?
  @State private var groupsSearch = ""
  @State private var groupsFilter: NativeGroupFilter = .all
  @State private var artifactAction: NativeArtifactActionRequest?
  @State private var artifactLink: String?
  @State private var artifactLinkTitle = ""
  @State private var artifactVisibilityFilter: NativeArtifactVisibilityFilter = .all
  @State private var sessionAction: NativeSessionActionRequest?
  @State private var sessionQuery = ""
  @State private var sessionOnlyTyped = true
  @State private var sessionSearchHits: [NativeSessionSearchHit]?
  @State private var isSearchingSessions = false
  @State private var sessionSearchGeneration = UUID()

  init(model: NativeHostModel, session: NativePageSession, command: NativePageCommand, openLegacyPage: (() -> Void)? = nil) {
    _page = StateObject(wrappedValue: NativeAdminPageModel(model: model, session: session, page: command))
    self.openLegacyPage = openLegacyPage
  }
  var openLegacyPage: (() -> Void)?

  var body: some View {
    ScrollView {
      LazyVStack(alignment: .leading, spacing: 14) {
        intro
        if page.page == .library { librarySectionPicker }
        if page.page == .usage {
          usageSummaryCard
        } else if page.page == .masking {
          maskingSummaryCard
        } else if page.page != .gateway && !page.metrics.isEmpty {
          metricGrid
        }
        if page.isLoading && (page.page == .artifacts ? page.artifacts.isEmpty : page.records.isEmpty) {
          ProgressView("正在读取 Magpie 数据")
            .frame(maxWidth: .infinity, minHeight: 150)
        } else if let error = page.error {
          errorPanel(error)
        } else if page.page == .usage {
          usageSummaryStatus
        } else if page.page == .masking {
          maskingSummaryStatus
        } else if page.page == .settings {
          settingsControls
        } else if page.page == .gateway {
          gatewayKeyList
        } else if page.page == .routing {
          routingList
        } else if page.page == .groups {
          groupsList
        } else if page.page == .plugins {
          builtinPluginList
        } else if page.page == .agents {
          if let snapshot = page.value as? NativeRemoteClientSnapshot {
            NativeRemoteClientList(snapshot: snapshot)
          } else {
            Text("请刷新以读取当前实例的远程客户端。")
              .font(.footnote).foregroundStyle(.secondary)
          }
        } else if page.page == .library && page.librarySection == "servers" {
          libraryServersList
        } else if page.page == .library && page.librarySection == "rules" {
          libraryRulesList
        } else if page.page == .library && page.librarySection == "hooks" {
          libraryHooksList
        } else if page.page == .library && page.librarySection == "foundServers" {
          libraryFoundServersList
        } else if page.page == .library && page.librarySection == "foundSkills" {
          libraryFoundSkillsList
        } else if page.page == .library && page.librarySection == "foundHooks" {
          libraryFoundHooksList
        } else if page.page == .library && page.librarySection == "env" {
          libraryEnvList
        } else if page.page == .library && page.librarySection == "subagents" {
          librarySubagentsList
        } else if page.page == .library && page.librarySection == "projects" {
          libraryProjectsList
        } else if page.page == .library && page.librarySection == "commands" {
          libraryCommandsList
        } else if page.page == .library && page.librarySection == "plugins" {
          libraryPluginsList
        } else if page.page == .library && page.librarySection == "instructions" {
          libraryInstructionsList
        } else if page.page == .library && page.librarySection == "skillGroups" {
          librarySkillGroupsList
        } else if page.page == .library && page.librarySection == "sameNameSkills" {
          librarySameNameSkillsList
        } else if page.page == .library && page.librarySection == "memory" {
          libraryMemoryList
        } else if page.page == .library && page.librarySection == "agents" {
          libraryAgentsList
        } else if page.page == .library && !["skills", "servers", "rules", "hooks", "foundServers", "foundSkills", "foundHooks", "env", "subagents", "projects", "commands", "plugins", "instructions", "skillGroups", "sameNameSkills", "memory", "agents"].contains(page.librarySection) {
          libraryUnsupported
        } else if page.page == .sessions {
          sessionList
        } else if page.page == .artifacts {
          artifactList
        } else if page.records.isEmpty {
          emptyState
        } else {
          records
        }
        if page.page == .plugins {
          pluginCompatibilityCard
        }
        if openLegacyPage != nil {
          nativeParityNotice
        }
        if page.page == .library || page.page == .agents {
          capabilityNote
        }
      }
      .padding(.horizontal, 18)
      .padding(.top, 12)
      .padding(.bottom, 32)
      .frame(maxWidth: 760)
      .frame(maxWidth: .infinity)
    }
    .background(NativePalette.background.ignoresSafeArea())
    .accessibilityIdentifier("magpie.native.page.\(page.page.rawValue)")
    .navigationTitle(page.page.title)
    .navigationBarTitleDisplayMode(.inline)
    .toolbar {
      if let openLegacyPage {
        ToolbarItem(placement: .navigationBarTrailing) {
          Button(action: openLegacyPage) {
            Image(systemName: "safari")
              .frame(minWidth: 42, minHeight: 42)
              .contentShape(Circle())
              .magpieFloatingControl()
          }
          .accessibilityLabel("打开完整原版管理页面")
          .accessibilityIdentifier("magpie.native.\(page.page.rawValue).legacy")
        }
      }
      ToolbarItem(placement: .navigationBarTrailing) {
        Button { Task { await page.load() } } label: {
          Image(systemName: page.isLoading ? "arrow.clockwise" : "arrow.clockwise")
            .frame(minWidth: 42, minHeight: 42)
            .contentShape(Circle())
            .magpieFloatingControl()
        }
        .disabled(page.isLoading || page.isSavingSettings)
        .accessibilityLabel("刷新\(page.page.title)")
        .accessibilityIdentifier("magpie.native.\(page.page.rawValue).refresh")
      }
      if page.page == .providers {
        ToolbarItem(placement: .navigationBarTrailing) {
          Button { addProvider = true } label: {
            Image(systemName: "plus")
              .font(.headline.weight(.semibold))
              .frame(minWidth: 42, minHeight: 42)
              .contentShape(Circle())
              .magpieFloatingControl()
          }
          .accessibilityLabel("添加供应商")
          .accessibilityIdentifier("magpie.native.providers.add")
        }
      }
    }
    .refreshable { await page.load() }
    .task { await page.load() }
    .sheet(isPresented: $editingWebAppearance) {
      if let appearance = page.settingsAppearance {
        NativeWebAppearanceEditor(page: page, current: appearance) { editingWebAppearance = false }
          .magpieSheet()
      }
    }
    .sheet(isPresented: $addProvider) {
      NativeProviderAddSheet(page: page)
        .magpieSheet()
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
    }
    .confirmationDialog("确认删除此项目？", isPresented: $showingDelete, titleVisibility: .visible) {
      Button("删除", role: .destructive) {
        guard let deleteTarget else { return }
        Task { await page.remove(deleteTarget) }
      }
      Button("取消", role: .cancel) { deleteTarget = nil }
    } message: {
      Text("此操作将提交给当前 Magpie 实例，并沿用其原有删除规则。")
    }
    .confirmationDialog(artifactAction?.action.label ?? "确认操作", isPresented: Binding(
      get: { artifactAction != nil }, set: { if !$0 { artifactAction = nil } }
    ), titleVisibility: .visible) {
      if let request = artifactAction {
        Button(request.action.label, role: request.action == .delete || request.action == .unshare ? .destructive : nil) {
          artifactAction = nil
          Task { await performArtifactAction(request) }
        }
      }
      Button("取消", role: .cancel) { artifactAction = nil }
    } message: {
      Text(artifactAction?.action.explanation ?? "")
    }
    .confirmationDialog(sessionAction?.action.title ?? "确认会话操作", isPresented: Binding(
      get: { sessionAction != nil }, set: { if !$0 { sessionAction = nil } }
    ), titleVisibility: .visible) {
      if let request = sessionAction {
        Button(request.action.label, role: request.action.destructive ? .destructive : nil) {
          sessionAction = nil
          Task { await performSessionAction(request.action) }
        }
      }
      Button("取消", role: .cancel) { sessionAction = nil }
    } message: {
      Text(sessionAction?.action.message ?? "")
    }
    .sheet(isPresented: Binding(get: { artifactLink != nil }, set: { if !$0 { artifactLink = nil } }), onDismiss: {
      artifactLink = nil
      artifactLinkTitle = ""
      Task { await page.load() }
    }) {
      if let artifactLink {
        NativeArtifactLinkSheet(title: artifactLinkTitle, url: artifactLink)
          .magpieSheet()
          .presentationDetents([.medium])
          .presentationDragIndicator(.visible)
      }
    }
    .alert("Magpie", isPresented: Binding(get: { page.notice != nil || page.error != nil }, set: { if !$0 { page.dismissNotice() } })) {
      Button("好", role: .cancel) { page.dismissNotice() }
    } message: {
      Text(page.notice ?? page.error ?? "")
    }
    .onDisappear {
      sessionSearchGeneration = UUID()
      sessionQuery = ""
      sessionSearchHits = nil
      isSearchingSessions = false
    }
  }

  private func performSessionAction(_ action: NativeSessionAction) async {
    switch action {
    case .delete(let record): await page.deleteSession(record)
    case .restore(let record): await page.restoreSession(record)
    case .purge(let record): await page.purgeSession(record)
    case .clearRecordings: await page.setSessionRecording(false, clear: true)
    }
  }

  private func performArtifactAction(_ request: NativeArtifactActionRequest) async {
    let id = request.artifactID
    switch request.action {
    case .share:
      if let link = await page.createArtifactLink(action: "share", id: id) {
        artifactLinkTitle = "公开分享链接"
        artifactLink = link
      }
    case .ownerLink:
      if let link = await page.createArtifactLink(action: "owner-link", id: id) {
        artifactLinkTitle = "一次性所有者链接"
        artifactLink = link
      }
    case .unshare:
      await page.unshareArtifact(id: id)
    case .delete:
      await page.deleteArtifact(id: id)
    }
  }

  private var intro: some View {
    VStack(alignment: .leading, spacing: 6) {
      HStack(spacing: 9) {
        Image(systemName: page.page.symbol)
          .font(.headline.weight(.semibold))
          .foregroundStyle(Color.accentColor)
          .frame(width: 38, height: 38)
          .background(Color.accentColor.opacity(0.11), in: RoundedRectangle(cornerRadius: 13, style: .continuous))
        VStack(alignment: .leading, spacing: 2) {
          Text(page.page.sectionTitle).font(.caption.weight(.semibold)).foregroundStyle(.secondary)
          Text(page.page.title).font(.title3.bold()).accessibilityAddTraits(.isHeader)
        }
        Spacer()
        if page.isLoading { ProgressView().controlSize(.small) }
      }
      Text(page.page.nativeDescription)
        .font(.subheadline)
        .foregroundStyle(.secondary)
        .fixedSize(horizontal: false, vertical: true)
    }
    .padding(15)
    .magpieGlassSurface(in: RoundedRectangle(cornerRadius: 21, style: .continuous))
  }

  private var librarySectionPicker: some View {
    ScrollView(.horizontal, showsIndicators: false) {
      HStack(spacing: 8) {
        ForEach(page.librarySections) { section in
          Button {
            let previous = page.librarySection
            page.librarySection = section.id
            if previous != section.id {
              Task { await page.load() }
            }
          } label: {
            Text(section.title)
              .font(.caption.weight(.semibold))
              .padding(.horizontal, 13)
              .frame(minHeight: 36)
              .foregroundStyle(page.librarySection == section.id ? Color.white : Color.primary)
              .background(page.librarySection == section.id ? Color.accentColor : Color.clear, in: Capsule())
              .magpieGlassOverlay(in: Capsule())
          }
          .buttonStyle(.plain)
          .accessibilityIdentifier("magpie.native.library.section.\(section.id)")
          .accessibilityAddTraits(page.librarySection == section.id ? .isSelected : [])
        }
      }
      .padding(.vertical, 2)
    }
    .accessibilityIdentifier("magpie.native.library.sections")
    .accessibilityLabel("资源库类别")
  }

  private var maskingSummaryCard: some View {
    VStack(alignment: .leading, spacing: 10) {
      Picker("脱敏统计周期", selection: Binding(
        get: { page.maskingPeriod },
        set: { period in Task { await page.selectMaskingPeriod(period) } }
      )) {
        ForEach(NativeMaskingPeriod.allCases, id: \.self) { period in
          Text(period.title).tag(period)
        }
      }
      .pickerStyle(.segmented)
      .disabled(page.isLoading)
      .accessibilityIdentifier("magpie.native.masking.period")
      if let activity = page.maskingActivity {
        let summary = activity.summary
        VStack(alignment: .leading, spacing: 10) {
          HStack {
            Text("\(activity.period.title)脱敏活动").font(.headline)
            Spacer()
            Text("聚合统计").font(.caption).foregroundStyle(.secondary)
          }
          NativeMaskingTrendCard(activity: activity, metric: $maskingMetric)
          Divider()
          LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 9) {
            usageMetric("涉及请求", summary.requests, "magpie.native.masking.requests")
            usageMetric("替换次数", summary.values, "magpie.native.masking.values")
            usageMetric("不同值", summary.distinct, "magpie.native.masking.distinct")
            usageMetric("警告放行", summary.warned, "magpie.native.masking.warned")
            usageMetric("未读取图片", summary.unread, "magpie.native.masking.unread")
            usageMetric("拦截请求", summary.blocked, "magpie.native.masking.blocked")
            usageMetric("恢复占位符", summary.putBack, "magpie.native.masking.put-back")
            usageMetric("未恢复占位符", summary.notPutBack, "magpie.native.masking.not-put-back")
          }
        }
        .padding(14)
        .magpieGlassSurface(in: RoundedRectangle(cornerRadius: 19, style: .continuous))
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("magpie.native.masking.summary")
      }
    }
  }

  @ViewBuilder
  private var maskingSummaryStatus: some View {
    if page.maskingActivity == nil {
      Label("脱敏汇总或逐日数据与所选周期不符，未展示原始响应。", systemImage: "exclamationmark.shield")
        .font(.caption).foregroundStyle(.secondary)
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .magpieGlassSurface(in: RoundedRectangle(cornerRadius: 17, style: .continuous))
    } else {
      Label("仅显示按服务端日期汇总的计数。原生页不保留占位符、原值或请求正文，也不请求脱敏明细。", systemImage: "lock.shield")
        .font(.caption2).foregroundStyle(.secondary)
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .magpieGlassSurface(in: RoundedRectangle(cornerRadius: 15, style: .continuous))
    }
  }

  private var usageCalendarActions: some View {
    ViewThatFits(in: .horizontal) {
      HStack(spacing: 22) {
        usageHeatmapButton
        usageRecapButton
      }
      .fixedSize(horizontal: true, vertical: false)
      VStack(alignment: .leading, spacing: 8) {
        usageHeatmapButton
        usageRecapButton
      }
    }
    .sheet(item: $page.usageCalendarOwner) { owner in
      Group {
        switch owner.kind {
        case .heatmap:
          NativeUsageHeatmapView(load: { await page.usageHeatmap(for: owner) }, openRequests: { day in
            page.openDayRequests(day, calendar: owner)
          })
        case .recap:
          NativeUsageRecapView(load: { year in await page.usageRecap(year: year, for: owner) }, openRequests: { report in
            page.openBusiestDay(report, calendar: owner)
          })
        }
      }
      .magpieSheet()
      .sheet(item: $page.usageDayRequest) { day in
        NativeUsageRequestsView(page: page, periodTitle: day.date, dayRequest: day)
          .magpieSheet()
      }
    }
  }

  private var usageRecapButton: some View {
    Button { page.openUsageCalendar(.recap) } label: {
      Label("年度回顾", systemImage: "calendar.badge.clock")
        .font(.subheadline.weight(.semibold)).frame(minHeight: 44)
    }
    .disabled(!page.canOpenUsageRequests)
    .accessibilityHint("查看年度调用、Token、活跃天数与最繁忙日期，不切换概览周期")
    .accessibilityIdentifier("magpie.native.usage.recap.open")
  }

  private var usageHeatmapButton: some View {
    Button { page.openUsageCalendar(.heatmap) } label: {
      Label("用量热力图", systemImage: "calendar")
        .font(.subheadline.weight(.semibold)).frame(minHeight: 44)
    }
    .disabled(!page.canOpenUsageRequests)
    .accessibilityHint("只在打开时读取最近 53 周的每日调用与含缓存 Token，不使用概览周期")
    .accessibilityIdentifier("magpie.native.usage.heatmap.open")
  }

  private var usageSummaryCard: some View {
    VStack(alignment: .leading, spacing: 10) {
      Picker("统计周期", selection: Binding(
        get: { page.usagePeriod },
        set: { period in Task { await page.selectUsagePeriod(period) } }
      )) {
        Text("今天").tag("today")
        Text("7 天").tag("7d")
        Text("30 天").tag("30d")
        Text("全部").tag("all")
      }
      .pickerStyle(.segmented)
      .disabled(page.isLoading)
      .accessibilityIdentifier("magpie.native.usage.period")
      Group {
        if let summary = page.usageSummary {
          VStack(alignment: .leading, spacing: 10) {
            HStack {
              Text(Self.usagePeriodTitle(summary.period)).font(.headline)
                .accessibilityIdentifier("magpie.native.usage.period-title")
              Spacer()
              if let trend = page.usageTrend, trend.period == summary.period,
                 summary.period == page.usagePeriod, !page.isLoading {
                Button { page.showingUsageBreakdown = true } label: {
                  Label("分时明细", systemImage: "list.bullet.rectangle")
                    .font(.subheadline.weight(.semibold)).frame(minHeight: 44)
                }
                .accessibilityHint("按时段对照调用、错误和 Token 用量")
                .accessibilityIdentifier("magpie.native.usage.breakdown.open")
                .sheet(isPresented: $page.showingUsageBreakdown) {
                  NativeUsageBreakdown(summary: summary, trend: trend,
                                       periodTitle: Self.usagePeriodTitle(trend.period))
                    .magpieSheet()
                }
              } else {
                Text("暂无分时明细").font(.caption).foregroundStyle(.secondary)
              }
            }
            if summary.period == page.usagePeriod {
              Button { page.showingUsageRequests = true } label: {
                Label("逐请求明细", systemImage: "list.bullet.rectangle.portrait")
                  .font(.subheadline.weight(.semibold)).frame(minHeight: 44)
              }
              .disabled(!page.canOpenUsageRequests)
              .accessibilityHint("点按后按需读取上游单次调用记录；与汇总、分时和排行分开，每次最多读取 100 条")
              .accessibilityIdentifier("magpie.native.usage.requests.open")
              .sheet(isPresented: $page.showingUsageRequests, onDismiss: page.invalidateUsageRequests) {
                NativeUsageRequestsView(page: page, periodTitle: Self.usagePeriodTitle(summary.period))
                  .magpieSheet()
              }
              usageCalendarActions
            }
            Button { page.showingUsageRanking = true } label: {
              Label("用量排行", systemImage: "chart.bar.xaxis")
                .font(.subheadline.weight(.semibold)).frame(minHeight: 44)
            }
            .disabled(page.isLoading || summary.period != page.usagePeriod)
            .accessibilityHint("按供应商或模型对照调用与 Token 聚合，不是逐请求日志")
            .accessibilityIdentifier("magpie.native.usage.ranking.open")
            .sheet(isPresented: $page.showingUsageRanking) {
              NativeUsageRankingView(ranking: page.usageRanking, summary: summary,
                                     periodTitle: Self.usagePeriodTitle(summary.period))
                .magpieSheet()
            }
            NativeUsageTokenOverview(
              summary: summary, trend: page.usageTrend,
              selectedTrendIndex: $page.usageTokenTrendSelection
            )
            Divider()
            NativeSummaryMetrics(items: [
              ("调用", summary.calls, "magpie.native.usage.calls"),
              ("错误", summary.errors, "magpie.native.usage.errors"),
              ("重试后成功", summary.retried, "magpie.native.usage.retried"),
              ("已取消", summary.canceled, "magpie.native.usage.canceled"),
              ("循环错误", summary.loops, "magpie.native.usage.loops"),
              ("缓存未知调用", summary.cacheUnknownCalls, "magpie.native.usage.cache-unknown-calls"),
              ("输入 token", summary.input, "magpie.native.usage.input"),
              ("输出 token", summary.output, "magpie.native.usage.output"),
              ("缓存读取", summary.cacheRead, "magpie.native.usage.cache-read"),
              ("缓存写入", summary.cacheWrite, "magpie.native.usage.cache-write"),
              ("缓存写入（5 分钟）", summary.cacheWriteFiveMinute, "magpie.native.usage.cache-write-5m"),
              ("缓存写入（1 小时）", summary.cacheWrite1h, "magpie.native.usage.cache-write-1h"),
              ("推理 token", summary.reasoning, "magpie.native.usage.reasoning")
            ])
            cacheHitRateMetric(summary)
          }
          .padding(14)
          .magpieGlassSurface(in: RoundedRectangle(cornerRadius: 19, style: .continuous))
        }
      }
      if let trend = page.usageTrend {
        usageTrendCard(trend)
      }
    }
  }

  private func usageTrendCard(_ trend: NativeUsageTrend) -> some View {
    VStack(alignment: .leading, spacing: 8) {
      HStack {
        Text("调用趋势").font(.headline)
        Spacer()
        Text(trend.bucketTitle)
          .font(.caption).foregroundStyle(.secondary)
      }
      Text("\(trend.points.count) 个时间段 · \(trend.totalCalls) 次调用 · \(trend.totalErrors) 次错误")
        .font(.caption).foregroundStyle(.secondary)
      ScrollView(.horizontal, showsIndicators: false) {
        HStack(alignment: .bottom, spacing: 4) {
          ForEach(trend.points) { point in
            VStack(spacing: 4) {
              Capsule()
                .fill(Color.accentColor.opacity(point.calls == 0 ? 0.25 : 0.85))
                .frame(width: 17, height: trend.peakCalls == 0 ? 2 : max(2, CGFloat(point.calls) / CGFloat(trend.peakCalls) * 56))
              if trend.points.count <= 14 || point.index == 0 || point.index == trend.points.count - 1 {
                Text(point.label)
                  .font(.system(size: 9, weight: .regular, design: .rounded))
                  .foregroundStyle(.secondary)
                  .lineLimit(1)
              }
            }
            .frame(width: 32, height: 78, alignment: .bottom)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("\(point.label)：\(point.calls) 次调用，\(point.errors) 次错误")
            .accessibilityIdentifier("magpie.native.usage.trend.point.\(point.index)")
          }
        }
        .padding(.horizontal, 2)
      }
      .frame(height: 86)
      HStack {
        Text("缓存趋势").font(.subheadline.weight(.semibold))
        Spacer()
        HStack(spacing: 8) {
          Label("读取", systemImage: "circle.fill").foregroundStyle(.green)
          Label("5 分钟", systemImage: "circle.fill").foregroundStyle(.orange)
          Label("1 小时", systemImage: "circle.fill").foregroundStyle(.purple)
        }
        .font(.caption2)
      }
      Text("缓存读写按各自峰值缩放；仅显示聚合 token 数")
        .font(.caption2).foregroundStyle(.secondary)
      ScrollView(.horizontal, showsIndicators: false) {
        HStack(alignment: .bottom, spacing: 4) {
          ForEach(trend.points) { point in
            VStack(spacing: 4) {
              HStack(alignment: .bottom, spacing: 1) {
                Capsule()
                  .fill(Color.green.opacity(point.cacheRead == 0 ? 0.25 : 0.85))
                  .frame(width: 5, height: trend.peakCacheRead == 0 ? 2 : max(2, CGFloat(point.cacheRead) / CGFloat(trend.peakCacheRead) * 40))
                Capsule()
                  .fill(Color.orange.opacity(point.cacheWriteFiveMinute == 0 ? 0.25 : 0.85))
                  .frame(width: 5, height: trend.peakCacheWriteFiveMinute == 0 ? 2 : max(2, CGFloat(point.cacheWriteFiveMinute) / CGFloat(trend.peakCacheWriteFiveMinute) * 40))
                Capsule()
                  .fill(Color.purple.opacity(point.cacheWrite1h == 0 ? 0.25 : 0.85))
                  .frame(width: 5, height: trend.peakCacheWrite1h == 0 ? 2 : max(2, CGFloat(point.cacheWrite1h) / CGFloat(trend.peakCacheWrite1h) * 40))
              }
              .frame(width: 18, height: 44, alignment: .bottom)
              if trend.points.count <= 14 || point.index == 0 || point.index == trend.points.count - 1 {
                Text(point.label)
                  .font(.system(size: 9, weight: .regular, design: .rounded))
                  .foregroundStyle(.secondary)
                  .lineLimit(1)
              }
            }
            .frame(width: 32, height: 66, alignment: .bottom)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("\(point.label)：缓存读取 \(point.cacheRead)，5 分钟写入 \(point.cacheWriteFiveMinute)，1 小时写入 \(point.cacheWrite1h) token")
            .accessibilityIdentifier("magpie.native.usage.trend.cache.point.\(point.index)")
          }
        }
        .padding(.horizontal, 2)
      }
      .frame(height: 74)
    }
    .padding(13)
    .magpieGlassSurface(in: RoundedRectangle(cornerRadius: 17, style: .continuous))
    .accessibilityElement(children: .contain)
    .accessibilityIdentifier("magpie.native.usage.trend")
  }

  @ViewBuilder
  private var usageSummaryStatus: some View {
    if page.usageSummary == nil {
      Label("用量响应未通过安全校验，未展示原始数据。", systemImage: "exclamationmark.shield")
        .font(.caption).foregroundStyle(.secondary)
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .magpieGlassSurface(in: RoundedRectangle(cornerRadius: 17, style: .continuous))
    } else {
      Label("仅显示调用、token 和缓存计数；账户、密钥、路径、成本、正文与请求明细不会进入此页。", systemImage: "lock.shield")
        .font(.caption2).foregroundStyle(.secondary)
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .magpieGlassSurface(in: RoundedRectangle(cornerRadius: 15, style: .continuous))
    }
  }

  private func cacheHitRateMetric(_ summary: NativeUsageAdminSummary) -> some View {
    VStack(alignment: .leading, spacing: 5) {
      Text("缓存命中率").font(.caption).foregroundStyle(.secondary)
      Text(summary.formattedCacheHitRate())
        .font(.title3.weight(.semibold)).monospacedDigit()
      if summary.cachePrompt > 0 {
        Text("参与统计的提示 token：\(summary.cachePrompt.formatted())")
          .font(.caption2).foregroundStyle(.secondary)
      } else {
        Text("暂无可统计的提示 token")
          .font(.caption2).foregroundStyle(.secondary)
      }
      if summary.cacheUnknownCalls > 0 {
        Text("已排除 \(summary.cacheUnknownCalls.formatted()) 次缓存用量未知的调用")
          .font(.caption2).foregroundStyle(.secondary)
      }
    }
    .frame(maxWidth: .infinity, alignment: .leading)
    .padding(11)
    .background(Color.primary.opacity(0.045), in: RoundedRectangle(cornerRadius: 13, style: .continuous))
    .accessibilityElement(children: .combine)
    .accessibilityIdentifier("magpie.native.usage.cache-hit-rate")
  }

  private func usageMetric(_ title: String, _ value: Int, _ identifier: String) -> some View {
    VStack(alignment: .leading, spacing: 4) {
      Text(title).font(.caption).foregroundStyle(.secondary)
      Text(value.formatted()).font(.title3.weight(.semibold)).monospacedDigit()
    }
    .frame(maxWidth: .infinity, alignment: .leading)
    .padding(11)
    .magpieGlassOverlay(in: RoundedRectangle(cornerRadius: 13, style: .continuous))
    .accessibilityElement(children: .combine)
    .accessibilityIdentifier(identifier)
  }

  private static func usagePeriodTitle(_ period: String) -> String {
    switch period {
    case "today": return "今日"
    case "7d": return "近 7 日"
    case "30d": return "近 30 日"
    case "all": return "全部"
    default: return "用量"
    }
  }

  private var metricGrid: some View {
    LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 9) {
      ForEach(page.metrics.indices, id: \.self) { index in
        let metric = page.metrics[index]
        VStack(alignment: .leading, spacing: 5) {
          Text(metric.0).font(.caption).foregroundStyle(.secondary).lineLimit(1)
          Text(metric.1).font(.headline.monospacedDigit()).lineLimit(2).minimumScaleFactor(0.8)
        }
        .frame(maxWidth: .infinity, minHeight: 66, alignment: .leading)
        .padding(.horizontal, 13)
        .magpieGlassSurface(in: RoundedRectangle(cornerRadius: 17, style: .continuous))
      }
    }
    .accessibilityIdentifier("magpie.native.\(page.page.rawValue).metrics")
  }

  private func gatewayNetworkCard(_ settings: NativeGatewaySettings) -> some View {
    VStack(alignment: .leading, spacing: 8) {
      Label("网关网络状态", systemImage: "point.3.connected.trianglepath.dotted")
        .font(.subheadline.weight(.semibold))
      if !settings.address.isEmpty {
        LabeledContent("地址", value: settings.address)
          .font(.caption)
          .textSelection(.disabled)
      }
      if let port = settings.port {
        LabeledContent("端口", value: String(port)).font(.caption)
      }
      LabeledContent("LAN 共享", value: settings.lan ? "开启" : "关闭").font(.caption)
      LabeledContent("HTTPS / TLS", value: settings.https ? "HTTPS" : "HTTP").font(.caption)
      if settings.mtls {
        LabeledContent("客户端证书", value: "mTLS 已启用").font(.caption)
      }
      LabeledContent("CORS 来源", value: "\(settings.corsOriginCount) 项").font(.caption)
      if settings.onNetwork || settings.lan {
        LabeledContent("来源 IP 限制", value: settings.allowIPsOverridden ? "由 MAGPIE_ALLOW_IPS 控制" : (settings.allowIPCount == 0 ? "未限制" : "\(settings.allowIPCount) 项")).font(.caption)
      }
      if settings.addressOverridden {
        Label("网关地址由 MAGPIE_ADDR 控制", systemImage: "lock.fill")
          .font(.caption2).foregroundStyle(.secondary)
      }
      if settings.inContainer {
        Label("网关运行于容器网络", systemImage: "shippingbox")
          .font(.caption2).foregroundStyle(.secondary)
      }
      Text("以上为只读状态。端口、LAN、CORS、来源 IP 和证书设置仍使用完整原版管理页及其确认流程。")
        .font(.caption2).foregroundStyle(.secondary)
        .fixedSize(horizontal: false, vertical: true)
    }
    .padding(13)
    .magpieGlassSurface(in: RoundedRectangle(cornerRadius: 17, style: .continuous))
  }

  private func gatewayUsageVisibilityCard(hidden: Bool, invalid: Bool) -> some View {
    VStack(alignment: .leading, spacing: 8) {
      HStack {
        Label("原版密钥用量线", systemImage: "chart.line.uptrend.xyaxis")
          .font(.subheadline.weight(.semibold))
        Spacer()
        Text(invalid ? "未知" : (hidden ? "已隐藏" : "显示中"))
          .font(.caption.weight(.medium))
          .foregroundStyle(invalid ? .orange : .secondary)
      }
      if invalid {
        Label("上游返回的用量可见性不是合法布尔值。", systemImage: "exclamationmark.shield")
          .font(.caption2).foregroundStyle(.orange)
      }
      Text("这里只读显示完整原版 Gateway 页的用量线偏好；原生摘要不会加载用量或消费明细，修改仍通过原版页面完成。")
        .font(.caption2).foregroundStyle(.secondary)
        .fixedSize(horizontal: false, vertical: true)
    }
    .padding(13)
    .magpieGlassSurface(in: RoundedRectangle(cornerRadius: 17, style: .continuous))
    .accessibilityIdentifier("magpie.native.gateway.usage-visibility")
  }

  private func gatewayAccountGroupCard(_ summary: NativeGatewayAccountGroupSummary) -> some View {
    VStack(alignment: .leading, spacing: 9) {
      HStack {
        Label("账户组摘要", systemImage: "person.3")
          .font(.subheadline.weight(.semibold))
        Spacer()
        Text("只读").font(.caption).foregroundStyle(.secondary)
      }
      LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 8) {
        LabeledContent("账户组", value: "\(summary.groupCount) 个")
          .font(.caption)
        LabeledContent("账户条目", value: "\(summary.memberCount) 项")
          .font(.caption)
      }
      if summary.invalid {
        Label("部分账户组元数据未通过安全校验，计数可能不完整。", systemImage: "exclamationmark.shield")
          .font(.caption2).foregroundStyle(.orange)
      }
      Text("账户组名称、ID 和账户条目不会进入原生状态；编辑、保存和删除仍使用完整原版页面。")
        .font(.caption2).foregroundStyle(.secondary)
        .fixedSize(horizontal: false, vertical: true)
    }
    .padding(13)
    .magpieGlassSurface(in: RoundedRectangle(cornerRadius: 17, style: .continuous))
    .accessibilityIdentifier("magpie.native.gateway.account-groups.summary")
  }

  private var filteredGatewayKeys: [NativeGatewayKey] {
    let query = search.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !query.isEmpty else { return page.gatewayKeys }
    return page.gatewayKeys.filter {
      $0.name.localizedCaseInsensitiveContains(query) || $0.id.localizedCaseInsensitiveContains(query)
    }
  }

  private var gatewayKeyList: some View {
    VStack(alignment: .leading, spacing: 10) {
      if let settings = page.gatewaySettings { gatewayNetworkCard(settings) }
      if let usage = page.gatewayUsageHidden {
        gatewayUsageVisibilityCard(hidden: usage.hidden, invalid: usage.invalid)
      }
      if let accountGroups = page.gatewayAccountGroupSummary {
        gatewayAccountGroupCard(accountGroups)
      }
      HStack {
        Text("调用密钥").font(.headline)
        Spacer()
        Text("\(filteredGatewayKeys.count) 项").font(.caption).foregroundStyle(.secondary)
        NativeGatewayAddKeyButton(page: page)
      }
      HStack(spacing: 9) {
        Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
        TextField("搜索网关密钥", text: $search)
          .textInputAutocapitalization(.never)
          .autocorrectionDisabled()
          .accessibilityIdentifier("magpie.native.gateway.search")
      }
      .padding(.horizontal, 12)
      .frame(minHeight: 46)
      .magpieGlassSurface(in: RoundedRectangle(cornerRadius: 15, style: .continuous))
      if filteredGatewayKeys.isEmpty {
        NativeUnavailableView {
          Label(page.gatewayKeys.isEmpty ? "尚无网关调用密钥" : "没有匹配的密钥", systemImage: "key.horizontal")
        } description: {
          Text("密钥原文不会从列表载入；可用上方新建。轮换、权限编辑和网络设置仍通过完整原版页操作。")
        } actions: {
          EmptyView()
        }
        .padding(.top, 20)
      } else {
        ForEach(filteredGatewayKeys) { key in
          NativeGatewayKeyRow(page: page, key: key)
        }
      }
      Text("原始密钥、权限范围、限额、账户组和网络暴露设置不会显示在通用详情中。")
        .font(.caption)
        .foregroundStyle(.secondary)
        .padding(.top, 2)
    }
  }

  private var matchingLibraryServers: [NativeAdminRecord] {
    let query = search.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !query.isEmpty else { return page.records }
    return page.records.filter { $0.title.localizedCaseInsensitiveContains(query) }
  }

  private var libraryServersList: some View {
    VStack(alignment: .leading, spacing: 10) {
      HStack {
        Text("MCP 服务概览").font(.headline)
        Spacer()
        Text("\(matchingLibraryServers.count) 项").font(.caption).foregroundStyle(.secondary)
      }
      Text("只显示服务名、传输类型、Agent 数量和本机状态；不读取 command、参数、环境变量、URL、headers 或 OAuth 配置。")
        .font(.caption).foregroundStyle(.secondary)
        .fixedSize(horizontal: false, vertical: true)
      HStack(spacing: 9) {
        Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
        TextField("搜索 MCP 服务名称", text: $search)
          .textInputAutocapitalization(.never)
          .autocorrectionDisabled()
          .accessibilityIdentifier("magpie.native.library.servers.search")
      }
      .padding(.horizontal, 12)
      .frame(minHeight: 44)
      .magpieGlassSurface(in: RoundedRectangle(cornerRadius: 15, style: .continuous))
      if page.libraryServersIncomplete {
        Label("部分 MCP 项目未通过安全校验，已跳过不安全或不兼容行。", systemImage: "exclamationmark.shield")
          .font(.caption).foregroundStyle(.orange)
          .accessibilityIdentifier("magpie.native.library.servers.incomplete")
      }
      if matchingLibraryServers.isEmpty {
        NativeUnavailableView {
          Label(page.records.isEmpty ? "没有可显示的 MCP 服务" : "没有匹配的服务", systemImage: "server.rack")
        } description: {
          Text("原生列表只保留经验证的服务元数据；其余配置仍可从完整原版页面查看。")
        } actions: { EmptyView() }
      } else {
        ForEach(matchingLibraryServers) { record in
          NavigationLink {
            NativeAdminRecordDetail(page: page, record: record)
          } label: {
            VStack(alignment: .leading, spacing: 5) {
              Text(record.title).font(.subheadline.weight(.semibold)).foregroundStyle(.primary)
              if !record.subtitle.isEmpty {
                Text(record.subtitle).font(.caption).foregroundStyle(.secondary).lineLimit(2)
              }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(12)
            .contentShape(Rectangle())
            .magpieGlassSurface(in: RoundedRectangle(cornerRadius: 16, style: .continuous))
          }
          .buttonStyle(.plain)
          .accessibilityIdentifier("magpie.native.library.servers.row.\(record.id)")
        }
      }
    }
    .accessibilityElement(children: .contain)
    .accessibilityIdentifier("magpie.native.library.servers.summary")
  }

  private var matchingLibraryHooks: [NativeAdminRecord] {
    let query = search.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !query.isEmpty else { return page.records }
    return page.records.filter { $0.title.localizedCaseInsensitiveContains(query) }
  }

  private var matchingLibraryFoundServers: [NativeAdminRecord] {
    let query = search.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !query.isEmpty else { return page.records }
    return page.records.filter { $0.title.localizedCaseInsensitiveContains(query) }
  }

  private var libraryFoundServersList: some View {
    VStack(alignment: .leading, spacing: 10) {
      HStack {
        Text("Agent 中发现的 MCP").font(.headline)
        Spacer()
        Text("\(matchingLibraryFoundServers.count) 项").font(.caption).foregroundStyle(.secondary)
      }
      Text("仅显示 Agent 本机配置中发现的服务名称、传输方式和出现数量，不读取命令、URL、环境变量、headers 或工具配置；不会导入或修改服务。")
        .font(.caption).foregroundStyle(.secondary)
        .fixedSize(horizontal: false, vertical: true)
      HStack(spacing: 9) {
        Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
        TextField("搜索发现的 MCP 服务", text: $search)
          .textInputAutocapitalization(.never)
          .autocorrectionDisabled()
          .accessibilityIdentifier("magpie.native.library.found-servers.search")
      }
      .padding(.horizontal, 12)
      .frame(minHeight: 44)
      .magpieGlassSurface(in: RoundedRectangle(cornerRadius: 15, style: .continuous))
      if (page.value as? [String: Any])?["invalid"] as? Bool == true {
        Label("部分发现项未通过安全校验，已跳过不兼容行。", systemImage: "exclamationmark.shield")
          .font(.caption).foregroundStyle(.orange)
      }
      if matchingLibraryFoundServers.isEmpty {
        NativeUnavailableView {
          Label(page.records.isEmpty ? "没有可显示的发现项" : "没有匹配的发现项", systemImage: "magnifyingglass")
        } description: {
          Text("这里只读显示基础元数据；完整配置仍由受控原版页面管理。")
        } actions: { EmptyView() }
      } else {
        ForEach(matchingLibraryFoundServers) { record in
          NavigationLink {
            NativeAdminRecordDetail(page: page, record: record)
          } label: {
            VStack(alignment: .leading, spacing: 5) {
              Text(record.title).font(.subheadline.weight(.semibold)).foregroundStyle(.primary)
              if !record.subtitle.isEmpty {
                Text(record.subtitle).font(.caption).foregroundStyle(.secondary).lineLimit(2)
              }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(12)
            .contentShape(Rectangle())
            .magpieGlassSurface(in: RoundedRectangle(cornerRadius: 16, style: .continuous))
          }
          .buttonStyle(.plain)
          .accessibilityIdentifier("magpie.native.library.found-servers.row.\(record.id)")
        }
      }
    }
    .accessibilityElement(children: .contain)
    .accessibilityIdentifier("magpie.native.library.found-servers.summary")
  }

  private var matchingLibraryFoundSkills: [NativeAdminRecord] {
    let query = search.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !query.isEmpty else { return page.records }
    return page.records.filter { $0.title.localizedCaseInsensitiveContains(query) }
  }

  private var matchingLibraryFoundHooks: [NativeAdminRecord] {
    let query = search.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !query.isEmpty else { return page.records }
    return page.records.filter { $0.title.localizedCaseInsensitiveContains(query) }
  }

  private var libraryEnvRows: [NativeAdminRecord] {
    let rows = page.records
    let query = search.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !query.isEmpty else { return rows }
    return rows.filter { $0.title.localizedCaseInsensitiveContains(query) }
  }

  private var librarySubagentsRows: [NativeAdminRecord] {
    let query = search.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !query.isEmpty else { return page.records }
    return page.records.filter { $0.title.localizedCaseInsensitiveContains(query) }
  }

  private var libraryProjectsRows: [NativeAdminRecord] {
    let query = search.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !query.isEmpty else { return page.records }
    return page.records.filter { $0.title.localizedCaseInsensitiveContains(query) }
  }

  private var libraryCommandsRows: [NativeAdminRecord] {
    let query = search.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !query.isEmpty else { return page.records }
    return page.records.filter { $0.title.localizedCaseInsensitiveContains(query) }
  }

  private var librarySkillGroupsList: some View {
    let root = page.value as? [String: Any] ?? [:]
    let groupCount = NativeAdminPageModel.safeUsageCount(root["groupCount"]) ?? 0
    let membershipCount = NativeAdminPageModel.safeUsageCount(root["membershipCount"]) ?? 0
    return VStack(alignment: .leading, spacing: 10) {
      Text("技能分组摘要").font(.headline)
      Text("为避免展示可能含个人信息的自定义分组名或技能名，此处只显示分组和分配关系数量；不会修改分组。")
        .font(.caption).foregroundStyle(.secondary)
        .fixedSize(horizontal: false, vertical: true)
      if root["invalid"] as? Bool == true {
        Label("部分分组摘要未通过安全校验。", systemImage: "exclamationmark.shield")
          .font(.caption).foregroundStyle(.orange)
      }
      LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 9) {
        libraryMetric("分组数量", groupCount, "magpie.native.library.skill-groups.count")
        libraryMetric("技能分配", membershipCount, "magpie.native.library.skill-groups.memberships")
      }
      .padding(14)
      .magpieGlassSurface(in: RoundedRectangle(cornerRadius: 19, style: .continuous))
      .accessibilityElement(children: .contain)
      .accessibilityIdentifier("magpie.native.library.skill-groups.summary")
    }
  }

  private func libraryMetric(_ title: String, _ value: Int, _ id: String) -> some View {
    VStack(alignment: .leading, spacing: 4) {
      Text(title).font(.caption).foregroundStyle(.secondary)
      Text(value.formatted()).font(.title3.weight(.semibold)).monospacedDigit()
    }
    .frame(maxWidth: .infinity, alignment: .leading)
    .padding(11)
    .magpieGlassOverlay(in: RoundedRectangle(cornerRadius: 13, style: .continuous))
    .accessibilityElement(children: .combine)
    .accessibilityIdentifier(id)
  }

  private var librarySameNameSkillsList: some View {
    let root = page.value as? [String: Any] ?? [:]
    let entryCount = NativeAdminPageModel.safeUsageCount(root["entryCount"]) ?? 0
    let skillCount = NativeAdminPageModel.safeUsageCount(root["skillCount"]) ?? 0
    let agentCount = NativeAdminPageModel.safeUsageCount(root["agentCount"]) ?? 0
    let sameCount = NativeAdminPageModel.safeUsageCount(root["sameCount"]) ?? 0
    let manualCount = NativeAdminPageModel.safeUsageCount(root["manualCount"]) ?? 0
    return VStack(alignment: .leading, spacing: 10) {
      Text("重名技能聚合摘要").font(.headline)
      Text("同名技能可能含个人项目名称；只显示条目、技能和 Agent 计数，以及内容一致/手动调用计数，不显示技能名、正文或路径。")
        .font(.caption).foregroundStyle(.secondary)
        .fixedSize(horizontal: false, vertical: true)
      if root["invalid"] as? Bool == true {
        Label("部分重名技能元数据未通过安全校验。", systemImage: "exclamationmark.shield")
          .font(.caption).foregroundStyle(.orange)
      }
      LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 9) {
        libraryMetric("条目", entryCount, "magpie.native.library.same-name-skills.entries")
        libraryMetric("不同技能名", skillCount, "magpie.native.library.same-name-skills.names")
        libraryMetric("涉及 Agent", agentCount, "magpie.native.library.same-name-skills.agents")
        libraryMetric("内容一致", sameCount, "magpie.native.library.same-name-skills.same")
        libraryMetric("手动调用", manualCount, "magpie.native.library.same-name-skills.manual")
      }
      .padding(14)
      .magpieGlassSurface(in: RoundedRectangle(cornerRadius: 19, style: .continuous))
      .accessibilityElement(children: .contain)
      .accessibilityIdentifier("magpie.native.library.same-name-skills.summary")
    }
  }

  private func memoryActivityMetrics(_ stats: NativeMemoryStats) -> [NativeSummaryMetrics.Item] {
    guard stats.recordedDays > 0 else {
      return [("补录新增", stats.createdTotal, "magpie.native.library.memory.stats.created")]
    }
    return [
      ("新增", stats.createdTotal, "magpie.native.library.memory.stats.created"),
      ("更新", stats.updatedTotal, "magpie.native.library.memory.stats.updated"),
      ("清理", stats.cleanedTotal, "magpie.native.library.memory.stats.cleaned"),
      ("Agent 搜索", stats.searchTotal, "magpie.native.library.memory.stats.searches"),
      ("命中搜索", stats.foundTotal, "magpie.native.library.memory.stats.found"),
      ("返回记忆", stats.recalledTotal, "magpie.native.library.memory.stats.recalled")
    ]
  }

  private var libraryMemoryList: some View {
    let root = page.value as? [String: Any] ?? [:]
    let metrics: [(String, String, String)] = [
      ("记忆条目", "memoryCount", "magpie.native.library.memory.total"),
      ("启用", "activeCount", "magpie.native.library.memory.active"),
      ("候选", "candidateCount", "magpie.native.library.memory.candidates"),
      ("归档", "archivedCount", "magpie.native.library.memory.archived"),
      ("项目", "projectCount", "magpie.native.library.memory.projects"),
      ("建议", "suggestionCount", "magpie.native.library.memory.suggestions")
    ]
    return VStack(alignment: .leading, spacing: 10) {
      Text("记忆计数摘要").font(.headline)
      Text("记忆正文、名称、标签、来源和项目身份都不会进入此页；仅展示分类计数与摘要分发状态。此为独立只读摘要，不是记忆列表或编辑器。")
        .font(.caption).foregroundStyle(.secondary)
        .fixedSize(horizontal: false, vertical: true)
      if root["invalid"] as? Bool == true {
        Label("部分记忆数据未通过安全校验，计数可能不完整。", systemImage: "exclamationmark.shield")
          .font(.caption).foregroundStyle(.orange)
      }
      LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 9) {
        ForEach(metrics.indices, id: \.self) { index in
          let item = metrics[index]
          libraryMetric(item.0, NativeAdminPageModel.safeUsageCount(root[item.1]) ?? 0, item.2)
        }
        libraryMetric("摘要分发", root["digestEnabled"] as? Bool == true ? 1 : 0,
                      "magpie.native.library.memory.digest")
        libraryMetric("分发 Agent", NativeAdminPageModel.safeUsageCount(root["digestAgentCount"]) ?? 0,
                      "magpie.native.library.memory.digest-agents")
      }
      .padding(14)
      .magpieGlassSurface(in: RoundedRectangle(cornerRadius: 19, style: .continuous))
      .accessibilityElement(children: .contain)
      .accessibilityIdentifier("magpie.native.library.memory.summary")
      let activity = page.memoryActivity
      Picker("记忆统计周期", selection: Binding(
        get: { page.memoryActivity.period },
        set: { period in Task { await page.selectMemoryPeriod(period) } }
      )) {
        ForEach(NativeMemoryActivity.Period.allCases, id: \.self) { period in
          Text(period.title).tag(period)
        }
      }
      .pickerStyle(.segmented)
      .disabled(page.isLoading || !activity.isBound || activity.pending != nil)
      .accessibilityIdentifier("magpie.native.library.memory.period")
      if !activity.isBound {
        Label("页面已变化，请刷新记忆摘要后再查看活动统计。", systemImage: "arrow.clockwise")
          .font(.caption).foregroundStyle(.secondary)
      } else if activity.pending != nil {
        ProgressView("正在读取记忆统计…").font(.caption)
      } else if let stats = activity.stats {
        VStack(alignment: .leading, spacing: 10) {
          Text("\(activity.period.title)记忆活动").font(.headline)
          NativeMemoryRatesView(stats: stats)
          NativeSummaryMetrics(items: memoryActivityMetrics(stats))
          .padding(14)
          .magpieGlassSurface(in: RoundedRectangle(cornerRadius: 19, style: .continuous))
          Text("当前启用记忆：\(stats.active)；候选记忆：\(stats.candidates)；统计窗口内使用：\(stats.used)。")
            .font(.caption2).foregroundStyle(.secondary)
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("magpie.native.library.memory.stats")
      } else if !page.isLoading {
        Text("此周期的活动统计暂不可用，基础计数仍可查看。")
          .font(.caption).foregroundStyle(.secondary)
        Button("重试活动统计") { Task { await page.selectMemoryPeriod(nil) } }
          .buttonStyle(.bordered)
          .accessibilityIdentifier("magpie.native.library.memory.retry")
      }
      Label("上游 GET 会读取本机记忆以生成响应；原生页只保留计数并立即丢弃正文。首读可能迁移 legacy 数据或刷新索引缓存。", systemImage: "info.circle")
        .font(.caption2).foregroundStyle(.secondary)
    }
  }

  private var libraryAgentsList: some View {
    let root = page.value as? [String: Any] ?? [:]
    let values: [(String, String, String)] = [
      ("配置 Agent", "agentCount", "magpie.native.library.local-agents.total"),
      ("Instructions", "instructionsCount", "magpie.native.library.local-agents.instructions"),
      ("MCP", "mcpCount", "magpie.native.library.local-agents.mcp"),
      ("Skills", "skillsCount", "magpie.native.library.local-agents.skills"),
      ("项目 Skills", "projectSkillsCount", "magpie.native.library.local-agents.project-skills"),
      ("禁止远程 MCP", "noRemoteCount", "magpie.native.library.local-agents.no-remote"),
      ("禁止 SSE", "noSSECount", "magpie.native.library.local-agents.no-sse"),
      ("单工具禁用支持", "toolsOffCount", "magpie.native.library.local-agents.tools-off"),
      ("共享 Skills 关系", "sameSkillsCount", "magpie.native.library.local-agents.same-skills"),
      ("共享 MCP 关系", "sameMCPCount", "magpie.native.library.local-agents.same-mcp")
    ]
    return VStack(alignment: .leading, spacing: 10) {
      Text("本机 Agent 配置摘要").font(.headline)
      Text("只统计 Library 中 Agent 配置能力；不展示或保存 Agent 名称、配置路径、共享资源名或文件内容，也不会修改配置。")
        .font(.caption).foregroundStyle(.secondary)
        .fixedSize(horizontal: false, vertical: true)
      if root["invalid"] as? Bool == true {
        Label("部分 Agent 配置元数据未通过安全校验，统计可能不完整。", systemImage: "exclamationmark.shield")
          .font(.caption).foregroundStyle(.orange)
      }
      LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 9) {
        ForEach(values.indices, id: \.self) { index in
          let item = values[index]
          libraryMetric(item.0, NativeAdminPageModel.safeUsageCount(root[item.1]) ?? 0, item.2)
        }
      }
      .padding(14)
      .magpieGlassSurface(in: RoundedRectangle(cornerRadius: 19, style: .continuous))
      .accessibilityElement(children: .contain)
      .accessibilityIdentifier("magpie.native.library.local-agents.summary")
    }
  }

  private var libraryInstructionsList: some View {
    VStack(alignment: .leading, spacing: 10) {
      Text("指令配置摘要").font(.headline)
      Text("共享指令与每个 Agent 的指令正文不会载入原生状态；此处只显示存在性和启用计数，不展示名称、路径或文本。")
        .font(.caption).foregroundStyle(.secondary)
        .fixedSize(horizontal: false, vertical: true)
      if (page.value as? [String: Any])?["invalid"] as? Bool == true {
        Label("部分指令元数据未通过安全校验。", systemImage: "exclamationmark.shield")
          .font(.caption).foregroundStyle(.orange)
      }
      if let record = page.records.first {
        VStack(alignment: .leading, spacing: 5) {
          Text(record.title).font(.subheadline.weight(.semibold)).foregroundStyle(.primary)
          if !record.subtitle.isEmpty { Text(record.subtitle).font(.caption).foregroundStyle(.secondary) }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(12)
        .magpieGlassSurface(in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .accessibilityIdentifier("magpie.native.library.instructions.summary")
      } else {
        NativeUnavailableView {
          Label("指令元数据不可用", systemImage: "text.alignleft")
        } description: {
          Text("完整指令仍通过受控原版页面管理。")
        } actions: { EmptyView() }
      }
    }
  }

  private var libraryPluginsRows: [NativeAdminRecord] {
    let query = search.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !query.isEmpty else { return page.records }
    return page.records.filter { $0.title.localizedCaseInsensitiveContains(query) }
  }

  private var libraryPluginsList: some View {
    VStack(alignment: .leading, spacing: 10) {
      HStack {
        Text("插件资源元数据").font(.headline)
        Spacer()
        Text("\(libraryPluginsRows.count) 项").font(.caption).foregroundStyle(.secondary)
      }
      Text("仅显示安全插件名、版本、Agent 数量及技能/MCP/Hook/子智能体/扩展/命令计数；不会显示来源、描述、路径或检查错误，也不触发远程检查。")
        .font(.caption).foregroundStyle(.secondary)
        .fixedSize(horizontal: false, vertical: true)
      HStack(spacing: 9) {
        Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
        TextField("搜索插件名称", text: $search)
          .textInputAutocapitalization(.never)
          .autocorrectionDisabled()
          .accessibilityIdentifier("magpie.native.library.plugins.search")
      }
      .padding(.horizontal, 12)
      .frame(minHeight: 44)
      .magpieGlassSurface(in: RoundedRectangle(cornerRadius: 15, style: .continuous))
      if (page.value as? [String: Any])?["invalid"] as? Bool == true {
        Label("部分插件元数据未通过安全校验，已跳过不兼容行。", systemImage: "exclamationmark.shield")
          .font(.caption).foregroundStyle(.orange)
      }
      if libraryPluginsRows.isEmpty {
        NativeUnavailableView {
          Label("没有可显示的插件元数据", systemImage: "puzzlepiece.extension")
        } description: {
          Text("这里只读显示数量摘要；插件来源和正文由受控原版页面管理。")
        } actions: { EmptyView() }
      } else {
        ForEach(libraryPluginsRows) { record in
          VStack(alignment: .leading, spacing: 5) {
            Text(record.title).font(.subheadline.weight(.semibold)).foregroundStyle(.primary)
            if !record.subtitle.isEmpty {
              Text(record.subtitle).font(.caption).foregroundStyle(.secondary).lineLimit(3)
            }
          }
          .frame(maxWidth: .infinity, alignment: .leading)
          .padding(12)
          .magpieGlassSurface(in: RoundedRectangle(cornerRadius: 16, style: .continuous))
          .accessibilityIdentifier("magpie.native.library.plugins.row.\(record.id)")
        }
      }
    }
    .accessibilityElement(children: .contain)
    .accessibilityIdentifier("magpie.native.library.plugins.summary")
  }

  private var libraryCommandsList: some View {
    VStack(alignment: .leading, spacing: 10) {
      HStack {
        Text("斜杠命令元数据").font(.headline)
        Spacer()
        Text("\(libraryCommandsRows.count) 项").font(.caption).foregroundStyle(.secondary)
      }
      Text("仅显示命令名、分配的 Agent 数量及是否包含提示/说明；不会读取或显示命令正文，也不提供运行或编辑动作。")
        .font(.caption).foregroundStyle(.secondary)
        .fixedSize(horizontal: false, vertical: true)
      HStack(spacing: 9) {
        Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
        TextField("搜索命令名称", text: $search)
          .textInputAutocapitalization(.never)
          .autocorrectionDisabled()
          .accessibilityIdentifier("magpie.native.library.commands.search")
      }
      .padding(.horizontal, 12)
      .frame(minHeight: 44)
      .magpieGlassSurface(in: RoundedRectangle(cornerRadius: 15, style: .continuous))
      if (page.value as? [String: Any])?["invalid"] as? Bool == true {
        Label("部分命令元数据未通过安全校验，已跳过不兼容行。", systemImage: "exclamationmark.shield")
          .font(.caption).foregroundStyle(.orange)
      }
      if libraryCommandsRows.isEmpty {
        NativeUnavailableView {
          Label("没有可显示的斜杠命令", systemImage: "terminal")
        } description: {
          Text("命令内容不会在原生页载入；完整编辑仍使用受控原版页面。")
        } actions: { EmptyView() }
      } else {
        ForEach(libraryCommandsRows) { record in
          VStack(alignment: .leading, spacing: 5) {
            Text(record.title).font(.subheadline.weight(.semibold)).foregroundStyle(.primary)
            if !record.subtitle.isEmpty {
              Text(record.subtitle).font(.caption).foregroundStyle(.secondary).lineLimit(2)
            }
          }
          .frame(maxWidth: .infinity, alignment: .leading)
          .padding(12)
          .magpieGlassSurface(in: RoundedRectangle(cornerRadius: 16, style: .continuous))
          .accessibilityIdentifier("magpie.native.library.commands.row.\(record.id)")
        }
      }
    }
    .accessibilityElement(children: .contain)
    .accessibilityIdentifier("magpie.native.library.commands.summary")
  }

  private var libraryProjectsList: some View {
    VStack(alignment: .leading, spacing: 10) {
      HStack {
        Text("项目作用域摘要").font(.headline)
        Spacer()
        Text("\(libraryProjectsRows.count) 项").font(.caption).foregroundStyle(.secondary)
      }
      Text("项目路径和配置名称不会进入原生视图；只显示每个项目的 Agent 与资源数量、同步/缺失布尔摘要。不会修改项目或读取文件正文。")
        .font(.caption).foregroundStyle(.secondary)
        .fixedSize(horizontal: false, vertical: true)
      HStack(spacing: 9) {
        Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
        TextField("搜索合成项目编号", text: $search)
          .textInputAutocapitalization(.never)
          .autocorrectionDisabled()
          .accessibilityIdentifier("magpie.native.library.projects.search")
      }
      .padding(.horizontal, 12)
      .frame(minHeight: 44)
      .magpieGlassSurface(in: RoundedRectangle(cornerRadius: 15, style: .continuous))
      if (page.value as? [String: Any])?["invalid"] as? Bool == true {
        Label("部分项目摘要未通过安全校验，已跳过不兼容行。", systemImage: "exclamationmark.shield")
          .font(.caption).foregroundStyle(.orange)
      }
      if libraryProjectsRows.isEmpty {
        NativeUnavailableView {
          Label("没有可显示的项目摘要", systemImage: "folder")
        } description: {
          Text("原生视图不会显示项目路径、配置名或正文。")
        } actions: { EmptyView() }
      } else {
        ForEach(libraryProjectsRows) { record in
          VStack(alignment: .leading, spacing: 6) {
            Text(record.title).font(.subheadline.weight(.semibold)).foregroundStyle(.primary)
            if !record.subtitle.isEmpty {
              Text(record.subtitle).font(.caption).foregroundStyle(.secondary).lineLimit(3)
            }
          }
          .frame(maxWidth: .infinity, alignment: .leading)
          .padding(12)
          .magpieGlassSurface(in: RoundedRectangle(cornerRadius: 16, style: .continuous))
          .accessibilityIdentifier("magpie.native.library.projects.row.\(record.id)")
        }
      }
    }
    .accessibilityElement(children: .contain)
    .accessibilityIdentifier("magpie.native.library.projects.summary")
  }

  private var librarySubagentsList: some View {
    VStack(alignment: .leading, spacing: 10) {
      HStack {
        Text("子智能体元数据").font(.headline)
        Spacer()
        Text("\(librarySubagentsRows.count) 项").font(.caption).foregroundStyle(.secondary)
      }
      Text("只显示名称、分配数量及模型/工具是否配置，不读取 prompt、说明、工具名、技能/MCP 清单或来源路径；不会修改子智能体。")
        .font(.caption).foregroundStyle(.secondary)
        .fixedSize(horizontal: false, vertical: true)
      HStack(spacing: 9) {
        Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
        TextField("搜索子智能体", text: $search)
          .textInputAutocapitalization(.never)
          .autocorrectionDisabled()
          .accessibilityIdentifier("magpie.native.library.subagents.search")
      }
      .padding(.horizontal, 12)
      .frame(minHeight: 44)
      .magpieGlassSurface(in: RoundedRectangle(cornerRadius: 15, style: .continuous))
      if (page.value as? [String: Any])?["invalid"] as? Bool == true {
        Label("部分子智能体未通过安全校验，已跳过不兼容行。", systemImage: "exclamationmark.shield")
          .font(.caption).foregroundStyle(.orange)
      }
      if librarySubagentsRows.isEmpty {
        NativeUnavailableView {
          Label("没有可显示的子智能体", systemImage: "person.2")
        } description: {
          Text("这里只读显示安全元数据；完整配置继续由受控原版页面管理。")
        } actions: { EmptyView() }
      } else {
        ForEach(librarySubagentsRows) { record in
          NavigationLink {
            NativeAdminRecordDetail(page: page, record: record)
          } label: {
            VStack(alignment: .leading, spacing: 5) {
              Text(record.title).font(.subheadline.weight(.semibold)).foregroundStyle(.primary)
              if !record.subtitle.isEmpty {
                Text(record.subtitle).font(.caption).foregroundStyle(.secondary).lineLimit(2)
              }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(12)
            .contentShape(Rectangle())
            .magpieGlassSurface(in: RoundedRectangle(cornerRadius: 16, style: .continuous))
          }
          .buttonStyle(.plain)
          .accessibilityIdentifier("magpie.native.library.subagents.row.\(record.id)")
        }
      }
    }
    .accessibilityElement(children: .contain)
    .accessibilityIdentifier("magpie.native.library.subagents.summary")
  }

  private var libraryEnvList: some View {
    VStack(alignment: .leading, spacing: 10) {
      HStack {
        Text("环境变量元数据").font(.headline)
        Spacer()
        Text("\(libraryEnvRows.count) 项").font(.caption).foregroundStyle(.secondary)
      }
      Text("名称疑似敏感的变量只计数、不显示。其他变量仅显示名称、是否已设置和 Agent 数量；值不会进入原生状态。")
        .font(.caption).foregroundStyle(.secondary)
        .fixedSize(horizontal: false, vertical: true)
      if page.libraryEnvHiddenCount > 0 {
        Label("已隐藏 \(page.libraryEnvHiddenCount) 个疑似敏感变量名。", systemImage: "eye.slash")
          .font(.caption).foregroundStyle(.secondary)
          .accessibilityIdentifier("magpie.native.library.env.hidden-count")
      }
      if page.libraryEnvIncomplete {
        Label("部分变量未通过安全校验，已跳过不兼容行。", systemImage: "exclamationmark.shield")
          .font(.caption).foregroundStyle(.orange)
      }
      HStack(spacing: 9) {
        Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
        TextField("搜索变量名", text: $search)
          .textInputAutocapitalization(.never)
          .autocorrectionDisabled()
          .accessibilityIdentifier("magpie.native.library.env.search")
      }
      .padding(.horizontal, 12)
      .frame(minHeight: 44)
      .magpieGlassSurface(in: RoundedRectangle(cornerRadius: 15, style: .continuous))
      if libraryEnvRows.isEmpty {
        NativeUnavailableView {
          Label("没有可显示的环境变量", systemImage: "terminal")
        } description: {
          Text("变量值与疑似敏感名称均不会在此展示。完整配置仍由受控原版页面管理。")
        } actions: { EmptyView() }
      } else {
        ForEach(libraryEnvRows) { record in
          VStack(alignment: .leading, spacing: 5) {
            Text(record.title).font(.subheadline.weight(.semibold)).foregroundStyle(.primary)
            if !record.subtitle.isEmpty {
              Text(record.subtitle).font(.caption).foregroundStyle(.secondary).lineLimit(2)
            }
          }
          .frame(maxWidth: .infinity, alignment: .leading)
          .padding(12)
          .magpieGlassSurface(in: RoundedRectangle(cornerRadius: 16, style: .continuous))
          .accessibilityIdentifier("magpie.native.library.env.row.\(record.id)")
        }
      }
    }
    .accessibilityElement(children: .contain)
    .accessibilityIdentifier("magpie.native.library.env.summary")
  }

  private var libraryFoundHooksList: some View {
    VStack(alignment: .leading, spacing: 10) {
      HStack {
        Text("Agent 中发现的 Hooks").font(.headline)
        Spacer()
        Text("\(matchingLibraryFoundHooks.count) 项").font(.caption).foregroundStyle(.secondary)
      }
      Text("仅显示 Agent、事件类别和命令数量；不保存命令内容、matcher、文件路径或错误原因，不提供导入和移除动作。")
        .font(.caption).foregroundStyle(.secondary)
        .fixedSize(horizontal: false, vertical: true)
      HStack(spacing: 9) {
        Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
        TextField("搜索发现的 Hook", text: $search)
          .textInputAutocapitalization(.never)
          .autocorrectionDisabled()
          .accessibilityIdentifier("magpie.native.library.found-hooks.search")
      }
      .padding(.horizontal, 12)
      .frame(minHeight: 44)
      .magpieGlassSurface(in: RoundedRectangle(cornerRadius: 15, style: .continuous))
      if (page.value as? [String: Any])?["invalid"] as? Bool == true {
        Label("部分发现 Hook 未通过安全校验，已跳过不兼容行。", systemImage: "exclamationmark.shield")
          .font(.caption).foregroundStyle(.orange)
      }
      if matchingLibraryFoundHooks.isEmpty {
        NativeUnavailableView {
          Label(page.records.isEmpty ? "没有可显示的发现 Hook" : "没有匹配的 Hook", systemImage: "bolt")
        } description: {
          Text("这里只读显示经过筛选的元数据；完整 Hook 配置仍由原版页面管理。")
        } actions: { EmptyView() }
      } else {
        ForEach(matchingLibraryFoundHooks) { record in
          NavigationLink {
            NativeAdminRecordDetail(page: page, record: record)
          } label: {
            VStack(alignment: .leading, spacing: 5) {
              Text(record.title).font(.subheadline.weight(.semibold)).foregroundStyle(.primary)
              if !record.subtitle.isEmpty {
                Text(record.subtitle).font(.caption).foregroundStyle(.secondary).lineLimit(2)
              }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(12)
            .contentShape(Rectangle())
            .magpieGlassSurface(in: RoundedRectangle(cornerRadius: 16, style: .continuous))
          }
          .buttonStyle(.plain)
          .accessibilityIdentifier("magpie.native.library.found-hooks.row.\(record.id)")
        }
      }
    }
    .accessibilityElement(children: .contain)
    .accessibilityIdentifier("magpie.native.library.found-hooks.summary")
  }

  private var libraryFoundSkillsList: some View {
    VStack(alignment: .leading, spacing: 10) {
      HStack {
        Text("Agent 中发现的技能").font(.headline)
        Spacer()
        Text("\(matchingLibraryFoundSkills.count) 项").font(.caption).foregroundStyle(.secondary)
      }
      Text("只显示技能名称、出现数量和手动调用标记，不读取技能正文、来源仓库、文件路径或安装信息；不会导入或修改技能。")
        .font(.caption).foregroundStyle(.secondary)
        .fixedSize(horizontal: false, vertical: true)
      HStack(spacing: 9) {
        Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
        TextField("搜索发现的技能", text: $search)
          .textInputAutocapitalization(.never)
          .autocorrectionDisabled()
          .accessibilityIdentifier("magpie.native.library.found-skills.search")
      }
      .padding(.horizontal, 12)
      .frame(minHeight: 44)
      .magpieGlassSurface(in: RoundedRectangle(cornerRadius: 15, style: .continuous))
      if (page.value as? [String: Any])?["invalid"] as? Bool == true {
        Label("部分发现技能未通过安全校验，已跳过不兼容行。", systemImage: "exclamationmark.shield")
          .font(.caption).foregroundStyle(.orange)
      }
      if matchingLibraryFoundSkills.isEmpty {
        NativeUnavailableView {
          Label(page.records.isEmpty ? "没有可显示的发现技能" : "没有匹配的发现技能", systemImage: "sparkles")
        } description: {
          Text("这里只读显示基础元数据；完整来源和技能内容仍由受控原版页面管理。")
        } actions: { EmptyView() }
      } else {
        ForEach(matchingLibraryFoundSkills) { record in
          NavigationLink {
            NativeAdminRecordDetail(page: page, record: record)
          } label: {
            VStack(alignment: .leading, spacing: 5) {
              Text(record.title).font(.subheadline.weight(.semibold)).foregroundStyle(.primary)
              if !record.subtitle.isEmpty {
                Text(record.subtitle).font(.caption).foregroundStyle(.secondary).lineLimit(2)
              }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(12)
            .contentShape(Rectangle())
            .magpieGlassSurface(in: RoundedRectangle(cornerRadius: 16, style: .continuous))
          }
          .buttonStyle(.plain)
          .accessibilityIdentifier("magpie.native.library.found-skills.row.\(record.id)")
        }
      }
    }
    .accessibilityElement(children: .contain)
    .accessibilityIdentifier("magpie.native.library.found-skills.summary")
  }

  private var libraryHooksList: some View {
    VStack(alignment: .leading, spacing: 10) {
      HStack {
        Text("Hooks 摘要").font(.headline)
        Spacer()
        Text("\(matchingLibraryHooks.count) 项").font(.caption).foregroundStyle(.secondary)
      }
      Text("只显示 Hook 名称、标准事件类别和分配的 Agent 数量；命令、路径、matcher 与执行细节不会进入原生状态。")
        .font(.caption).foregroundStyle(.secondary)
        .fixedSize(horizontal: false, vertical: true)
      HStack(spacing: 9) {
        Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
        TextField("搜索 Hook 名称", text: $search)
          .textInputAutocapitalization(.never)
          .autocorrectionDisabled()
          .accessibilityIdentifier("magpie.native.library.hooks.search")
      }
      .padding(.horizontal, 12)
      .frame(minHeight: 44)
      .magpieGlassSurface(in: RoundedRectangle(cornerRadius: 15, style: .continuous))
      if (page.value as? [String: Any])?["invalid"] as? Bool == true {
        Label("部分 Hook 未通过安全校验，已跳过不兼容行。", systemImage: "exclamationmark.shield")
          .font(.caption).foregroundStyle(.orange)
      }
      if matchingLibraryHooks.isEmpty {
        NativeUnavailableView {
          Label(page.records.isEmpty ? "没有可显示的 Hook" : "没有匹配的 Hook", systemImage: "bolt")
        } description: {
          Text("Hook 命令和执行细节仍由受控的完整原版页面管理。")
        } actions: { EmptyView() }
      } else {
        ForEach(matchingLibraryHooks) { record in
          NavigationLink {
            NativeAdminRecordDetail(page: page, record: record)
          } label: {
            VStack(alignment: .leading, spacing: 5) {
              Text(record.title).font(.subheadline.weight(.semibold)).foregroundStyle(.primary)
              if !record.subtitle.isEmpty {
                Text(record.subtitle).font(.caption).foregroundStyle(.secondary).lineLimit(2)
              }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(12)
            .contentShape(Rectangle())
            .magpieGlassSurface(in: RoundedRectangle(cornerRadius: 16, style: .continuous))
          }
          .buttonStyle(.plain)
          .accessibilityIdentifier("magpie.native.library.hooks.row.\(record.id)")
        }
      }
    }
    .accessibilityElement(children: .contain)
    .accessibilityIdentifier("magpie.native.library.hooks.summary")
  }

  private var matchingLibraryRules: [NativeAdminRecord] {
    let query = search.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !query.isEmpty else { return page.records }
    return page.records.filter { $0.title.localizedCaseInsensitiveContains(query) }
  }

  private var libraryRulesList: some View {
    VStack(alignment: .leading, spacing: 10) {
      HStack {
        Text("规则摘要").font(.headline)
        Spacer()
        Text("\(matchingLibraryRules.count) 项").font(.caption).foregroundStyle(.secondary)
      }
      Text("只显示规则名称、分配的 Agent 数量和是否按文件匹配；不读取或展示规则正文、路径匹配模式或本机文件路径。")
        .font(.caption).foregroundStyle(.secondary)
        .fixedSize(horizontal: false, vertical: true)
      HStack(spacing: 9) {
        Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
        TextField("搜索规则名称", text: $search)
          .textInputAutocapitalization(.never)
          .autocorrectionDisabled()
          .accessibilityIdentifier("magpie.native.library.rules.search")
      }
      .padding(.horizontal, 12)
      .frame(minHeight: 44)
      .magpieGlassSurface(in: RoundedRectangle(cornerRadius: 15, style: .continuous))
      if (page.value as? [String: Any])?["invalid"] as? Bool == true {
        Label("部分规则未通过安全校验，已跳过不安全或不兼容行。", systemImage: "exclamationmark.shield")
          .font(.caption).foregroundStyle(.orange)
      }
      if matchingLibraryRules.isEmpty {
        NativeUnavailableView {
          Label(page.records.isEmpty ? "没有可显示的规则" : "没有匹配的规则", systemImage: "text.alignleft")
        } description: {
          Text("完整规则正文仍可在受控原版页面查看。")
        } actions: { EmptyView() }
      } else {
        ForEach(matchingLibraryRules) { record in
          NavigationLink {
            NativeAdminRecordDetail(page: page, record: record)
          } label: {
            VStack(alignment: .leading, spacing: 5) {
              Text(record.title).font(.subheadline.weight(.semibold)).foregroundStyle(.primary)
              if !record.subtitle.isEmpty {
                Text(record.subtitle).font(.caption).foregroundStyle(.secondary).lineLimit(2)
              }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(12)
            .contentShape(Rectangle())
            .magpieGlassSurface(in: RoundedRectangle(cornerRadius: 16, style: .continuous))
          }
          .buttonStyle(.plain)
          .accessibilityIdentifier("magpie.native.library.rules.row.\(record.id)")
        }
      }
    }
    .accessibilityElement(children: .contain)
    .accessibilityIdentifier("magpie.native.library.rules.summary")
  }

  private var libraryUnsupported: some View {
    VStack(alignment: .leading, spacing: 10) {
      Label("此资源库分区暂未原生迁移", systemImage: "books.vertical")
        .font(.headline)
      Text("该分区的原始响应可能包含本机路径、环境变量、MCP 认证信息或用户正文。为避免把这些内容放入原生摘要，当前仅展示脱敏的本机 Agent 能力计数、技能/MCP/Rules/Hooks、Memory、Instructions、Projects、Subagents、Commands、Plugins 和 Environment 摘要；其余分区请使用受控的完整原版页面。")
        .font(.caption).foregroundStyle(.secondary)
        .fixedSize(horizontal: false, vertical: true)
      if let openLegacyPage {
        Button {
          openLegacyPage()
        } label: {
          Label("打开完整原版页面", systemImage: "safari")
            .frame(maxWidth: .infinity, minHeight: 42)
        }
        .buttonStyle(.borderedProminent)
        .accessibilityIdentifier("magpie.native.library.legacy-unsupported")
      }
    }
    .padding(14)
    .magpieGlassSurface(in: RoundedRectangle(cornerRadius: 18, style: .continuous))
  }

  private var builtinPluginList: some View {
    let plugins = page.builtinPluginRows
    let visible = NativeBuiltinPlugin.matching(plugins, query: builtinSearch, filter: builtinFilter)
    return VStack(alignment: .leading, spacing: 10) {
      HStack {
        Text("内置插件").font(.headline)
        Spacer()
        Text("\(visible.count) / \(plugins.count) 项").font(.caption.monospacedDigit()).foregroundStyle(.secondary)
          .accessibilityIdentifier("magpie.native.plugins.count")
      }
      Text("这里仅管理 Magpie 自带功能模块。第三方插件仍按现有信任、权限和隔离流程管理；动态插件页面继续运行在受隔离的 WebView 中。")
        .font(.caption).foregroundStyle(.secondary)
        .fixedSize(horizontal: false, vertical: true)
      if plugins.isEmpty {
        NativeUnavailableView {
          Label("没有可管理的内置插件", systemImage: "puzzlepiece.extension")
        } description: {
          Text("请刷新或打开完整原版管理页检查当前实例兼容性。")
        } actions: { EmptyView() }
      } else {
        builtinPluginControls
        if visible.isEmpty {
          Text("没有匹配的内置插件。")
            .font(.footnote).foregroundStyle(.secondary)
            .frame(maxWidth: .infinity, minHeight: 46)
            .accessibilityIdentifier("magpie.native.plugins.no-matches")
        }
        ForEach(visible) { plugin in
          NativeBuiltinPluginRow(page: page, plugin: plugin)
        }
      }
    }
  }

  private var builtinPluginControls: some View {
    VStack(alignment: .leading, spacing: 8) {
      HStack(spacing: 9) {
        Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
        TextField("搜索插件名称或说明", text: $builtinSearch)
          .textInputAutocapitalization(.never)
          .autocorrectionDisabled()
          .accessibilityIdentifier("magpie.native.plugins.search")
      }
      .padding(.horizontal, 12)
      .frame(minHeight: 44)
      .magpieGlassSurface(in: RoundedRectangle(cornerRadius: 15, style: .continuous))
      HStack {
        Menu {
          ForEach(NativeBuiltinPluginFilter.allCases, id: \.self) { filter in
            Button(filter.rawValue) { builtinFilter = filter }
          }
        } label: {
          Label(builtinFilter.rawValue, systemImage: "line.3.horizontal.decrease.circle")
            .fixedSize(horizontal: false, vertical: true).frame(minHeight: 44)
        }
        .buttonStyle(.bordered)
        .accessibilityLabel("内置插件状态")
        .accessibilityValue(builtinFilter.rawValue)
        .accessibilityIdentifier("magpie.native.plugins.filter")
        Spacer(minLength: 4)
        if !builtinSearch.isEmpty || builtinFilter != .all {
          Button {
            builtinSearch = ""
            builtinFilter = .all
          } label: {
            Label("清除插件筛选", systemImage: "xmark.circle").labelStyle(.iconOnly)
              .frame(width: 44, height: 44)
          }
          .accessibilityIdentifier("magpie.native.plugins.reset")
        }
      }
      if builtinFilter == .attention {
        Text("显示正在等待依赖、启动失败或配置异常的内置插件。")
          .font(.caption).foregroundStyle(.secondary)
      }
    }
  }

  private var groupsList: some View {
    VStack(alignment: .leading, spacing: 10) {
      HStack {
        Text("路由组摘要").font(.headline)
        Spacer()
        Text(groupsSearch.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && groupsFilter == .all ? "\(page.groupSummaries.count) 个" : "\(filteredGroupSummaries.count) / \(page.groupSummaries.count) 个")
          .font(.caption).foregroundStyle(.secondary)
          .accessibilityIdentifier("magpie.native.groups.count")
      }
      Text("只读显示组的路由模式、保持策略和安全计数；成员标识、账户、密钥、匹配正文及写操作不会进入原生状态。筛选在本机完成。")
        .font(.caption).foregroundStyle(.secondary)
        .fixedSize(horizontal: false, vertical: true)
      HStack(spacing: 9) {
        Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
        TextField("搜索组名、模式或状态", text: $groupsSearch)
          .textInputAutocapitalization(.never)
          .autocorrectionDisabled()
          .accessibilityIdentifier("magpie.native.groups.search")
        if !groupsSearch.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || groupsFilter != .all {
          Button {
            groupsSearch = ""
            groupsFilter = .all
          } label: {
            Image(systemName: "xmark.circle")
              .frame(width: 44, height: 44)
          }
          .buttonStyle(.plain)
          .accessibilityLabel("清除路由组筛选")
          .accessibilityIdentifier("magpie.native.groups.reset-filters")
        }
      }
      .padding(.horizontal, 12)
      .frame(minHeight: 44)
      .magpieGlassSurface(in: RoundedRectangle(cornerRadius: 15, style: .continuous))
      Picker("路由组状态", selection: $groupsFilter) {
        ForEach(NativeGroupFilter.allCases) { filter in
          Text(filter.title).tag(filter)
        }
      }
      .pickerStyle(.segmented)
      .accessibilityIdentifier("magpie.native.groups.filter")
      if page.groupSummaryInvalid {
        NativeUnavailableView {
          Label("路由组响应未通过安全校验", systemImage: "exclamationmark.shield")
        } description: {
          Text("未展示原始成员和账户配置。请刷新或打开完整原版管理页。")
        } actions: {
          if let openLegacyPage {
            Button("打开完整原版页面", action: openLegacyPage)
          }
        }
      } else {
        if page.groupSummaryIncomplete {
          Label("部分路由组因格式异常或数量上限未进入原生摘要。", systemImage: "exclamationmark.triangle")
            .font(.caption2).foregroundStyle(.orange)
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityIdentifier("magpie.native.groups.incomplete")
        }
        if page.groupSummaries.isEmpty {
          NativeUnavailableView {
            Label("尚无路由组", systemImage: "square.3.layers.3d")
          } description: {
            Text("当前实例没有可显示的路由组。创建、编辑、切换和分享仍使用完整原版管理页面。")
          } actions: {
            if let openLegacyPage {
              Button("打开完整原版页面", action: openLegacyPage)
            }
          }
        } else if filteredGroupSummaries.isEmpty {
          Text("没有匹配的路由组。")
            .font(.footnote).foregroundStyle(.secondary)
            .frame(maxWidth: .infinity, minHeight: 46)
            .accessibilityIdentifier("magpie.native.groups.no-matches")
        } else {
          ForEach(filteredGroupSummaries) { group in
            VStack(alignment: .leading, spacing: 9) {
              HStack(alignment: .top, spacing: 12) {
                Image(systemName: "square.3.layers.3d")
                  .font(.title3)
                  .foregroundStyle(group.ready ? Color.accentColor : Color.secondary)
                  .frame(width: 38, height: 38)
                  .background(.thinMaterial, in: RoundedRectangle(cornerRadius: 11, style: .continuous))
                VStack(alignment: .leading, spacing: 4) {
                  Text(group.name).font(.subheadline.weight(.semibold)).lineLimit(2)
                  Text("\(group.memberCount) 个候选成员 · \(group.routingLabel) · \(group.affinityLabel)")
                    .font(.caption).foregroundStyle(.secondary).lineLimit(2)
                }
                Spacer(minLength: 8)
                Label(group.ready ? "可用" : "未就绪", systemImage: group.ready ? "checkmark.circle.fill" : "minus.circle")
                  .font(.caption2.weight(.medium))
                  .foregroundStyle(group.ready ? Color.green : Color.secondary)
              }
              NativeGroupRuleBadges(group: group)
              if (1...64).contains(group.patternCount) {
                NativeGroupPatternPreviewControl(page: page, group: group)
              } else if group.patternCount > 64 {
                Label("规则超出原生预览范围，请使用完整原版页面。", systemImage: "info.circle")
                  .font(.caption2).foregroundStyle(.secondary)
              }
              HStack(spacing: 8) {
                if group.isAuto { nativeAdminBadge("自动发现", symbol: "wand.and.stars") }
                if group.isHidden { nativeAdminBadge("已隐藏", symbol: "eye.slash") }
                if group.needsAttention && !group.isHidden { nativeAdminBadge("需检查", symbol: "exclamationmark.triangle") }
              }
            }
            .padding(12)
            .magpieGlassSurface(in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            .accessibilityIdentifier("magpie.native.groups.item.\(group.id)")
          }
          if let openLegacyPage {
            Button {
              openLegacyPage()
            } label: {
              Label("在完整原版页面编辑路由组", systemImage: "safari")
                .frame(maxWidth: .infinity, minHeight: 42)
            }
            .buttonStyle(.bordered)
            .accessibilityIdentifier("magpie.native.groups.legacy")
          }
        }
      }
    }
    .accessibilityElement(children: .contain)
    .accessibilityIdentifier("magpie.native.groups.summary")
  }

  @ViewBuilder
  private var routingMenus: some View {
    Menu {
      ForEach(NativeRoutingStatusFilter.allCases, id: \.self) { filter in
        Button(filter.title) { routingStatusFilter = filter }
      }
    } label: {
      Label(routingStatusFilter.title, systemImage: "line.3.horizontal.decrease.circle")
        .fixedSize(horizontal: false, vertical: true)
        .frame(minHeight: 44)
    }
    .accessibilityLabel("路由处理状态")
    .accessibilityValue(routingStatusFilter.title)
    .accessibilityIdentifier("magpie.native.routing.status-filter")
    Menu {
      Button("最新优先") { routingSort = nil }
      ForEach(NativeRoutingEvent.Timing.allCases, id: \.self) { metric in
        Button(metric.title) { routingSort = metric }
      }
    } label: {
      Label(routingSort?.title ?? "最新优先", systemImage: "arrow.up.arrow.down")
        .fixedSize(horizontal: false, vertical: true)
        .frame(minHeight: 44)
    }
    .accessibilityLabel("路由排序")
    .accessibilityValue(routingSort?.title ?? "最新优先")
    .accessibilityIdentifier("magpie.native.routing.sort")
  }

  private var routingList: some View {
    let events = page.routingEvents
    let filtered = NativeRoutingEvent.matching(events, query: routingSearch, status: routingStatusFilter)
    let presentation = NativeRoutingEvent.presentation(filtered, by: routingSort)
    let isFiltering = routingStatusFilter != .all || !routingSearch.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    return VStack(alignment: .leading, spacing: 10) {
      HStack {
        Text("实时路由决策").font(.headline)
        Spacer()
        Text(isFiltering ? "\(filtered.count) / \(events.count) 条" : "\(events.count) 条")
          .font(.caption).foregroundStyle(.secondary)
          .accessibilityIdentifier("magpie.native.routing.count")
      }
      HStack(spacing: 9) {
        Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
        TextField("筛选智能体、模型、供应商、状态或序号", text: $routingSearch)
          .textInputAutocapitalization(.never)
          .autocorrectionDisabled()
          .accessibilityIdentifier("magpie.native.routing.search")
      }
      .padding(.horizontal, 12)
      .frame(minHeight: 44)
      .magpieGlassSurface(in: RoundedRectangle(cornerRadius: 15, style: .continuous))
      HStack(spacing: 8) {
        ViewThatFits(in: .horizontal) {
          HStack(spacing: 8) { routingMenus }.fixedSize(horizontal: true, vertical: false)
          VStack(alignment: .leading, spacing: 6) { routingMenus }
        }
        .buttonStyle(.bordered)
        Spacer(minLength: 0)
        if isFiltering || routingSort != nil {
          Button {
            routingSearch = ""
            routingStatusFilter = .all
            routingSort = nil
          } label: {
            Label("清除筛选和排序", systemImage: "xmark.circle")
              .labelStyle(.iconOnly)
              .frame(width: 44, height: 44)
          }
          .accessibilityIdentifier("magpie.native.routing.reset-filters")
        }
      }
      if let metric = routingSort {
        if let summary = presentation.summary {
          Text("P50 \(summary.p50) ms　·　P95 \(summary.p95) ms")
            .font(.subheadline.monospacedDigit().weight(.semibold))
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityIdentifier("magpie.native.routing.percentiles")
        }
        Text("\(presentation.summary?.count ?? 0) / \(filtered.count) 条有\(metric.title)记录，按耗时从长到短排列，未记录的排在最后。")
          .font(.caption2).foregroundStyle(.secondary)
          .fixedSize(horizontal: false, vertical: true)
          .accessibilityIdentifier("magpie.native.routing.timing-count")
      } else {
        Text("只筛选已加载记录；状态码分组不代表请求最终结果。")
          .font(.caption2).foregroundStyle(.secondary)
          .fixedSize(horizontal: false, vertical: true)
      }
      if page.routingIncomplete {
        Label("部分路由记录或计时因格式异常或数量上限未进入原生摘要。", systemImage: "exclamationmark.triangle")
          .font(.caption2).foregroundStyle(.orange)
          .fixedSize(horizontal: false, vertical: true)
          .accessibilityIdentifier("magpie.native.routing.incomplete")
      }
      if events.isEmpty {
        NativeUnavailableView {
          Label("暂无路由记录", systemImage: "arrow.triangle.branch")
        } description: {
          Text("这里显示 Magpie 保留的实时决策摘要；不会展示调用密钥、请求正文或上游错误原文。")
        } actions: { EmptyView() }
      } else if filtered.isEmpty {
        Text("没有匹配的路由记录。")
          .font(.footnote).foregroundStyle(.secondary)
          .frame(maxWidth: .infinity, minHeight: 46)
          .accessibilityIdentifier("magpie.native.routing.no-matches")
      } else {
        ForEach(presentation.ordered) { event in
          VStack(alignment: .leading, spacing: 7) {
            HStack(alignment: .firstTextBaseline) {
              Text(event.model).font(.subheadline.weight(.semibold)).lineLimit(2)
              Spacer(minLength: 6)
              Text(event.statusLabel)
                .font(.caption2.weight(.semibold))
                .foregroundStyle(event.statusCategory == .http4xx5xx ? Color.orange : Color.secondary)
            }
            HStack(spacing: 5) {
              Text(event.agent)
              if !event.provider.isEmpty { Text("→ \(event.provider)") }
              if !event.kind.isEmpty { Text("· \(event.kind)") }
            }
            .font(.caption).foregroundStyle(.secondary).lineLimit(2)
            if !event.timings.isEmpty {
              let columns = [GridItem(.adaptive(minimum: 136), spacing: 8, alignment: .leading)]
              LazyVGrid(columns: columns, alignment: .leading, spacing: 4) {
                ForEach(NativeRoutingEvent.Timing.allCases, id: \.self) { metric in
                  if let value = event.timings[metric] {
                    Text("\(metric.title) \(value) ms")
                      .font(.caption.monospacedDigit())
                      .fontWeight(routingSort == metric ? .semibold : .regular)
                      .foregroundStyle(routingSort == metric ? Color.accentColor : Color.secondary)
                      .fixedSize(horizontal: false, vertical: true)
                  }
                }
              }
              .accessibilityElement(children: .combine)
            }
            HStack {
              if event.attempts > 0 {
                Label("\(event.attempts) 次尝试", systemImage: "arrow.triangle.2.circlepath")
              }
              if !event.time.isEmpty { Text(event.time).lineLimit(1) }
              Spacer()
              Text("#\(event.sequence)").monospacedDigit()
            }
            .font(.caption2).foregroundStyle(.tertiary)
            NativeRoutingDecisionSummary(eventID: event.id, decision: event.decision)
          }
          .padding(12)
          .magpieGlassSurface(in: RoundedRectangle(cornerRadius: 16, style: .continuous))
          .accessibilityIdentifier("magpie.native.routing.event.\(event.id)")
        }
      }
      Text("请求内容、账户密钥和上游错误正文不会在此通用原生摘要中显示。使用右上角刷新以获取新事件。")
        .font(.caption2).foregroundStyle(.secondary)
    }
  }

  private var sessionOverviewButton: some View {
    Button { page.openSessionOverview() } label: {
      Label("会话活动", systemImage: "chart.bar.xaxis")
        .frame(maxWidth: .infinity, minHeight: 32)
    }
    .buttonStyle(.bordered)
    .disabled(!page.canOpenSessionOverview)
    .accessibilityIdentifier("magpie.native.sessions.overview")
    .sheet(item: $page.sessionOverviewOwner) { owner in
      NativeSessionOverviewView { period in
        await page.sessionOverview(for: owner, period: period)
      }
    }
  }

  private var sessionList: some View {
    VStack(alignment: .leading, spacing: 11) {
      sessionOverviewButton
      VStack(alignment: .leading, spacing: 8) {
        Toggle("记录网关会话", isOn: Binding(
          get: { page.sessionRecording },
          set: { enabled in Task { await page.setSessionRecording(enabled) } }
        ))
        .accessibilityIdentifier("magpie.native.sessions.recording")
        Text(page.sessionRecorded ? "已有网关会话文本保存于此实例。" : "关闭录制不会清除已有文本；清除是单独确认的不可恢复操作。")
          .font(.caption).foregroundStyle(.secondary)
          .fixedSize(horizontal: false, vertical: true)
        if page.sessionRecorded {
          Button(role: .destructive) {
            sessionAction = NativeSessionActionRequest(action: .clearRecordings)
          } label: {
            Label("停止并清除已记录文本…", systemImage: "trash")
              .frame(minHeight: 40)
          }
          .accessibilityIdentifier("magpie.native.sessions.clear-recordings")
        }
      }
      .padding(13)
      .magpieGlassSurface(in: RoundedRectangle(cornerRadius: 17, style: .continuous))

      if let progress = page.sessionProgress {
        VStack(alignment: .leading, spacing: 8) {
          HStack {
            Label("会话索引", systemImage: progress.indexing ? "arrow.triangle.2.circlepath" : "checkmark.circle")
              .font(.subheadline.weight(.semibold))
            Spacer()
            Text(progress.indexing ? "正在读取" : "已就绪")
              .font(.caption.weight(.medium))
              .foregroundStyle(progress.indexing ? Color.secondary : Color.green)
              .accessibilityIdentifier("magpie.native.sessions.progress.status")
          }
          if progress.indexing {
            Text("已处理 \(progress.done) / \(progress.files) 个文件")
              .font(.caption)
            if progress.files > 0 {
              ProgressView(value: Double(progress.done), total: Double(progress.files))
                .accessibilityLabel("文件索引进度")
            }
            Text("已读取 \(progress.read) / \(progress.bytes) 字节")
              .font(.caption)
            if progress.bytes > 0 {
              ProgressView(value: Double(progress.read), total: Double(progress.bytes))
                .accessibilityLabel("字节索引进度")
            }
          } else {
            Text("索引已就绪。")
              .font(.caption)
              .foregroundStyle(.secondary)
          }
        }
        .padding(13)
        .magpieGlassSurface(in: RoundedRectangle(cornerRadius: 17, style: .continuous))
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("magpie.native.sessions.progress")
      }

      HStack {
        Text("会话").font(.headline)
        Spacer()
        Text(page.sessionHasMore ? "已加载 \(page.records.count) / \(page.sessionTotal)" : "\(filteredRecords.count) 项")
          .font(.caption).foregroundStyle(.secondary)
      }
      HStack(spacing: 9) {
        Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
        TextField("搜索会话名称或 ID", text: $search)
          .textInputAutocapitalization(.never)
          .autocorrectionDisabled()
          .accessibilityIdentifier("magpie.native.sessions.search")
      }
      .padding(.horizontal, 12)
      .frame(minHeight: 46)
      .magpieGlassSurface(in: RoundedRectangle(cornerRadius: 15, style: .continuous))
      Text(page.sessionHasMore ? "仅搜索已加载会话；找不到时可继续加载。" : "仅在当前会话列表中筛选。")
        .font(.caption2).foregroundStyle(.secondary)
        .accessibilityIdentifier("magpie.native.sessions.search-scope")
      sessionFullTextSearch
      ForEach(filteredRecords) { record in
        HStack(spacing: 0) {
          NavigationLink {
            NativeAdminRecordDetail(page: page, record: record)
          } label: {
            VStack(alignment: .leading, spacing: 4) {
              Text(record.title).font(.subheadline.weight(.semibold)).foregroundStyle(.primary).lineLimit(2)
              Text(record.subtitle.isEmpty ? record.id : record.subtitle)
                .font(.caption).foregroundStyle(.secondary).lineLimit(2)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.vertical, 8)
            .contentShape(Rectangle())
          }
          .buttonStyle(.plain)
          if record.values["undeletable"] as? Bool != true &&
              (record.values["deletable"] as? Bool == true || record.values["forget"] as? Bool == true || record.values["permanent"] as? Bool == true) {
            Menu {
              Button(role: .destructive) {
                sessionAction = NativeSessionActionRequest(action: .delete(record))
              } label: {
                Label(record.values["forget"] as? Bool == true ? "从 Magpie 隐藏…" : "删除会话…", systemImage: "trash")
              }
            } label: {
              Image(systemName: "ellipsis")
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
            }
            .accessibilityLabel("\(record.title)操作")
          }
        }
        .padding(.horizontal, 12)
        .magpieGlassSurface(in: RoundedRectangle(cornerRadius: 16, style: .continuous))
      }
      if filteredRecords.isEmpty {
        NativeUnavailableView {
          Label(page.records.isEmpty ? "尚无会话" : "没有匹配的会话", systemImage: "bubble.left.and.bubble.right")
        } description: {
          Text("会话正文不会在列表自动读取。搜索、全文、录制和导出仍需按需原生化。")
        } actions: { EmptyView() }
      }
      if page.sessionHasMore {
        VStack(spacing: 8) {
          if let error = page.sessionPageError {
            Text(error).font(.caption).foregroundStyle(.red)
          }
          Button {
            Task { await page.loadMoreSessions() }
          } label: {
            if page.isLoadingMoreSessions {
              ProgressView("正在加载下一页")
                .frame(maxWidth: .infinity, minHeight: 44)
            } else {
              Label("加载更多会话", systemImage: "arrow.down.circle")
                .frame(maxWidth: .infinity, minHeight: 44)
            }
          }
          .buttonStyle(.bordered)
          .disabled(page.isLoadingMoreSessions || page.isLoading)
          .accessibilityIdentifier("magpie.native.sessions.load-more")
        }
      }
      sessionTrashList
    }
  }

  private var sessionFullTextSearch: some View {
    VStack(alignment: .leading, spacing: 9) {
      HStack {
        Label("会话正文搜索", systemImage: "text.magnifyingglass")
          .font(.subheadline.weight(.semibold))
        Spacer()
        if sessionSearchHits != nil {
          Button("清除结果") { sessionSearchHits = nil }
            .font(.caption)
        }
      }
      HStack(spacing: 8) {
        TextField("输入至少两个字符", text: $sessionQuery)
          .textInputAutocapitalization(.never)
          .autocorrectionDisabled()
          .accessibilityIdentifier("magpie.native.sessions.fulltext-query")
        Button {
          Task {
            let request = UUID()
            sessionSearchGeneration = request
            isSearchingSessions = true
            let hits = await page.searchSessions(sessionQuery, onlyTyped: sessionOnlyTyped)
            guard sessionSearchGeneration == request else { return }
            sessionSearchHits = hits
            isSearchingSessions = false
          }
        } label: {
          if isSearchingSessions { ProgressView().frame(width: 42, height: 42) }
          else { Image(systemName: "magnifyingglass").frame(width: 42, height: 42) }
        }
        .disabled(isSearchingSessions || sessionQuery.trimmingCharacters(in: .whitespacesAndNewlines).count < 2)
        .accessibilityLabel("搜索会话正文")
        .accessibilityIdentifier("magpie.native.sessions.fulltext-submit")
      }
      Toggle("仅搜索用户输入", isOn: $sessionOnlyTyped)
        .font(.caption)
        .accessibilityIdentifier("magpie.native.sessions.only-typed")
      Text("搜索仅在点按按钮后发送。结果片段可能包含会话正文。")
        .font(.caption2).foregroundStyle(.secondary)
      if let hits = sessionSearchHits {
        if hits.isEmpty {
          Text("没有匹配结果。")
            .font(.caption).foregroundStyle(.secondary)
        } else {
          ForEach(hits) { hit in
            VStack(alignment: .leading, spacing: 5) {
              Text("\(hit.sessionID) · \(hit.role)")
                .font(.caption.weight(.semibold)).foregroundStyle(.secondary)
              Text(hit.before + hit.match + hit.after)
                .font(.footnote)
                .lineLimit(5)
                .textSelection(.enabled)
                .privacySensitive()
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(10)
            .magpieGlassSurface(in: RoundedRectangle(cornerRadius: 13, style: .continuous))
          }
        }
      }
    }
    .padding(12)
    .magpieGlassSurface(in: RoundedRectangle(cornerRadius: 16, style: .continuous))
    .onChange(of: sessionQuery) { _ in
      sessionSearchGeneration = UUID()
      sessionSearchHits = nil
      isSearchingSessions = false
    }
    .accessibilityElement(children: .contain)
    .accessibilityIdentifier("magpie.native.sessions.fulltext")
  }

  private var sessionTrashList: some View {
    VStack(alignment: .leading, spacing: 8) {
      HStack {
        Text("回收站").font(.headline)
        Spacer()
        Text("\(page.sessionTrash.count) 项").font(.caption).foregroundStyle(.secondary)
      }
      if page.sessionTrash.isEmpty {
        Text("没有待恢复的会话。")
          .font(.caption).foregroundStyle(.secondary)
          .frame(maxWidth: .infinity, alignment: .leading)
          .padding(13)
          .magpieGlassSurface(in: RoundedRectangle(cornerRadius: 15, style: .continuous))
      } else {
        ForEach(Array(page.sessionTrash.enumerated()), id: \.element.id) { index, item in
          HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 4) {
              Text(item.title).font(.subheadline.weight(.semibold)).lineLimit(2)
              Text([item.agent, item.deleted].filter { !$0.isEmpty }.joined(separator: " · "))
                .font(.caption).foregroundStyle(.secondary).lineLimit(1)
              if item.gateway { Label("网关记录", systemImage: "point.3.connected.trianglepath.dotted").font(.caption2) }
            }
            Spacer(minLength: 4)
            Menu {
              Button {
                sessionAction = NativeSessionActionRequest(action: .restore(item))
              } label: { Label("恢复…", systemImage: "arrow.uturn.backward") }
              Button(role: .destructive) {
                sessionAction = NativeSessionActionRequest(action: .purge(item))
              } label: { Label("永久清除…", systemImage: "trash") }
            } label: {
              Image(systemName: "ellipsis")
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
            }
            .accessibilityLabel("回收站项目 \(index + 1) 操作")
          }
          .padding(.horizontal, 12)
          .padding(.vertical, 8)
          .magpieGlassSurface(in: RoundedRectangle(cornerRadius: 16, style: .continuous))
          .accessibilityIdentifier("magpie.native.sessions.trash.\(index)")
        }
      }
    }
    .padding(.top, 8)
  }

  private var artifactList: some View {
    let artifacts = page.artifacts
    let filteredArtifacts = NativeArtifact.matching(artifacts, query: search, visibility: artifactVisibilityFilter)
    let isFiltering = artifactVisibilityFilter != .all || !search.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    return VStack(alignment: .leading, spacing: 10) {
      HStack {
        Text("资源库制品").font(.headline)
        Spacer()
        Text(isFiltering ? "\(filteredArtifacts.count) / \(artifacts.count) 项" : "\(artifacts.count) 项")
          .font(.caption).foregroundStyle(.secondary)
          .accessibilityIdentifier("magpie.native.artifacts.count")
      }
      HStack(spacing: 9) {
        Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
        TextField("搜索制品", text: $search)
          .textInputAutocapitalization(.never)
          .autocorrectionDisabled()
          .accessibilityIdentifier("magpie.native.artifacts.search")
      }
      .padding(.horizontal, 12)
      .frame(minHeight: 46)
      .magpieGlassSurface(in: RoundedRectangle(cornerRadius: 15, style: .continuous))
      HStack(spacing: 8) {
        Menu {
          ForEach(NativeArtifactVisibilityFilter.allCases, id: \.self) { filter in
            Button(filter.title) { artifactVisibilityFilter = filter }
          }
        } label: {
          Label(artifactVisibilityFilter.title, systemImage: "line.3.horizontal.decrease.circle")
            .fixedSize(horizontal: false, vertical: true)
            .frame(minHeight: 44)
        }
        .buttonStyle(.bordered)
        .accessibilityLabel("制品公开状态")
        .accessibilityValue(artifactVisibilityFilter.title)
        .accessibilityIdentifier("magpie.native.artifacts.visibility-filter")
        Spacer(minLength: 0)
        if isFiltering {
          Button {
            search = ""
            artifactVisibilityFilter = .all
          } label: {
            Label("清除筛选", systemImage: "xmark.circle")
              .labelStyle(.iconOnly)
              .frame(width: 44, height: 44)
          }
          .accessibilityIdentifier("magpie.native.artifacts.reset-filters")
        }
      }
      Text("只筛选已加载制品；公开状态来自当前快照，不会改变分享状态。")
        .font(.caption2).foregroundStyle(.secondary)
        .fixedSize(horizontal: false, vertical: true)
      if filteredArtifacts.isEmpty {
        NativeUnavailableView {
          Label(artifacts.isEmpty ? "尚无制品" : "没有匹配的制品", systemImage: "shippingbox")
        } description: {
          Text("制品由 Magpie agent 创建。版本信息仅展示经校验的元数据；公开分享、所有者链接和删除均需单独确认。")
        } actions: { EmptyView() }
      } else {
        ForEach(filteredArtifacts) { artifact in
          VStack(alignment: .leading, spacing: 9) {
            HStack(alignment: .top, spacing: 8) {
              NavigationLink {
                NativeArtifactDetail(artifact: artifact)
              } label: {
                VStack(alignment: .leading, spacing: 4) {
                  Text(artifact.title).font(.subheadline.weight(.semibold)).foregroundStyle(.primary)
                  Text(artifact.id).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
              }
              .buttonStyle(.plain)
              Menu {
                if artifact.isShared {
                  Button {
                    artifactAction = NativeArtifactActionRequest(action: .unshare, artifactID: artifact.id)
                  } label: { Label("取消公开分享…", systemImage: "link.badge.minus") }
                } else {
                  Button {
                    artifactAction = NativeArtifactActionRequest(action: .share, artifactID: artifact.id)
                  } label: { Label("公开分享…", systemImage: "square.and.arrow.up") }
                }
                Button {
                  artifactAction = NativeArtifactActionRequest(action: .ownerLink, artifactID: artifact.id)
                } label: { Label("生成所有者链接…", systemImage: "person.crop.circle.badge.key") }
                Divider()
                Button(role: .destructive) {
                  artifactAction = NativeArtifactActionRequest(action: .delete, artifactID: artifact.id)
                } label: { Label("删除制品及所有版本…", systemImage: "trash") }
              } label: {
                Image(systemName: "ellipsis")
                  .frame(width: 44, height: 44)
                  .contentShape(Rectangle())
              }
              .accessibilityLabel("\(artifact.title)操作")
            }
            if !artifact.description.isEmpty {
              Text(artifact.description).font(.caption).foregroundStyle(.secondary).lineLimit(3)
            }
            HStack(spacing: 10) {
              Label("\(artifact.versions.count) 个版本", systemImage: "clock.arrow.circlepath")
              if artifact.isShared { Label("已公开", systemImage: "globe") }
              Text("更新 \(artifact.updated.formatted(date: .abbreviated, time: .shortened))").lineLimit(1)
            }
            .font(.caption2).foregroundStyle(.secondary)
          }
          .padding(12)
          .magpieGlassSurface(in: RoundedRectangle(cornerRadius: 17, style: .continuous))
          .accessibilityIdentifier("magpie.native.artifacts.row.\(artifact.id)")
        }
      }
    }
  }

  private var settingsControls: some View {
    VStack(alignment: .leading, spacing: 11) {
      Text("Magpie 偏好").font(.headline)
      Text("外观在点按“保存”后生效，其他开关单独保存。更多选项请打开原版管理页面。")
        .font(.caption).foregroundStyle(.secondary)
        .fixedSize(horizontal: false, vertical: true)
      if let appearance = page.settingsAppearance {
        NativeWebAppearanceRow(appearance: appearance) { editingWebAppearance = true }
          .disabled(page.isSavingSettings)
      }
      VStack(alignment: .leading, spacing: 8) {
        Text("额度显示").font(.subheadline.weight(.semibold))
        Picker("额度显示", selection: Binding(
          get: { page.settingsQuotaLeft },
          set: { value in Task { await page.updateQuotaLeft(value) } }
        )) {
          Text("已用").tag(false)
          Text("剩余").tag(true)
        }
        .pickerStyle(.segmented)
        .accessibilityIdentifier("magpie.native.settings.quotaLeft")
        Text("适用于当前实例的额度窗口、面板和托盘；不改变额度或读取策略。")
          .font(.caption).foregroundStyle(.secondary)
      }
      .padding(.horizontal, 13)
      .padding(.vertical, 9)
      .magpieGlassSurface(in: RoundedRectangle(cornerRadius: 15, style: .continuous))
      .disabled(page.isSavingSettings || !page.settingsReadyForEditing)
      ForEach(page.settingsToggles) { item in
        Toggle(isOn: Binding(
          get: { page.settingsToggles.first(where: { $0.id == item.id })?.value ?? item.value },
          set: { value in Task { await page.updateSetting(item.id, value: value) } }
        )) {
          VStack(alignment: .leading, spacing: 3) {
            Text(item.title).font(.subheadline.weight(.semibold))
            Text(item.subtitle).font(.caption).foregroundStyle(.secondary)
          }
        }
        .tint(.accentColor)
        .padding(.horizontal, 13)
        .padding(.vertical, 9)
        .magpieGlassSurface(in: RoundedRectangle(cornerRadius: 15, style: .continuous))
        .disabled(page.isSavingSettings)
        .accessibilityIdentifier("magpie.native.settings.\(item.id)")
      }
      if page.settingsToggles.isEmpty {
        NativeUnavailableView {
          Label("没有可安全原生化的偏好", systemImage: "slider.horizontal.3")
        } description: {
          Text("请刷新当前实例，或使用右上角完整原版页面编辑高级设置。")
        } actions: { EmptyView() }
      }
      Label("网络、密钥、请求正文、遥测、录制、账号发现、自动更新和远端控制等高影响设置不会出现在这里。", systemImage: "lock.shield")
        .font(.caption2).foregroundStyle(.secondary)
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .magpieGlassSurface(in: RoundedRectangle(cornerRadius: 15, style: .continuous))
    }
  }

  private var filteredGroupSummaries: [NativeGroupSummary] {
    NativeGroupSummary.matching(page.groupSummaries, query: groupsSearch, filter: groupsFilter)
  }

  private var filteredRecords: [NativeAdminRecord] {
    NativeAdminRecord.matching(page.records, query: search)
  }

  private var records: some View {
    let snapshot = page.records
    let filter: NativeProviderPoolFilter = page.page == .providers ? providerPoolFilter : .all
    let matches = NativeAdminRecord.matching(snapshot, query: search, pool: filter)
    let isFiltering = page.page == .providers && (filter != .all || !search.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
    return VStack(alignment: .leading, spacing: 9) {
      HStack {
        Text(page.page.listTitle).font(.headline)
        Spacer()
        Text(isFiltering ? "\(matches.count) / \(snapshot.count) 项" : "\(matches.count) 项")
          .font(.caption).foregroundStyle(.secondary)
          .accessibilityIdentifier("magpie.native.\(page.page.rawValue).count")
      }
      HStack(spacing: 9) {
        Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
        TextField("搜索\(page.page.listTitle)", text: $search)
          .textInputAutocapitalization(.never)
          .autocorrectionDisabled()
          .accessibilityIdentifier("magpie.native.\(page.page.rawValue).search")
      }
      .padding(.horizontal, 12)
      .frame(minHeight: 46)
      .magpieGlassSurface(in: RoundedRectangle(cornerRadius: 15, style: .continuous))
      if page.page == .providers {
        HStack(spacing: 8) {
          NativeProviderFilterMenu(selection: $providerPoolFilter)
          Spacer(minLength: 0)
          if isFiltering {
            Button {
              search = ""
              providerPoolFilter = .all
            } label: {
              Label("清除筛选", systemImage: "xmark.circle")
                .labelStyle(.iconOnly)
                .frame(width: 44, height: 44)
            }
            .accessibilityIdentifier("magpie.native.providers.reset-filters")
          }
        }
        Text("启用数包含待命 Key，活动数指当前首选 Key。只筛选已加载的摘要，不显示账户身份或密钥。")
          .font(.caption).foregroundStyle(.secondary)
          .fixedSize(horizontal: false, vertical: true)
          .accessibilityIdentifier("magpie.native.providers.pool-summary")
        if matches.isEmpty {
          Label("没有匹配的供应商", systemImage: "magnifyingglass")
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityIdentifier("magpie.native.providers.no-matches")
        }
      }
      ForEach(matches) { record in
        HStack(spacing: 0) {
          NavigationLink {
            if page.page == .providers {
              NativeProviderEditor(page: page, record: record)
            } else if page.page == .sessions {
              NativeSessionDetail(page: page, record: record)
            } else {
              NativeAdminRecordDetail(page: page, record: record)
            }
          } label: {
            VStack(alignment: .leading, spacing: 8) {
              HStack(spacing: 11) {
                Image(systemName: page.page.rowSymbol)
                  .font(.subheadline.weight(.semibold))
                  .foregroundStyle(Color.accentColor)
                  .frame(width: 42, height: 42)
                  .background(Color.accentColor.opacity(0.10), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                VStack(alignment: .leading, spacing: 4) {
                  Text(record.title).font(.subheadline.weight(.semibold)).foregroundStyle(.primary).lineLimit(2)
                  if !record.subtitle.isEmpty || page.page != .providers {
                    Text(record.subtitle.isEmpty ? record.id : record.subtitle)
                      .font(.caption).foregroundStyle(.secondary).lineLimit(2)
                  }
                }
                Spacer(minLength: 4)
                Image(systemName: "chevron.right").font(.caption2.weight(.bold)).foregroundStyle(.tertiary)
              }
              if page.page == .providers {
                if record.values["off"] as? Bool == true {
                  Label("已停用", systemImage: "pause.circle").font(.caption).foregroundStyle(.secondary)
                }
                NativeProviderPoolBadges(pool: record.providerPool)
              }
            }
            .padding(.vertical, 9)
            .padding(.leading, 11)
            .contentShape(Rectangle())
          }
          .buttonStyle(.plain)
          if page.canRemove {
            Menu {
              Button("删除…", role: .destructive) {
                deleteTarget = record
                showingDelete = true
              }
            } label: {
              Image(systemName: "ellipsis")
                .frame(width: 44, height: 48)
                .contentShape(Rectangle())
            }
            .accessibilityLabel("\(record.title)操作")
          }
        }
        .magpieGlassSurface(in: RoundedRectangle(cornerRadius: 17, style: .continuous))
        .accessibilityIdentifier("magpie.native.\(page.page.rawValue).row.\(record.id)")
      }
    }
  }

  private func errorPanel(_ error: String) -> some View {
    VStack(alignment: .leading, spacing: 10) {
      Label("暂时无法读取数据", systemImage: "exclamationmark.triangle.fill")
        .font(.subheadline.weight(.semibold))
        .foregroundStyle(.orange)
      Text(error).font(.footnote).foregroundStyle(.secondary)
      Button("重试") { Task { await page.load() } }
        .buttonStyle(.borderedProminent)
        .controlSize(.small)
    }
    .padding(15)
    .frame(maxWidth: .infinity, alignment: .leading)
    .magpieGlassSurface(in: RoundedRectangle(cornerRadius: 18, style: .continuous))
    .accessibilityIdentifier("magpie.native.page.error")
  }

  private var emptyState: some View {
    NativeUnavailableView {
      Label(page.page.emptyTitle, systemImage: page.page.symbol)
    } description: {
      Text(page.page.emptyDescription)
    } actions: {
      Button("重新读取") { Task { await page.load() } }
        .buttonStyle(.bordered)
    }
    .padding(.top, 34)
  }

  private var nativeParityNotice: some View {
    VStack(alignment: .leading, spacing: 8) {
      Label("功能迁移中", systemImage: "arrow.triangle.2.circlepath")
        .font(.subheadline.weight(.semibold))
      Text("此原生页目前覆盖基础查看、刷新和部分管理操作。尚未移植的原版功能仍可从右上角打开；不会假称功能已完整迁移。")
        .font(.caption).foregroundStyle(.secondary)
      if let openLegacyPage {
        Button(action: openLegacyPage) {
          Label("打开完整原版管理页面", systemImage: "safari")
            .frame(maxWidth: .infinity, minHeight: 42)
        }
        .buttonStyle(.bordered)
      }
    }
    .padding(14)
    .magpieGlassSurface(in: RoundedRectangle(cornerRadius: 18, style: .continuous))
  }

  private var pluginCompatibilityCard: some View {
    VStack(alignment: .leading, spacing: 8) {
      Label("动态插件页面保持兼容", systemImage: "puzzlepiece.extension")
        .font(.subheadline.weight(.semibold))
      Text("由插件作者提供的自定义页面仍在隔离的 WebKit 容器中运行；原生插件管理页不会读取、改写或授予插件页面额外权限。")
        .font(.caption).foregroundStyle(.secondary)
      Text("打开动态页面：切换到底部「插件」标签，并从插件目录选择页面。")
        .font(.caption.weight(.medium)).foregroundStyle(Color.accentColor)
    }
    .padding(14)
    .magpieGlassSurface(in: RoundedRectangle(cornerRadius: 18, style: .continuous))
  }

  private var capabilityNote: some View {
    Label("本机与远程实例只展示服务器实际提供的能力。", systemImage: "info.circle")
      .font(.caption)
      .foregroundStyle(.secondary)
      .padding(12)
      .frame(maxWidth: .infinity, alignment: .leading)
  }
}

private struct NativeProviderFilterMenu: View {
  typealias Filter = NativeProviderPoolFilter
  @Binding var selection: Filter

  var body: some View {
    Menu {
      options(in: nil)
      Divider()
      ForEach(Filter.Group.allCases, id: \.self) { group in
        Menu(group.rawValue) { options(in: group) }
      }
    } label: {
      Label(selection.title, systemImage: "line.3.horizontal.decrease.circle")
        .fixedSize(horizontal: false, vertical: true)
        .frame(minHeight: 44)
    }
    .buttonStyle(.bordered)
    .accessibilityLabel("供应商状态筛选")
    .accessibilityValue(selection.title)
    .accessibilityIdentifier("magpie.native.providers.pool-filter")
  }

  private func options(in group: Filter.Group?) -> some View {
    ForEach(Filter.allCases.filter { $0.group == group }, id: \.self) { option in
      Button { selection = option } label: {
        if option == selection { Label(option.title, systemImage: "checkmark") }
        else { Text(option.title) }
      }
    }
  }
}

private struct NativeProviderPoolBadges: View {
  @Environment(\.dynamicTypeSize) private var dynamicTypeSize
  let pool: NativeProviderPoolSummary?

  var body: some View {
    let size: GridItem.Size = dynamicTypeSize.isAccessibilitySize ? .flexible(minimum: 0) : .adaptive(minimum: 122)
    LazyVGrid(columns: [GridItem(size, spacing: 6, alignment: .leading)], alignment: .leading, spacing: 6) {
      if let pool {
        ForEach(pool.badges, id: \.title) { badge in
          nativeAdminBadge(badge.title, symbol: badge.symbol)
            .fixedSize(horizontal: false, vertical: true)
        }
      } else {
        nativeAdminBadge("摘要不完整", symbol: "exclamationmark.triangle")
          .fixedSize(horizontal: false, vertical: true)
      }
    }
    .lineLimit(nil)
    .foregroundStyle(.secondary)
    .accessibilityElement(children: .combine)
  }
}

private struct NativeGroupPatternPreviewControl: View {
  @ObservedObject var page: NativeAdminPageModel
  let group: NativeGroupSummary

  private var state: NativeGroupPatternPreviewState? { page.groupPatternPreviews[group.id] }

  var body: some View {
    VStack(alignment: .leading, spacing: 7) {
      Button {
        Task { await page.previewGroupPatterns(group) }
      } label: {
        Label(state == .loading ? "正在核对规则…" : "预览规则命中", systemImage: "text.magnifyingglass")
          .frame(minHeight: 40)
      }
      .buttonStyle(.bordered)
      .disabled(state == .loading)
      .accessibilityIdentifier("magpie.native.groups.preview.\(group.id)")
      NativeGroupPatternPreviewResult(groupID: group.id, state: state)
    }
    .frame(maxWidth: .infinity, alignment: .leading)
    .accessibilityElement(children: .contain)
  }
}

struct NativeGroupPatternPreviewResult: View {
  let groupID: String
  let state: NativeGroupPatternPreviewState?

  var body: some View {
    VStack(alignment: .leading, spacing: 7) {
      switch state {
      case .loading:
        ProgressView("正在使用实例的匹配规则…")
          .font(.caption2).accessibilityIdentifier("magpie.native.groups.preview.loading.\(groupID)")
      case .ready(let counts):
        VStack(alignment: .leading, spacing: 3) {
          Text("仅显示命中数量，不显示模型标识。")
            .font(.caption2).foregroundStyle(.secondary)
          ForEach(counts.indices, id: \.self) { index in
            Text("规则 \(index + 1)：\(counts[index]) 个模型")
              .font(.caption2.monospacedDigit()).foregroundStyle(.secondary)
              .accessibilityIdentifier("magpie.native.groups.preview.count.\(groupID).\(index)")
          }
        }
      case .refused(let message):
        Label(message, systemImage: "exclamationmark.triangle")
          .font(.caption2).foregroundStyle(.secondary)
      case .unavailable, .stale:
        Label("暂时无法安全核对，请刷新或打开完整原版页面。", systemImage: "exclamationmark.triangle")
          .font(.caption2).foregroundStyle(.secondary)
      case nil:
        EmptyView()
      }
    }
    .frame(maxWidth: .infinity, alignment: .leading)
    .accessibilityElement(children: .contain)
  }

  #if DEBUG && targetEnvironment(simulator)
  static var testFixture: some View {
    VStack(alignment: .leading, spacing: 16) {
      NativeGroupPatternPreviewResult(groupID: "fixture", state: .ready([3, 0]))
      NativeGroupPatternPreviewResult(groupID: "refusal", state: .refused("第 2 条规则无法解析，请在原版页面检查。"))
      NativeGroupPatternPreviewResult(groupID: "loading", state: .loading)
      NativeGroupPatternPreviewResult(groupID: "unavailable", state: .unavailable)
      NativeGroupPatternPreviewResult(groupID: "stale", state: .stale)
    }
    .padding()
    .navigationTitle("路由组预览样例")
  }
  #endif
}

private struct NativeGroupRuleBadges: View {
  @Environment(\.dynamicTypeSize) private var dynamicTypeSize
  let group: NativeGroupSummary

  private struct Badge: Identifiable {
    let title: String
    let count: Int
    let symbol: String
    var id: String { title }

    init(_ title: String, _ count: Int, _ symbol: String) {
      self.title = title
      self.count = count
      self.symbol = symbol
    }
  }

  private var ruleBadges: [Badge] {
    [
      .init("规则总数", group.ruleCount, "line.3.horizontal.decrease.circle"),
      .init("意图", group.intentRuleCount, "sparkles"),
      .init("暂停", group.pauseRuleCount, "pause.circle"),
      .init("Agent 规则", group.agentRuleCount, "person.crop.circle"),
      .init("目录", group.folderRuleCount, "folder"),
      .init("时间", group.timeRuleCount, "clock"),
      .init("图片", group.imageRuleCount, "photo"),
      .init("含条件式", group.conditionRuleCount, "line.3.horizontal.decrease"),
      .init("匹配模式", group.patternCount, "text.magnifyingglass"),
      .init("停用", group.offMemberCount, "pause.circle"),
      .init("嵌套", group.holdsCount, "square.stack.3d.up")
    ].filter { $0.count > 0 }
  }

  private var conditionBadges: [Badge] {
    [
      .init("Token", group.tokenConditionCount, "number"),
      .init("推理级别", group.effortConditionCount, "brain.head.profile"),
      .init("Agent", group.agentConditionCount, "person.crop.circle"),
      .init("子 Agent", group.subagentConditionCount, "person.2"),
      .init("文本", group.textConditionCount, "text.quote")
    ].filter { $0.count > 0 }
  }

  var body: some View {
    let rules = ruleBadges
    let conditions = conditionBadges
    if !rules.isEmpty || group.classifierConfigured {
      VStack(alignment: .leading, spacing: 7) {
        badgeGrid(rules, showClassifier: group.classifierConfigured)
        if !conditions.isEmpty {
          Text("条件式明细（按条目计）")
            .fontWeight(.medium)
            .accessibilityAddTraits(.isHeader)
          badgeGrid(conditions)
        }
      }
      .font(.caption2)
      .foregroundStyle(.secondary)
    }
  }

  private func badgeGrid(_ badges: [Badge], showClassifier: Bool = false) -> some View {
    let columns = [GridItem(dynamicTypeSize.isAccessibilitySize ? .flexible() : .adaptive(minimum: 100),
                            spacing: 8, alignment: .leading)]
    return LazyVGrid(columns: columns, alignment: .leading, spacing: 6) {
      ForEach(badges) { badge in
        Label("\(badge.title) \(badge.count)", systemImage: badge.symbol)
          .fixedSize(horizontal: false, vertical: true)
      }
      if showClassifier {
        Label("分类器", systemImage: "sparkles")
          .fixedSize(horizontal: false, vertical: true)
      }
    }
  }
}

private struct NativeGatewayAddKeyButton: View {
  @ObservedObject var page: NativeAdminPageModel
  @State private var showing = false

  var body: some View {
    Button { showing = true } label: {
      Label("新建", systemImage: "plus")
        .font(.caption.weight(.semibold))
        .frame(minHeight: 38)
    }
    .buttonStyle(.bordered)
    .accessibilityIdentifier("magpie.native.gateway.add")
    .sheet(isPresented: $showing) {
      NativeGatewayKeyCreateSheet(page: page)
        .magpieSheet()
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
    }
  }
}

private struct NativeGatewayKeyCreateSheet: View {
  @ObservedObject var page: NativeAdminPageModel
  @Environment(\.dismiss) private var dismiss
  @State private var name = ""
  @State private var secret: String?
  @State private var saving = false

  var body: some View {
    NavigationStack {
      Form {
        if let secret {
          Section("一次性密钥") {
            Text("原文只在此次响应中显示。请复制到安全的密码管理器；离开本页后无法再次查看。")
              .font(.footnote).foregroundStyle(.secondary)
            Text(secret)
              .font(.system(.footnote, design: .monospaced))
              .textSelection(.enabled)
              .privacySensitive()
              .accessibilityIdentifier("magpie.native.gateway.new-secret")
          }
        } else {
          Section("创建调用密钥") {
            TextField("名称", text: $name)
              .textInputAutocapitalization(.words)
              .accessibilityIdentifier("magpie.native.gateway.create.name")
            Text("Magpie 会生成密钥原文，不会将其写入原生列表或普通日志。")
              .font(.caption).foregroundStyle(.secondary)
          }
        }
      }
      .magpiePage()
      .navigationTitle(secret == nil ? "新建网关密钥" : "保存新密钥")
      .navigationBarTitleDisplayMode(.inline)
      .toolbar {
        ToolbarItem(placement: .cancellationAction) {
          Button(secret == nil ? "取消" : "关闭") { dismiss() }
        }
        if secret == nil {
          ToolbarItem(placement: .confirmationAction) {
            Button(saving ? "创建中…" : "创建") {
              saving = true
              Task {
                secret = await page.createGatewayKey(name: name)
                saving = false
              }
            }
            .disabled(saving || name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            .accessibilityIdentifier("magpie.native.gateway.create.submit")
          }
        }
      }
      .onDisappear { secret = nil }
    }
  }
}

private struct NativeGatewayKeyRenameSheet: View {
  @ObservedObject var page: NativeAdminPageModel
  let key: NativeGatewayKey
  @Environment(\.dismiss) private var dismiss
  @State private var name: String
  @State private var saving = false

  init(page: NativeAdminPageModel, key: NativeGatewayKey) {
    self.page = page
    self.key = key
    _name = State(initialValue: key.name)
  }

  var body: some View {
    NavigationStack {
      Form {
        Section("调用密钥") {
          TextField("名称", text: $name)
            .textInputAutocapitalization(.words)
            .accessibilityIdentifier("magpie.native.gateway.rename.name")
        }
      }
      .magpiePage()
      .navigationTitle("重命名密钥")
      .navigationBarTitleDisplayMode(.inline)
      .toolbar {
        ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
        ToolbarItem(placement: .confirmationAction) {
          Button(saving ? "保存中…" : "保存") {
            saving = true
            Task {
              let saved = await page.updateGatewayKey(action: "rename-key", id: key.id, name: name)
              saving = false
              if saved { dismiss() }
            }
          }
          .disabled(saving || name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        }
      }
    }
  }
}

private struct NativeBuiltinPluginRow: View {
  @ObservedObject var page: NativeAdminPageModel
  let plugin: NativeBuiltinPlugin
  @State private var confirmingDisable = false
  @State private var showingSettings = false

  var body: some View {
    VStack(alignment: .leading, spacing: 8) {
      HStack(alignment: .top, spacing: 10) {
        VStack(alignment: .leading, spacing: 4) {
          Text(plugin.name).font(.subheadline.weight(.semibold))
          if !plugin.subtitle.isEmpty {
            Text(plugin.subtitle).font(.caption).foregroundStyle(.secondary)
              .fixedSize(horizontal: false, vertical: true)
          }
        }
        Spacer(minLength: 4)
        Toggle(plugin.name, isOn: Binding(
          get: { plugin.isOn },
          set: { enabled in
            guard !page.isLoading, !plugin.broken else { return }
            if enabled {
              Task { await page.setBuiltin(plugin, on: true) }
            } else if plugin.inUse == 0 {
              confirmingDisable = true
            }
          }
        ))
        .labelsHidden()
        .disabled(page.isLoading || plugin.broken || (plugin.isOn && plugin.inUse > 0))
        .accessibilityLabel("\(plugin.name)开关")
        .accessibilityIdentifier("magpie.native.plugins.builtin.\(plugin.id).toggle")
      }
      LazyVGrid(columns: [GridItem(.adaptive(minimum: 132), alignment: .leading)], alignment: .leading, spacing: 5) {
        Label(plugin.statusTitle, systemImage: plugin.isOn ? "checkmark.circle.fill" : "circle")
          .foregroundStyle(plugin.needsAttention ? Color.orange : (plugin.isOn ? Color.accentColor : Color.secondary))
        if plugin.inUse > 0 {
          Label("正在使用 · \(plugin.inUse)", systemImage: "lock.fill")
            .foregroundStyle(Color.orange)
        }
        if let source = plugin.source {
          Label(source.label, systemImage: "list.bullet.rectangle")
            .foregroundStyle(Color.secondary)
        }
        if plugin.hasSettings {
          Label("有设置项", systemImage: "slider.horizontal.3")
            .foregroundStyle(Color.secondary)
        }
      }
      .font(.caption2)
      if plugin.canOpenSettings {
        Button {
          showingSettings = true
        } label: {
          Label("设置…", systemImage: "slider.horizontal.3")
            .font(.caption.weight(.medium))
            .frame(minHeight: 34)
        }
        .buttonStyle(.bordered)
        .accessibilityIdentifier("magpie.native.plugins.builtin.\(plugin.id).settings")
      }
      if plugin.broken {
        Label("插件配置状态异常，原版服务已禁止修改。", systemImage: "exclamationmark.triangle")
          .font(.caption2).foregroundStyle(.orange)
      } else if plugin.inUse > 0 && plugin.isOn {
        Text("正在使用的内置插件保持开启；此开关已锁定，服务器也会拒绝停用。")
          .font(.caption2).foregroundStyle(.secondary)
      }
      if plugin.canOpenSettings {
        Text("可在上方编辑非敏感设置；敏感字段保留在原版管理页。")
          .font(.caption2).foregroundStyle(.secondary)
      } else if plugin.hasSettings && !plugin.broken {
        Text("插件运行后才能打开原生设置。")
          .font(.caption2).foregroundStyle(.secondary)
      }
    }
    .padding(13)
    .magpieGlassSurface(in: RoundedRectangle(cornerRadius: 17, style: .continuous))
    .accessibilityElement(children: .contain)
    .accessibilityIdentifier("magpie.native.plugins.builtin.\(plugin.id)")
    .sheet(isPresented: $showingSettings) {
      NativeBuiltinEditorSheet(page: page, plugin: plugin)
        .magpieSheet()
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
    }
    .confirmationDialog("停用\(plugin.name)？", isPresented: $confirmingDisable, titleVisibility: .visible) {
      Button("停用", role: .destructive) {
        Task { await page.setBuiltin(plugin, on: false) }
      }
      Button("取消", role: .cancel) {}
    } message: {
      Text("停用会隐藏该内置功能在 Magpie 界面中的入口。若当前已被使用，Magpie 会保持启用并拒绝此操作。")
    }
  }
}

private struct NativeBuiltinEditorSheet: View {
  @ObservedObject var page: NativeAdminPageModel
  let plugin: NativeBuiltinPlugin
  @Environment(\.dismiss) private var dismiss
  @State private var editor: NativeBuiltinPluginEditorData?
  @State private var values: [String: String] = [:]
  @State private var loading = true
  @State private var saving = false
  @State private var localError: String?

  var body: some View {
    NavigationStack {
      Group {
        if loading {
          ProgressView("读取安全设置…")
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if let editor {
          Form {
            Section {
              Text("设置按插件 schema 校验，并只提交此表单显示的非敏感字段。")
                .font(.footnote).foregroundStyle(.secondary)
              if editor.omittedSensitiveSettings {
                Label("敏感或不支持的字段未在原生表单读取；完整设置请使用原版管理页。", systemImage: "lock.fill")
                  .font(.caption).foregroundStyle(.orange)
              }
              if editor.fields.isEmpty {
                Text("没有可安全编辑的原生字段；请通过完整原版管理页编辑此插件设置。")
                  .font(.caption).foregroundStyle(.secondary)
              }
            }
            ForEach(editor.fields) { field in
              Section {
                settingInput(field)
                if !field.description.isEmpty {
                  Text(field.description).font(.caption).foregroundStyle(.secondary)
                }
              } header: { Text(field.title) }
            }
          }
        } else {
          NativeUnavailableView {
            Label("无法打开安全设置", systemImage: "exclamationmark.triangle")
          } description: {
            Text(localError ?? "该插件的设置 schema 暂不兼容。")
          } actions: { EmptyView() }
        }
      }
      .navigationTitle("\(plugin.name)设置")
      .navigationBarTitleDisplayMode(.inline)
      .toolbar {
        ToolbarItem(placement: .cancellationAction) {
          Button("关闭") { dismiss() }
        }
        if let editor, !editor.fields.isEmpty {
          ToolbarItem(placement: .confirmationAction) {
            Button {
              Task {
                saving = true
                let ok = await page.saveBuiltinConfig(editor, values: values)
                saving = false
                if ok { dismiss() }
              }
            } label: {
              if saving { ProgressView() } else { Text("保存") }
            }
            .disabled(saving || loading)
            .accessibilityIdentifier("magpie.native.plugins.builtin.\(plugin.id).save")
          }
        }
      }
      .task {
        let loaded = await page.loadBuiltinEditor(for: plugin)
        editor = loaded
        localError = page.error
        if let loaded { values = Dictionary(uniqueKeysWithValues: loaded.fields.map { ($0.id, $0.value) }) }
        loading = false
      }
      .onDisappear {
        values.removeAll()
        editor = nil
        localError = nil
      }
    }
  }

  @ViewBuilder
  private func settingInput(_ field: NativeBuiltinSettingField) -> some View {
    if field.type == "boolean" {
      Toggle(field.title, isOn: Binding(
        get: { (values[field.id] ?? field.value) == "true" },
        set: { values[field.id] = $0 ? "true" : "false" }
      ))
      .labelsHidden()
      .accessibilityIdentifier("magpie.native.plugins.builtin.\(plugin.id).field.\(field.id)")
    } else if !field.choices.isEmpty {
      Picker(field.title, selection: Binding(
        get: { values[field.id] ?? field.value },
        set: { values[field.id] = $0 }
      )) {
        ForEach(field.choices, id: \.self) { choice in
          Text(choice).tag(choice)
        }
      }
      .accessibilityIdentifier("magpie.native.plugins.builtin.\(plugin.id).field.\(field.id)")
    } else {
      TextField(field.title, text: Binding(
        get: { values[field.id] ?? field.value },
        set: { values[field.id] = $0 }
      ))
      .textInputAutocapitalization(.never)
      .autocorrectionDisabled()
      .accessibilityIdentifier("magpie.native.plugins.builtin.\(plugin.id).field.\(field.id)")
    }
  }
}

private enum NativeGatewayKeyAction: String, Identifiable {
  case enable, disable, remove
  var id: String { rawValue }
  var title: String {
    switch self {
    case .enable: return "启用调用密钥？"
    case .disable: return "停用调用密钥？"
    case .remove: return "永久删除调用密钥？"
    }
  }
  var buttonTitle: String {
    switch self {
    case .enable: return "启用"
    case .disable: return "停用"
    case .remove: return "删除"
    }
  }
  var apiAction: String {
    switch self {
    case .enable: return "on-key"
    case .disable: return "off-key"
    case .remove: return "remove-key"
    }
  }
  var message: String {
    switch self {
    case .enable: return "允许持有此密钥的客户端继续调用网关。"
    case .disable: return "会立即阻止持有此密钥的客户端调用网关。"
    case .remove: return "删除不可撤销；使用此密钥的客户端将无法继续调用。"
    }
  }
}

private struct NativeGatewayKeyRow: View {
  @ObservedObject var page: NativeAdminPageModel
  let key: NativeGatewayKey
  @State private var pendingAction: NativeGatewayKeyAction?
  @State private var showingRename = false

  var body: some View {
    HStack(spacing: 10) {
      Image(systemName: key.lan ? "network" : "key.fill")
        .foregroundStyle(key.off ? Color.secondary : Color.accentColor)
        .frame(width: 38, height: 38)
        .background(Color.accentColor.opacity(0.11), in: RoundedRectangle(cornerRadius: 13, style: .continuous))
      VStack(alignment: .leading, spacing: 5) {
        HStack {
          Text(key.name).font(.subheadline.weight(.semibold)).lineLimit(2)
          Spacer(minLength: 4)
          Text(key.off ? "已停用" : "可用")
            .font(.caption2.weight(.semibold))
            .foregroundStyle(key.off ? Color.secondary : Color.green)
        }
        Text(key.masked.isEmpty ? "密钥值不在原生列表中回显" : key.masked)
          .font(.caption.monospaced()).foregroundStyle(.secondary)
          .textSelection(.disabled)
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 82), alignment: .leading)],
                  alignment: .leading, spacing: 6) {
          if key.lan { nativeAdminBadge("LAN", symbol: "wifi") }
          if key.readOnly { nativeAdminBadge("只读", symbol: "eye") }
          if key.browser { nativeAdminBadge("浏览器", symbol: "safari") }
          if key.quotas { nativeAdminBadge("配额", symbol: "chart.bar") }
          if key.admin { nativeAdminBadge("管理", symbol: "lock.shield") }
          if key.memory { nativeAdminBadge("记忆", symbol: "brain.head.profile") }
          if key.library { nativeAdminBadge("资源库", symbol: "books.vertical") }
          if key.issues { nativeAdminBadge("可发放", symbol: "key") }
          if key.kinds { nativeAdminBadge("多类型", symbol: "square.stack.3d.up") }
          if key.concurrencyLimited { nativeAdminBadge("并发限额", symbol: "arrow.up.arrow.down") }
          if key.sessionsLimited { nativeAdminBadge("会话限额", symbol: "bubble.left.and.bubble.right") }
          if key.noQueue { nativeAdminBadge("不排队", symbol: "bolt.horizontal") }
          if key.serviceTierConfigured { nativeAdminBadge("服务等级", symbol: "speedometer") }
          if key.redactConfigured { nativeAdminBadge("独立脱敏", symbol: "eye.slash") }
          if key.routingConfigured { nativeAdminBadge("独立路由", symbol: "arrow.triangle.branch") }
          if key.modelScope == "none" {
            nativeAdminBadge("无模型", symbol: "cube")
            if key.accountScopeCount > 0 { nativeAdminBadge("账户条目 \(key.accountScopeCount)", symbol: "person.crop.circle") }
          }
          if key.modelScope == "limited" { nativeAdminBadge("模型范围 \(key.modelScopeCount)", symbol: "cube") }
          if key.modelScope == "accounts" { nativeAdminBadge("账户条目 \(key.accountScopeCount)", symbol: "person.crop.circle") }
          if key.modelScope == "models+accounts" {
            nativeAdminBadge("模型 \(key.modelScopeCount) · 账户条目 \(key.accountScopeCount)", symbol: "cube")
          }
          if key.mcpScope == "none" { nativeAdminBadge("无 MCP", symbol: "server.rack") }
          if key.mcpScope == "limited" { nativeAdminBadge("MCP 范围 \(key.mcpScopeCount)", symbol: "server.rack") }
          if key.aliasCount > 0 { nativeAdminBadge("别名 \(key.aliasCount)", symbol: "textformat") }
          if key.limitCount > 0 { nativeAdminBadge("限额 \(key.limitCount)", symbol: "gauge.with.dots.needle.67percent") }
          if !key.expires.isEmpty { nativeAdminBadge("有期限", symbol: "clock") }
        }
      }
      Menu {
        Button { showingRename = true } label: { Label("重命名", systemImage: "pencil") }
        Button { pendingAction = key.off ? .enable : .disable } label: {
          Label(key.off ? "启用" : "停用", systemImage: key.off ? "checkmark.circle" : "pause.circle")
        }
        Button(role: .destructive) { pendingAction = .remove } label: {
          Label("删除密钥", systemImage: "trash")
        }
      } label: {
        Image(systemName: "ellipsis")
          .frame(width: 44, height: 48)
          .contentShape(Rectangle())
      }
      .accessibilityLabel("\(key.name)操作")
    }
    .padding(12)
    .magpieGlassSurface(in: RoundedRectangle(cornerRadius: 17, style: .continuous))
    .accessibilityIdentifier("magpie.native.gateway.key.\(key.id)")
    .sheet(isPresented: $showingRename) { NativeGatewayKeyRenameSheet(page: page, key: key) }
    .confirmationDialog(Text(pendingAction?.title ?? "确认操作"), isPresented: Binding(
      get: { pendingAction != nil },
      set: { if !$0 { pendingAction = nil } }
    ), titleVisibility: .visible) {
      if let action = pendingAction {
        Button(action.buttonTitle, role: action == .remove ? .destructive : nil) {
          pendingAction = nil
          Task { _ = await page.updateGatewayKey(action: action.apiAction, id: key.id) }
        }
      }
      Button("取消", role: .cancel) { pendingAction = nil }
    } message: {
      Text(pendingAction?.message ?? "")
    }
  }
}

private func nativeAdminBadge(_ title: String, symbol: String) -> some View {
  Label(title, systemImage: symbol)
    .font(.caption2.weight(.medium))
    .padding(.horizontal, 8)
    .padding(.vertical, 5)
    .background(Color.secondary.opacity(0.09), in: Capsule())
}

private struct NativeSessionDetail: View {
  @ObservedObject var page: NativeAdminPageModel
  let record: NativeAdminRecord
  @State private var transcript: NativeSessionTranscript?
  @State private var loading = false
  @State private var loadError: String?

  private var agent: String { record.values["agent"] as? String ?? "" }
  private var sessionID: String { record.values["id"] as? String ?? "" }

  var body: some View {
    ScrollView {
      VStack(alignment: .leading, spacing: 12) {
        VStack(alignment: .leading, spacing: 6) {
          Text(record.title).font(.title3.weight(.semibold))
          Text(record.subtitle.isEmpty ? sessionID : record.subtitle)
            .font(.caption).foregroundStyle(.secondary)
          Label("正文不会自动读取；点按后才向当前 Magpie 请求。", systemImage: "hand.tap")
            .font(.caption2).foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(14)
        .magpieGlassSurface(in: RoundedRectangle(cornerRadius: 17, style: .continuous))

        Button {
          Task {
            loading = true
            loadError = nil
            let result = await page.loadSessionTranscript(agent: agent, id: sessionID)
            transcript = result.0
            loadError = result.1
            loading = false
          }
        } label: {
          if loading { ProgressView("读取中…").frame(maxWidth: .infinity, minHeight: 48) }
          else { Label(transcript == nil ? "读取会话正文" : "重新读取正文", systemImage: "text.alignleft").frame(maxWidth: .infinity, minHeight: 48) }
        }
        .buttonStyle(.borderedProminent)
        .disabled(loading || agent.isEmpty || sessionID.isEmpty)
        .accessibilityIdentifier("magpie.native.sessions.transcript.load")

        if let loadError {
          Label(loadError, systemImage: "exclamationmark.triangle")
            .font(.footnote).foregroundStyle(.orange)
            .padding(12)
            .magpieGlassSurface(in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        }
        if let transcript {
          if transcript.cut {
            Label("此结果可能已截断；完整续读与导出仍待移植。", systemImage: "exclamationmark.circle")
              .font(.caption).foregroundStyle(.orange)
          }
          ForEach(transcript.parts) { part in
            VStack(alignment: .leading, spacing: 6) {
              HStack {
                Text(part.role).font(.caption.weight(.semibold))
                if !part.name.isEmpty { Text(part.name).font(.caption2) }
                Spacer()
                if !part.model.isEmpty { Text(part.model).font(.caption2).lineLimit(1) }
              }
              Text(part.text.isEmpty ? "[\(part.kind)]" : part.text)
                .font(.footnote)
                .textSelection(.enabled)
                .privacySensitive()
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(12)
            .magpieGlassSurface(in: RoundedRectangle(cornerRadius: 15, style: .continuous))
          }
        }
      }
      .padding(18)
      .frame(maxWidth: 760)
      .frame(maxWidth: .infinity)
    }
    .background(NativePalette.background.ignoresSafeArea())
    .navigationTitle("会话详情")
    .navigationBarTitleDisplayMode(.inline)
    .onDisappear { transcript = nil; loadError = nil }
  }
}

private struct NativeArtifactDetail: View {
  let artifact: NativeArtifact

  var body: some View {
    List {
      Section("制品") {
        LabeledContent("ID", value: artifact.id)
        LabeledContent("状态", value: artifact.isShared ? "已公开分享" : "未公开")
        if let version = artifact.sharedVersion, artifact.isShared {
          LabeledContent("公开版本", value: "v\(version)")
        }
        LabeledContent("创建", value: artifact.created.formatted(date: .abbreviated, time: .shortened))
        LabeledContent("更新", value: artifact.updated.formatted(date: .abbreviated, time: .shortened))
      }
      if !artifact.description.isEmpty {
        Section("说明") {
          Text(artifact.description)
            .font(.subheadline)
            .textSelection(.enabled)
        }
      }
      Section("版本（\(artifact.versions.count)）") {
        if artifact.versions.isEmpty {
          Text("当前实例没有可用的版本元数据。")
            .font(.subheadline).foregroundStyle(.secondary)
        }
        ForEach(artifact.versions) { version in
          VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline) {
              Text("版本 \(version.number)").font(.subheadline.weight(.semibold))
              Spacer()
              if !version.label.isEmpty { Text(version.label).font(.caption).foregroundStyle(.secondary) }
            }
            LabeledContent("发布时间", value: version.date.formatted(date: .abbreviated, time: .shortened))
            HStack(spacing: 16) {
              Label("\(version.files) 个文件", systemImage: "doc.on.doc")
              Label(ByteCountFormatter.string(fromByteCount: Int64(version.size), countStyle: .file), systemImage: "externaldrive")
            }
            .font(.caption).foregroundStyle(.secondary)
            if !version.agentName.isEmpty {
              LabeledContent("发布来源", value: version.agentName)
                .font(.caption)
            }
          }
          .padding(.vertical, 5)
          .accessibilityIdentifier("magpie.native.artifacts.version.\(version.number)")
        }
      }
      Section {
        Label("此页只显示经校验的版本元数据，不读取或渲染制品正文。", systemImage: "info.circle")
          .font(.caption).foregroundStyle(.secondary)
      }
    }
    .magpiePage()
    .accessibilityIdentifier("magpie.native.artifacts.detail")
    .navigationTitle(artifact.title)
    .navigationBarTitleDisplayMode(.inline)
    .toolbarBackground(.visible, for: .navigationBar)
  }
}

private struct NativeAdminRecordDetail: View {
  @ObservedObject var page: NativeAdminPageModel
  let record: NativeAdminRecord
  @State private var showingDelete = false
  @Environment(\.dismiss) private var dismiss

  var body: some View {
    List {
      Section {
        Label(record.title, systemImage: page.page.rowSymbol)
          .font(.headline)
        if !record.subtitle.isEmpty { Text(record.subtitle).font(.subheadline).foregroundStyle(.secondary) }
      }
      Section("详情") {
        ForEach(fields) { field in
          VStack(alignment: .leading, spacing: 4) {
            Text(field.id).font(.caption).foregroundStyle(.secondary)
            Text(field.value).font(.subheadline).textSelection(.enabled)
          }
          .padding(.vertical, 3)
        }
      }
      if page.canRemove {
        Section {
          Button("删除此项目…", role: .destructive) { showingDelete = true }
        }
      }
    }
    .magpiePage()
    .navigationTitle(record.title)
    .navigationBarTitleDisplayMode(.inline)
    .toolbarBackground(.visible, for: .navigationBar)
    .confirmationDialog("确认删除此项目？", isPresented: $showingDelete, titleVisibility: .visible) {
      Button("删除", role: .destructive) {
        Task { await page.remove(record); dismiss() }
      }
      Button("取消", role: .cancel) {}
    } message: { Text("将通过当前 Magpie 实例执行原有删除操作。") }
  }

  private var fields: [NativeAdminField] {
    record.values.keys.sorted().compactMap { key in
      let lower = key.lowercased()
      guard !NativeAdminPageModel.isSensitive(key),
            !["cert", "certificate", "path"].contains(where: lower.contains),
            let value = record.values[key], !(value is NSNull) else { return nil }
      if let object = value as? [String: Any] {
        return NativeAdminField(id: key, value: "\(object.count) 项")
      }
      if let list = value as? [Any] {
        if list.contains(where: { $0 is [String: Any] || $0 is [Any] }) {
          return NativeAdminField(id: key, value: "\(list.count) 项")
        }
        return NativeAdminField(id: key, value: list.map { String(describing: $0) }.joined(separator: ", "))
      }
      return NativeAdminField(id: key, value: String(describing: value))
    }
  }
}

private struct NativeArtifactLinkSheet: View {
  @Environment(\.dismiss) private var dismiss
  @State private var link: String
  let title: String

  init(title: String, url: String) {
    self.title = title
    _link = State(initialValue: url)
  }

  var body: some View {
    NavigationStack {
      VStack(alignment: .leading, spacing: 16) {
        Label(title, systemImage: "link")
          .font(.headline)
        Text(link)
          .font(.footnote.monospaced())
          .textSelection(.enabled)
          .privacySensitive()
          .accessibilityIdentifier("magpie.native.artifacts.link")
        ShareLink(item: link) {
          Label("通过系统分享…", systemImage: "square.and.arrow.up")
            .frame(maxWidth: .infinity, minHeight: 48)
        }
        .buttonStyle(.borderedProminent)
        Spacer(minLength: 0)
      }
      .padding(20)
      .navigationTitle("链接")
      .navigationBarTitleDisplayMode(.inline)
      .toolbar {
        ToolbarItem(placement: .confirmationAction) {
          Button("完成") { dismiss() }
        }
      }
      .onDisappear { link = "" }
    }
  }
}

private struct NativeProviderAddSheet: View {
  @ObservedObject var page: NativeAdminPageModel
  @Environment(\.dismiss) private var dismiss
  @State private var preset = ""
  @State private var apiKey = ""
  @State private var displayName = ""
  @State private var submitting = false

  var body: some View {
    NavigationStack {
      Form {
        Section("服务商") {
          Picker("预设", selection: $preset) {
            Text("选择供应商").tag("")
            ForEach(page.presets) { item in Text(item.title).tag(item.id) }
          }
          TextField("自定义名称（可选）", text: $displayName)
        }
        Section("凭据") {
          SecureField("API Key", text: $apiKey)
            .privacySensitive()
            .textInputAutocapitalization(.never)
            .autocorrectionDisabled()
          Text("密钥通过原有 Magpie 保存接口提交；这里不写入本机日志。")
            .font(.caption).foregroundStyle(.secondary)
        }
      }
      .magpiePage()
      .navigationTitle("添加供应商")
      .navigationBarTitleDisplayMode(.inline)
      .toolbar {
        ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
        ToolbarItem(placement: .confirmationAction) {
          Button(submitting ? "保存中…" : "添加") {
            submitting = true
            Task {
              let saved = await page.addProvider(preset: preset, key: apiKey, name: displayName)
              submitting = false
              if saved { dismiss() }
            }
          }
          .disabled(submitting || preset.isEmpty)
        }
      }
      .onDisappear { apiKey = "" }
    }
  }
}

private extension NativeAdminPageModel {
  var presets: [NativeAdminPreset] {
    guard let root = value as? [String: Any], let list = root["presets"] as? [[String: Any]] else { return [] }
    return list.compactMap { item in
      guard let id = item["id"] as? String, let name = item["name"] as? String else { return nil }
      return NativeAdminPreset(id: id, title: name)
    }.sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
  }

  var canRemove: Bool { [.providers, .artifacts, .plugins].contains(page) }

  func dismissNotice() { notice = nil; error = nil }
}

private extension NativePageCommand {
  var sectionTitle: String {
    switch self {
    case .providers, .gateway: return "接入与网关"
    case .routing, .groups, .masking: return "路由与策略"
    case .usage, .sessions, .library, .artifacts: return "数据与工作区"
    case .agents: return "远程实例"
    case .plugins: return "扩展"
    default: return "Magpie 管理"
    }
  }

  var symbol: String {
    switch self {
    case .providers: return "server.rack"
    case .routing: return "arrow.triangle.branch"
    case .groups: return "square.3.layers.3d"
    case .gateway: return "point.3.connected.trianglepath.dotted"
    case .usage: return "chart.bar.xaxis"
    case .masking: return "eye.slash"
    case .sessions: return "bubble.left.and.bubble.right"
    case .library: return "books.vertical"
    case .artifacts: return "shippingbox"
    case .plugins: return "puzzlepiece.extension"
    case .agents: return "sparkles"
    default: return "square.grid.2x2"
    }
  }

  var rowSymbol: String { symbol }

  var nativeDescription: String {
    switch self {
    case .providers: return "管理服务来源、账户与模型。密钥字段不会在列表或详情中回显。"
    case .routing: return "查看近期请求的路由轨迹与处理结果；刷新间隔由用户控制。"
    case .groups: return "查看现有路由组和服务器给出的成员信息。"
    case .gateway: return "查看当前实例状态与网关运行信息。"
    case .usage: return "查看当前统计周期。请求内容与密钥默认不展示。"
    case .masking: return "查看脱敏活动摘要。规则仍由 Magpie 核心执行。"
    case .sessions: return "浏览实例提供的会话记录；危险操作沿用服务器端确认语义。"
    case .library: return "浏览服务器提供的资源与能力。文件访问不会超出 Magpie 授权范围。"
    case .artifacts: return "查看由当前实例管理的生成制品。"
    case .plugins: return "管理插件数据；动态插件页面继续在隔离 WebKit 容器中运行。"
    case .agents: return "只读查看服务端记录的远程客户端与主动报告设备；不会控制其他计算机。"
    default: return "使用原有 Magpie 管理 API。"
    }
  }

  var listTitle: String {
    switch self {
    case .providers: return "已配置供应商"
    case .routing: return "近期请求轨迹"
    case .groups: return "路由组"
    case .gateway: return "网关项目"
    case .usage: return "统计项目"
    case .masking: return "脱敏记录"
    case .sessions: return "会话记录"
    case .library: return "资源项目"
    case .artifacts: return "制品"
    case .plugins: return "插件"
    case .agents: return "智能体"
    default: return "项目"
    }
  }

  var emptyTitle: String {
    switch self {
    case .providers: return "尚无供应商"
    case .groups: return "尚无路由组"
    case .sessions: return "没有会话记录"
    case .artifacts: return "没有制品"
    default: return "暂无数据"
    }
  }

  var emptyDescription: String {
    switch self {
    case .providers: return "可通过右上角添加现有 Magpie 供应商预设。"
    case .groups: return "路由组数据由当前实例提供。"
    case .sessions: return "当前实例暂未返回会话记录。"
    case .artifacts: return "生成的制品会显示在这里。"
    default: return "请下拉刷新，或检查当前实例的服务状态。"
    }
  }
}
