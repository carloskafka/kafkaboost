'use strict';
// Frame caps page. RivaTuner part: the work is done in the main process (kb.fpscap); what is shown and which consents are asked comes
// from js/fpscaplogic.js, and everything is written with textContent. NVIDIA part: the steps to set Max Frame Rate by hand; the number
// only fills in the step text.
(function () {
  const { $, t } = KB;
  const L = window.KBFpsCap;
  const SUGGESTED_CAP = 146;
  const TONES = { offline: 'level', online: 'level', anticheat: 'status fail', unsure: 'status warn' };

  let state = null;     // answer of fpscap.state()
  let found = [];       // games of the last scan
  let chosen = null;    // the game whose type is being asked: { id, exe, name, antiCheat }
  let busy = false;

  const el = (tag, text, className) => {
    const e = document.createElement(tag);
    if (text) e.textContent = text;
    if (className) e.className = className;
    return e;
  };
  const button = (text, onClick, className = 'btn small ghost') => {
    const b = el('button', text, className);
    b.type = 'button'; b.disabled = busy;
    b.addEventListener('click', onClick);
    return b;
  };
  const row = (...cells) => {
    const tr = el('tr');
    cells.forEach((cell) => { const td = el('td'); td.append(cell); tr.append(td); });
    return tr;
  };

  const api = () => window.kb.fpscap;
  const confirm = (name, files) => KB.confirm({
    title: t(`fpscap.confirm.${name}.title`),
    paragraphs: [t(`fpscap.confirm.${name}.body`), name === 'close' && state.on ? t('fpscap.confirm.close.reopens') : ''].filter(Boolean),
    blocks: files ? [{ kind: 'mono', text: L.previewText(files, t('fpscap.notSet')) }] : [],
    ok: t(`fpscap.confirm.${name}.ok`), wide: !!files
  });
  const deps = () => ({
    api: api(), confirm,
    preview: (opts) => window.kb.runStep('fpscap-preview', opts),
    install: (ref) => window.kb.apps.install(ref)
  });

  function notices(watch) {
    const problem = watch.status === 'failed' ? watch : watch.problem;
    return [
      watch.competitive && t('fpscap.watch.competitive', { exe: watch.competitive }),
      watch.differs && t('fpscap.watch.differs', { files: watch.differs }),
      watch.antiCheat && t(`fpscap.watch.removed.${watch.antiCheat.reason}`, { exe: watch.antiCheat.exe }),
      problem && problem.code && KB.t(problem.code, problem.args || {})
    ].filter(Boolean);
  }

  function renderGames(games, canMark) {
    $('fpsNoGames').hidden = games.length > 0;
    $('fpsGames').replaceChildren(...games.map((g) => {
      const change = button(t('fpscap.games.change'), () => ask(g));
      change.disabled = !canMark;
      return row(g.name, el('span', t(`fpscap.type.${g.class}`), `chip ${TONES[g.class]}`), t(`fpscap.cap.${g.class}`), change);
    }));
  }

  function renderFound(canMark) {
    $('fpsFound').replaceChildren(...found.map((game) => {
      const picker = el('select', '', 'field');
      game.exes.forEach((exe) => picker.append(new Option(exe.exe, exe.id)));
      const choose = button(t('fpscap.found.choose'), () => {
        const exe = game.exes.find((x) => x.id === picker.value);
        ask({ ...exe, name: game.name, antiCheat: game.antiCheat });
      });
      choose.disabled = !canMark;
      const flag = game.antiCheat === false ? '' : el('span', t(game.antiCheat ? 'fpscap.found.antiCheat' : 'fpscap.found.unchecked'), 'chip status warn');
      const program = game.exes.length > 1 ? picker : (game.exes[0] ? game.exes[0].exe : t('fpscap.found.noProgram'));
      return row(game.name, program, flag, game.exes.length ? choose : '');
    }));
  }

  // one question at a time: the game the user picked, otherwise the first new one the watch reported
  function renderAsk(unknown, canMark) {
    const game = chosen || unknown[0];
    $('fpsAsk').hidden = !game || !canMark;
    if ($('fpsAsk').hidden) return;
    $('fpsAskName').textContent = t('fpscap.ask.name', { name: game.name || game.exe });
    const answers = L.classesFor(game.antiCheat).map((cls) => button(t(`fpscap.ask.${cls}`), () => mark(game, cls), 'btn small'));
    if (chosen) answers.push(button(t('common.cancel'), () => { chosen = null; render(); }));
    $('fpsAskAnswers').replaceChildren(...answers);
  }

  function render() {
    const m = L.pageModel(state, busy);
    const watch = (state && state.watch) || {};
    $('fpsStatus').textContent = state ? t(`fpscap.status.${m.statusKey}`) : '';
    $('fpsNotice').replaceChildren(...notices(watch).map((text) => el('p', text)));
    $('fpsNotice').hidden = !$('fpsNotice').childElementCount;
    $('fpsAdmin').hidden = !m.needsAdmin;
    $('fpsInstall').hidden = !m.showInstall;
    $('fpsInstall').disabled = busy;
    $('fpsEnable').disabled = !m.canEnable;
    $('fpsDisable').disabled = !m.canDisable;
    $('fpsRevert').disabled = !m.canUndo;
    $('fpsScan').disabled = $('fpsPick').disabled = !m.canMark;
    renderGames(m.games, m.canMark);
    renderFound(m.canMark);
    renderAsk(watch.unknown || [], m.canMark);
  }

  function show(res) {
    KB.showResult($('fpsResult'), res.ok ? 'ok' : 'fail', KB.message(res) || t('common.failed'));
    $('fpsResult').scrollIntoView({ block: 'center' });
  }

  async function load() {
    state = await api().state();
    if (!state.ok) show(state);
    render();
  }

  // One action at a time. The state is read again even after a refusal: a refused mark can still remove a cap.
  async function act(action) {
    if (busy) return;
    busy = true; render(); KB.showResult($('fpsResult'), '', '');
    let res = null;
    try {
      res = await action();
    } finally {
      busy = false;
      await load();
    }
    if (res) show(res);
  }

  function ask(game) { chosen = game; render(); $('fpsAsk').scrollIntoView({ block: 'center' }); }

  const mark = (game, cls) => act(async () => {
    const res = await L.mark({ id: game.id, exe: game.exe, class: cls }, deps());
    if (res && res.ok) chosen = null;
    return res;
  });

  const scan = () => act(async () => {
    const res = await window.kb.runStep('fpscap-scan', {});
    found = res.ok ? res.data.games : [];
    return res;
  });

  const pick = () => act(async () => {
    const res = await api().pick();
    if (res.canceled) return null;
    if (!res.ok) return res;
    chosen = res;
    return null;
  });

  function onWatch(watch) {
    if (!state) return;
    const removed = watch.antiCheat && watch.antiCheat.exe !== (state.watch.antiCheat || {}).exe;
    state = { ...state, watch };
    if (removed && !busy) load(); else render();
  }

  const capFrom = (text) => (/^[1-9]\d*$/.test(text) ? text : SUGGESTED_CAP);
  const renderNvidia = () => KB.setText($('fpsNvStepCap'), t('fpscap.nvidia.step3', { fps: capFrom($('fpsNvCap').value) }));

  KB.registerView('fpscap', {
    onShow() { renderNvidia(); render(); KB.showResult($('fpsResult'), '', ''); load(); }
  });
  document.addEventListener('DOMContentLoaded', () => {
    $('fpsNvCap').addEventListener('input', renderNvidia);
    KB.onSettingsChanged(() => { renderNvidia(); render(); });
    $('fpsInstall').addEventListener('click', () => act(() => L.installRtss(deps())));
    $('fpsEnable').addEventListener('click', () => act(() => L.enable(deps())));
    $('fpsDisable').addEventListener('click', () => act(() => api().disable()));
    $('fpsRevert').addEventListener('click', () => act(() => L.revert(deps())));
    $('fpsScan').addEventListener('click', scan);
    $('fpsPick').addEventListener('click', pick);
    api().onUpdate(onWatch);
  });
})();
