'use strict';
// Shared runtime for every screen: tiny DOM helpers, translations, theme, settings cache, navigation.
// Other files attach to window.KB; there is no bundler, scripts are loaded in order by index.html.
(function () {
  const KB = (window.KB = {
    state: { info: null, view: 'health', health: null },
    settings: null,
    dict: {}, fallback: {}, lang: 'en',
    views: {},            // name -> { onShow() }
    hooks: { settingsChanged: [] }
  });

  KB.$ = (id) => document.getElementById(id);
  KB.setText = (el, text) => { el.textContent = text; };

  // ---- translations ---------------------------------------------------------------------------------------------
  KB.t = (key, vars) => {
    const raw = KB.dict[key] ?? KB.fallback[key] ?? key;
    return String(raw).replace(/\{(\w+)\}/g, (m, name) => (vars && name in vars ? String(vars[name]) : m));
  };
  // Message of a step result: the translated code when the script sent one, otherwise its English text.
  KB.message = (res) => (res && res.code && (KB.dict[res.code] || KB.fallback[res.code]) ? KB.t(res.code, res.args || {}) : ((res && res.message) || ''));

  KB.applyI18n = (root = document) => {
    root.querySelectorAll('[data-i18n]').forEach((el) => { el.textContent = KB.t(el.dataset.i18n); });
    root.querySelectorAll('[data-i18n-title]').forEach((el) => { el.title = KB.t(el.dataset.i18nTitle); });
    root.querySelectorAll('[data-i18n-placeholder]').forEach((el) => { el.placeholder = KB.t(el.dataset.i18nPlaceholder); });
    document.documentElement.lang = KB.lang;
  };

  KB.loadI18n = async () => {
    const p = await window.kb.i18n();
    KB.dict = p.dict; KB.fallback = p.fallback; KB.lang = p.lang;
    KB.applyI18n();
  };

  // ---- theme ----------------------------------------------------------------------------------------------------
  const dark = window.matchMedia('(prefers-color-scheme: dark)');
  KB.resolvedTheme = () => (KB.settings && KB.settings.theme !== 'system' ? KB.settings.theme : (dark.matches ? 'dark' : 'light'));
  KB.applyTheme = () => {
    const theme = KB.resolvedTheme();
    document.documentElement.dataset.theme = theme;
    const icon = KB.$('themeIcon'); if (icon) icon.textContent = theme === 'dark' ? '☾' : '☀';
  };
  dark.addEventListener('change', () => KB.applyTheme());

  // ---- results (the colored message boxes) ----------------------------------------------------------------------
  KB.showResult = (el, kind, text) => {
    if (!text) { el.hidden = true; return; }
    el.hidden = false; el.className = 'result ' + kind; el.textContent = text;
  };

  // ---- last result, shimmer, placeholders -----------------------------------------------------------------------
  // A page shows its last result at once and refreshes it in the background. The copy lives in localStorage (a per-viewer convenience: every
  // access is wrapped, and the page works without it). A stale value is only ever DISPLAYED: whatever acts on it stays disabled until the
  // fresh result arrives.
  const LAST = 'kb.last.v1.';
  KB.lastGet = (key) => { try { const c = JSON.parse(localStorage.getItem(LAST + key) || 'null'); return c && c.v !== undefined ? c : null; } catch { return null; } };
  KB.lastSet = (key, value) => { try { localStorage.setItem(LAST + key, JSON.stringify({ at: Date.now(), v: value })); } catch { /* storage unavailable */ } };
  KB.lastDrop = (key) => { try { localStorage.removeItem(LAST + key); } catch { /* storage unavailable */ } };
  // The shimmer sweep over a container that shows a last result while the fresh one loads.
  KB.refreshing = (el, on) => {
    if (!el) return;
    el.classList.toggle('refreshing', !!on);
    if (on) el.setAttribute('aria-busy', 'true'); else el.removeAttribute('aria-busy');
  };
  // Grey placeholder rows for a first load with nothing cached.
  KB.skeleton = (host, rows) => {
    host.textContent = '';
    for (let i = 0; i < (rows || 3); i++) { const d = document.createElement('div'); d.className = 'skel'; host.appendChild(d); }
  };
  // One `detect` request shared by the Dashboard hardware cards and System analysis (it is the slowest step); the last answer is kept.
  let hardwareReq = null;
  KB.getHardware = () => {
    if (!hardwareReq) {
      hardwareReq = window.kb.runStep('detect', {}).then(
        (res) => { if (res && res.data) KB.lastSet('detect', res.data); else hardwareReq = null; return res; },
        (e) => { hardwareReq = null; throw e; }
      );
    }
    return hardwareReq;
  };
  KB.getHardware.reset = () => { hardwareReq = null; };

  // ---- navigation -----------------------------------------------------------------------------------------------
  // Side menu: seven groups, each with its pages as tabs. The first page of a group is where its menu button goes.
  const GROUPS = {
    home: ['health', 'analysis'], tune: ['optimizations', 'wizard', 'gpu', 'tweaks', 'cs2', 'fpscap'], monitor: ['sensors', 'memory', 'insights'],
    maintain: ['cleanup', 'apps'], backup: ['setup', 'restore'], settings: ['settings'], help: ['help']
  };
  const TAB_OF = { rammap: 'memory', finish: 'wizard' };   // pages without a tab of their own light up this one
  // Which feature switch (info.features) a page without one of its own follows.
  const NAV_OF = { tweaks: 'optimizations', wizard: 'optimizations', finish: 'optimizations', cs2: 'optimizations', rammap: 'optimizations', gpu: 'optimizations', setup: 'optimizations', fpscap: 'optimizations' };
  const WINDOWS_ONLY = ['optimizations', 'tweaks', 'cleanup', 'restore', 'sensors', 'insights', 'wizard', 'finish', 'cs2', 'rammap', 'gpu', 'setup', 'memory', 'fpscap'];
  const ALL_VIEWS = ['health', 'analysis', 'optimizations', 'tweaks', 'tweaks', 'cleanup', 'wizard', 'finish', 'restore', 'sensors', 'insights', 'cs2', 'rammap', 'gpu', 'setup', 'memory', 'fpscap', 'apps', 'settings', 'help'];

  // The page a side-menu button opens: the first one of its group that works on this OS.
  KB.groupHome = (group) => GROUPS[group].find((v) => KB.featureOn(v)) || GROUPS[group][0];

  KB.registerView = (name, def) => { KB.views[name] = def || {}; };
  KB.featureOn = (view) => { const f = KB.state.info && KB.state.info.features; if (!f) return true; return f[NAV_OF[view] || view] !== false; };

  KB.showView = (name) => {
    const prev = KB.state.view;
    if (prev !== name && KB.views[prev] && KB.views[prev].onHide) KB.views[prev].onHide();   // lets a live screen stop its timer
    KB.state.view = name;
    const tab = TAB_OF[name] || name;
    const group = Object.keys(GROUPS).find((g) => GROUPS[g].includes(tab));
    document.querySelectorAll('.nav-btn').forEach((b) => b.classList.toggle('active', b.dataset.group === group));
    document.querySelectorAll('.tabs').forEach((bar) => { bar.hidden = bar.dataset.tabs !== group; });
    document.querySelectorAll('.tab').forEach((b) => {
      const on = b.dataset.view === tab;
      b.classList.toggle('active', on);
      if (on) b.setAttribute('aria-current', 'page'); else b.removeAttribute('aria-current');
    });
    const blocked = !KB.featureOn(name);
    ALL_VIEWS.forEach((v) => { const el = KB.$(v); if (el) el.hidden = blocked || v !== name; });
    KB.$('windowsOnly').hidden = !blocked;
    if (blocked) KB.setText(KB.$('windowsOnlyText'), KB.t('windowsOnly.text', { os: KB.state.info.osName }));
    KB.$('stepper').hidden = name !== 'wizard' || blocked;
    if (!blocked && KB.views[name] && KB.views[name].onShow) KB.views[name].onShow();
  };

  // ---- settings cache + live updates ----------------------------------------------------------------------------
  KB.setSettings = (s) => { KB.settings = s; KB.applyTheme(); };
  KB.saveSetting = async (patch) => {
    const r = await window.kb.settings.set(patch);
    KB.setSettings(r.settings);
    return r;
  };
  KB.onSettingsChanged = (cb) => KB.hooks.settingsChanged.push(cb);
  KB.windowsOnlyViews = WINDOWS_ONLY;
})();
