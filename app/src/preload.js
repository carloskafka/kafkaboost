const { contextBridge, ipcRenderer } = require('electron');

// The only surface the renderer can use. Everything is a plain IPC call; no Node access in the page.
contextBridge.exposeInMainWorld('kb', {
  info: () => ipcRenderer.invoke('app:info'),
  runStep: (step, opts) => ipcRenderer.invoke('step:run', step, opts),
  session: {
    state: () => ipcRenderer.invoke('session:state'),
    start: () => ipcRenderer.invoke('session:start'),
    stop: () => ipcRenderer.invoke('session:stop'),
    onUpdate: (cb) => ipcRenderer.on('session:update', (_e, st) => cb(st))
  },
  memory: {
    state: () => ipcRenderer.invoke('memory:state'),
    start: () => ipcRenderer.invoke('memory:start'),
    stop: () => ipcRenderer.invoke('memory:stop'),
    onUpdate: (cb) => ipcRenderer.on('memory:update', (_e, st) => cb(st))
  },
  advice: () => ipcRenderer.invoke('advice:get'),
  onLog: (cb) => ipcRenderer.on('step:log', (_e, step, line) => cb(step, line)),
  onAutoNotice: (cb) => ipcRenderer.on('rammap:autonotice', (_e, payload) => cb(payload)),
  settings: {
    get: () => ipcRenderer.invoke('settings:get'),
    set: (patch) => ipcRenderer.invoke('settings:set', patch),
    reset: () => ipcRenderer.invoke('settings:reset'),
    onChange: (cb) => ipcRenderer.on('settings:changed', (_e, payload) => cb(payload))
  },
  i18n: () => ipcRenderer.invoke('i18n:get'),
  autostart: (mode) => ipcRenderer.invoke('app:autostart', mode),
  checkUpdate: () => ipcRenderer.invoke('app:checkUpdate'),
  whatsNew: () => ipcRenderer.invoke('app:whatsNew'),
  installUpdate: () => ipcRenderer.invoke('app:installUpdate'),
  restartUpdate: () => ipcRenderer.invoke('app:restartUpdate'),
  downloadUpdate: () => ipcRenderer.invoke('app:downloadUpdate'),
  cancelDownload: () => ipcRenderer.invoke('app:cancelDownload'),
  installDownloaded: () => ipcRenderer.invoke('app:installDownloaded'),
  showDownloaded: () => ipcRenderer.invoke('app:showDownloaded'),
  discardDownloaded: () => ipcRenderer.invoke('app:discardDownloaded'),
  onUpdate: (event, cb) => ipcRenderer.on('update:' + event, (_e, payload) => cb(payload)),
  openPath: (which) => ipcRenderer.invoke('app:openPath', which),
  openInstallDir: () => ipcRenderer.invoke('app:openInstallDir'),
  clearCache: () => ipcRenderer.invoke('app:clearCache'),
  pickZip: () => ipcRenderer.invoke('dialog:zip'),
  apps: {
    info: () => ipcRenderer.invoke('apps:info'),
    list: () => ipcRenderer.invoke('apps:list'),
    search: (q) => ipcRenderer.invoke('apps:search', q),
    install: (ref) => ipcRenderer.invoke('apps:install', ref),
    uninstall: (ref) => ipcRenderer.invoke('apps:uninstall', ref),
    exportList: () => ipcRenderer.invoke('apps:export'),
    importPick: () => ipcRenderer.invoke('apps:importPick'),
    importRun: (ids) => ipcRenderer.invoke('apps:importRun', ids),
    onProgress: (cb) => ipcRenderer.on('apps:progress', (_e, payload) => cb(payload)),
    bloatList: () => ipcRenderer.invoke('apps:bloatList'),
    bloatRemove: (id) => ipcRenderer.invoke('apps:bloatRemove', id)
  },
  setup: {
    exportFile: () => ipcRenderer.invoke('setup:export'),
    open: () => ipcRenderer.invoke('setup:open'),
    apply: (opts) => ipcRenderer.invoke('setup:apply', opts),
    last: () => ipcRenderer.invoke('setup:last'),
    reopen: () => ipcRenderer.invoke('setup:reopen'),
    undo: (opts) => ipcRenderer.invoke('setup:undo', opts)
  },
  sensors: {
    copy: (snapshot) => ipcRenderer.invoke('sensors:copy', snapshot),
    save: (snapshot) => ipcRenderer.invoke('sensors:save', snapshot)
  },
  fpscap: {
    state: () => ipcRenderer.invoke('fpscap:state'),
    enable: (opts) => ipcRenderer.invoke('fpscap:enable', opts),
    disable: () => ipcRenderer.invoke('fpscap:disable'),
    mark: (opts) => ipcRenderer.invoke('fpscap:mark', opts),
    revert: (opts) => ipcRenderer.invoke('fpscap:revert', opts),
    pick: () => ipcRenderer.invoke('fpscap:pick'),
    onUpdate: (cb) => ipcRenderer.on('fpscap:update', (_e, st) => cb(st))
  },
  cs2: {
    pickExe: () => ipcRenderer.invoke('dialog:cs2exe')
  },
  pickFolder: () => ipcRenderer.invoke('dialog:folder'),
  relaunchAdmin: () => ipcRenderer.invoke('app:relaunchAdmin'),
  openExternal: (url) => ipcRenderer.invoke('app:openExternal', url)
});
