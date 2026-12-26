'use strict';
// Pure logic of the GPU undervolt screen: what each part shows for the gpu-state data, which buttons are enabled, and the consent flows
// around the gpu-* steps. Shared by the page (window.KBGpu) and the node tests. No DOM, no Electron.
(function (root, factory) {
  if (typeof module === 'object' && module.exports) module.exports = factory();
  else root.KBGpu = factory();
}(typeof self !== 'undefined' ? self : this, function () {
  const APP_ID = 'msi-afterburner';
  // refusal code of a step -> the flag that answers it and the confirmation that must be accepted first
  const CONSENTS = {
    'msg.gpu.closeNeeded': { flag: 'gpuCloseAfterburner', confirm: 'close' },
    'msg.gpu.overwriteNeeded': { flag: 'gpuOverwrite', confirm: 'overwrite' },
    'msg.gpu.changedSinceApply': { flag: 'gpuOverwrite', confirm: 'changed' }
  };

  const flagKey = (value) => (value === true ? 'gpu.value.yes' : value === false ? 'gpu.value.no' : 'gpu.value.missing');
  const namedKey = (prefix, value, known) => (known.includes(value) ? prefix + value : 'gpu.value.missing');

  function chips(s) {
    return [
      { key: 'installed', valueKey: flagKey(s.installed) },
      { key: 'profile', valueKey: namedKey('gpu.profile.', s.profile, ['missing', 'stock', 'target', 'other']) },
      { key: 'applied', valueKey: namedKey('gpu.applied.', s.applied, ['commandSent', 'changed']) },
      { key: 'backup', valueKey: flagKey(s.backup) },
      { key: 'startup', valueKey: flagKey(s.startup) }
    ];
  }

  // `state` is the gpu-state data or null; `ui` is what the page knows: previewed, tuningOff, busy.
  function pageModel(state, ui) {
    const s = state || {};
    const usable = s.installed === true && s.supported !== false && s.profile !== 'missing' && !ui.busy;
    return {
      chips: chips(s),
      showInstall: s.installed === false,
      unsupported: s.supported === false,
      guidanceKey: s.installed === true && s.profile === 'missing' ? 'msg.gpu.noProfile' : null,
      previewEnabled: usable,
      applyEnabled: usable && ui.previewed && ui.tuningOff,
      rollbackEnabled: !ui.busy,
      startupOn: s.startup === true,
      startupEnabled: typeof s.startup === 'boolean' && !ui.busy
    };
  }

  // Sentences added after the message of a step result.
  function extraLines(res) {
    const args = (res && res.args) || {};
    const before = args.before || (res && res.data && res.data.before);
    return [
      args.afterburnerClosed && { key: 'gpu.extra.leftClosed' },
      args.restartError && { key: 'gpu.extra.restartError', vars: { restartError: args.restartError } },
      before && { key: 'gpu.extra.before', vars: { before } }
    ].filter(Boolean);
  }

  // Runs a step; each refusal that a consent can answer is asked once, then the step is sent again with the flags gathered so far.
  async function runWithConsents(step, opts, { run, confirm }) {
    const sent = { ...opts };
    let leftClosed = false;
    for (;;) {
      const res = await run(step, { ...sent });
      leftClosed = leftClosed || !!(res.args && res.args.afterburnerClosed);
      const consent = !res.ok && CONSENTS[res.code];
      if (!consent || sent[consent.flag] || !(await confirm(consent.confirm))) {
        // a failed apply that reached the write has restarted Afterburner, unless it says it could not
        const restarted = res.args && res.args.before && !res.args.restartError;
        return !res.ok && leftClosed && !restarted ? { ...res, args: { ...res.args, afterburnerClosed: true } } : res;
      }
      sent[consent.flag] = true;
    }
  }

  // Each flow resolves with the step result, or null when the user declined before anything ran.
  async function applyCurve(deps) {
    if (!(await deps.confirm('apply')) || !(await deps.confirm('applyFinal'))) return null;
    return runWithConsents('gpu-apply', { allowRisky: true, gpuAutoTuningOff: true }, deps);
  }

  async function rollback(deps) {
    if (!(await deps.confirm('rollback'))) return null;
    return runWithConsents('gpu-rollback', {}, deps);
  }

  async function setStartup(enable, { run, confirm }) {
    if (!enable) return run('gpu-startup', { mode: 'off' });
    if (!(await confirm('startup')) || !(await confirm('startupFinal'))) return null;
    return run('gpu-startup', { mode: 'on', allowRisky: true });
  }

  async function installAfterburner({ confirm, install, reload }) {
    if (!(await confirm('install'))) return null;
    const res = await install({ appId: APP_ID });
    await reload();
    return res;
  }

  return { pageModel, extraLines, applyCurve, rollback, setStartup, installAfterburner };
}));
