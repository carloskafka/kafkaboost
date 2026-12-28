'use strict';
// The app's own parts of the setup file ('app': settings and start with Windows; 'apps': installed packages) and the flow around
// the PowerShell parts. No Electron imports, so it is unit tested. The file path never reaches the page.
const crypto = require('crypto');
const { RULES } = require('./settings');

// machine paths, bookkeeping and opt-ins that need their own consent stay out of the file
const SKIP = ['installDir', 'cs2Exe', 'lastCleanup', 'lastSeenVersion', 'fpsCap'];
const APP_KEYS = Object.keys(RULES).filter((k) => !SKIP.includes(k));
const APP_PARTS = ['app', 'apps'];

const fail = (code, args = {}) => ({ ok: false, code, args, message: code, data: null });

// the 'app' part as read from a file, or null when it holds anything that is not a known setting with a valid value
function readApp(item) {
  if (!item || typeof item !== 'object' || !item.settings || typeof item.autostart !== 'boolean') return null;
  const entries = Object.entries(item.settings);
  if (entries.some(([k, v]) => !APP_KEYS.includes(k) || !RULES[k](v))) return null;
  return { settings: Object.fromEntries(entries), autostart: item.autostart };
}

function createSetupFlow({ runStep, settings, appsSvc, appsLock, getAutostart, setAutostart, fs, undoFile, lastFile }) {
  let opened = null;   // { file, sha, app, apps (planned packages) } of the previewed file

  const sha = (file) => crypto.createHash('sha256').update(fs.readFileSync(file)).digest('hex');
  const readDoc = (file) => JSON.parse(fs.readFileSync(file, 'utf8').replace(/^\uFEFF/, ''));
  // a part that fails after others were applied is reported; it never throws the whole result away
  const problem = (id, e) => ({ id, code: 'msg.setup.partError', args: { detail: String((e && e.message) || e).slice(0, 200) } });
  async function switchAutostart(on) {
    if (!!(await getAutostart()) === on) return;
    await setAutostart(on);
    if (!!(await getAutostart()) !== on) throw new Error('Start with Windows could not be changed.');
  }
  const refused = (res) => !res.ok && !Array.isArray(res.data && res.data.failed);   // nothing was written
  const readUndo = () => { try { return JSON.parse(fs.readFileSync(undoFile, 'utf8')); } catch { return null; } };

  async function exportTo(file) {
    const res = await runStep('setup-export', { setupFile: file });
    if (!res.ok) return res;
    const doc = readDoc(file);
    const current = settings.get();
    doc.items.app = { settings: Object.fromEntries(APP_KEYS.map((k) => [k, current[k]])), autostart: !!(await getAutostart()) };
    let list = null;
    try { list = await appsSvc.exportData(); } catch { list = null; }
    if (list && list.packages.length) doc.items.apps = list;
    else if (!list) res.data.skipped = [...(res.data.skipped || []), { id: 'apps', code: 'msg.apps.noManager', args: {} }];
    fs.writeFileSync(file, JSON.stringify(doc, null, 2), 'utf8');
    res.data.items = [...res.data.items, ...APP_PARTS.filter((p) => doc.items[p])];
    return res;
  }

  async function open(file) {
    opened = null;
    const res = await runStep('setup-preview', { setupFile: file });
    if (!res.ok) return res;
    const doc = readDoc(file);
    const next = { file, sha: sha(file), app: null, apps: [] };
    const part = (id, rows, problem = null) => ({ id, rows, problem, untested: false, vbsOn: false });
    if (doc.items.app) {
      next.app = readApp(doc.items.app);
      if (!next.app) return fail('msg.setup.badFile');
      const current = settings.get();
      const rows = Object.entries(next.app.settings).filter(([k, v]) => current[k] !== v).map(([k, v]) => ({ key: k, current: String(current[k]), new: String(v) }));
      const auto = !!(await getAutostart());
      if (auto !== next.app.autostart) rows.push({ key: 'autostart', current: String(auto), new: String(next.app.autostart) });
      res.data.items.push(part('app', rows));
    }
    if (doc.items.apps) {
      let plan;
      try { plan = await appsSvc.planImport(JSON.stringify(doc.items.apps)); }   // the same checks as the Apps page import
      catch (e) { plan = { ok: false, code: 'msg.apps.noManager' }; }
      if (plan.ok) next.apps = plan.items;
      res.data.items.push(part('apps', next.apps.map((i) => ({ key: i.name, current: '-', new: 'install' })), plan.ok ? null : plan.code));
    }
    opened = next;
    if (lastFile) fs.writeFileSync(lastFile, JSON.stringify({ file }), 'utf8');     // to continue after a restart
    return res;
  }

  // flags are the consents the page collected; nothing is written until all of them are there
  async function apply(flags, onProgress) {
    let same = false;
    try { same = !!opened && sha(opened.file) === opened.sha; } catch { same = false; }
    if (!same) return fail('msg.setup.fileChanged');
    const doc = readDoc(opened.file);
    const all = Object.keys(doc.items);
    const chosen = flags.setupItems ? String(flags.setupItems).split(',').filter((p) => all.includes(p)) : all;
    if (!chosen.length) return fail('msg.setup.noItems');
    const app = chosen.includes('app') ? opened.app : null;
    const packages = chosen.includes('apps') ? opened.apps : [];
    if (app && app.settings.autoClean && !settings.get().autoClean && !flags.setupAutoClean) return fail('msg.setup.autoCleanConsent');
    if (packages.length && !flags.setupInstall) return fail('msg.setup.installConsent', { count: packages.length });

    const scripted = chosen.filter((p) => !APP_PARTS.includes(p));
    let res = { ok: true, code: 'msg.setup.applied', args: {}, message: 'applied', data: { items: [], failed: [], reboot: false } };
    if (scripted.length) {
      res = await runStep('setup-apply', { ...flags, setupItems: scripted.join(','), setupFile: opened.file });
      if (refused(res)) return res;
    }
    const done = [...((res.data && res.data.items) || [])];
    const failed = [...((res.data && res.data.failed) || [])];
    if (app) {
      try {
        if (!readUndo()) fs.writeFileSync(undoFile, JSON.stringify({ settings: Object.fromEntries(APP_KEYS.map((k) => [k, settings.get()[k]])), autostart: !!(await getAutostart()) }), 'utf8');
        settings.set(app.settings);
        await switchAutostart(app.autostart);
        done.push('app');
      } catch (e) { failed.push(problem('app', e)); }
    }
    if (packages.length) {
      try {
        const r = await appsLock(() => appsSvc.runImport(packages, onProgress));
        const bad = (r.results || []).filter((x) => !x.ok).map((x) => x.id).join(', ');
        if (r.ok) done.push('apps'); else failed.push(bad ? problem('apps', bad) : { id: 'apps', code: r.code, args: r.args });
      } catch (e) { failed.push(problem('apps', e)); }
    }
    const reboot = !!(res.data && res.data.reboot);
    if (!failed.length && lastFile && !flags.setupItems) fs.rmSync(lastFile, { force: true });
    const code = failed.length ? (reboot ? 'msg.setup.appliedPartlyReboot' : 'msg.setup.appliedPartly') : reboot ? 'msg.setup.appliedReboot' : 'msg.setup.applied';
    return { ok: !failed.length, code, args: {}, message: code, data: { items: done, failed, reboot } };
  }

  // installed packages are not uninstalled; settings and start with Windows go back
  async function undo(flags) {
    const res = await runStep('setup-revert', flags);
    if (refused(res)) return res;
    const before = readUndo();
    if (!before) return res;
    try {
      settings.set(before.settings);
      await switchAutostart(before.autostart);
      fs.rmSync(undoFile, { force: true });
    } catch (e) {
      return { ok: false, code: 'msg.setup.revertedPartly', args: {}, message: 'partly', data: { failed: [...((res.data && res.data.failed) || []), problem('app', e)] } };
    }
    return res.code === 'msg.setup.nothing' ? { ...res, code: 'msg.setup.reverted', message: 'reverted' } : res;
  }

  // the file of an unfinished restore, when it is still there
  function last() {
    if (!lastFile) return null;
    try { const { file } = JSON.parse(fs.readFileSync(lastFile, 'utf8')); return fs.existsSync(file) ? file : null; } catch { return null; }
  }

  return { exportTo, open, apply, undo, last };
}

module.exports = { createSetupFlow, readApp, APP_KEYS };
