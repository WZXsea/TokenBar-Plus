(() => {
  if (window.top && window.top !== window) return;
  const origin = "https://www.workbuddy.cn";
  const portalPath = "/profile/credits-usage";
  const path = "/billing/meter/get-user-resource-summary";
  function isPortal() {
    return location.origin === origin && (location.pathname === portalPath || location.pathname === portalPath + "/");
  }
  if (!isPortal()) return;

  let summary = null;
  let needsLogin = false;
  let invalidResponse = false;

  function isSummary(url) {
    try {
      const target = new URL(url, origin);
      return target.origin === origin && target.pathname === path;
    } catch {
      return false;
    }
  }

  function count(value) {
    if (typeof value === "string") {
      const text = value.trim();
      if (!/^\d+(?:\.\d+)?$|^\d{1,3}(?:,\d{3})+(?:\.\d+)?$/.test(text)) return null;
      value = Number(text.replaceAll(",", ""));
    }
    return typeof value === "number" && Number.isFinite(value) && value >= 0 ? value : null;
  }

  function observe(status, body) {
    if (!isPortal()) return;
    const code = body?.code;
    if (status === 401 || status === 403 || [401, 403, "401", "403"].includes(code)) {
      needsLogin = true;
      summary = null;
      return;
    }
    if (status !== 200 || (code != null && code !== 0 && code !== "0")) return;

    const data = body?.data;
    if (!data || typeof data !== "object") return;
    const remaining = count(data.TotalCredits);
    const hasPackages = Array.isArray(data.Packages) &&
      data.Packages.length > 0 && data.Packages.every(item => count(item?.CycleRemainCapacity) !== null);
    if (remaining === null && !hasPackages) {
      invalidResponse = true;
      return;
    }

    const groups = Array.isArray(data.CreditGroups) ? data.CreditGroups.flatMap(item => {
      const kind = item?.Kind;
      const remaining = count(item?.CycleRemainCapacity);
      return typeof kind === "string" && /^[a-z_]{1,40}$/.test(kind) && remaining !== null
        ? [{kind, remaining}]
        : [];
    }) : [];

    summary = {
      remaining,
      groups,
      plan: typeof data.SubscriptionPackageName === "string" ? data.SubscriptionPackageName.slice(0, 48) : null,
    };
    needsLogin = false;
    invalidResponse = false;
  }

  const xhrOpen = XMLHttpRequest.prototype.open;
  XMLHttpRequest.prototype.open = function(method, url, ...options) {
    if (String(method).toUpperCase() === "POST" && isSummary(url)) {
      this.addEventListener("load", () => {
        if (!this.responseURL || !isSummary(this.responseURL)) return;
        try {
          const body = this.responseType === "json" ? this.response : JSON.parse(this.responseText);
          observe(this.status, body);
        } catch {
          observe(this.status, null);
        }
      }, {once: true});
    }
    return xhrOpen.call(this, method, url, ...options);
  };

  const nativeFetch = window.fetch;
  window.fetch = function(input, options) {
    const method = options?.method ?? (input instanceof Request ? input.method : "GET");
    const url = input instanceof Request ? input.url : input;
    const request = nativeFetch.apply(this, arguments);
    if (String(method).toUpperCase() === "POST" && isSummary(url)) {
      void request.then(response => {
        if (!response.url || !isSummary(response.url)) return;
        return response.clone().json().then(
          body => observe(response.status, body),
          () => observe(response.status, null));
      }).catch(() => {});
    }
    return request;
  };

  function text(element, selector) {
    return element?.querySelector(selector)?.textContent?.trim().slice(0, 100) || null;
  }

  window.__tokenBarReadWorkBuddyCredits = () => {
    if (!isPortal()) return null;
    if (!summary) {
      const loginDialog = Array.from(document.querySelectorAll('[role="dialog"]'))
        .some(dialog => dialog.getClientRects().length > 0 && !dialog.closest('[hidden], [aria-hidden="true"]')
        && getComputedStyle(dialog).visibility === "visible" && /微信扫码登录|扫码登录|登录 WorkBuddy/.test(dialog.textContent ?? ""));
      return JSON.stringify({summary: null, needsLogin: needsLogin || loginDialog, invalidResponse});
    }

    const labels = new Set(["套餐基础积分", "套餐赠送积分", "平台奖励积分", "购买积分"]);
    const totals = document.querySelector(".credits-usage__totals");
    const rows = Array.from(document.querySelectorAll(".credits-usage__quota-item"));
    const displayedGroups = Array.from(totals?.querySelectorAll(".credits-usage__totals-col") ?? []).flatMap(row => {
      const name = text(row, ".credits-usage__totals-col-label");
      if (!labels.has(name)) return [];
      const detail = rows.find(item => text(item, ".credits-usage__quota-item-name") === name);
      return [{
        name,
        date: text(detail, ".credits-usage__quota-item-time"),
        remaining: count(text(row, ".credits-usage__totals-col-value")),
      }];
    });
    return JSON.stringify({
      summary: {
        ...summary,
        displayedRemaining: count(text(totals, ".credits-usage__totals-value")),
        displayedGroups,
        displayedPlan: text(document, ".credits-usage__plan-name"),
      },
      needsLogin: false,
      invalidResponse: false,
    });
  };
})();
