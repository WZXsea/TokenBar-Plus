// Evaluated with the two packaged observers in a lexical sandbox. This fixture
// has no network transport, no application cookie access and no real profile.
function portalSample(at, charged) {
  const location = new URL("https://www.workbuddy.cn/profile/credits-usage");
  const window = {};
  const document = { querySelector: () => null, querySelectorAll: () => [] };
  class XMLHttpRequest {
    callbacks = new Map();
    open(_method, url) { this.responseURL = url; }
    addEventListener(name, callback) { this.callbacks.set(name, callback); }
    send() {}
    answer(data) {
      this.status = 200;
      this.responseText = JSON.stringify({ code: 0, data });
      for (const name of ["load", "loadend"]) this.callbacks.get(name)?.();
    }
  }
  /* observers */
  const fire = (endpoint, body, response) => {
    const xhr = new XMLHttpRequest();
    xhr.open("POST", location.origin + "/billing/meter/" + endpoint);
    xhr.send(JSON.stringify(body));
    xhr.answer(response);
  };
  const iso = time => new Date(time).toISOString();
  fire("get-user-resource-summary", {}, {
    TotalCredits: 1000 - charged, SubscriptionPackageName: "Pro",
    CreditGroups: [
      { Kind: "plan_base", CycleRemainCapacity: 600 },
      { Kind: "benefit", CycleRemainCapacity: 400 - charged },
    ],
  });
  fire("get-user-request-usage", {
    startTime: iso(at - 8 * 86400000), endTime: iso(at), pageNum: 1,
    pageSize: 20, appTypes: ["workbuddy"],
  }, {
    total: 1, data: [{ requestTime: iso(at), requestId: "test", credit: charged, appType: "workbuddy" }],
  });
  return JSON.stringify({
    overview: JSON.parse(window.__tokenBarReadWorkBuddyCredits()),
    ledger: JSON.parse(window.__tokenBarReadWorkBuddyLedger(at, false)),
  });
}
