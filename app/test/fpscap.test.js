'use strict';
const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const { createCandidates, createFpsCapWatch, createFpsCapControl, isFpsCapStep } = require('../src/fpscap');
const demo = require('../src/demo');
const { loadDictionaries } = require('../src/i18n');

const tick = () => new Promise((r) => setImmediate(r));
const fakeFs = () => { const log = []; return { log, rmSync: () => log.push('rm'), writeFileSync: () => log.push('stop') }; };

// every step is recorded; the watch step stays running until the test (or a stop file) ends it
function harness({ on = false, results = {}, closesOnStop = false } = {}) {
  const calls = [], alerts = [];
  let endWatch = null, onLine = null;
  const files = fakeFs();
  files.writeFileSync = () => {
    if (!endWatch) return;
    if (closesOnStop) onLine('FPS {"event":"stopped"}');
    endWatch({ ok: true, code: 'msg.fpscap.watched' });
  };
  const runStep = (step, opts, line) => {
    calls.push({ step, opts });
    if (step === 'fpscap-watch') { onLine = line; return new Promise((r) => { endWatch = r; }); }
    return Promise.resolve(results[step] || { ok: true, code: 'msg.fpscap.state', args: {}, data: null });
  };
  let current = { fpsCap: on };
  const listeners = [];
  const settings = { get: () => ({ ...current }), set: (p) => { current = { ...current, ...p }; listeners.forEach((l) => l(current)); }, onChange: (l) => listeners.push(l) };
  const candidates = createCandidates();
  const watch = createFpsCapWatch({ runStep, fs: files, stopFile: 'x.stop', parentPid: 42, candidates, onAlert: (e) => alerts.push(e) });
  let picked = 'C:\\Games\\Solo\\solo.exe';
  const control = createFpsCapControl({ runStep, watch, settings, candidates, pickFile: async () => picked });
  return {
    control, watch, settings, calls, alerts,
    steps: () => calls.map((c) => c.step),
    emit: (event, data = {}) => onLine('FPS ' + JSON.stringify({ event, ...data })),
    end: (res) => endWatch(res),
    pick: (file) => { picked = file; }
  };
}

test('S-fps4 the watch passes the app process id and follows the engine events', () => {
  const h = harness({ on: true });
  h.watch.start();
  assert.equal(h.calls[0].opts.fpsParentPid, 42);
  h.emit('competitive', { exe: 'cs2.exe' });
  assert.equal(h.watch.getState().competitive, 'cs2.exe');
  h.emit('rtssReturned');
  assert.equal(h.watch.getState().competitive, null);
  h.emit('differs', { files: 'Global' });
  assert.equal(h.watch.getState().differs, 'Global');
  for (const event of ['startFailed', 'closeFailed', 'error']) {
    h.emit(event, { detail: 'boom' });
    assert.deepEqual(h.watch.getState().problem, { code: `msg.fpscap.${event}`, args: { detail: 'boom' } });
  }
  h.emit('started');
  assert.equal(h.watch.getState().problem, null);
  h.emit('antiCheat', { exe: 'a.exe', reason: 'unreadable' });
  assert.deepEqual(h.watch.getState().antiCheat, { exe: 'a.exe', reason: 'unreadable' });
  assert.deepEqual(h.alerts, ['startFailed', 'closeFailed', 'antiCheat']);
});

test('S-fps5 an unknown game is asked about once per app run, without showing its path', async () => {
  const h = harness({ on: true });
  h.watch.start();
  h.emit('unknown', { exe: 'new.exe', path: 'C:\\s\\new.exe' });
  h.watch.stop(); await h.watch.whenDone(); await tick();
  h.watch.start();
  h.emit('unknown', { exe: 'new.exe', path: 'C:\\s\\new.exe' });
  assert.deepEqual(h.alerts, ['unknown']);
  const [entry] = h.watch.getState().unknown;
  assert.deepEqual(Object.keys(entry), ['id', 'exe']);
  await h.control.mark({ id: entry.id, class: 'offline' });
  const sent = h.calls.at(-1).opts;
  assert.equal(sent.fpsPath, 'C:\\s\\new.exe');
  assert.deepEqual(h.watch.getState().unknown, []);
});

test('S-fps6 a failed watch keeps its code', async () => {
  const h = harness({ on: true });
  h.watch.start();
  h.end({ ok: false, code: 'msg.fpscap.needsAdmin', args: {} });
  await tick();
  assert.equal(h.watch.getState().status, 'failed');
  assert.equal(h.watch.getState().code, 'msg.fpscap.needsAdmin');
});

