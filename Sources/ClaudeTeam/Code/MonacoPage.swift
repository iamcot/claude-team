import Foundation

/// The code panel page, served as ctmonaco://app/index.html. Monaco (AMD build) loads from ctmonaco://app/vs/.
/// Talks to Swift through `webkit.messageHandlers.bridge.postMessage({op, args})`, which returns a promise
/// resolving to a JSON string (see `CodeBridge`).
enum MonacoPage {
    static let html = #"""
<!DOCTYPE html>
<html>
<head>
<meta charset="utf-8">
<style>
  :root { color-scheme: light dark; --bg:#fff; --side:#f6f6f6; --line:#e2e2e2; --muted:#777; --sel:rgba(0,120,255,.13); --warn:#b26b00; }
  @media (prefers-color-scheme: dark) { :root { --bg:#1e1e1e; --side:#252526; --line:#333; --muted:#999; --sel:rgba(0,120,255,.3); --warn:#e0a040; } }
  html, body { margin:0; height:100%; background:var(--bg); font:12px -apple-system, system-ui, sans-serif; overflow:hidden; }
  #app { display:flex; height:100%; }
  #side { width:220px; min-width:140px; background:var(--side); border-right:1px solid var(--line); overflow:auto; resize:horizontal; }
  #main { flex:1; display:flex; flex-direction:column; min-width:0; }
  #tabs { display:flex; overflow-x:auto; border-bottom:1px solid var(--line); min-height:30px; }
  .tab { display:flex; align-items:center; gap:6px; padding:0 10px; border-right:1px solid var(--line); cursor:default; white-space:nowrap; color:var(--muted); }
  .tab.active { background:var(--bg); color:inherit; box-shadow:inset 0 -2px 0 #0a84ff; }
  .tab .x { opacity:.6; } .tab .x:hover { opacity:1; }
  #bar { display:none; padding:5px 10px; border-bottom:1px solid var(--line); color:var(--warn); gap:8px; align-items:center; }
  #bar button { font-size:11px; }
  #editor, #diff { flex:1; min-height:0; }
  #empty { flex:1; display:flex; align-items:center; justify-content:center; color:var(--muted); text-align:center; padding:20px; }
  h4 { margin:10px 10px 4px; font-size:10px; text-transform:uppercase; color:var(--muted); letter-spacing:.04em; display:flex; justify-content:space-between; }
  h4 span { cursor:pointer; text-transform:none; }
  .row { padding:2px 8px; white-space:nowrap; overflow:hidden; text-overflow:ellipsis; cursor:default; border-radius:4px; margin:0 4px; }
  .row:hover { background:var(--sel); }
  .row .st { display:inline-block; width:14px; font-weight:600; font-family:ui-monospace,monospace; }
  .st-M { color:#c48a00 } .st-A, .st-\? { color:#2a9d3a } .st-D { color:#d03030 } .st-R { color:#3a7bd5 }
  #status { padding:3px 10px; border-top:1px solid var(--line); color:var(--muted); min-height:16px; }
  #tabrow { display:flex; align-items:stretch; border-bottom:1px solid var(--line); }
  #tabrow #tabs { flex:1; border-bottom:none; }
  #mdToggle { display:none; margin:3px 8px; font-size:11px; }
  #preview { flex:1; min-height:0; overflow:auto; padding:18px 32px 40px; font:14px/1.6 -apple-system, system-ui, sans-serif; }
  #preview > :first-child { margin-top:0; }
  #preview h1, #preview h2 { border-bottom:1px solid var(--line); padding-bottom:.3em; }
  #preview h1 { font-size:1.8em; } #preview h2 { font-size:1.4em; } #preview h3 { font-size:1.15em; }
  #preview code { font:12.5px ui-monospace, SFMono-Regular, Menlo, monospace; background:var(--side); padding:.15em .35em; border-radius:4px; }
  #preview pre { background:var(--side); padding:10px 12px; border-radius:6px; overflow:auto; }
  #preview pre code { background:none; padding:0; }
  #preview blockquote { margin:0; padding:0 1em; color:var(--muted); border-left:3px solid var(--line); }
  #preview table { border-collapse:collapse; margin:8px 0; }
  #preview th, #preview td { border:1px solid var(--line); padding:4px 10px; }
  #preview th { background:var(--side); }
  #preview img { max-width:100%; }
  #preview a { color:#0a84ff; }
  #preview hr { border:none; border-top:1px solid var(--line); }
  #preview .mermaid { margin:12px 0; text-align:center; overflow:auto; }
  #preview .mermaid svg { max-width:100%; height:auto; }
</style>
</head>
<body>
<div id="app">
  <div id="side">
    <div id="changesBox" style="display:none"><h4>Changes <span id="refreshChanges" title="Refresh">↻</span></h4><div id="changes"></div></div>
    <div id="treeBox"><h4>Files <span id="refreshTree" title="Refresh">↻</span></h4>
    <div id="tree"></div></div>
  </div>
  <div id="main">
    <div id="tabrow"><div id="tabs"></div><button id="mdToggle" title="Switch between the rendered view and the source"></button></div>
    <div id="bar"></div>
    <div id="editor" style="display:none"></div>
    <div id="preview" style="display:none"></div>
    <div id="diff" style="display:none"></div>
    <div id="empty">Open a file from the list on the left.<br>Changed files open as a diff; ⌘S saves.</div>
    <div id="status"></div>
  </div>
</div>
<!-- Before the AMD loader, so marked's UMD build sets window.marked instead of registering an AMD module. -->
<script src="vs/ext/marked.umd.js"></script>
<script src="vs/loader.js"></script>
<script>
const call = async (op, args = {}) => JSON.parse(await window.webkit.messageHandlers.bridge.postMessage({ op, args }));
const $ = (id) => document.getElementById(id);
const status = (t) => { $('status').textContent = t || ''; };
// ?tree=0: the project's own panel; the app sidebar already shows its files, so only Changes is listed here.
const showTree = new URLSearchParams(location.search).get('tree') !== '0';
// Without the tree (project panel), changes are listed in the app sidebar, so the page has no side column.
const updateSide = () => { $('side').style.display = showTree ? 'block' : 'none'; };
let monacoRef, editor, diffEditor, tabs = [], active = null, extMap = {}, lastChanges = [], diffBase = null;

const base = location.href.replace(/[^/]*$/, '');
window.MonacoEnvironment = { getWorkerUrl: () => base + 'vs/base/worker/workerMain.js' };
require.config({ paths: { vs: 'vs' } });
require(['vs/editor/editor.main'], function () {
  monacoRef = monaco;
  for (const l of monaco.languages.getLanguages()) {
    for (const e of (l.extensions || [])) extMap[e.toLowerCase()] = l.id;
    for (const f of (l.filenames || [])) extMap[f.toLowerCase()] = l.id;
  }
  const dark = window.matchMedia('(prefers-color-scheme: dark)');
  // Softer diff colours than Monaco's defaults (GitHub-like green/red tints).
  monaco.editor.defineTheme('ct-light', { base: 'vs', inherit: true, rules: [], colors: {
    'diffEditor.insertedLineBackground': '#2ea04312', 'diffEditor.insertedTextBackground': '#2ea04330',
    'diffEditor.removedLineBackground': '#f8514912', 'diffEditor.removedTextBackground': '#f8514930',
    'diffEditorGutter.insertedLineBackground': '#2ea04320', 'diffEditorGutter.removedLineBackground': '#f8514920' } });
  monaco.editor.defineTheme('ct-dark', { base: 'vs-dark', inherit: true, rules: [], colors: {
    'diffEditor.insertedLineBackground': '#2ea04318', 'diffEditor.insertedTextBackground': '#2ea04340',
    'diffEditor.removedLineBackground': '#f8514918', 'diffEditor.removedTextBackground': '#f8514940',
    'diffEditorGutter.insertedLineBackground': '#2ea04328', 'diffEditorGutter.removedLineBackground': '#f8514928' } });
  const theme = () => monaco.editor.setTheme(dark.matches ? 'ct-dark' : 'ct-light');
  dark.addEventListener('change', theme); theme();
  const opts = { automaticLayout: true, minimap: { enabled: false }, fontSize: 12, scrollBeyondLastLine: false };
  editor = monaco.editor.create($('editor'), opts);
  diffEditor = null;
  const saveCmd = monaco.KeyMod.CtrlCmd | monaco.KeyCode.KeyS;
  editor.addCommand(saveCmd, () => save());
  window.__saveCmd = saveCmd;
  if (showTree) loadTree($('tree'), ''); else $('treeBox').style.display = 'none';
  updateSide();
  loadChanges();
  $('refreshTree').onclick = () => { $('tree').innerHTML = ''; loadTree($('tree'), ''); };
  $('refreshChanges').onclick = loadChanges;
  $('mdToggle').onclick = () => { if (active) setPreview(active, !active.preview); };
  editor.addCommand(monaco.KeyMod.CtrlCmd | monaco.KeyMod.Shift | monaco.KeyCode.KeyV, () => {
    if (active && isMarkdown(active.path) && !active.diff) setPreview(active, true);
  });
  document.addEventListener('keydown', (ev) => {
    if (ev.metaKey && ev.shiftKey && ev.key.toLowerCase() === 'v' && active && active.preview) {
      ev.preventDefault(); setPreview(active, false);
    }
  });
  $('preview').addEventListener('click', (ev) => {
    const a = ev.target.closest('a');
    if (!a) return;
    const href = a.getAttribute('href') || '';
    if (/^(https?:|mailto:)/i.test(href)) return;  // the app opens these in the browser
    ev.preventDefault();
    if (href.startsWith('#')) {
      const el = document.getElementById(decodeURIComponent(href.slice(1)));
      if (el) el.scrollIntoView();
      return;
    }
    const target = active && resolveLink(active.path, href.split('#')[0]);
    if (target) openFile(target);
  });
  setInterval(watch, 2000);
  if (window.__pendingOpen) { const [p, d, l] = window.__pendingOpen; window.__pendingOpen = null; window.openPath(p, d, l); }
});

// ⌘W from the app: close the active editor tab. Returns false when there is none (the app closes the Code tab).
window.closeActiveTab = () => { if (!active) return false; closeTab(active); return true; };

// Called by the app when a file is clicked in the sidebar explorer.
window.openPath = (p, diff = false, line = null) => {
  if (monacoRef) { diff ? loadChanges().then(() => openFile(p, true)) : openFile(p).then(() => revealLine(line)); }
  else window.__pendingOpen = [p, diff, line];
};

// Incident tab: open a file at the line a thread pointed to (source view, not the Markdown preview).
function revealLine(line) {
  if (!line || !active || active.diff) return;
  if (active.preview) { active.preview = false; activate(active); }
  editor.revealLineInCenter(line);
  editor.setSelection({ startLineNumber: line, startColumn: 1, endLineNumber: line, endColumn: 1 });
  editor.focus();
}

// Markdown files open rendered (read view); the toolbar button or ⌘⇧V switches to the source to edit.
const isMarkdown = (p) => /\.(md|markdown|mdown|mkd)$/i.test(p);
const escapeHTML = (s) => s.replace(/[&<>"]/g, c => ({ '&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;' }[c]));

// The page can call the bridge (save files), so rendered HTML from a file must not run anything.
function sanitize(html) {
  const doc = new DOMParser().parseFromString(html, 'text/html');
  doc.querySelectorAll('script,iframe,frame,object,embed,style,link,meta,base,form,input,button,textarea,select')
    .forEach(e => e.remove());
  for (const e of doc.body.querySelectorAll('*')) {
    for (const a of [...e.attributes]) {
      const n = a.name.toLowerCase(), v = a.value.trim().toLowerCase();
      const badURL = (n === 'href' || n === 'src' || n === 'xlink:href' || n === 'action' || n === 'formaction')
        && /^(javascript|vbscript|data):/.test(v) && !(n === 'src' && v.startsWith('data:image/'));
      if (n.startsWith('on') || n === 'style' || n === 'srcdoc' || badURL) e.removeAttribute(a.name);
    }
  }
  return doc.body.innerHTML;
}

function renderPreview(tab) {
  const src = tab.model.getValue();
  const html = window.marked ? window.marked.parse(src, { gfm: true }) : '<pre>' + escapeHTML(src) + '</pre>';
  $('preview').innerHTML = sanitize(html);
  renderMermaid();
}

// ```mermaid blocks become diagrams. mermaid.min.js (5.7 MB) is only loaded the first time a file has one.
let mermaidLoad = null;
function loadMermaid() {
  if (!mermaidLoad) mermaidLoad = new Promise((resolve, reject) => {
    const s = document.createElement('script');
    s.src = 'vs/ext/mermaid.min.js';
    s.onload = () => {
      const dark = matchMedia('(prefers-color-scheme: dark)').matches;
      window.mermaid.initialize({ startOnLoad: false, securityLevel: 'strict', theme: dark ? 'dark' : 'default' });
      resolve(window.mermaid);
    };
    s.onerror = () => { mermaidLoad = null; reject(new Error('mermaid.min.js missing')); };
    document.head.appendChild(s);
  });
  return mermaidLoad;
}
function renderMermaid() {
  const nodes = [];
  for (const code of $('preview').querySelectorAll('pre > code.language-mermaid')) {
    const div = document.createElement('div');
    div.className = 'mermaid';
    div.textContent = code.textContent;
    code.parentElement.replaceWith(div);
    nodes.push(div);
  }
  if (!nodes.length) return;
  loadMermaid().then(m => m.run({ nodes, suppressErrors: true })).catch(() => {
    for (const d of nodes) {
      const pre = document.createElement('pre');
      pre.textContent = d.textContent;
      d.replaceWith(pre);
    }
  });
}

// Path of a relative link from the file at `from` ("docs/a.md" + "../b.md" → "b.md"); "/x" is from the root.
function resolveLink(from, href) {
  const parts = href.startsWith('/') ? [] : from.split('/').slice(0, -1);
  for (const seg of href.replace(/^\//, '').split('/')) {
    if (seg === '' || seg === '.') continue;
    if (seg === '..') { if (!parts.length) return null; parts.pop(); } else parts.push(decodeURIComponent(seg));
  }
  return parts.join('/');
}

function updateMdToggle() {
  const b = $('mdToggle');
  const show = active && !active.diff && isMarkdown(active.path);
  b.style.display = show ? 'block' : 'none';
  if (show) b.textContent = active.preview ? 'Edit Source' : 'Preview';
}

function setPreview(tab, on) {
  tab.preview = on;
  if (tab === active) activate(tab);
}

// New files (A, untracked ?) open as plain files: a diff against nothing is just one big green block.
const isModified = (s) => s === 'M' || s === 'R';

function language(path) {
  const name = path.split('/').pop().toLowerCase();
  if (extMap[name]) return extMap[name];
  const dot = name.lastIndexOf('.');
  return dot >= 0 ? (extMap[name.slice(dot)] || 'plaintext') : 'plaintext';
}

async function loadTree(el, path, depth = 0) {
  try {
    const entries = await call('list', { path });
    for (const e of entries) {
      const row = document.createElement('div');
      row.className = 'row';
      row.style.paddingLeft = (8 + depth * 12) + 'px';
      row.textContent = (e.dir ? '▸ ' : '') + e.name;
      row.title = e.path;
      el.appendChild(row);
      if (e.dir) {
        const kids = document.createElement('div');
        kids.style.display = 'none';
        el.appendChild(kids);
        let loaded = false;
        row.onclick = async () => {
          const open = kids.style.display === 'none';
          kids.style.display = open ? 'block' : 'none';
          row.textContent = (open ? '▾ ' : '▸ ') + e.name;
          if (open && !loaded) { loaded = true; await loadTree(kids, e.path, depth + 1); }
        };
      } else {
        row.onclick = () => openFile(e.path, lastChanges.some(c => c.path === e.path && isModified(c.status)));
      }
    }
  } catch (err) { status(String(err.message || err)); }
}

async function loadChanges() {
  try {
    const r = await call('changes');
    if (!r.git) { $('changesBox').style.display = 'none'; lastChanges = []; updateSide(); return; }
    diffBase = r.base;
    lastChanges = r.files;
    updateSide();
    $('changesBox').style.display = 'block';
    const el = $('changes');
    el.innerHTML = '';
    if (!r.files.length) { el.innerHTML = '<div class="row" style="color:var(--muted)">No changes</div>'; }
    for (const c of r.files) {
      const row = document.createElement('div');
      row.className = 'row';
      row.innerHTML = '<span class="st st-' + (c.status === '?' ? 'A' : c.status) + '">' + c.status + '</span>';
      row.appendChild(document.createTextNode(c.path));
      row.title = c.path;
      row.onclick = () => openFile(c.path, isModified(c.status), c.status === 'D');
      el.appendChild(row);
    }
  } catch (err) { status(String(err.message || err)); }
}

async function openFile(path, asDiff = false, deleted = false) {
  const key = (asDiff ? 'diff:' : 'file:') + path;
  let tab = tabs.find(t => t.key === key);
  if (!tab) {
    try {
      tab = { key, path, diff: asDiff, dirty: false, stale: false, preview: !asDiff && !deleted && isMarkdown(path) };
      const lang = language(path);
      if (asDiff || deleted) {
        const r = await call('diff', { path, base: diffBase });
        tab.hash = r.hash;
        tab.original = monacoRef.editor.createModel(r.original, lang);
        tab.model = monacoRef.editor.createModel(r.content, lang);
        tab.diff = true;
      } else {
        const r = await call('open', { path });
        tab.hash = r.hash;
        tab.model = monacoRef.editor.createModel(r.content, lang);
      }
      tab.saved = tab.model.getAlternativeVersionId();
      tab.model.onDidChangeContent(() => {
        tab.dirty = tab.model.getAlternativeVersionId() !== tab.saved; renderTabs();
        if (tab === active && tab.preview) renderPreview(tab);
      });
      tabs.push(tab);
    } catch (err) { status(String(err.message || err)); return; }
  }
  activate(tab);
}

function activate(tab) {
  active = tab;
  $('empty').style.display = 'none';
  const preview = !tab.diff && tab.preview;
  $('editor').style.display = tab.diff || preview ? 'none' : 'block';
  $('diff').style.display = tab.diff ? 'block' : 'none';
  $('preview').style.display = preview ? 'block' : 'none';
  updateMdToggle();
  if (preview) {
    editor.setModel(tab.model);
    renderPreview(tab);
  } else if (tab.diff) {
    if (!diffEditor) {
      diffEditor = monacoRef.editor.createDiffEditor($('diff'), { automaticLayout: true, minimap: { enabled: false }, fontSize: 12, originalEditable: false, renderSideBySide: true,
        renderMarginRevertIcon: false, renderGutterMenu: false });
      diffEditor.getModifiedEditor().addCommand(window.__saveCmd, () => save());
    }
    diffEditor.setModel({ original: tab.original, modified: tab.model });
    diffEditor.getModifiedEditor().focus();
  } else {
    editor.setModel(tab.model);
    editor.focus();
  }
  renderTabs();
  renderBar();
  status(tab.path + (tab.diff ? '  ·  diff against ' + (diffBase || 'HEAD').slice(0, 8) : ''));
}

function renderTabs() {
  const el = $('tabs');
  el.innerHTML = '';
  for (const t of tabs) {
    const d = document.createElement('div');
    d.className = 'tab' + (t === active ? ' active' : '');
    const name = t.path.split('/').pop();
    d.title = t.path;
    d.appendChild(document.createTextNode((t.diff ? 'Δ ' : '') + name + (t.dirty ? ' ●' : '')));
    const x = document.createElement('span');
    x.className = 'x'; x.textContent = '×';
    x.onclick = (ev) => { ev.stopPropagation(); closeTab(t); };
    d.appendChild(x);
    d.onclick = () => activate(t);
    el.appendChild(d);
  }
}

function closeTab(t) {
  if (t.dirty && !confirm('Discard unsaved changes to ' + t.path + '?')) return;
  tabs = tabs.filter(x => x !== t);
  if (active === t) {
    if (tabs.length) activate(tabs[tabs.length - 1]);
    else { active = null; editor.setModel(null); if (diffEditor) diffEditor.setModel(null);
           $('editor').style.display = 'none'; $('diff').style.display = 'none'; $('preview').style.display = 'none';
           $('empty').style.display = 'flex'; updateMdToggle(); renderTabs(); renderBar(); status(''); }
  }
  setTimeout(() => { t.model.dispose(); if (t.original) t.original.dispose(); }, 0);
}

function renderBar() {
  const bar = $('bar');
  if (!active || !active.stale) { bar.style.display = 'none'; return; }
  bar.style.display = 'flex';
  bar.innerHTML = '';
  bar.appendChild(document.createTextNode('This file changed on disk (a thread may have edited it) while you have unsaved changes.'));
  const reload = document.createElement('button'); reload.textContent = 'Reload from disk'; reload.onclick = () => reloadTab(active);
  const keep = document.createElement('button'); keep.textContent = 'Keep mine'; keep.onclick = () => { active.stale = false; renderBar(); };
  bar.appendChild(reload); bar.appendChild(keep);
}

async function reloadTab(t) {
  try {
    const r = t.diff ? await call('diff', { path: t.path, base: diffBase }) : await call('open', { path: t.path });
    t.hash = r.hash;
    t.model.setValue(r.content);
    if (t.original) t.original.setValue(r.original);
    t.saved = t.model.getAlternativeVersionId();
    t.dirty = false; t.stale = false;
    renderTabs(); renderBar();
  } catch (err) { status(String(err.message || err)); }
}

async function save(force = false) {
  const t = active;
  if (!t) return;
  try {
    const r = await call('save', { path: t.path, content: t.model.getValue(), baseHash: t.hash || null, force });
    if (r.saved) {
      t.hash = r.hash; t.saved = t.model.getAlternativeVersionId(); t.dirty = false; t.stale = false;
      renderTabs(); renderBar(); status('Saved ' + t.path);
      if (t.diff) loadChanges();
    } else if (r.conflict) {
      if (confirm(t.path + ' changed on disk since you opened it. Overwrite it with your version?\n\nCancel keeps the file on disk; use “Reload from disk” to see it.')) save(true);
      else { t.stale = true; renderBar(); }
    }
  } catch (err) { status('Could not save: ' + (err.message || err)); }
}

async function watch() {
  if (!tabs.length) return;
  try {
    const paths = [...new Set(tabs.map(t => t.path))];
    const hashes = await call('hashes', { paths });
    let changed = false;
    for (const t of tabs) {
      const h = hashes[t.path];
      if (h === undefined || h === t.hash) continue;
      if (h === null) { t.hash = null; t.stale = t.dirty; renderBar(); status(t.path + ' was deleted on disk.'); changed = true; continue; }
      changed = true;
      if (!t.dirty) { await reloadTab(t); status(t.path + ' was changed on disk, reloaded.'); }
      else if (!t.stale) { t.stale = true; renderBar(); }
    }
    if (changed) loadChanges();
  } catch (err) { /* panel closing */ }
}
</script>
</body>
</html>
"""#
}
