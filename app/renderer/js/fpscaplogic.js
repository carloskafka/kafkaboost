'use strict';
// Pure logic of the Frame caps page: what the page shows for the fpscap state and the consent flows around its writes. Shared by the
// page (window.KBFpsCap) and the node tests. No DOM, no Electron.
(function (root, factory) {
  if (typeof module === 'object' && module.exports) module.exports = factory();
  else root.KBFpsCap = factory();
}(typeof self !== 'undefined' ? self : this, function () {
  const APP_ID = 'rtss';
  const CLASSES = ['offline', 'online', 'anticheat', 'unsure'];
  const CAPPED = ['offline', 'online'];
  // refusal code -> the flag that answers it and the confirmation that must be accepted first
  const CONSENTS = {
    'msg.fpscap.closeNeeded': { flag: 'closeRtss', confirm: 'close' },
    'msg.fpscap.changedSinceApply': { flag: 'overwrite', confirm: 'changed' }
  };

  const statusKey = (on, watch) => (!on ? 'off' : watch.status === 'failed' ? 'failed' : 'on');

  // `state` is the answer of fpscap.state() or null while it is read
  function pageModel(state, busy) {
    const s = state || {};
    const data = s.data || {};
    const usable = data.installed === true && !busy;
    return {
      statusKey: statusKey(s.on, s.watch || {}),
      games: data.games || [],
      showInstall: data.installed === false,
      needsAdmin: data.admin === false,
      canEnable: usable && !s.on,
      canDisable: !!s.on && !busy,
      canUndo: !busy,
      canMark: usable && data.enabled === true
    };
  }

  // an anti-cheat game can only be kept without RivaTuner; "none found" proves nothing, so the user still chooses
  const classesFor = (antiCheat) => (antiCheat === true ? CLASSES.filter((c) => !CAPPED.includes(c)) : CLASSES);

  const previewText = (files, notSet) => (files || [])
    .map((f) => [f.file, ...f.values.map((v) => `  ${v.section}/${v.key}: ${v.old ?? notSet} -> ${v.new}`)].join('\n'))
    .join('\n\n');

  // each refusal that a consent can answer is asked once, then the write is sent again with the flags gathered so far
  async function withConsents(write, confirm) {
    const sent = {};
    for (;;) {
      const res = await write({ ...sent });
      const consent = !res.ok && CONSENTS[res.code];
      if (!consent || sent[consent.flag] || !(await confirm(consent.confirm))) return res;
      sent[consent.flag] = true;
    }
  }

  // Each flow resolves with the result of the last step, or null when the user declined before anything was written.
  async function previewed(name, previewOpts, write, { preview, confirm }) {
    const shown = await preview(previewOpts);
    if (!shown.ok) return shown;
    if (!(await confirm(name, shown.data.files))) return null;
    return withConsents(write, confirm);
  }

  const enable = (deps) => previewed('enable', {}, (flags) => deps.api.enable(flags), deps);
  const mark = ({ id, exe, class: cls }, deps) =>
    previewed('mark', { fpsExe: exe, fpsClass: cls }, (flags) => deps.api.mark({ id, class: cls, ...flags }), deps);

  async function revert({ api, confirm }) {
    if (!(await confirm('revert'))) return null;
    return withConsents((flags) => api.revert(flags), confirm);
  }

  async function installRtss({ confirm, install }) {
    if (!(await confirm('install'))) return null;
    return install({ appId: APP_ID });
  }

  return { pageModel, classesFor, previewText, enable, mark, revert, installRtss };
}));