test('S-fps7 the setting turns on only after enable succeeded', async () => {
  const refused = harness({ results: { 'fpscap-enable': { ok: false, code: 'msg.fpscap.closeNeeded' } } });
  assert.equal((await refused.control.enable({})).code, 'msg.fpscap.closeNeeded');
  assert.equal(refused.settings.get().fpsCap, false);
  assert.deepEqual(refused.steps(), ['fpscap-enable']);

  const h = harness();
  await h.control.enable({ closeRtss: true, overwrite: 'yes' });
  assert.deepEqual(h.calls[0].opts, { fpsCloseRtss: true, fpsOverwrite: false });
  assert.equal(h.settings.get().fpsCap, true);
  assert.equal(h.watch.getState().status, 'running');
});

test('S-fps8 turning off ends the watch before closing RivaTuner, keeps the profiles and says when the watch closed it', async () => {
  const results = { 'fpscap-stop': { ok: true, code: 'msg.fpscap.rtssNotOurs' } };
  const h = harness({ on: true, results, closesOnStop: true });
  h.watch.start();
  const res = await h.control.disable();
  assert.equal(res.code, 'msg.fpscap.rtssStopped');
  assert.equal(h.settings.get().fpsCap, false);
  assert.equal(h.watch.getState().status, 'idle');
  assert.deepEqual(h.steps(), ['fpscap-watch', 'fpscap-stop']);

  const untouched = harness({ on: true, results });
  untouched.watch.start();
  untouched.emit('stopped');
  assert.equal((await untouched.control.disable()).code, 'msg.fpscap.rtssNotOurs');
});

test('S-fps9 undo all turns the setting off only when the profiles were restored', async () => {
  const refused = harness({ on: true, results: { 'fpscap-revert': { ok: false, code: 'msg.fpscap.closeNeeded' } } });
  await refused.control.revert({});
  assert.equal(refused.settings.get().fpsCap, true);
  const h = harness({ on: true });
  await h.control.revert({ closeRtss: true });
  assert.equal(h.settings.get().fpsCap, false);
});

test('S-fps10 startup runs the watch while on and only cleans up while off', async () => {
  const on = harness({ on: true });
  await on.control.startup();
  assert.deepEqual(on.steps(), ['fpscap-watch']);
  const off = harness();
  await off.control.startup();
  assert.deepEqual(off.steps(), ['fpscap-stop']);
});

test('S-fps11 a settings reset stops the watch; other changes do not start it again', async () => {
  const h = harness({ on: true });
  h.watch.start();
  h.end({ ok: false, code: 'msg.fpscap.needsAdmin' });
  await tick();
  h.settings.set({ theme: 'dark' });
  assert.equal(h.steps().length, 1);
  h.watch.start();
  h.settings.set({ fpsCap: false });
  await h.watch.whenDone(); await tick();
  assert.equal(h.watch.getState().status, 'idle');
});

test('S-fps12 the page may only read through step:run, with a valid program name and answer', async () => {
  const h = harness();
  for (const step of ['fpscap-enable', 'fpscap-mark', 'fpscap-watch', 'fpscap-stop', 'fpscap-revert']) {
    assert.equal((await h.control.pageStep(step, {})).ok, false, step);
  }
  assert.equal((await h.control.pageStep('fpscap-preview', { fpsExe: '-x.exe' })).code, 'msg.fpscap.badExe');
  assert.equal((await h.control.pageStep('fpscap-preview', { fpsExe: 'a.exe', fpsClass: 'x' })).code, 'msg.fpscap.badClass');
  assert.equal(h.calls.length, 0);
  await h.control.pageStep('fpscap-preview', { fpsExe: 'a.exe', fpsClass: 'online', fpsPath: 'C:\\evil.exe', fpsCloseRtss: true });
  assert.deepEqual(h.calls[0].opts, { fpsExe: 'a.exe', fpsClass: 'online' });
});

