import Foundation

@MainActor
enum WorkBuddyPortalLedgerReader {
    static let detailsURL = URL(string: "https://www.workbuddy.cn/profile/plans-usage#usage-detail")!

    static func isDetails(_ url: URL?) -> Bool {
        guard let url else { return false }
        return url.scheme == "https" && url.host == detailsURL.host
            && (url.port == nil || url.port == 443) && url.user == nil && url.password == nil
            && url.path == detailsURL.path && url.query == nil && url.fragment == detailsURL.fragment
    }

    struct Observation: Decodable {
        struct Row: Decodable {
            let timestamp: Double
            let charged: Double
        }

        let rows: [Row]?
        let coveredFrom: Double?
        let coveredThrough: Double?
        let opensDetails: Bool?
        let finished: Bool?
        let needsLogin: Bool?

        func ledger(asOf: Date) -> WorkBuddyCreditLedger? {
            guard let rows, let coveredFrom, let coveredThrough, coveredFrom.isFinite, coveredThrough.isFinite else {
                return nil
            }
            let cutoff = min(asOf, Date(timeIntervalSince1970: coveredThrough / 1_000))
            let coveredFromDate = Date(timeIntervalSince1970: coveredFrom / 1_000)
            guard coveredFromDate <= cutoff else { return nil }
            let events = rows.map {
                WorkBuddyCreditEvent(at: Date(timeIntervalSince1970: $0.timestamp / 1_000), charged: $0.charged)
            }
            return WorkBuddyCreditLedger(asOf: cutoff, coveredFrom: coveredFromDate, events: events)
        }
    }

