const fs = require('node:fs');
const assert = require('node:assert/strict');
const vm = require('node:vm');

const path = require('node:path');
const source = fs.readFileSync(path.join(__dirname, "../../Sources/TokenBarCore/Portal/workbuddy-ledger.js"), "utf8");
const balance = fs.readFileSync(path.join(__dirname, "../../Sources/TokenBarCore/Portal/workbuddy-balance.js"), "utf8");

const origin = 'https://www.workbuddy.cn';
const endpoint = origin + '/billing/meter/get-user-request-usage';
const asOf = Date.parse('2026-12-12T11:12:13.456+08:00');
const ranges = {
  startTime: '2026-12-05 00:00:00',
  endTime: '2026-12-12 23:59:59',
};
const detailsURL = new URL('/profile/plans-usage#usage-detail', origin);
const q1 = { ...ranges, appTypes: ['codebuddy'], pageNum: 1, pageSize: 2 };
const q2 = { ...q1, pageNum: 2 };
const qv2 = { ...ranges, appTypes: ['codebuddy'], version: 2, timezone: 'Asia/Shanghai', pageToken: '', pageSize: 2 };

function simulate({recent = false, link = detailsURL, filter = false, dialogs = [], onNext} = {}) {
  const actions = [];
  let filterShown = false;
  class XMLHttpRequest {
    callbacks = new Map();
    open(...args) { this.openArgs = args; }
    send(...args) { this.sendArgs = args; }
    addEventListener(name, callback) { this.callbacks.set(name, callback); }
    reply({status = 200, data, returnedURL = endpoint}) {
      this.status = status;
      this.responseURL = returnedURL;
      this.responseText = typeof data === 'string' ? data : JSON.stringify(data);
      this.callbacks.get('load')?.();
      this.callbacks.get('loadend')?.();
    }
  }
  const button = (label, callback) => ({textContent: label, click: callback});
  const document = {
    querySelector(selector) {
      if (selector === '.credits-detail__more') return link;
      if (filter && selector === '.request-usage-table__buddy-filter')
        return {querySelector: () => button('产品', () => {actions.push('show product filter'); filterShown = true;})};
    },
    querySelectorAll(selector) {
      if (selector === '[role="dialog"]') return dialogs;
      if (selector === '.credits-usage__tabs button')
        return [button('消耗明细', () => actions.push('open recent tab'))];
      if (filterShown && selector.includes('buddy-filter-popup'))
        return [button('WorkBuddy', () => actions.push('select WorkBuddy filter'))];
      if (selector === '#usage-detail .request-usage-table__page-arrow')
        return [button('previous', () => actions.push('prev page')),
          button('next', () => { actions.push('next page'); onNext?.(); })];
      return [];
    }
  };
  const location = {origin, pathname: recent ? '/profile/credits-usage' : detailsURL.pathname,
                            hash: recent ? '' : detailsURL.hash, search: ''};
  const window = {};
  vm.runInNewContext(balance, {document, XMLHttpRequest, location, URL, window, getComputedStyle: node => node.style});
  vm.runInNewContext(source, {document, XMLHttpRequest, location, URL, window, getComputedStyle: node => node.style});
  function submit(query, data, {url = endpoint, method = 'POST', status, returnedURL} = {}) {
    const xhr = new XMLHttpRequest();
    xhr.open(method, url, true);
    const body = JSON.stringify(query);
    xhr.send(body);
    assert.deepEqual(xhr.openArgs, [method, url, true]);
    assert.deepEqual(xhr.sendArgs, [body]);
    xhr.reply({status, data, returnedURL});
  }
  return { actions, submit, balance: () => JSON.parse(window.__tokenBarReadWorkBuddyCredits()),
    read: (canOpen = false) => JSON.parse(window.__tokenBarReadWorkBuddyLedger(asOf, canOpen)) };
}

// WebView2 installs both observers at document start. A response belongs to only one.
{
  const url = origin + '/billing/meter/get-user-resource-summary';
  const portal = simulate({recent:true});
  const reply = {code:0, data:{TotalCredits:'3,480.44', SubscriptionPackageName:'Synthetic',
    CreditGroups:[{Kind:'benefit', CycleRemainCapacity:'480.44'}], account:'PRIVATE FIXTURE'}};
  portal.submit({}, reply, {url, returnedURL: 'https://example.com/login'});
  assert.equal(portal.balance().summary, null);
  portal.submit({}, reply, {url, returnedURL:url});
  const state = portal.balance();
  assert.equal(state.summary.remaining, 3480.44);
  assert.deepEqual(state.summary.groups, [{kind:'benefit',remaining:480.44}]);
  assert(!JSON.stringify(state).includes("PRIVATE FIXTURE"));
  assert.equal(portal.read(), null);
  portal.submit({}, {}, {url, returnedURL:url, status:401});
  assert.equal(portal.balance().needsLogin, true);
  assert.equal(portal.balance().summary, null);
}

const row = (id, time, credit, appType = 'codebuddy') => ({
  requestId: id, requestTime: time, credit, appType, input: 'SYNTHETIC PRIVATE PROMPT', originalCredit: 99,
});
const fresh = row('fresh', '2026-12-12 08:00:00', '2.125');
const sameInstant = row('fresh2', '2026-12-12 08:00:00', 9);
const free = row('free', '2026-12-11 16:00:00', 0);
const early = row('early', '2026-12-05 00:00:00', 1);
const response = (data, meta) => ({code: 0, data: {data, ...meta}});

