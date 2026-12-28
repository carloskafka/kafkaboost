'use strict';
const test = require('node:test');
const assert = require('node:assert');
const fs = require('fs');
const os = require('os');
const path = require('path');
const { createSetupFlow, APP_KEYS } = require('../src/setup');
const { createStore } = require('../src/settings');

function sandbox() {
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'kb-setup-'));
  const calls = [];
  const state = { autostart: true, packages: [{ id: 'A.B' }], planned: [{ id: 'A.B', name: 'App' }], applyResult: null };
  const settings = createStore(path.join(dir, 'settings.json'));
  const svc = {
    exportData: async () => ({ app: 'KafkaBoost', packages: state.packages }),
    planImport: async () => ({ ok: true, items: state.planned }),
    runImport: async (items) => { calls.push('install ' + items.length); return { ok: true }; }
  };
  const flow = createSetupFlow({
    fs, settings, undoFile: path.join(dir, 'undo.json'), lastFile: path.join(dir, 'last.json'),
    runStep: async (step, opts = {}) => {
      calls.push(step + (opts.setupItems ? ' ' + opts.setupItems : ''));
      if (step === 'setup-export') { fs.writeFileSync(opts.setupFile, '\uFEFF' + JSON.stringify({ items: { legion: {} } })); return { ok: true, code: 'msg.setup.exported', data: { items: ['legion'] } }; }
      if (step === 'setup-preview') return { ok: true, code: 'msg.setup.preview', data: { items: [] } };
      if (step === 'setup-revert') return { ok: true, code: 'msg.setup.nothing', data: null };
      return state.applyResult || { ok: true, code: 'msg.setup.applied', data: { items: ['legion'], failed: [], reboot: false } };
    },
    appsSvc: svc,
    appsLock: (fn) => fn(),
    getAutostart: async () => state.autostart,
    setAutostart: async (on) => { state.autostart = on; }
  });
  return { dir, calls, state, settings, flow, svc, file: path.join(dir, 'setup.json') };
}

test('export adds settings without machine paths, and the app list', async () => {
  const s = sandbox();
  s.settings.set({ installDir: 'C:\\x' });
  const res = await s.flow.exportTo(s.file);
  const doc = JSON.parse(fs.readFileSync(s.file, 'utf8'));
  assert.deepStrictEqual(res.data.items, ['legion', 'app', 'apps']);
  assert.deepStrictEqual(Object.keys(doc.items.app.settings), APP_KEYS);
  assert.ok(!('installDir' in doc.items.app.settings) && !('cs2Exe' in doc.items.app.settings));
});

test('apply asks before auto clean and installs, writing nothing meanwhile; undo restores the settings', async () => {
  const s = sandbox();
  s.settings.set({ autoClean: true, theme: 'dark' });
  await s.flow.exportTo(s.file);
  s.settings.set({ autoClean: false, theme: 'light' }); s.state.autostart = false; s.calls.length = 0;
  const open = await s.flow.open(s.file);
  assert.deepStrictEqual(open.data.items.map((p) => p.id), ['app', 'apps']);
  assert.strictEqual((await s.flow.apply({})).code, 'msg.setup.autoCleanConsent');
  assert.strictEqual((await s.flow.apply({ setupAutoClean: true })).code, 'msg.setup.installConsent');
  assert.strictEqual(s.settings.get().theme, 'light');
  const res = await s.flow.apply({ setupAutoClean: true, setupInstall: true });
  assert.strictEqual(res.code, 'msg.setup.applied');
  assert.deepStrictEqual(s.calls, ['setup-preview', 'setup-apply legion', 'install 1']);
  assert.strictEqual(s.settings.get().theme, 'dark');
  assert.strictEqual(s.state.autostart, true);
  assert.strictEqual((await s.flow.undo({})).code, 'msg.setup.reverted');
  assert.strictEqual(s.settings.get().theme, 'light');
  assert.strictEqual(s.state.autostart, false);
});