    // Observe responses from the normal portal controls. The browser sends every original request
    // unchanged. Only the timing and amount of WorkBuddy debits leave the page.
    static let script = #"""
    (() => {
      const origin = "https://www.workbuddy.cn";
      const portalPath = "\#(WorkBuddyAccountConnection.portalURL.path)";
      const detailsPath = "\#(detailsURL.path)";
      const detailsHash = "#\#(detailsURL.fragment!)";
      const endpoint = "/billing/meter/get-user-request-usage";
      const week = 7 * 24 * 60 * 60 * 1000;
      if (location.origin !== origin) return;
      const recent = location.pathname === portalPath || location.pathname === portalPath + "/";
      if (!recent && (location.pathname !== detailsPath || location.hash !== detailsHash || location.search)) return;

      const workBuddy = new Set(["codebuddy", "workbuddy"]);
      const otherProducts = new Set(["meeting", "doc", "docs", "tencentdocs", "ima", "drive", "netdisk", "netdrive"]);
      let sequence, best, recentAnswered = false, finished = false, needsLogin = false;
      let tabClicked = false, filterOpened = false, filterSelected = false;
      let sizeOpened = false, sizeChanged = false;
      let nextClicked = false, awaitingReplies = 0;

      function isEndpoint(value) {
        try {
          const url = new URL(value, origin);
          return url.origin === origin && url.pathname === endpoint;
        } catch {
          return false;
        }
      }

      function timestampOf(value) {
        if (typeof value !== "string") return NaN;
        const match = /^(\d{4}-\d{2}-\d{2})[ T]([01]\d|2[0-3]):([0-5]\d):([0-5]\d)(\.\d+)?(Z|[+-]\d{2}:?\d{2})?$/.exec(value.trim());
        if (!match) return NaN;
        const [, day, hour, minute, second, fraction, zone] = match;
        const calendarDay = new Date(day + "T00:00:00Z");
        if (!Number.isFinite(calendarDay.getTime()) || calendarDay.toISOString().slice(0, 10) !== day) return NaN;
        return Date.parse(day + "T" + hour + ":" + minute + ":" + second + (fraction ?? "") + (zone ?? "+08:00"));
      }

      function queryOf(body) {
        const query = JSON.parse(body);
        const start = timestampOf(query.startTime);
        const end = timestampOf(query.endTime);
        if (!Number.isFinite(start) || !Number.isFinite(end) || end < start) return null;
        const v2 = query.version === 2;
        if (v2 && (typeof query.pageToken !== "string" || query.timezone !== "Asia/Shanghai")) return null;
        if (!v2 && (!Number.isSafeInteger(query.pageNum) || query.pageNum < 1)) return null;
        if (!Number.isSafeInteger(query.pageSize) || query.pageSize < 1 || query.pageSize > 100) return null;
        const filtered = Array.isArray(query.appTypes) && query.appTypes.length === 1 && workBuddy.has(query.appTypes[0]);
        if ((recent || query.appTypes?.length) && !filtered) return null;
        return {
          start, end, v2, filtered, size: query.pageSize,
          page: v2 ? query.pageToken : query.pageNum,
          first: v2 ? query.pageToken === "" : query.pageNum === 1,
          key: JSON.stringify([start, end, v2, filtered, query.pageSize]),
        };
      }

      function observe(query, status, body) {
        if (recent) recentAnswered = true;
        nextClicked = false;
        if (status === 401 || body?.code === 401 || body?.code === "401") {
          needsLogin = true;
          return;
        }
        const page = body?.data;
        if (status !== 200 || (body?.code != null && ![0, "0"].includes(body.code))
            || !Array.isArray(page?.data) || page.data.length > query.size) return;
        if (!query.filtered && document.querySelector(".request-usage-table__buddy-filter")) return;
        const total = page.total == null ? null : Number(page.total);
        if (total !== null && (!Number.isSafeInteger(total) || total < 0)) return;
        if (!query.v2 && total === null && (!recent || page.data.length === 0)) return;
        const more = query.v2 ? (page.nextPageToken ?? "") : total === null || query.page * query.size < total;
        if ((query.v2 && typeof more !== "string") || (more && page.data.length === 0)) return;

        if (query.first && (!sequence || sequence.key !== query.key || sequence.next === query.page)) {
          sequence = {
            key: query.key, start: query.start, end: query.end, next: query.page,
            rows: [], seen: new Set(), cursors: new Set(), oldest: Infinity, count: 0,
          };
        }
        const current = sequence;
        if (!current || current.key !== query.key || current.next !== query.page) return;
        if (query.v2 && more && (more === query.page || current.cursors.has(more))) return;
        if (!query.v2 && total !== null && current.count + page.data.length > total) return;
        if (!query.v2 && total !== null && more && page.data.length !== query.size) return;

        const rows = [];
        const ids = new Set();
        let oldest = current.oldest;
        for (const row of page.data) {
          const timestamp = timestampOf(row?.requestTime);
          if (!Number.isFinite(timestamp) || timestamp > oldest || timestamp < query.start || timestamp > query.end + 999)
            return;
          oldest = timestamp;
          const type = row.appType;
          if ((type == null || type === "") ? !query.filtered : !workBuddy.has(type)) {
            if (!query.filtered && otherProducts.has(type)) continue;
            return;
          }
          const value = row.credit;
          const charged = typeof value === "string" && /^\d+(?:\.\d+)?$/.test(value.trim()) ? Number(value) : value;
          if (typeof charged !== "number" || !Number.isFinite(charged) || charged < 0) return;
          const id = row.requestId;
          if (id && (current.seen.has(id) || ids.has(id))) return;
          if (id) ids.add(id);
          if (charged > 0) rows.push({timestamp, charged});
        }

        const count = current.count + page.data.length;
        if (!query.v2 && !more && count !== total) return;
        if (query.v2 && !more && ((total !== null && total !== count) || (page.nextPageToken == null
            && (page.data.length === query.size || (total === null && body.code == null))))) return;
        current.count = count;
        for (const id of ids) current.seen.add(id);
        current.rows.push(...rows);
        current.oldest = oldest;
        current.next = more ? (query.v2 ? more : query.page + 1) : null;
        if (query.v2 && more) current.cursors.add(more);
        // An incomplete page sequence covers dates strictly newer than its oldest record.
        const coveredFrom = more ? oldest + 1 : query.start;
        const candidate = {coveredFrom, end: query.end, rows: current.rows.slice()};
        if (!best || coveredFrom <= best.coveredFrom) best = candidate;
        if (!recent && !more) finished = true;
      }

      const xhrOpen = XMLHttpRequest.prototype.open;
      const xhrSend = XMLHttpRequest.prototype.send;
      const usageRequests = new WeakSet();
      XMLHttpRequest.prototype.open = function(method, url, ...options) {
        if (String(method).toUpperCase() === "POST" && isEndpoint(url)) usageRequests.add(this);
        else usageRequests.delete(this);
        return xhrOpen.call(this, method, url, ...options);
      };
      XMLHttpRequest.prototype.send = function(body) {
        if (usageRequests.has(this) && typeof body === "string") {
          try {
            const query = queryOf(body);
            if (query) {
              awaitingReplies++;
              this.addEventListener("loadend", () => {
                awaitingReplies--;
                if (recent) recentAnswered = true;
                if (!this.responseURL || !isEndpoint(this.responseURL)) return;
                if (this.status === 401) { needsLogin = true; return; }
                try {
                  const response = this.responseType === "json" ? this.response : JSON.parse(this.responseText);
                  observe(query, this.status, response);
                } catch {}
              }, {once: true});
            }
          } catch {}
        }
        return xhrSend.call(this, body);
      };

      const clickByLabel = (scope, wanted) => Array.from(document.querySelectorAll(scope))
        .find(element => element.textContent.trim() === wanted);
      function readRecent(canOpenDetails) {
        if (!tabClicked) {
          const tab = clickByLabel(".credits-usage__tabs button", "消耗明细");
          if (tab) { tabClicked = true; tab.click(); }
        }
        const link = document.querySelector(".credits-detail__more");
        return (recentAnswered || canOpenDetails) && link?.origin === origin && link.pathname === detailsPath
          && link.hash === detailsHash && !link.search;
      }

      function advanceDetails() {
        if (!tabClicked) {
          const tab = clickByLabel("#usage-detail .buddy-one-detail-tabs button", "消耗明细");
          if (tab) { tabClicked = true; tab.click(); return; }
        }
        const filter = document.querySelector(".request-usage-table__buddy-filter");
        if (filter && !filterSelected) {
          if (!filterOpened) {
            filterOpened = true;
            (filter.querySelector(".t-select__wrap, [role=combobox], input") ?? filter).click();
            return;
          }
          const option = clickByLabel(".request-usage-table__buddy-filter-popup [role=option], .request-usage-table__buddy-filter-popup li", "WorkBuddy");
          if (option) { filterSelected = true; option.click(); }
          return;
        }
        if (finished || awaitingReplies > 0 || sequence?.next == null) return;
        const pageSize = document.querySelector("#usage-detail .request-usage-table__page-size");
        if (pageSize && sequence?.key && !sizeChanged) {
          if (!sizeOpened) { sizeOpened = true; pageSize.click(); return; }
          const options = Array.from(document.querySelectorAll("#usage-detail .request-usage-table__page-size-option"));
          const largest = options.at(-1);
          if (!largest) return;
          sizeChanged = true;
          if (!largest.classList.contains("is-active")) { largest.click(); return; }
          pageSize.click();
        }
        if (nextClicked) return;
        const arrows = document.querySelectorAll("#usage-detail .request-usage-table__page-arrow");
        const next = arrows[1];
        if (next && !next.disabled) { nextClicked = true; next.click(); }
      }

      window.__tokenBarReadWorkBuddyLedger = (asOf, canOpenDetails) => {
        const login = Array.from(document.querySelectorAll('[role="dialog"]'))
          .some(dialog => dialog.getClientRects().length > 0 && !dialog.closest('[hidden], [aria-hidden="true"]')
            && getComputedStyle(dialog).visibility === "visible" && /微信扫码登录|扫码登录|登录 WorkBuddy/.test(dialog.textContent ?? ""));
        if (needsLogin || login) return JSON.stringify({needsLogin: true});
        const opensDetails = recent && readRecent(canOpenDetails);
        if (!recent && !(best?.end + 999 >= asOf && asOf - best.coveredFrom >= week)) advanceDetails();
        const coveredThrough = best ? Math.min(asOf, best.end + 999) : null;
        const covered = best && best.coveredFrom <= coveredThrough;
        const enoughHistory = covered && coveredThrough === asOf && asOf - best.coveredFrom >= week;
        if (!covered && !opensDetails && !finished) return null;
        return JSON.stringify({
          opensDetails: opensDetails && !enoughHistory, finished: finished || enoughHistory,
          ...(covered ? {
            coveredFrom: best.coveredFrom, coveredThrough,
            rows: best.rows.filter(row => row.timestamp <= coveredThrough),
          } : {}),
        });
      };
    })();
    """#
}
