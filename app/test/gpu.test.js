'use strict';
const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const childProcess = require('node:child_process');
const G = require('../renderer/js/gpulogic');
const { loadDictionaries, translate } = require('../src/i18n');
const { loadCatalog } = require('../src/packages');

const read = (...parts) => fs.readFileSync(path.join(__dirname, '..', '..', ...parts), 'utf8');
const dicts = loadDictionaries(path.join(__dirname, '..', 'renderer', 'i18n'));
const en = (key, vars) => translate(dicts, 'en', key, vars);

const INSTALLED = { supported: true, installed: true, profile: 'stock', applied: null, backup: false, startup: false, afterburnerRunning: false, admin: true };
const READY = { previewed: true, tuningOff: true, busy: false };
const chipText = (state) => G.pageModel(state, READY).chips.map((c) => en(c.valueKey));

// Answers each confirmation from `answers` (default yes) and records what was asked and which steps ran.
function fakes(results = [], answers = {}) {
  const asked = [], ran = [];
  return {
    asked, ran,
    confirm: async (name) => { asked.push(name); return answers[name] !== false; },
    run: async (step, opts) => { ran.push([step, opts]); return results.shift() || { ok: true, code: 'msg.gpu.applied', args: {} }; }
  };
}
const refusal = (code, args = {}) => ({ ok: false, code: 'msg.gpu.' + code, args });

test('MVP2-F01 an unknown or unreadable state is shown as missing, never 0 or applied', () => {
  for (const state of [null, { installed: null, profile: null, applied: null, backup: null, startup: null }]) {
    assert.deepEqual(chipText(state), ['Missing', 'Missing', 'Missing', 'Missing', 'Missing']);
    const m = G.pageModel(state, READY);
    assert.equal(m.showInstall, false);
    assert.equal(m.applyEnabled, false);
    assert.equal(m.startupOn, false);
    assert.equal(m.rollbackEnabled, true, 'rollback is the way out, so it stays offered');
  }
});

test('MVP2-F02 a sent apply command reads "Command sent", never verified, and no gain is claimed', () => {
  const texts = chipText({ ...INSTALLED, profile: 'target', applied: 'commandSent' });
  assert.ok(texts.includes('Command sent'), texts.join());
  for (const lang of Object.keys(dicts)) {
    for (const [key, value] of Object.entries(dicts[lang]).filter(([k]) => /^(opt\.|msg\.)?gpu\./.test(k))) {
      assert.doesNotMatch(value, /verified|verificad/i, `${lang} ${key}`);
      if (/\bfps\b|stabilit|estabilidade/i.test(value)) assert.match(value, /\b(no|not|nenhum|não|sem)\b/i, `${lang} ${key} claims a gain`);
    }
  }
});

test('MVP2-F03 an installed Afterburner without a saved curve gets the Save then 1 guidance', () => {
  const m = G.pageModel({ ...INSTALLED, profile: 'missing' }, READY);
  assert.equal(m.guidanceKey, 'msg.gpu.noProfile');
  assert.match(en(m.guidanceKey), /click Save, then 1/);
  assert.equal(m.previewEnabled, false);
  assert.equal(G.pageModel({ ...INSTALLED, installed: false, profile: 'missing' }, READY).guidanceKey, null);
});

test('MVP2-F04 apply needs a preview and the auto tuning box', () => {
  const apply = (ui, state = INSTALLED) => G.pageModel(state, { ...READY, ...ui }).applyEnabled;
  assert.equal(apply({}), true);
  assert.equal(apply({ previewed: false }), false);
  assert.equal(apply({ tuningOff: false }), false);
  assert.equal(apply({ busy: true }), false);
  assert.equal(apply({}, { ...INSTALLED, supported: false }), false);
  assert.equal(G.pageModel({ ...INSTALLED, profile: null }, READY).previewEnabled, true, 'preview explains why the file cannot be read');
});