{
  const portal = simulate({recent: true});
  assert.equal(portal.read(), null);
  assert.deepEqual(portal.actions, ['open recent tab']);
  portal.submit(q1, response([fresh, free], {total: 4}));
  const state = portal.read();
  assert.equal(state.opensDetails, true);
  assert.equal(state.coveredFrom, Date.parse('2026-12-11T16:00:00.001+08:00'));
  assert.equal(state.coveredThrough, asOf);
  assert.deepEqual(state.rows, [{timestamp: Date.parse('2026-12-12T08:00:00+08:00'), charged: 2.125}]);
}

{
  const portal = simulate({recent: true});
  portal.submit(q1, response([fresh], {}));
  assert.equal(portal.read().coveredFrom, Date.parse('2026-12-12T08:00:00.001+08:00'));
}
{
  const portal = simulate({recent: true, link: new URL('https://example.com/profile/plans-usage#usage-detail')});
  portal.submit(q1, response([], {total: 0}));
  assert.equal(portal.read().opensDetails, false);
}
{
  const portal = simulate({recent: true});
  portal.submit(q1, response([], {total: 0}), {returnedURL:'https://www.workbuddy.cn/login'});
  assert.equal(portal.read().rows, undefined);
}
{
  const portal = simulate({recent: true});
  portal.submit(q1, response([], {total: 0}), {status: 500});
  assert.equal(portal.read().rows, undefined);
}
{
  const portal = simulate({filter: true});
  assert.equal(portal.read(), null);
  assert.equal(portal.read(), null);
  assert.deepEqual(portal.actions, ['show product filter','select WorkBuddy filter']);
}
{
  const portal = simulate({onNext: () => portal.submit(q2, response([early], {total: 3}))});
  portal.submit(q1, response([fresh, free], {total: 3}));
  const state = portal.read();
  assert.equal(state.finished, true);
  assert.equal(state.coveredFrom, Date.parse('2026-12-05T00:00:00+08:00'));
  assert.deepEqual(state.rows.map(row => row.charged), [2.125, 1]);
  assert.equal(JSON.stringify(state).includes('SYNTHETIC PRIVATE PROMPT'), false);
  assert.deepEqual(portal.actions, ['next page']);
}
{
  const portal = simulate();
  portal.submit(q1, response([fresh, sameInstant], {total: 5}));
  assert.equal(portal.read().coveredFrom, Date.parse('2026-12-12T08:00:00.001+08:00'));
  portal.submit(q2, response([row('bad', '2026-12-11 12:00:00', null)], {total: 5}));
  assert.equal(portal.read().finished, false);
  assert.equal(portal.read().coveredFrom, Date.parse('2026-12-12T08:00:00.001+08:00'));
}
{
  const portal = simulate();
  portal.submit(qv2, response([fresh, free], {nextPageToken: 'cursor'}));
  assert.equal(portal.read().finished, false);
  portal.submit({...qv2, pageToken: 'not-the-cursor'}, response([early], {nextPageToken: ''}));
  assert.equal(portal.read().finished, false);
  portal.submit({...qv2, pageToken: 'cursor'}, response([early], {nextPageToken: ''}));
  assert.equal(portal.read().finished, true);
  assert.deepEqual(portal.read().rows.map(row => row.charged), [2.125, 1]);
}
{
  const portal = simulate();
  portal.submit({...q1, appTypes: undefined}, response([fresh, row('other', '2026-12-11 08:00:00', null, 'doc')], {total: 2}));
  assert.equal(portal.read().finished, true);
  assert.deepEqual(portal.read().rows.map(row => row.charged), [2.125]);
}
{
  const portal = simulate();
  portal.submit({...q1, appTypes: undefined}, response([fresh, {...early, appType: null}], {total: 2}));
  assert.equal(portal.read(), null);
}
{
  const portal = simulate();
  portal.submit(q1, response([], {total: 0}));
  assert.deepEqual(portal.read().rows, []);
  assert.equal(portal.read().finished, true);
}
{
  const portal = simulate();
  portal.submit(q1, response([], {total: 4}));
  assert.equal(portal.read(), null);
  portal.submit(q1, {code:400, data:{data: [], total:0}});
  assert.equal(portal.read(), null);
  portal.submit(q1, response([], {total: 0}), {method: 'GET'});
  assert.equal(portal.read(), null);
  portal.submit(q1, response([], {total: 0}), {url: 'https://example.com' + new URL(endpoint).pathname});
  assert.equal(portal.read(), null);
}
{
  const portal = simulate();
  portal.submit({...q1, endTime: '2026-12-11 23:59:59'}, response([early], {total:1}));
  assert.equal(portal.read().coveredThrough, Date.parse('2026-12-11T23:59:59.999+08:00'));
}
{
  const hidden = {textContent: '微信扫码登录', getClientRects: () => []};
  const portal = simulate({dialogs: [hidden]});
  portal.submit(q1, response([fresh], {total: 1}));
  assert.equal(portal.read().rows.length, 1);
  portal.submit(q1, 'Session expired', {status: 401});
  assert.equal(portal.read().needsLogin, true);
}
{
  const portal = simulate();
  portal.submit(qv2, response([fresh], {nextPageToken: '', total: 0}));
  assert.equal(portal.read(), null);
}
console.log('WorkBuddy portal ledger fixtures passed.');
