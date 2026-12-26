'use strict';
// Setup backup and restore (opened from the Optimizations card). The work is done by scripts/lib/Legion.ps1 through the setup-* steps;
// the file paths stay in the main process. Everything is written with textContent.
(function () {
  const { $, t } = KB;

  let preview = null;   // setup-preview data
  let busy = false;

  const confirm = (name) => KB.confirm({
    title: t(`setup.confirm.${name}.title`), paragraphs: [t(`setup.confirm.${name}.body`)], ok: t(`setup.confirm.${name}.ok`), danger: true
  });

  function render() {
    $('setupPreview').hidden = !preview;
    $('setupApply').disabled = busy || !preview;
    ['setupExport', 'setupOpen', 'setupUndo'].forEach((id) => { $(id).disabled = busy; });
    const host = $('setupRows');
    host.textContent = '';
    (preview ? preview.rows : []).forEach((r) => {
      const tr = document.createElement('tr');
      const a = document.createElement('td'); a.textContent = t(`setup.row.${r.key}`);
      const b = document.createElement('td'); b.textContent = t('setup.change', { current: r.current, new: r.new });
      tr.append(a, b); host.appendChild(tr);
    });
  }

  function show(res) {
    KB.showResult($('setupResult'), res.ok ? 'ok' : 'fail', KB.message(res) || t('common.failed'));
    $('setupResult').scrollIntoView({ block: 'nearest' });
  }

  // One action at a time; a cancelled file dialog answers null and shows nothing.
  async function act(action) {
    if (busy) return;
    busy = true; render(); KB.showResult($('setupResult'), '', '');
    let res = null;
    try { res = await action(); } finally { busy = false; render(); }
    if (res) show(res);
  }

  const save = () => act(() => window.kb.setup.exportFile());

  const open = () => act(async () => {
    const res = await window.kb.setup.open();
    if (res) preview = res.ok ? res.data : null;
    return res;
  });

  // asks before closing Legion Toolkit or replacing newer settings, only when the step says it needs it
  async function withConsents(run) {
    const flags = {};
    for (;;) {
      const res = await run(flags);
      const need = res.code === 'msg.setup.closeNeeded' && !flags.legionClose ? 'close'
        : res.code === 'msg.setup.changed' && !flags.setupOverwrite ? 'overwrite' : null;
      if (!need || !(await confirm(need))) return res;
      flags[need === 'close' ? 'legionClose' : 'setupOverwrite'] = true;
    }
  }

  const apply = () => act(() => withConsents((flags) => window.kb.setup.apply({ ...flags, legionActivate: $('setupActivate').checked })));
  const undo = () => act(() => withConsents((flags) => window.kb.runStep('setup-revert', flags)));

  KB.registerView('setup', { onShow() { preview = null; $('setupActivate').checked = false; render(); KB.showResult($('setupResult'), '', ''); } });
  document.addEventListener('DOMContentLoaded', () => {
    $('openSetup').addEventListener('click', () => KB.showView('setup'));
    $('backFromSetup').addEventListener('click', () => KB.showView('optimizations'));
    $('setupExport').addEventListener('click', save);
    $('setupOpen').addEventListener('click', open);
    $('setupApply').addEventListener('click', apply);
    $('setupUndo').addEventListener('click', undo);
  });
})();
