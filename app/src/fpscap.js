'use strict';
// Automatic frame cap (main process). While the setting is on, one PowerShell process (`Steps.ps1 -Step fpscap-watch`) keeps RivaTuner
// open except during competitive games and streams "FPS {json}" events. The control holds the consent flows and keeps the program paths
// here: the page only ever sends the id of a program this process has seen. No Electron imports (see test/fpscap.test.js).
const path = require('path');

const INTERVAL_SEC = 5;
const CLASSES = ['offline', 'online', 'anticheat', 'unsure'];
const PAGE_STEPS = ['fpscap-state', 'fpscap-scan', 'fpscap-preview'];
const ALERTS = ['unknown', 'antiCheat', 'startFailed', 'closeFailed'];
const MAX_RESTARTS = 3;
const EXE_NAME = /^[^-\\/:*?"<>|][^\\/:*?"<>|]*\.exe$/i;   // no leading "-": PowerShell would read it as a parameter
const DRIVE_EXE = /^[A-Za-z]:\\.*\.exe$/i;

const isFpsCapStep = (step) => String(step).toLowerCase().startsWith('fpscap-');
// a watch that ends with a reason of its own refused to run; without one (or after failing checks) it died
const died = (res) => !(res && res.ok) && (!res || !res.code || res.code === 'msg.fpscap.failed');
const refuse = (code) => ({ ok: false, code: `msg.fpscap.${code}`, args: {}, message: code, data: null });
const consents = (opts) => ({ fpsCloseRtss: opts.closeRtss === true, fpsOverwrite: opts.overwrite === true });
const cleanName = (name, exe) => String(name || '').replace(/[\x00-\x1f]/g, '').replace(/^[-\s]+/, '').slice(0, 100) || exe;

function createCandidates() {
  const byId = new Map(), ids = new Map();
  function add(exe, file, name) {
    const key = String(file || exe).toLowerCase();
    if (!ids.has(key)) ids.set(key, `g${ids.size + 1}`);
    const id = ids.get(key);
    byId.set(id, { exe, path: file || '', name: name || exe });
    return id;
  }
  return { add, get: (id) => byId.get(id) };
}

function createFpsCapWatch({ runStep, fs, stopFile, parentPid, candidates, onChange = () => {}, onAlert = () => {} }) {
  const fresh = { competitive: null, differs: null, problem: null, antiCheat: null };
  let state = { status: 'idle', code: null, args: null, unknown: [], ...fresh };
  let done = null, stopping = false, restart = false, restarts = 0, closedOnStop = false;
  const asked = new Set();   // each engine process reports a program again; the user is asked once per app run

  const getState = () => ({ ...state, unknown: state.unknown.slice() });
  const set = (patch) => { state = { ...state, ...patch }; onChange(getState()); };
  const problem = (e) => ({ problem: { code: `msg.fpscap.${e.event}`, args: { detail: e.detail || '' } } });
  const notClosed = (e) => ({ ...problem(e), competitive: null });
  const running = () => ({ competitive: null, problem: null });
  const on = {
    started: running,
    rtssReturned: running,
    stopped: () => ({}),
    competitive: (e) => ({ competitive: e.exe, differs: null }),
    differs: (e) => ({ differs: e.files || null, competitive: null }),   // only checked while no competitive game runs
    startFailed: notClosed,
    closeFailed: notClosed,
    error: problem,
    antiCheat: (e) => ({ antiCheat: { exe: e.exe, reason: e.reason } }),
    unknown: (e) => ({ unknown: [...state.unknown, { id: candidates.add(e.exe, e.path), exe: e.exe }] })
  };

  function onLine(line) {
    if (typeof line !== 'string' || !line.startsWith('FPS ')) return;
    let e; try { e = JSON.parse(line.slice(4)); } catch { return; }
    if (!Object.hasOwn(on, e.event)) return;
    if (e.event === 'unknown') {
      const key = String(e.exe).toLowerCase();
      if (asked.has(key)) return;
      asked.add(key);
    }
    if (e.event === 'stopped' && stopping) closedOnStop = true;
    set(on[e.event](e));
    if (ALERTS.includes(e.event)) onAlert(e.event);
  }

  function start() {
    if (state.status === 'running') {
      if (!stopping) return false;
      restart = true; return true;        // turned off and on again quickly: wait for the old process, then start again
    }
    restarts = 0;
    launch();
    return true;
  }

  function launch() {
    stopping = false; restart = false; closedOnStop = false;
    try { fs.rmSync(stopFile, { force: true }); } catch { /* nothing to remove */ }
    set({ status: 'running', code: null, args: null, ...fresh });
    done = runStep('fpscap-watch', { sessionStopFile: stopFile, sessionIntervalSec: INTERVAL_SEC, fpsParentPid: parentPid }, onLine).then((res) => {
      const unexpected = !stopping && died(res);
      set({ status: res && res.ok ? 'idle' : 'failed', code: (res && res.code) || null, args: (res && res.args) || null, competitive: null, differs: null });
      try { fs.rmSync(stopFile, { force: true }); } catch { /* ignore */ }
      const again = restart; stopping = false; restart = false;
      if (again) start();
      else if (unexpected) recover();
    });
  }

  // a dead watch leaves RivaTuner unattended: start it again, or close the one we started
  function recover() {
    onAlert('watchDied');
    if (restarts < MAX_RESTARTS) { restarts++; launch(); return; }
    set({ code: 'msg.fpscap.watchDied', args: {} });
    runStep('fpscap-stop', {}, () => {});
  }

  function stop() {
    if (state.status !== 'running') return false;
    closedOnStop = closedOnStop || !!state.competitive;   // a game is running: the watch has closed it already
    stopping = true; restart = false;
    try { fs.writeFileSync(stopFile, 'stop'); } catch { stopping = false; return false; }
    return true;
  }

  const whenDone = () => (state.status === 'running' && done ? done : Promise.resolve());
  const forget = (exe) => set({ unknown: state.unknown.filter((u) => u.exe.toLowerCase() !== exe.toLowerCase()) });

  const rtssRunning = () => { if (state.competitive) set({ competitive: null }); };
  const closedRtss = () => closedOnStop;

  return { start, stop, getState, whenDone, forget, rtssRunning, closedRtss };
}

