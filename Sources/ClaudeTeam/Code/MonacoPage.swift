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
  /* Dracula (draculatheme.com palette), whatever macOS's appearance is. */
  html.dracula { color-scheme: dark; --bg:#282a36; --side:#21222c; --line:#191a21; --muted:#6272a4; --sel:#44475a; --warn:#ffb86c; color:#f8f8f2; }
  html.dracula .st-M { color:#ffb86c } html.dracula .st-A, html.dracula .st-\? { color:#50fa7b }
  html.dracula .st-D { color:#ff5555 } html.dracula .st-R { color:#8be9fd }
  html.dracula .cnt .add { color:#50fa7b } html.dracula .cnt .del { color:#ff5555 }
  html.dracula .tab.active { box-shadow:inset 0 -2px 0 #bd93f9; }
  html.dracula #preview a { color:#8be9fd; }
  html.dracula button, html.dracula select { color:#f8f8f2; background:#44475a; border:1px solid #191a21; border-radius:4px; }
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
  .row.active { background:var(--sel); }
  .row .cnt { float:right; margin-left:6px; font:10px ui-monospace,monospace; opacity:.8; }
  .cnt .add { color:#2a9d3a } .cnt .del { color:#d03030 }
  .row .dir { color:var(--muted); margin-left:6px; font-size:11px; }
  .row.gone .nm { text-decoration:line-through; }
  .row .chev { display:inline-block; width:12px; color:var(--muted); }
  #crumbs { display:none; align-items:center; padding:3px 10px; border-bottom:1px solid var(--line); color:var(--muted); white-space:nowrap; min-height:18px; }
  #crumbs .path { display:flex; align-items:center; overflow:hidden; flex:1; min-width:0; }
  #crumbs .seg { padding:1px 4px; border-radius:4px; cursor:default; flex-shrink:0; }
  #crumbs .seg:hover { background:var(--sel); color:inherit; }
  #crumbs .seg.file { color:inherit; font-weight:500; }
  #crumbs .sep { opacity:.6; padding:0 1px; flex-shrink:0; }
  #crumbs .tag { margin-left:8px; font-size:11px; padding:0 6px; border-radius:8px; background:var(--side); flex-shrink:0; }
  #crumbs .tool { margin-left:6px; flex-shrink:0; cursor:default; padding:1px 6px; border-radius:4px; }
  #crumbs .tool:hover { background:var(--sel); color:inherit; }
  #crumbPop { display:none; position:fixed; z-index:10; min-width:200px; max-width:420px; max-height:320px; overflow:auto;
    background:var(--bg); border:1px solid var(--line); border-radius:6px; box-shadow:0 6px 20px rgba(0,0,0,.18); padding:4px 0; }
  #crumbPop .head { padding:3px 12px 5px; color:var(--muted); font-size:11px; border-bottom:1px solid var(--line); margin-bottom:3px; }
  .tab .par { color:var(--muted); font-size:11px; }
  #statusRow { display:flex; align-items:center; border-top:1px solid var(--line); }
  #status { flex:1; padding:3px 10px; color:var(--muted); min-height:16px; white-space:nowrap; overflow:hidden; text-overflow:ellipsis; }
  #themePick { margin:2px 8px; font-size:11px; }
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
    <div id="changesBox" style="display:none"><h4><span id="changesTitle" style="cursor:default">Changes</span><span><span id="changesView" title="View as List"></span>&nbsp; <span id="refreshChanges" title="Refresh">↻</span></span></h4><div id="changes"></div></div>
    <div id="treeBox"><h4>Files <span id="refreshTree" title="Refresh">↻</span></h4>
    <div id="tree"></div></div>
  </div>
  <div id="main">
    <div id="tabrow"><div id="tabs"></div><button id="mdToggle" title="Switch between the rendered view and the source"></button></div>
    <div id="crumbs"></div>
    <div id="bar"></div>
    <div id="editor" style="display:none"></div>
    <div id="preview" style="display:none"></div>
    <div id="diff" style="display:none"></div>
    <div id="empty">Open a file from the list on the left.<br>Changed files open as a diff; ⌘S saves.</div>
    <div id="statusRow"><div id="status"></div>
      <select id="themePick" title="Colours of the code editor">
        <option value="dracula">Dracula</option>
        <option value="system">Light / Dark (follow macOS)</option>
      </select></div>
  </div>
</div>
<div id="crumbPop"></div>
<!-- Before the AMD loader, so marked's UMD build sets window.marked instead of registering an AMD module. -->
<script src="vs/ext/marked.umd.js"></script>
<script src="vs/loader.js"></script>
<script>
const call = async (op, args = {}) => JSON.parse(await window.webkit.messageHandlers.bridge.postMessage({ op, args }));
const $ = (id) => document.getElementById(id);
const status = (t) => { $('status').textContent = t || ''; };
// ?tree=0: the project's own panel; the app sidebar already shows its files, so only Changes is listed here.
const params = new URLSearchParams(location.search);
const showTree = params.get('tree') !== '0';
// Settings kept by the app (UserDefaults), passed in the page address and saved back with the `pref` op.
let themePref = params.get('theme') === 'system' ? 'system' : 'dracula';
let sideBySide = params.get('sbs') === '1';
const savePref = (key, value) => call('pref', { key, value }).catch(() => {});
// Without the tree (project panel), changes are listed in the app sidebar, so the page has no side column.
const updateSide = () => { $('side').style.display = showTree ? 'block' : 'none'; };
let monacoRef, editor, diffEditor, tabs = [], active = null, extMap = {}, lastChanges = [], lastTree = [], diffBase = null;
// Changes panel: tree (grouped by folder, like VS Code's "View as Tree") or a flat list; folders the person closed.
let changesAsTree = params.get('changes') !== 'list';
const collapsedDirs = new Set();

const base = location.href.replace(/[^/]*$/, '');
window.MonacoEnvironment = { getWorkerUrl: () => base + 'vs/base/worker/workerMain.js' };
require.config({ paths: { vs: 'vs' } });
require(['vs/editor/editor.main'], function () {
  monacoRef = monaco;
  // Monaco only sees the open file, not the project, so TypeScript's semantic checks (unresolved imports such as
  // "./x/index.js" → x/index.ts, missing types) would mark correct code red. Keep syntax errors, drop the rest.
  const tsApi = monaco.languages.typescript;
  for (const d of [tsApi && tsApi.typescriptDefaults, tsApi && tsApi.javascriptDefaults].filter(Boolean)) {
    d.setDiagnosticsOptions({ noSemanticValidation: true, noSuggestionDiagnostics: true, noSyntaxValidation: false });
  }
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
  // Dracula: token colours as in the Dracula theme for VS Code; diffs in its green and red, kept faint so code stays readable.
  const D = { bg: '282a36', cur: '44475a', fg: 'f8f8f2', comment: '6272a4', cyan: '8be9fd', green: '50fa7b',
              orange: 'ffb86c', pink: 'ff79c6', purple: 'bd93f9', red: 'ff5555', yellow: 'f1fa8c' };
  monaco.editor.defineTheme('ct-dracula', { base: 'vs-dark', inherit: true,
    rules: [
      { token: '', foreground: D.fg, background: D.bg },
      { token: 'comment', foreground: D.comment, fontStyle: 'italic' },
      { token: 'keyword', foreground: D.pink }, { token: 'keyword.flow', foreground: D.pink },
      { token: 'storage', foreground: D.pink }, { token: 'operator', foreground: D.pink },
      { token: 'string', foreground: D.yellow }, { token: 'string.escape', foreground: D.pink },
      { token: 'regexp', foreground: D.red },
      { token: 'number', foreground: D.purple }, { token: 'constant', foreground: D.purple },
      { token: 'type', foreground: D.cyan, fontStyle: 'italic' }, { token: 'type.identifier', foreground: D.cyan },
      { token: 'identifier', foreground: D.fg }, { token: 'variable', foreground: D.fg },
      { token: 'variable.predefined', foreground: D.purple }, { token: 'predefined', foreground: D.green },
      { token: 'function', foreground: D.green }, { token: 'annotation', foreground: D.green },
      { token: 'delimiter', foreground: D.fg }, { token: 'tag', foreground: D.pink },
      { token: 'attribute.name', foreground: D.green }, { token: 'attribute.value', foreground: D.yellow },
      { token: 'metatag', foreground: D.pink }, { token: 'key', foreground: D.cyan },
      { token: 'string.key.json', foreground: D.cyan }, { token: 'string.value.json', foreground: D.yellow },
      { token: 'keyword.md', foreground: D.purple }, { token: 'emphasis', fontStyle: 'italic', foreground: D.yellow },
      { token: 'strong', fontStyle: 'bold', foreground: D.orange },
    ],
    colors: {
      'editor.background': '#' + D.bg, 'editor.foreground': '#' + D.fg,
      'editor.lineHighlightBackground': '#44475a75', 'editor.selectionBackground': '#44475a',
      'editor.inactiveSelectionBackground': '#44475a75', 'editor.findMatchBackground': '#ffb86c55',
      'editor.findMatchHighlightBackground': '#ffffff40', 'editor.wordHighlightBackground': '#8be9fd30',
      'editorCursor.foreground': '#f8f8f0', 'editorLineNumber.foreground': '#' + D.comment,
      'editorLineNumber.activeForeground': '#' + D.fg, 'editorIndentGuide.background': '#ffffff1a',
      'editorIndentGuide.activeBackground': '#ffffff45', 'editorWhitespace.foreground': '#ffffff1a',
      'editorBracketMatch.border': '#' + D.comment, 'editorBracketMatch.background': '#44475a',
      'editorWidget.background': '#21222c', 'editorSuggestWidget.background': '#21222c',
      'editorHoverWidget.background': '#21222c', 'editorGutter.background': '#' + D.bg,
      'scrollbarSlider.background': '#44475a80', 'scrollbarSlider.hoverBackground': '#44475a',
      'diffEditor.insertedLineBackground': '#50fa7b14', 'diffEditor.insertedTextBackground': '#50fa7b30',
      'diffEditor.removedLineBackground': '#ff555514', 'diffEditor.removedTextBackground': '#ff555538',
      'diffEditorGutter.insertedLineBackground': '#50fa7b22', 'diffEditorGutter.removedLineBackground': '#ff555522',
      'diffEditor.diagonalFill': '#44475a80',
    } });
  const theme = () => {
    const drac = themePref === 'dracula';
    document.documentElement.classList.toggle('dracula', drac);
    monaco.editor.setTheme(drac ? 'ct-dracula' : (dark.matches ? 'ct-dark' : 'ct-light'));
  };
  dark.addEventListener('change', theme); theme();
  $('themePick').value = themePref;
  $('themePick').onchange = (ev) => { themePref = ev.target.value; savePref('codeTheme', themePref); theme(); };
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
  $('changesView').onclick = () => { changesAsTree = !changesAsTree; savePref('changesAsTree', changesAsTree); renderChanges(); };
  document.addEventListener('mousedown', (ev) => { if (!ev.target.closest('#crumbPop') && !ev.target.closest('#crumbs .seg')) hidePop(); });
  document.addEventListener('keydown', (ev) => { if (ev.key === 'Escape') hidePop(); });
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
      const dark = themePref === 'dracula' || matchMedia('(prefers-color-scheme: dark)').matches;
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
    if (!r.git) { $('changesBox').style.display = 'none'; lastChanges = []; lastTree = []; updateSide(); return; }
    diffBase = r.base;
    lastChanges = r.files;
    lastTree = r.tree || [];
    updateSide();
    $('changesBox').style.display = 'block';
    renderChanges();
    if (active) renderCrumbs();
  } catch (err) { status(String(err.message || err)); }
}

const statusClass = (st) => 'st st-' + (st === '?' ? 'A' : st);
const changeOf = (path) => lastChanges.find(c => c.path === path);
const counts = (c) => {
  let h = '';
  if (c.added > 0) h += '<span class="add">+' + c.added + '</span> ';
  if (c.removed > 0) h += '<span class="del">−' + c.removed + '</span>';
  return h ? '<span class="cnt">' + h.trim() + '</span>' : '';
};

// One changed file: status letter, name, (list view) its folder, lines added and removed.
function changeRow(c, depth, showDir) {
  const row = document.createElement('div');
  row.className = 'row' + (c.status === 'D' ? ' gone' : '') + (active && active.path === c.path ? ' active' : '');
  row.style.paddingLeft = (8 + depth * 12 + (depth ? 12 : 0)) + 'px';
  const name = c.path.split('/').pop();
  const dir = c.path.split('/').slice(0, -1).join('/');
  row.innerHTML = counts(c) + '<span class="' + statusClass(c.status) + '">' + c.status + '</span><span class="nm"></span>'
    + (showDir && dir ? '<span class="dir"></span>' : '');
  row.querySelector('.nm').textContent = name;
  if (showDir && dir) row.querySelector('.dir').textContent = dir;
  row.title = c.path;
  row.dataset.path = c.path;
  row.onclick = () => openFile(c.path, isModified(c.status), c.status === 'D');
  return row;
}

function renderChanges() {
  const el = $('changes');
  el.innerHTML = '';
  $('changesTitle').textContent = 'Changes' + (lastChanges.length ? ' ' + lastChanges.length : '');
  $('changesView').textContent = changesAsTree ? '☰' : '⋮';
  $('changesView').title = changesAsTree ? 'View as List' : 'View as Tree';
  if (!lastChanges.length) { el.innerHTML = '<div class="row" style="color:var(--muted)">No changes</div>'; return; }
  if (!changesAsTree) { for (const c of lastChanges) el.appendChild(changeRow(c, 0, true)); return; }
  const walk = (nodes, depth) => {
    for (const n of nodes) {
      if (!n.dir) { el.appendChild(changeRow(changeOf(n.path) || n, depth, false)); continue; }
      const open = !collapsedDirs.has(n.path);
      const row = document.createElement('div');
      row.className = 'row';
      row.style.paddingLeft = (8 + depth * 12) + 'px';
      row.innerHTML = '<span class="chev">' + (open ? '▾' : '▸') + '</span><span class="nm"></span>';
      row.querySelector('.nm').textContent = n.name;
      row.title = n.path;
      row.onclick = () => { open ? collapsedDirs.add(n.path) : collapsedDirs.delete(n.path); renderChanges(); };
      el.appendChild(row);
      if (open) walk(n.children || [], depth + 1);
    }
  };
  walk(lastTree, 0);
}

// Breadcrumb above the editor: where the file lives. Each segment opens a list of the files beside it;
// Copy Path copies the path (⌥ for the full path). A changed file shows how it changed.
function renderCrumbs() {
  const el = $('crumbs');
  if (!active) { el.style.display = 'none'; return; }
  el.style.display = 'flex';
  el.innerHTML = '';
  const path = document.createElement('div');
  path.className = 'path';
  const parts = active.path.split('/');
  parts.forEach((p, i) => {
    if (i) { const s = document.createElement('span'); s.className = 'sep'; s.textContent = '›'; path.appendChild(s); }
    const seg = document.createElement('span');
    const last = i === parts.length - 1;
    seg.className = 'seg' + (last ? ' file' : '');
    seg.textContent = p;
    const dir = parts.slice(0, i).join('/');
    if (last) {
      seg.title = 'Show the other files in ' + (dir || 'the top folder');
      seg.onclick = (ev) => togglePop(seg, dir);
    } else {
      seg.title = parts.slice(0, i + 1).join('/');
      seg.onclick = (ev) => togglePop(seg, parts.slice(0, i + 1).join('/'));
    }
    path.appendChild(seg);
  });
  el.appendChild(path);
  const c = changeOf(active.path);
  if (c) {
    const tag = document.createElement('span');
    tag.className = 'tag';
    const word = { M: 'Modified', A: 'Added', '?': 'New', D: 'Deleted', R: 'Renamed' }[c.status] || c.status;
    tag.innerHTML = '<span class="' + statusClass(c.status) + '" style="width:auto">' + word + '</span> ' + counts(c).replace('class="cnt"', '');
    if (active.diff) tag.title = 'Compared with ' + (diffBase || 'HEAD').slice(0, 8);
    el.appendChild(tag);
  }
  if (active.diff) {
    const lay = document.createElement('span');
    lay.className = 'tool';
    lay.textContent = sideBySide ? 'Inline' : 'Side by Side';
    lay.title = sideBySide ? 'Show the diff in one column' : 'Show the old and new file next to each other';
    lay.onclick = () => {
      sideBySide = !sideBySide;
      savePref('diffSideBySide', sideBySide);
      if (diffEditor) diffEditor.updateOptions({ renderSideBySide: sideBySide });
      renderCrumbs();
    };
    el.appendChild(lay);
  }
  const copy = document.createElement('span');
  copy.className = 'tool';
  copy.textContent = 'Copy Path';
  copy.title = 'Copy the path from the project folder (⌥-click: the full path)';
  copy.onclick = async (ev) => {
    try { const t = await call('copy', { path: active.path, absolute: ev.altKey }); status('Copied ' + t); }
    catch (err) { status(String(err.message || err)); }
  };
  el.appendChild(copy);
}

function hidePop() { const p = $('crumbPop'); p.style.display = 'none'; p.dataset.anchor = ''; }

// Lists a folder under its breadcrumb segment; folders open in place, files open in a tab.
async function togglePop(anchor, dir) {
  const pop = $('crumbPop');
  if (pop.style.display === 'block' && pop.dataset.anchor === anchor.textContent + '|' + dir) { hidePop(); return; }
  pop.dataset.anchor = anchor.textContent + '|' + dir;
  const r = anchor.getBoundingClientRect();
  pop.style.left = Math.max(4, Math.min(r.left, window.innerWidth - 220)) + 'px';
  pop.style.top = (r.bottom + 2) + 'px';
  await fillPop(dir);
}

async function fillPop(dir) {
  const pop = $('crumbPop');
  let entries;
  try { entries = await call('list', { path: dir }); } catch (err) { status(String(err.message || err)); return; }
  pop.innerHTML = '';
  const head = document.createElement('div');
  head.className = 'head';
  head.textContent = (dir || 'Top folder') + '/';
  pop.appendChild(head);
  if (dir) {
    const up = document.createElement('div');
    up.className = 'row'; up.textContent = '‹ ..';
    up.onclick = () => fillPop(dir.split('/').slice(0, -1).join('/'));
    pop.appendChild(up);
  }
  for (const e of entries) {
    const row = document.createElement('div');
    const c = e.dir ? null : changeOf(e.path);
    row.className = 'row' + (active && active.path === e.path ? ' active' : '');
    row.innerHTML = (c ? counts(c) + '<span class="' + statusClass(c.status) + '">' + c.status + '</span>' : '<span class="st"></span>')
      + '<span class="nm"></span>';
    row.querySelector('.nm').textContent = (e.dir ? '▸ ' : '') + e.name;
    row.title = e.path;
    row.onclick = () => {
      if (e.dir) { fillPop(e.path); return; }
      hidePop();
      openFile(e.path, !!c && isModified(c.status));
    };
    pop.appendChild(row);
  }
  pop.style.display = 'block';
}

async function openFile(path, asDiff = false, deleted = false) {
  // PDF, Word, images…: the app shows them in their own tab.
  if (!deleted && await call('preview', { path }).catch(() => false)) return;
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
    } catch (err) {
      const why = String(err.message || err);
      status(why);
      // Nothing else is open: say it in the middle of the page, the status line alone is easy to miss.
      if (!active) $('empty').textContent = 'Could not open ' + path + ': ' + why;
      return;
    }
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
      diffEditor = monacoRef.editor.createDiffEditor($('diff'), { automaticLayout: true, minimap: { enabled: false }, fontSize: 12, originalEditable: false, renderSideBySide: sideBySide,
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
  renderCrumbs();
  hidePop();
  for (const r of document.querySelectorAll('#changes .row[data-path]')) r.classList.toggle('active', r.dataset.path === tab.path);
  status(tab.diff ? 'Diff against ' + (diffBase || 'HEAD').slice(0, 8) : '');
}

// Folder to show after a tab's name when another open tab has the same name (as VS Code does):
// as many parent folders as it takes to tell them apart.
function tabParents() {
  const out = new Map();
  const byName = new Map();
  for (const t of tabs) {
    const n = t.path.split('/').pop();
    if (!byName.has(n)) byName.set(n, new Set());
    byName.get(n).add(t.path);
  }
  for (const paths of byName.values()) {
    if (paths.size < 2) continue;
    const list = [...paths].map(p => p.split('/').slice(0, -1));
    for (let k = 1; k <= Math.max(...list.map(l => l.length)); k++) {
      const labels = list.map(l => l.slice(-k).join('/'));
      if (new Set(labels).size === labels.length || k === Math.max(...list.map(l => l.length))) {
        [...paths].forEach((p, i) => out.set(p, labels[i] || '.'));
        break;
      }
    }
  }
  return out;
}

function renderTabs() {
  const el = $('tabs');
  el.innerHTML = '';
  const parents = tabParents();
  for (const t of tabs) {
    const d = document.createElement('div');
    d.className = 'tab' + (t === active ? ' active' : '');
    const name = t.path.split('/').pop();
    d.title = t.path;
    d.appendChild(document.createTextNode((t.diff ? 'Δ ' : '') + name + (t.dirty ? ' ●' : '')));
    if (parents.has(t.path)) {
      const par = document.createElement('span');
      par.className = 'par';
      par.textContent = parents.get(t.path);
      d.appendChild(par);
    }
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
           $('empty').style.display = 'flex'; updateMdToggle(); renderTabs(); renderBar(); renderCrumbs(); status(''); }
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