test('S-fps13 marking uses the path the main process saw, never one from the page', async () => {
  const scan = { ok: true, code: 'msg.fpscap.scanned', data: { games: [{ name: '-Bad\u0007 Name', dir: 'C:\\g', antiCheat: false, exes: [{ exe: 'g.exe', path: 'C:\\g\\g.exe' }] }] } };
  const h = harness({ results: { 'fpscap-scan': scan } });
  const [exe] = (await h.control.pageStep('fpscap-scan', {})).data.games[0].exes;
  assert.equal((await h.control.mark({ id: 'nope', class: 'offline' })).code, 'msg.fpscap.badExe');
  assert.equal((await h.control.mark({ id: exe.id, class: 'x' })).code, 'msg.fpscap.badClass');
  await h.control.mark({ id: exe.id, class: 'unsure', fpsPath: 'C:\\evil.exe', closeRtss: true });
  assert.deepEqual(h.calls.at(-1).opts, { fpsExe: 'g.exe', fpsPath: 'C:\\g\\g.exe', fpsName: 'Bad Name', fpsClass: 'unsure', fpsCloseRtss: true, fpsOverwrite: false });
});

test('S-fps14 state gives the saved games an id, the setting and the watch; pick takes only a program on a drive', async () => {
  const saved = { exe: 'm.exe', path: 'C:\\m\\m.exe', name: 'M', class: 'offline' };
  const h = harness({ results: { 'fpscap-state': { ok: true, code: 'msg.fpscap.state', data: { installed: true, games: [saved] } } } });
  const s = await h.control.state();
  assert.equal(s.on, false);
  assert.equal(s.watch.status, 'idle');
  await h.control.mark({ id: s.data.games[0].id, class: 'online' });
  assert.equal(h.calls.at(-1).opts.fpsPath, saved.path);
  const picked = await h.control.pick();
  assert.deepEqual([picked.ok, picked.exe, picked.name], [true, 'solo.exe', 'solo']);
  h.pick('\\\\server\\share\\a.exe');
  assert.equal((await h.control.pick()).code, 'msg.fpscap.badExe');
  h.pick(null);
  assert.equal((await h.control.pick()).canceled, true);
});

test('S-fps15 demo: RivaTuner is missing until installed, then enable, mark and undo change the state', async () => {
  demo.resetFpsCap();
  const run = (step, opts = {}) => demo.demoStep(step, opts).res;
  assert.equal(run('fpscap-state').data.installed, false);
  assert.equal(run('fpscap-enable').code, 'msg.fpscap.notInstalled');
  await demo.appsService({ apps: [{ id: 'rtss', ids: { win32: 'Guru3D.RTSS' } }], categories: [], bloatware: [] }, 'win32').install({ appId: 'rtss' });
  assert.equal(run('fpscap-enable').code, 'msg.fpscap.enabled');
  assert.ok(run('fpscap-preview', { fpsExe: 'a.exe' }).data.files.length);
  const [game] = run('fpscap-scan').data.games;
  assert.equal(run('fpscap-mark', { fpsExe: game.exes[0].exe, fpsClass: 'offline' }).code, 'msg.fpscap.marked');
  assert.equal(run('fpscap-state').data.games.length, 1);
  assert.match(demo.demoStep('fpscap-watch', {}).logs.join('\n'), /^FPS .*"unknown"/m);
  assert.equal(run('fpscap-revert').code, 'msg.fpscap.reverted');
  assert.equal(run('fpscap-state').data.enabled, false);
});