function createFpsCapControl({ runStep, watch, settings, candidates, pickFile }) {
  const run = (step, opts = {}) => runStep(step, opts, () => {});
  let on = settings.get().fpsCap;
  settings.onChange((s) => {
    if (s.fpsCap === on) return;
    on = s.fpsCap;
    if (on) watch.start(); else watch.stop();
  });

  const withId = (game) => ({ ...game, id: candidates.add(game.exe, game.path, game.name) });
  const withData = (res, edit) => (res.ok && res.data ? { ...res, data: { ...res.data, ...edit(res.data) } } : res);

  async function state() {
    const res = await run('fpscap-state');
    if (res.ok && res.data && res.data.running) watch.rtssRunning();
    return { ...withData(res, (d) => ({ games: (d.games || []).map(withId) })), on: settings.get().fpsCap, watch: watch.getState() };
  }

  async function scan() {
    const res = await run('fpscap-scan');
    const exesOf = (game) => game.exes.map((e) => ({ ...e, id: candidates.add(e.exe, e.path, game.name) }));
    return withData(res, (d) => ({ games: d.games.map((g) => ({ ...g, exes: exesOf(g) })) }));
  }

  // without a program the engine previews turning the feature on; with one, marking it
  async function preview({ fpsExe, fpsClass }) {
    if (!fpsExe) return run('fpscap-preview');
    if (typeof fpsExe !== 'string' || !EXE_NAME.test(fpsExe)) return refuse('badExe');
    if (!CLASSES.includes(fpsClass)) return refuse('badClass');
    return run('fpscap-preview', { fpsExe, fpsClass });
  }

  async function pageStep(rawStep, opts = {}) {
    const step = String(rawStep).toLowerCase();
    if (!PAGE_STEPS.includes(step)) return refuse('failed');
    if (step === 'fpscap-preview') return preview(opts);
    return step === 'fpscap-scan' ? scan() : state();
  }

  async function enable(opts = {}) {
    const res = await run('fpscap-enable', consents(opts));
    if (res.ok) { settings.set({ fpsCap: true }); watch.start(); }
    return res;
  }

  // the profiles stay: only the watch ends and the RivaTuner we started is closed
  async function disable() {
    settings.set({ fpsCap: false });
    watch.stop();
    await watch.whenDone();
    const res = await run('fpscap-stop');
    const closedByWatch = watch.closedRtss() && res.code === 'msg.fpscap.rtssNotOurs';
    return closedByWatch ? { ...res, code: 'msg.fpscap.rtssStopped', message: 'RivaTuner was closed.' } : res;
  }

  async function revert(opts = {}) {
    const res = await run('fpscap-revert', consents(opts));
    if (res.ok) settings.set({ fpsCap: false });
    return res;
  }

  async function mark(opts = {}) {
    const game = candidates.get(opts.id);
    if (!game || !EXE_NAME.test(game.exe)) return refuse('badExe');
    if (!CLASSES.includes(opts.class)) return refuse('badClass');
    const res = await run('fpscap-mark', { fpsExe: game.exe, fpsPath: game.path, fpsName: cleanName(game.name, game.exe), fpsClass: opts.class, ...consents(opts) });
    if (res.ok) watch.forget(game.exe);
    return res;
  }

  async function pick() {
    const file = await pickFile();
    if (!file) return { ok: false, canceled: true };
    const exe = path.win32.basename(file);
    if (!DRIVE_EXE.test(file) || !EXE_NAME.test(exe)) return refuse('badExe');
    const name = exe.replace(/\.exe$/i, '');
    return { ok: true, id: candidates.add(exe, file, name), exe, name };
  }

  // while on, the watch adopts a RivaTuner we left running (closing it first would uncap a running game); while off, close leftovers
  async function startup() {
    if (settings.get().fpsCap) watch.start(); else await run('fpscap-stop');
  }

  return { state, pageStep, enable, disable, revert, mark, pick, startup };
}

module.exports = { createCandidates, createFpsCapWatch, createFpsCapControl, isFpsCapStep, INTERVAL_SEC };
