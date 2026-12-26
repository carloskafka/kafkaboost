'use strict';
// Setup backup and restore (opened from the Optimizations card). The work is done by scripts/lib/Legion.ps1 through the setup-* steps;
// the file paths stay in the main process. Everything is written with textContent.
(function () {
  const { $, t } = KB;

  let preview = null;   // setup-preview data
  let busy = false;

  const confirm = (name, args) => KB.confirm({
    title: t(`setup.confirm.${name}.title`), paragraphs: [t(`setup.confirm.${name}.body`, args)], ok: t(`setup.confirm.${name}.ok`), danger: true
  });

  // the parts of the opened file that this PC can take and that are ticked
  const chosen = () => [...document.querySelectorAll('#setupRows input[data-part]:checked')].map((c) => c.dataset.part);

  function render() {
    $('setupPreview').hidden = !preview;
    $('setupApply').disabled = busy || !chosen().length;
    ['setupExport', 'setupOpen', 'setupUndo'].forEach((id) => { $(id).disabled = busy; });
  }

  function cell(text) { const td = document.createElement('td'); td.textContent = text; return td; }

  // one tick box per part, then what it would change
  function renderRows() {
    const host = $('setupRows');
    host.textContent = '';
    (preview ? preview.items : []).forEach((part) => {
      const head = document.createElement('tr');
      const label = document.createElement('label'); label.className = 'check';
      const box = document.createElement('input'); box.type = 'checkbox'; box.dataset.part = part.id;
      box.checked = !part.problem; box.disabled = !!part.problem;
      box.addEventListener('change', render);
      const name = document.createElement('strong'); name.textContent = t(`setup.part.${part.id}`);
      label.append(box, name);
      const first = document.createElement('td'); first.append(label);
      head.append(first, cell(part.problem ? t(part.problem) : part.untested ? t('setup.untested') : ''));
      host.appendChild(head);
      if (part.id === 'throttlestop' && !part.problem) {   // what KafkaBoost can see (VBS) and what it cannot (BIOS)
        const note = document.createElement('tr');
        const td = cell(t(part.vbsOn ? 'setup.ts.vbsOn' : 'setup.ts.vbsOff')); td.colSpan = 2; td.className = 'muted';
        note.append(td); host.appendChild(note);
      }
      part.rows.filter(Boolean).forEach((r) => {
        const tr = document.createElement('tr');
        const tweak = part.id === 'tweaks';
        // ini keys and app names are shown as they are
        const key = tweak ? t(`tweak.${r.key}.title`) : part.id === 'throttlestop' || part.id === 'apps' ? r.key : t(`setup.${part.id === 'app' ? 'app' : 'row'}.${r.key}`);
        const value = (v) => (tweak ? t(`setup.status.${v}`) : v === 'install' ? t('setup.toInstall') : v);
        tr.append(cell(key), cell(t('setup.change', { current: value(r.current), new: value(r.new) })));
        host.appendChild(tr);
      });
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
    const res = await window.kb.setup.open();
    if (res) { preview = res.ok ? res.data : null; renderRows(); }
    return res;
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

  KB.registerView('setup', { onShow() { preview = null; $('setupActivate').checked = false; renderRows(); render(); KB.showResult($('setupResult'), '', ''); } });
  document.addEventListener('DOMContentLoaded', () => {
    $('openSetup').addEventListener('click', () => KB.showView('setup'));
    $('backFromSetup').addEventListener('click', () => KB.showView('optimizations'));
    $('setupExport').addEventListener('click', save);
    $('setupOpen').addEventListener('click', open);
    $('setupApply').addEventListener('click', apply);
    $('setupUndo').addEventListener('click', undo);
  });
})();