test('MVP2-F05 closeNeeded and changedSinceApply ask first and resend with the matching flag', async () => {
  const both = fakes([refusal('closeNeeded'), refusal('changedSinceApply', { afterburnerClosed: true })]);
  const done = await G.rollback(both);
  assert.deepEqual(both.asked, ['rollback', 'close', 'changed']);
  assert.deepEqual(both.ran.map(([, o]) => o), [{}, { gpuCloseAfterburner: true }, { gpuCloseAfterburner: true, gpuOverwrite: true }]);
  assert.equal(done.ok, true);

  const no = fakes([refusal('closeNeeded')], { close: false });
  assert.equal((await G.applyCurve(no)).code, 'msg.gpu.closeNeeded');
  assert.equal(no.ran.length, 1);

  const applied = fakes([refusal('overwriteNeeded')]);
  await G.applyCurve(applied);
  assert.deepEqual(applied.asked, ['apply', 'applyFinal', 'overwrite']);
  assert.deepEqual(applied.ran[1], ['gpu-apply', { allowRisky: true, gpuAutoTuningOff: true, gpuOverwrite: true }]);

  const stopped = fakes([], { applyFinal: false });
  assert.equal(await G.applyCurve(stopped), null);
  assert.equal(stopped.ran.length, 0);
});

test('MVP2-F05 "Afterburner was left closed" survives a later refusal, and the saved copy is named', async () => {
  const f = fakes([refusal('closeNeeded'), refusal('overwriteNeeded', { afterburnerClosed: true })], { overwrite: false });
  const res = await G.applyCurve(f);
  assert.deepEqual(G.extraLines(res).map((l) => l.key), ['gpu.extra.leftClosed']);
  const restarted = fakes([refusal('closeNeeded'), refusal('overwriteNeeded', { afterburnerClosed: true }), refusal('applyFailed', { detail: 'x', before: 'b' })]);
  assert.deepEqual(G.extraLines(await G.applyCurve(restarted)).map((l) => l.key), ['gpu.extra.before']);
  const failed = G.extraLines(refusal('applyFailed', { detail: 'x', before: 'C:\\b.cfg', restartError: 'no' }));
  assert.deepEqual(failed.map((l) => l.key), ['gpu.extra.restartError', 'gpu.extra.before']);
  assert.deepEqual(G.extraLines({ ok: true, code: 'msg.gpu.applied', data: { before: 'C:\\b.cfg' } })[0], { key: 'gpu.extra.before', vars: { before: 'C:\\b.cfg' } });
});

test('MVP2-F06 Afterburner is installed only after consent, then the state is read again', async () => {
  const calls = [];
  const deps = (agree) => ({
    confirm: async () => agree,
    install: async (ref) => { calls.push(ref); return { ok: true }; },
    reload: async () => { calls.push('reload'); }
  });
  assert.equal(await G.installAfterburner(deps(false)), null);
  assert.deepEqual(calls, []);
  await G.installAfterburner(deps(true));
  assert.deepEqual(calls, [{ appId: 'msi-afterburner' }, 'reload']);
});

test('MVP2-F07 the demo steps answer with canned data and touch nothing', () => {
  const demo = require('../src/demo');
  const touched = [];
  const spies = [[fs, 'writeFileSync'], [fs, 'appendFileSync'], [fs, 'mkdirSync'], [fs, 'rmSync'], [fs, 'renameSync'], [fs, 'unlinkSync'],
    [childProcess, 'spawn'], [childProcess, 'spawnSync'], [childProcess, 'execFile'], [childProcess, 'exec']];
  const originals = spies.map(([o, k]) => o[k]);
  spies.forEach(([o, k]) => { o[k] = () => { touched.push(k); }; });
  try {
    const step = (name, opts) => demo.demoStep(name, opts).res;
    const consents = { allowRisky: true, gpuAutoTuningOff: true };
    demo.resetGpu();
    assert.equal(step('gpu-state').data.installed, false);
    assert.equal(step('gpu-apply', consents).code, 'msg.gpu.notInstalled');
    demo.state.gpu.installed = true;
    assert.ok(step('gpu-preview').data.points.length);
    assert.equal(step('gpu-apply', {}).code, 'msg.gpu.riskyNeedsConsent');
    assert.equal(step('gpu-apply', { allowRisky: true }).code, 'msg.gpu.autoTuningConsent');
    assert.equal(step('gpu-apply', consents).code, 'msg.gpu.closeNeeded');
    assert.equal(step('gpu-apply', { ...consents, gpuCloseAfterburner: true }).code, 'msg.gpu.applied');
    assert.equal(step('gpu-state').data.applied, 'commandSent');
    assert.equal(step('gpu-startup', { mode: 'on', allowRisky: true }).data.enabled, true);
    assert.equal(step('gpu-rollback', { gpuCloseAfterburner: true }).code, 'msg.gpu.rolledBack');
    const after = step('gpu-state').data;
    assert.deepEqual([after.profile, after.applied, after.backup, after.startup], ['stock', null, false, false]);
    assert.equal(step('gpu-rollback').code, 'msg.gpu.rollback.nothing');
  } finally {
    spies.forEach(([o, k], i) => { o[k] = originals[i]; });
    demo.resetGpu();
  }
  assert.deepEqual(touched, []);
});

