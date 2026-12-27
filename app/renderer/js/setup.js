'use strict';
// Setup backup and restore (opened from the Optimizations card). The work is done by scripts/lib/Legion.ps1 through the setup-* steps;
// the file paths stay in the main process. Everything is written with textContent.
(function () {
  const { $, t } = KB;

  let preview = null;   // setup-preview data
  let busy = false;
  let hasLast = false;  // a file opened earlier and not fully applied yet
  let applied = false;  // the opened file was applied without problems
  const opened = new Set();   // parts with the comparison table open

  // what KafkaBoost can get for a part that cannot be restored yet; the rest of the step is the user's (see setup.fix.*.hint)
  const FIXES = {
    'msg.setup.noLegion': { app: 'LenovoLegionToolkitTeam.LenovoLegionToolkit', name: 'Lenovo Legion Toolkit' },
    'msg.setup.noAfterburner': { app: 'Guru3D.Afterburner', name: 'MSI Afterburner' },
    'msg.setup.noThrottleStop': { step: 'get', name: 'ThrottleStop' },
    'msg.setup.noProfile': {}
  };

  const confirm = (name, args) => KB.confirm({
    title: t(`setup.confirm.${name}.title`), paragraphs: [t(`setup.confirm.${name}.body`, args)], ok: t(`setup.confirm.${name}.ok`), danger: true
  });

  // the parts of the opened file that this PC can take and that are ticked
  const chosen = () => [...document.querySelectorAll('#setupRows input[data-part]:checked')].map((c) => c.dataset.part);

  function render() {
    $('setupPreview').hidden = !preview;
    $('setupActivateRow').hidden = !preview;
    const done = [!!preview, applied, applied], now = done.indexOf(false);
    [...$('setupSteps').children].forEach((li, i) => { li.className = done[i] ? 'ok' : (i === now ? 'active' : ''); });
    $('setupApply').disabled = busy || !chosen().length;
    $('setupContinue').hidden = !hasLast || !!preview;
    ['setupExport', 'setupOpen', 'setupContinue', 'setupUndo'].forEach((id) => { $(id).disabled = busy; });
  }

  const el = (tag, cls, text) => { const e = document.createElement(tag); if (cls) e.className = cls; if (text !== undefined) e.textContent = text; return e; };
  const has = (key) => (KB.dict[key] ?? KB.fallback[key]) !== undefined;

  // the install button (when there is something to install), what is left to do by hand, and a way to look again
  function fixBox(code, fix) {
    const box = el('div', 'setup-fixes');
    box.append(el('p', 'muted', t(`setup.fix.${code.split('.').pop()}`)));
    const button = (cls, text, run) => { const b = el('button', cls, text); b.type = 'button'; b.addEventListener('click', run); box.append(b); };
    if (fix.name) button('btn small primary setup-fix', t('setup.fix.install', { name: fix.name }), () => getTool(fix));
    button('btn small ghost setup-again', t('setup.fix.again'), reopen);
    return box;
  }

  function getTool(fix) {
    return act(async () => {
      if (!(await KB.confirm({ title: t('setup.fix.install', { name: fix.name }), paragraphs: [t('setup.fix.consent', { name: fix.name })], ok: t('setup.confirm.install.ok') }))) return null;
      const res = fix.app ? await window.kb.apps.install({ id: fix.app }) : await window.kb.runStep(fix.step, { download: true });
      if (res.ok) await load(await window.kb.setup.reopen());
      return res;
    });
  }

  async function load(res) {
    if (res) { preview = res.ok ? res.data : null; applied = false; renderRows(); }
    hasLast = !!(await window.kb.setup.last());
    return res;
  }

  const reopen = () => act(async () => load(await window.kb.setup.reopen()));

  // readable names and values: the file's internal keys and true/false are never shown
  function rowName(part, key) {
    if (part === 'tweaks') return t(`tweak.${key}.title`);
    if (part === 'apps') return key;
    if (part === 'throttlestop') return has(`setup.ini.${key}`) ? t(`setup.ini.${key}`) : key;
    return t(`setup.${part === 'app' ? 'app' : 'row'}.${key}`);
  }
  function rowValue(part, value) {
    if (part === 'tweaks') return t(`setup.status.${value}`);
    if (value === 'install') return t('setup.toInstall');
    if (part === 'throttlestop' && (value === '0' || value === '1')) return t(value === '1' ? 'setup.on' : 'setup.off');   // ini switches
    if (value === 'true' || value === 'false') return t(value === 'true' ? 'setup.on' : 'setup.off');
    return value;
  }

  const changes = (part) => part.rows.filter((r) => r && r.current !== r.new);

  // one line under the part's name: the first two changes, then how many more
  function summary(part) {
    const list = changes(part);
    if (!list.length) return t('setup.same');
    const text = list.slice(0, 2).map((r) => `${rowName(part.id, r.key)}: ${t('setup.change', { current: rowValue(part.id, r.current), new: rowValue(part.id, r.new) })}`);
    if (list.length > 2) text.push(t('setup.more', { count: list.length - 2 }));
    return text.join(' · ');
  }

  function table(part) {
    const d = el('details', 'setup-diff'); d.open = opened.has(part.id);
    d.addEventListener('toggle', () => { if (d.open) opened.add(part.id); else opened.delete(part.id); });
    d.append(el('summary', '', t('setup.compare')));
    const tb = el('table', 'kv');
    const line = (cells, tag) => { const tr = el('tr'); cells.forEach((c) => tr.append(el(tag, '', c))); tb.append(tr); };
    line([t('setup.col.setting'), t('setup.col.now'), t('setup.col.file')], 'th');
    part.rows.filter(Boolean).forEach((r) => line([rowName(part.id, r.key), rowValue(part.id, r.current), rowValue(part.id, r.new)], 'td'));
    d.append(tb);
    return d;
  }

  // one block per part: the tick, what it is, what changes, and the full comparison one click away
  function renderRows() {
    const host = $('setupRows');
    host.textContent = '';
    const parts = preview ? preview.items : [];
    $('setupCount').textContent = preview ? t('setup.count', { parts: parts.length, changes: parts.reduce((n, p) => n + changes(p).length, 0) }) : '';
    parts.forEach((part) => {
      const block = el('div', 'setup-part'); block.dataset.part = part.id;
      const label = el('label', 'check');
      const box = el('input'); box.type = 'checkbox'; box.dataset.part = part.id;
      box.checked = !part.problem; box.disabled = !!part.problem;
      box.addEventListener('change', render);
      label.append(box, el('strong', '', t(`setup.part.${part.id}`)));
      if (part.untested && !part.problem) label.append(el('span', 'chip risk-advanced', t('setup.untested')));
      if (part.id === 'gpu' && !part.problem) label.append(el('span', 'chip risk-risky', t('setup.risky')));
      block.append(label);
      block.append(el('p', 'muted setup-sum', part.problem ? t(part.problem, part.problemArgs || {}) : summary(part)));
      const fix = FIXES[part.problem];
      if (fix) block.append(fixBox(part.problem, fix));
      // what KafkaBoost can see (VBS) and what it cannot (BIOS)
      if (part.id === 'throttlestop' && !part.problem) block.append(el('p', 'muted setup-note', t(part.vbsOn ? 'setup.ts.vbsOn' : 'setup.ts.vbsOff')));
      if (part.rows.filter(Boolean).length) block.append(table(part));
      host.append(block);
    });
  }

  function show(res) {
    const data = res.data || {};
    const names = (ids) => ids.map((id) => t(`setup.part.${id}`)).join(', ');
    const lines = [KB.message(res) || t('common.failed')];
    if (String(res.code).startsWith('msg.setup.exported')) lines.push(t('setup.saved', { parts: names(data.items || []) }));
    const problems = [['setup.skipped', data.skipped], ['setup.failed', data.failed]].flatMap(([key, list]) => (list || []).filter(Boolean)
      .map((s) => t(key, { part: t(`setup.part.${s.id}`), reason: KB.message(s) })));
    KB.showResult($('setupResult'), res.ok && !problems.length ? 'ok' : 'fail', [...lines, ...problems].join(' '));
    if (String(res.code).startsWith('msg.setup.applied')) applied = !!res.ok && !problems.length;
    else if (String(res.code).startsWith('msg.setup.reverted')) applied = false;
    render();
    $('setupResult').scrollIntoView({ block: 'nearest' });
  }

  // One action at a time; a cancelled file dialog answers null and shows nothing.
  async function act(action) {
    if (busy) return;
    busy = true; render(); KB.showResult($('setupResult'), '', '');
    let res = null;
    try { res = await action(); } catch { res = { ok: false }; } finally { busy = false; render(); }
    if (res) show(res);
  }

  const save = () => act(() => window.kb.setup.exportFile());

  const open = () => act(async () => {
    return load(await window.kb.setup.open());
  });

  // asks before closing Legion Toolkit, using untested values, turning VBS off or replacing newer settings, only when the step needs it
  const CONSENTS = {
    'msg.setup.closeNeeded': ['close', 'legionClose'], 'msg.setup.untested': ['untested', 'setupUntested'], 'msg.setup.vbsOn': ['vbs', 'setupDisableVbs'],
    'msg.setup.gpuConsent': ['gpu', 'setupGpuConsent'], 'msg.setup.autoCleanConsent': ['autoclean', 'setupAutoClean'], 'msg.setup.installConsent': ['install', 'setupInstall'],
    'msg.setup.tweaksRisky': ['tweaks', 'setupRisky'],
    'msg.setup.changed': ['overwrite', 'setupOverwrite'], 'msg.setup.tsChanged': ['overwrite', 'setupOverwrite']
  };
  async function withConsents(run) {
    const flags = {};
    for (;;) {
      const res = await run(flags);
      const [name, flag] = CONSENTS[res.code] || [];
      if (!name || flags[flag] || !(await confirm(name, res.args))) return res;
      flags[flag] = true;
    }
  }

  const apply = () => act(() => withConsents((flags) => window.kb.setup.apply({ ...flags, legionActivate: $('setupActivate').checked, setupItems: chosen().join(',') })));
  const undo = () => act(() => withConsents((flags) => window.kb.setup.undo(flags)));

  // a long install reports each package, so the page does not look frozen
  window.kb.apps.onProgress((p) => {
    if (busy && KB.state.view === 'setup') KB.showResult($('setupResult'), 'ok', t('setup.installing', { done: p.done, total: p.total, id: p.id }));
  });

  KB.registerView('setup', { onShow() {
    preview = null; applied = false; opened.clear(); $('setupActivate').checked = false; renderRows(); render(); KB.showResult($('setupResult'), '', '');
    window.kb.setup.last().then((v) => { hasLast = !!v; render(); });
  } });
  document.addEventListener('DOMContentLoaded', () => {
    $('setupExport').addEventListener('click', save);
    $('setupOpen').addEventListener('click', open);
    $('setupContinue').addEventListener('click', reopen);
    $('setupApply').addEventListener('click', apply);
    $('setupUndo').addEventListener('click', undo);
  });
})();