test('S-fps16 every engine code and watch problem has text in both languages', () => {
  const engine = fs.readFileSync(path.join(__dirname, '..', '..', 'scripts', 'lib', 'FpsCap.ps1'), 'utf8');
  const table = engine.slice(engine.indexOf('$script:FpsMessages = @{'), engine.indexOf('function Stop-Fps'));
  const codes = [...table.matchAll(/^\s+'?([A-Za-z.]+)'?\s+= '/gm)].map((m) => m[1]);
  assert.ok(codes.length > 20 && codes.includes('revert.nothing'));
  const keys = [...codes, 'startFailed', 'error', 'watchDied'].map((c) => `msg.fpscap.${c}`)
    .concat(['unknown', 'antiCheat', 'startFailed', 'closeFailed', 'watchDied'].flatMap((e) => [`notify.fpscap.${e}.title`, `notify.fpscap.${e}.body`]));
  const d = loadDictionaries(path.join(__dirname, '..', 'renderer', 'i18n'));
  for (const lang of ['en', 'pt-BR']) assert.deepEqual(keys.filter((k) => !d[lang][k]), [], lang);
});

test('S-fps21 a watch that dies is reported and restarted three times, then RivaTuner is closed', async () => {
  const h = harness({ on: true });
  const crash = async (res = { ok: false, message: 'gone' }) => { h.end(res); await tick(); };
  h.watch.start();
  await crash();
  await crash({ ok: false, code: 'msg.fpscap.failed' });
  await crash();
  assert.equal(h.watch.getState().status, 'running');
  await crash();
  assert.deepEqual(h.steps(), ['fpscap-watch', 'fpscap-watch', 'fpscap-watch', 'fpscap-watch', 'fpscap-stop']);
  assert.deepEqual(h.alerts, ['watchDied', 'watchDied', 'watchDied', 'watchDied']);
  assert.deepEqual([h.watch.getState().status, h.watch.getState().code], ['failed', 'msg.fpscap.watchDied']);
  h.watch.start();
  await crash();
  assert.equal(h.watch.getState().status, 'running');

  const refused = harness({ on: true });
  refused.watch.start();
  refused.end({ ok: false, code: 'msg.fpscap.needsAdmin' });
  await tick();
  assert.deepEqual([refused.steps(), refused.alerts], [['fpscap-watch'], []]);
});

test('S-fps22 notices that no longer hold are cleared by later events and by a state refresh', async () => {
  const state = (running) => ({ ok: true, code: 'msg.fpscap.state', data: { running, games: [] } });
  const results = { 'fpscap-state': state(false) };
  const h = harness({ on: true, results });
  h.watch.start();
  for (const event of ['differs', 'startFailed', 'closeFailed']) {
    h.emit('competitive', { exe: 'cs2.exe' });
    h.emit(event, { files: 'Global' });
    assert.equal(h.watch.getState().competitive, null, event);
  }
  h.emit('differs', { files: '' });
  assert.equal(h.watch.getState().differs, null);
  h.emit('competitive', { exe: 'cs2.exe' });
  assert.equal((await h.control.state()).watch.competitive, 'cs2.exe');
  results['fpscap-state'] = state(true);
  assert.equal((await h.control.state()).watch.competitive, null);
});

test('S-fps24 turning off during or after a game, or with a differing profile, leaves no false notice', async () => {
  const results = { 'fpscap-stop': { ok: true, code: 'msg.fpscap.rtssNotOurs' } };
  const h = harness({ on: true, results });
  h.watch.start();
  h.emit('differs', { files: 'Global' });
  h.emit('competitive', { exe: 'cs2.exe' });
  assert.equal(h.watch.getState().differs, null);
  h.emit('stopped');
  assert.equal((await h.control.disable()).code, 'msg.fpscap.rtssStopped');

  const off = harness({ on: true });
  off.watch.start();
  off.emit('differs', { files: 'Global' });
  await off.control.disable();
  assert.equal(off.watch.getState().differs, null);

  const nameless = harness({ on: true });
  nameless.watch.start();
  nameless.end({ ok: false, code: null });
  await tick();
  assert.deepEqual(nameless.alerts, ['watchDied']);
});

test('S-fps23 a frame cap step is recognised in any letter case, so step:run cannot reach the engine with it', async () => {
  assert.equal(isFpsCapStep('FPSCAP-Stop'), true);
  assert.equal(isFpsCapStep('health'), false);
  const h = harness();
  assert.equal((await h.control.pageStep('FpsCap-Stop', {})).ok, false);
  assert.equal(h.calls.length, 0);
  await h.control.pageStep('FPSCAP-PREVIEW', {});
  assert.deepEqual(h.steps(), ['fpscap-preview']);
  const main = fs.readFileSync(path.join(__dirname, '..', 'src', 'main.js'), 'latin1');
  assert.match(main, /if \(isFpsCapStep\(step\)\) return fpsCap\.pageStep/);
});

// ---- page logic -----------------------------------------------------------------------------------------------------
const L = require('../renderer/js/fpscaplogic');

const PREVIEW = { ok: true, code: 'msg.fpscap.preview', data: { files: [{ file: 'a.exe.cfg', values: [{ section: 'Framerate', key: 'Limit', old: null, new: '60' }] }] } };
const no = (code) => ({ ok: false, code: `msg.fpscap.${code}`, args: {} });
function flowDeps({ answers = {}, results = {} } = {}) {
  const asked = [], sent = [];
  const step = (name) => async (opts) => { sent.push([name, opts]); const r = results[name]; return (Array.isArray(r) ? r.shift() : r) || { ok: true, code: 'msg.fpscap.x' }; };
  const api = { enable: step('enable'), mark: step('mark'), revert: step('revert') };
  const preview = async (opts) => { sent.push(['preview', opts]); return results.preview || PREVIEW; };
  const confirm = async (name) => { asked.push(name); return answers[name] !== false; };
  return { api, preview, confirm, asked, sent };
}

test('S-fps17 page model: install only when RivaTuner is known to be missing, undo stays while off, status follows the watch', () => {
  const state = (data, extra = {}) => ({ ok: true, on: false, watch: { status: 'idle' }, data, ...extra });
  assert.equal(L.pageModel(null, false).showInstall, false);
  assert.equal(L.pageModel(state({ installed: false, games: [] }), false).showInstall, true);
  assert.equal(L.pageModel({ ok: false, on: true, data: null }, false).showInstall, false);
  const off = L.pageModel(state({ installed: true, enabled: true, games: [] }), false);
  assert.deepEqual([off.statusKey, off.canEnable, off.canDisable, off.canUndo, off.canMark], ['off', true, false, true, true]);
  const on = L.pageModel(state({ installed: true, enabled: true, running: true, games: [] }, { on: true }), false);
  assert.deepEqual([on.statusKey, on.canEnable, on.canDisable], ['on', false, true]);
  assert.equal(L.pageModel(state({ installed: true, games: [] }, { on: true, watch: { status: 'failed' } }), false).statusKey, 'failed');
  assert.equal(L.pageModel(state({ installed: true, enabled: false, games: [] }), false).canMark, false);
  assert.equal(L.pageModel(state({ installed: true, games: [] }), true).canEnable, false);
});

test('S-fps18 every write is previewed; declining the preview writes nothing', async () => {
  for (const flow of [(d) => L.enable(d), (d) => L.mark({ id: 'g1', exe: 'a.exe', class: 'offline' }, d)]) {
    const declined = flowDeps({ answers: { enable: false, mark: false } });
    assert.equal(await flow(declined), null);
    assert.deepEqual(declined.sent.map((s) => s[0]), ['preview']);
  }
  const d = flowDeps();
  await L.mark({ id: 'g1', exe: 'a.exe', class: 'offline' }, d);
  assert.deepEqual(d.sent, [['preview', { fpsExe: 'a.exe', fpsClass: 'offline' }], ['mark', { id: 'g1', class: 'offline' }]]);
  const failed = flowDeps({ results: { preview: no('notInstalled') } });
  assert.equal((await L.enable(failed)).code, 'msg.fpscap.notInstalled');
  assert.deepEqual(failed.asked, []);
});

test('S-fps19 closing RivaTuner and replacing edited profiles are each asked once, then the write is sent again', async () => {
  const d = flowDeps({ results: { enable: [no('closeNeeded'), no('changedSinceApply'), { ok: true, code: 'msg.fpscap.enabled' }] } });
  assert.equal((await L.enable(d)).code, 'msg.fpscap.enabled');
  assert.deepEqual(d.asked, ['enable', 'close', 'changed']);
  assert.deepEqual(d.sent.at(-1), ['enable', { closeRtss: true, overwrite: true }]);
  const refused = flowDeps({ answers: { close: false }, results: { revert: no('closeNeeded') } });
  assert.equal((await L.revert(refused)).code, 'msg.fpscap.closeNeeded');
  assert.deepEqual(refused.asked, ['revert', 'close']);
  const again = flowDeps({ results: { revert: [no('closeNeeded'), no('closeNeeded')] } });
  await L.revert(again);
  assert.equal(again.sent.length, 2);
  const declined = flowDeps({ answers: { revert: false } });
  assert.equal(await L.revert(declined), null);
  assert.equal(declined.sent.length, 0);
});

test('S-fps20 RivaTuner is installed only after a yes; the preview text says "not set" for a missing value', async () => {
  const calls = [];
  const deps = (yes) => ({ confirm: async () => yes, install: async (ref) => { calls.push(ref); return { ok: true }; } });
  assert.equal(await L.installRtss(deps(false)), null);
  assert.equal(calls.length, 0);
  await L.installRtss(deps(true));
  assert.deepEqual(calls, [{ appId: 'rtss' }]);
  assert.equal(L.previewText(PREVIEW.data.files, 'not set'), 'a.exe.cfg\n  Framerate/Limit: not set -> 60');
});