test('MVP2-F07 a demo install of Afterburner shows in the demo GPU state', async () => {
  const demo = require('../src/demo');
  demo.resetGpu();
  const apps = demo.appsService(loadCatalog(path.join(__dirname, '..', '..', 'config', 'apps.json')), 'win32');
  assert.equal((await apps.install({ appId: 'msi-afterburner' })).ok, true);
  assert.equal(demo.demoStep('gpu-state').res.data.installed, true);
  demo.resetGpu();
});

test('MVP2-F08 the catalog offers MSI Afterburner through winget only, with no bundled binary', () => {
  const app = loadCatalog(path.join(__dirname, '..', '..', 'config', 'apps.json')).apps.find((a) => a.id === 'msi-afterburner');
  assert.ok(app, 'msi-afterburner is in the catalog');
  assert.equal(app.category, 'tools');
  assert.deepEqual(app.ids, { win32: 'Guru3D.Afterburner' });
  assert.doesNotMatch(JSON.stringify(app), /\.exe|https?:/i);
});

test('MVP2-F09 every GPU text exists in both languages, including every code the engine can return', () => {
  const gpuKeys = (lang) => Object.keys(dicts[lang]).filter((k) => /^(opt\.gpu\.|gpu\.|msg\.gpu\.)/.test(k) || k === 'apps.app.msi-afterburner.desc').sort();
  assert.ok(gpuKeys('en').length);
  assert.deepEqual(gpuKeys('pt-BR'), gpuKeys('en'));
  const table = /\$script:GpuMessages = @\{([\s\S]*?)\n\}/.exec(read('scripts', 'lib', 'Gpu.ps1'))[1];
  const codes = [...table.matchAll(/^\s*'?([\w.]+)'?\s*=/gm)].map((m) => m[1]);
  assert.ok(codes.length > 30);
  const needed = [...codes.map((c) => 'msg.gpu.' + c), 'apps.app.msi-afterburner.desc'];
  for (const lang of Object.keys(dicts)) assert.deepEqual(needed.filter((k) => !dicts[lang][k]), [], lang);
  const args = { detail: 'failed{detail}', path: 'untrustedData{path}', backup: 'badBackup{backup}' };
  assert.match(dicts.en['msg.gpu.failed'], /\{detail\}/, args.detail);
  assert.match(dicts.en['msg.gpu.untrustedData'], /\{path\}/, args.path);
  assert.match(dicts.en['msg.gpu.badBackup'], /\{detail\}[\s\S]*\{backup\}/, args.backup);
});

test('MVP2-F10 start with Windows is off by default and asks twice before turning on', async () => {
  assert.equal(G.pageModel(INSTALLED, READY).startupOn, false);
  assert.equal(G.pageModel({ ...INSTALLED, startup: true }, READY).startupOn, true);
  const on = fakes();
  await G.setStartup(true, on);
  assert.deepEqual(on.asked, ['startup', 'startupFinal']);
  assert.deepEqual(on.ran, [['gpu-startup', { mode: 'on', allowRisky: true }]]);
  const no = fakes([], { startup: false });
  assert.equal(await G.setStartup(true, no), null);
  assert.equal(no.ran.length, 0);
  const second = fakes([], { startupFinal: false });
  assert.equal(await G.setStartup(true, second), null);
  assert.equal(second.ran.length, 0);
  const off = fakes();
  await G.setStartup(false, off);
  assert.deepEqual([off.asked, off.ran], [[], [['gpu-startup', { mode: 'off' }]]]);
});

test('MVP2-F11 main.js forwards each GPU consent only when it is exactly true', () => {
  const src = read('app', 'src', 'main.js');
  for (const [option, flag] of [['gpuAutoTuningOff', '-GpuAutoTuningOff'], ['gpuCloseAfterburner', '-GpuCloseAfterburner'], ['gpuOverwrite', '-GpuOverwrite']]) {
    assert.ok(src.includes(`if (opts.${option} === true) args.push('${flag}');`), option);
  }
});
