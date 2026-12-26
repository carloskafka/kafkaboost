'use strict';
// GPU undervolt page (opened from the Optimizations card). The work is done by scripts/lib/Gpu.ps1 through the gpu-* steps; what each part
// shows and which consents are asked comes from js/gpulogic.js. Everything is written with textContent.
(function () {
  const { $, t } = KB;
  const L = window.KBGpu;

  let data = null;          // gpu-state data
  let previewed = false;
  let busy = false;

  const run = (step, opts) => window.kb.runStep(step, opts);
  const confirm = (name) => KB.confirm({
    title: t(`gpu.confirm.${name}.title`), paragraphs: [t(`gpu.confirm.${name}.body`)], ok: t(`gpu.confirm.${name}.ok`), danger: name !== 'install'
  });

  function kvTable(host, rows) {
    host.textContent = '';
    rows.forEach(([k, v]) => {
      const tr = document.createElement('tr');
      const a = document.createElement('td'); a.textContent = k;
      const b = document.createElement('td'); b.textContent = v;
      tr.append(a, b); host.appendChild(tr);
    });
  }

  function render() {
    const m = L.pageModel(data, { previewed, tuningOff: $('gpuTuningOff').checked, busy });
    kvTable($('gpuState'), m.chips.map((c) => [t(`gpu.state.${c.key}`), t(c.valueKey)]));
    const guidance = m.unsupported ? t('msg.gpu.unsupported', { gpu: data.gpuName || t('gpu.value.missing') }) : m.guidanceKey ? t(m.guidanceKey) : '';
    $('gpuGuidance').textContent = guidance;
    $('gpuGuidance').hidden = !guidance;
    $('gpuInstall').hidden = !m.showInstall;
    $('gpuInstall').disabled = busy;
    $('gpuPreview').disabled = !m.previewEnabled;
    $('gpuPreviewOut').hidden = !previewed;
    $('gpuApply').disabled = !m.applyEnabled;
    $('gpuRollback').disabled = !m.rollbackEnabled;
    $('gpuStartup').checked = m.startupOn;
    $('gpuStartup').disabled = !m.startupEnabled;
  }

  function show(res) {
    const args = { ...res.args };
    if (args.version === null) args.version = t('gpu.value.missing');
    const lines = [KB.message({ ...res, args }) || t('common.failed'), ...L.extraLines(res).map((l) => t(l.key, l.vars))];
    KB.showResult($('gpuResult'), res.ok ? 'ok' : 'fail', lines.join(' '));
    $('gpuResult').scrollIntoView({ block: 'nearest' });   // the buttons sit below the result box
  }

  async function load() {
    const res = await run('gpu-state', {});
    data = res.ok ? res.data : null;
    if (!res.ok) show(res);
    render();
  }

  // One action at a time: the buttons stay off until the step answered and the state was read again.
  async function act(action) {
    if (busy) return;
    busy = true; render(); KB.showResult($('gpuResult'), '', '');
    let res = null;
    try {
      res = await action();
    } finally {
      busy = false;
      await load();
    }
    if (res) show(res);   // after the re-read, so the layout it scrolls in is final
  }

  function forgetPreview() {
    previewed = false;
    $('gpuTuningOff').checked = false;
  }

  function changeCurve(flow) {
    return act(async () => {
      const res = await flow({ run, confirm });
      if (res) forgetPreview();
      return res;
    });
  }

  function renderPreview(p) {
    const slot = p.alreadyTarget ? 'target' : p.needsOverwrite ? 'overwrite' : 'stock';
    kvTable($('gpuSummary'), [
      [t('gpu.preview.target'), t('gpu.preview.targetValue', { mhz: p.targetMHz, mv: p.targetMv })],
      [t('gpu.preview.offset'), `${Math.round(p.offsetAtTargetMHz)} MHz`],
      [t('gpu.preview.slot'), t(`gpu.preview.slot.${slot}`)]
    ]);
    kvTable($('gpuPoints'), p.points.map((x) => [`${Math.round(x.mv)} mV`,
      t('gpu.preview.point', { current: Math.round(x.currentOffsetMHz), next: Math.round(x.newOffsetMHz), result: Math.round(x.newMHz) })]));
  }

  function preview() {
    return act(async () => {
      const res = await run('gpu-preview', {});
      previewed = res.ok;
      if (res.ok) renderPreview(res.data);
      return res;
    });
  }

  const install = () => act(() => L.installAfterburner({ confirm, install: (ref) => window.kb.apps.install(ref), reload: load }));

  KB.registerView('gpu', { onShow() { forgetPreview(); render(); KB.showResult($('gpuResult'), '', ''); load(); } });
  document.addEventListener('DOMContentLoaded', () => {
    $('openGpu').addEventListener('click', () => KB.showView('gpu'));
    $('backFromGpu').addEventListener('click', () => KB.showView('optimizations'));
    $('gpuRefresh').addEventListener('click', load);
    $('gpuTuningOff').addEventListener('change', render);
    $('gpuInstall').addEventListener('click', install);
    $('gpuPreview').addEventListener('click', preview);
    $('gpuApply').addEventListener('click', () => { if ($('gpuTuningOff').checked) changeCurve(L.applyCurve); });
    $('gpuRollback').addEventListener('click', () => changeCurve(L.rollback));
    $('gpuStartup').addEventListener('change', () => { const enable = $('gpuStartup').checked; act(() => L.setStartup(enable, { run, confirm })); });
  });
})();