test('a refusal of the scripted parts changes no setting and installs nothing', async () => {
  const s = sandbox();
  await s.flow.exportTo(s.file);
  s.settings.set({ theme: 'light' });
  await s.flow.open(s.file);
  s.state.applyResult = { ok: false, code: 'msg.setup.closeNeeded', data: null };
  s.calls.length = 0;
  assert.strictEqual((await s.flow.apply({ setupInstall: true })).code, 'msg.setup.closeNeeded');
  assert.strictEqual(s.settings.get().theme, 'light');
  assert.deepStrictEqual(s.calls, ['setup-apply legion']);
});

test('refuses a changed file and unknown or invalid settings', async () => {
  const s = sandbox();
  await s.flow.exportTo(s.file);
  await s.flow.open(s.file);
  fs.appendFileSync(s.file, ' ');
  assert.strictEqual((await s.flow.apply({})).code, 'msg.setup.fileChanged');
  for (const bad of [{ installDir: 'C:\\evil' }, { theme: 'neon' }]) {
    const doc = JSON.parse(fs.readFileSync(s.file, 'utf8'));
    doc.items.app.settings = bad;
    fs.writeFileSync(s.file, JSON.stringify(doc));
    assert.strictEqual((await s.flow.open(s.file)).code, 'msg.setup.badFile');
  }
});

test('an install that throws keeps the restart notice; an app list that throws is reported on save', async () => {
  const s = sandbox();
  s.svc.exportData = async () => { throw new Error('winget'); };
  const saved = await s.flow.exportTo(s.file);
  assert.deepStrictEqual(saved.data.items, ['legion', 'app']);
  assert.strictEqual(saved.data.skipped[0].id, 'apps');
  s.svc.exportData = async () => ({ app: 'KafkaBoost', packages: [{ id: 'A.B' }] });
  await s.flow.exportTo(s.file);
  await s.flow.open(s.file);
  s.state.applyResult = { ok: true, code: 'msg.setup.appliedReboot', data: { items: ['legion'], failed: [], reboot: true } };
  s.svc.runImport = async () => { throw new Error('boom'); };
  const res = await s.flow.apply({ setupInstall: true });
  assert.strictEqual(res.code, 'msg.setup.appliedPartlyReboot');
  assert.strictEqual(res.data.failed[0].id, 'apps');
});

test('a refusal that carries data still changes nothing', async () => {
  const s = sandbox();
  await s.flow.exportTo(s.file);
  s.settings.set({ theme: 'light' });
  await s.flow.open(s.file);
  s.state.applyResult = { ok: false, code: 'msg.gpu.applyFailed', data: {} };
  s.calls.length = 0;
  assert.strictEqual((await s.flow.apply({ setupInstall: true })).code, 'msg.gpu.applyFailed');
  assert.strictEqual(s.settings.get().theme, 'light');
  assert.deepStrictEqual(s.calls, ['setup-apply legion']);
});

test('remembers the opened file, so a restore can continue after a restart', async () => {
  const s = sandbox();
  assert.strictEqual(s.flow.last(), null);
  await s.flow.exportTo(s.file);
  await s.flow.open(s.file);
  assert.strictEqual(s.flow.last(), s.file);
  await s.flow.apply({ setupInstall: true });
  assert.strictEqual(s.flow.last(), null);
});

test('every ThrottleStop key KafkaBoost restores has a readable name in both languages', () => {
  const fs = require('node:fs'), path = require('node:path');
  const template = fs.readFileSync(path.join(__dirname, '..', '..', 'config', 'ThrottleStop.settings.ini'), 'utf8');
  const keys = [...template.matchAll(/^([A-Za-z]\w*)=/gm)].map((m) => m[1]).concat('IccMaxNew20');
  assert.ok(keys.length > 10);
  for (const lang of ['en', 'pt-BR']) {
    const dict = JSON.parse(fs.readFileSync(path.join(__dirname, '..', 'renderer', 'i18n', `${lang}.json`), 'utf8'));
    assert.deepEqual(keys.filter((k) => !dict[`setup.ini.${k}`]), [], lang);
  }
});

test('S-fps2 a setup file neither carries nor turns on the automatic frame cap', () => {
  assert.ok(!APP_KEYS.includes('fpsCap'));
  assert.strictEqual(require('../src/setup').readApp({ settings: { fpsCap: true } }), null);
});
