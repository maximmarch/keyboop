const { test } = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const vm = require('node:vm');
const path = require('node:path');
const source = fs.readFileSync(path.join(__dirname, '../../Extensions/chrome/background.js'), 'utf8');

function event() {
  let listener;
  return { addListener(fn) { listener = fn; }, fire(...args) { return listener(...args); } };
}

function fixture() {
  const messages = [];
  const status = {};
  const port = { onMessage: event(), onDisconnect: event(), postMessage(payload) { messages.push(payload); } };
  const chrome = {
    windows: { onFocusChanged: event(), onRemoved: event(), getLastFocused: async () => ({ id: 1, focused: true }) },
    tabs: { onActivated: event(), onUpdated: event(), onRemoved: event() },
    alarms: { get: async () => true, onAlarm: event() },
    runtime: { connectNative: () => port, onInstalled: event(), onStartup: event(), onMessage: event() },
    storage: { session: { set: async patch => Object.assign(status, patch) } }
  };
  vm.runInNewContext(source, { chrome, URL, Date });
  return { chrome, port, messages, status };
}

const tab = (id, incognito = false) => ({ id, windowId: 1, active: true, incognito, url: 'https://tab' + id + '.example/private?q=a' });

test('a slow query cannot restore an older focused tab', async () => {
  const { chrome, messages, status } = fixture();
  let finishOld;
  const old = new Promise(resolve => { finishOld = resolve; });
  let queries = 0;
  chrome.tabs.query = () => ++queries === 1 ? old : Promise.resolve([tab(2)]);
  const first = chrome.tabs.onActivated.fire();
  await new Promise(setImmediate);
  await chrome.tabs.onActivated.fire();
  finishOld([tab(1)]);
  await first;
  assert.deepEqual(messages.map(message => message.domain), ['tab2.example']);
  assert.equal(status.domain, 'tab2.example');
});

test('private domains require a live affirmative policy and never enter storage', async () => {
  const { chrome, port, messages, status } = fixture();
  chrome.tabs.query = async () => [tab(7, true)];
  await chrome.tabs.onActivated.fire();
  assert.equal(messages.at(-1).domain, null);
  assert.equal(messages.at(-1).incognito, true);
  await port.onMessage.fire({ type: 'query', trackIncognito: true });
  assert.equal(messages.at(-1).domain, 'tab7.example');
  assert.equal(status.domain, null);
  await port.onMessage.fire({ type: 'status', keyboopRunning: false });
  await chrome.tabs.onActivated.fire();
  assert.equal(messages.at(-1).domain, null);
  await port.onMessage.fire({ type: 'query' });
  assert.equal(messages.at(-1).domain, null);
});
