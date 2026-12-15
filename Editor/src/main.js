import { EditorState, Compartment } from "@codemirror/state";
import {
  EditorView, keymap, lineNumbers, highlightActiveLine, highlightActiveLineGutter,
  drawSelection, dropCursor, highlightSpecialChars, rectangularSelection,
} from "@codemirror/view";
import { defaultKeymap, history, historyKeymap, indentWithTab } from "@codemirror/commands";
import {
  syntaxHighlighting, defaultHighlightStyle, bracketMatching, foldGutter, foldKeymap,
  indentOnInput, StreamLanguage,
} from "@codemirror/language";
import { searchKeymap, highlightSelectionMatches, openSearchPanel } from "@codemirror/search";
import { closeBrackets, closeBracketsKeymap } from "@codemirror/autocomplete";
import { oneDarkHighlightStyle } from "@codemirror/theme-one-dark";

import { javascript } from "@codemirror/lang-javascript";
import { json } from "@codemirror/lang-json";
import { html } from "@codemirror/lang-html";
import { css } from "@codemirror/lang-css";
import { markdown } from "@codemirror/lang-markdown";
import { python } from "@codemirror/lang-python";
import { yaml } from "@codemirror/lang-yaml";
import { xml } from "@codemirror/lang-xml";
import { sql } from "@codemirror/lang-sql";
import { rust } from "@codemirror/lang-rust";
import { go } from "@codemirror/lang-go";
import { cpp } from "@codemirror/lang-cpp";
import { java } from "@codemirror/lang-java";
import { php } from "@codemirror/lang-php";
import { swift } from "@codemirror/legacy-modes/mode/swift";
import { shell } from "@codemirror/legacy-modes/mode/shell";
import { ruby } from "@codemirror/legacy-modes/mode/ruby";
import { toml } from "@codemirror/legacy-modes/mode/toml";
import { lua } from "@codemirror/legacy-modes/mode/lua";
import { dockerFile } from "@codemirror/legacy-modes/mode/dockerfile";
import { properties } from "@codemirror/legacy-modes/mode/properties";
import { kotlin, dart, csharp, objectiveC } from "@codemirror/legacy-modes/mode/clike";

const legacy = (mode) => StreamLanguage.define(mode);

const byExtension = {
  js: () => javascript(), mjs: () => javascript(), cjs: () => javascript(),
  jsx: () => javascript({ jsx: true }), ts: () => javascript({ typescript: true }),
  tsx: () => javascript({ jsx: true, typescript: true }),
  json: () => json(), jsonc: () => json(), html: () => html(), htm: () => html(),
  vue: () => html(), svelte: () => html(),
  css: () => css(), scss: () => css(), less: () => css(),
  md: () => markdown(), markdown: () => markdown(),
  py: () => python(), yaml: () => yaml(), yml: () => yaml(),
  xml: () => xml(), plist: () => xml(), svg: () => xml(), xib: () => xml(), storyboard: () => xml(),
  sql: () => sql(), rs: () => rust(), go: () => go(),
  c: () => cpp(), h: () => cpp(), cc: () => cpp(), cpp: () => cpp(), hpp: () => cpp(), cxx: () => cpp(),
  java: () => java(), php: () => php(),
  swift: () => legacy(swift),
  sh: () => legacy(shell), zsh: () => legacy(shell), bash: () => legacy(shell),
  rb: () => legacy(ruby), toml: () => legacy(toml), lua: () => legacy(lua),
  kt: () => legacy(kotlin), kts: () => legacy(kotlin), dart: () => legacy(dart),
  cs: () => legacy(csharp), m: () => legacy(objectiveC), mm: () => legacy(objectiveC),
  ini: () => legacy(properties), properties: () => legacy(properties), env: () => legacy(properties),
};

const byName = {
  dockerfile: () => legacy(dockerFile), makefile: () => legacy(shell),
  ".zshrc": () => legacy(shell), ".bashrc": () => legacy(shell), ".zprofile": () => legacy(shell),
  ".gitignore": () => legacy(properties), ".env": () => legacy(properties),
};

function languageFor(filename) {
  const name = filename.toLowerCase();
  if (byName[name]) return byName[name]();
  const dot = name.lastIndexOf(".");
  const ext = dot >= 0 ? name.slice(dot + 1) : "";
  return byExtension[ext] ? byExtension[ext]() : [];
}

const post = (message) => window.webkit?.messageHandlers?.panely?.postMessage(message);

const language = new Compartment();
const highlight = new Compartment();
const wrapping = new Compartment();

let view = null;
let dirty = false;

function setDirty(value) {
  if (dirty === value) return;
  dirty = value;
  post({ type: "dirty", value });
}

const chrome = EditorView.theme({
  "&": { height: "100%", color: "var(--fg)", backgroundColor: "var(--bg)", fontSize: "var(--font-size)" },
  ".cm-scroller": { fontFamily: "var(--font)", lineHeight: "1.5" },
  ".cm-content": { caretColor: "var(--accent)" },
  ".cm-cursor, .cm-dropCursor": { borderLeftColor: "var(--accent)" },
  "&.cm-focused .cm-selectionBackground, .cm-selectionBackground, ::selection": { backgroundColor: "var(--selection) !important" },
  ".cm-gutters": { backgroundColor: "var(--bg)", color: "var(--dim)", border: "none" },
  ".cm-activeLine": { backgroundColor: "var(--hover)" },
  ".cm-activeLineGutter": { backgroundColor: "var(--hover)", color: "var(--fg)" },
  ".cm-selectionMatch": { backgroundColor: "var(--hover)" },
  ".cm-matchingBracket": { backgroundColor: "var(--selection)", outline: "none" },
  ".cm-panels": { backgroundColor: "var(--chrome)", color: "var(--fg)" },
  ".cm-panels.cm-panels-bottom": { borderTop: "1px solid var(--border)" },
  ".cm-textfield": { backgroundColor: "var(--bg)", color: "var(--fg)", border: "1px solid var(--border)" },
  ".cm-button": { backgroundImage: "none", backgroundColor: "var(--hover)", color: "var(--fg)", border: "1px solid var(--border)" },
  ".cm-searchMatch": { backgroundColor: "var(--selection)" },
  ".cm-searchMatch.cm-searchMatch-selected": { backgroundColor: "var(--accent)", color: "var(--accent-fg)" },
  ".cm-foldPlaceholder": { backgroundColor: "var(--hover)", border: "none", color: "var(--dim)" },
});

function create(content, filename) {
  if (view) view.destroy();
  const updates = EditorView.updateListener.of((update) => {
    if (update.docChanged) setDirty(true);
  });
  view = new EditorView({
    parent: document.getElementById("editor"),
    state: EditorState.create({
      doc: content,
      extensions: [
        lineNumbers(), highlightActiveLineGutter(), highlightSpecialChars(), history(),
        foldGutter(), drawSelection(), dropCursor(), indentOnInput(), bracketMatching(),
        closeBrackets(), rectangularSelection(), highlightActiveLine(), highlightSelectionMatches(),
        keymap.of([
          { key: "Mod-s", run: () => { post({ type: "save" }); return true; }, preventDefault: true },
          ...closeBracketsKeymap, ...defaultKeymap, ...searchKeymap, ...historyKeymap, ...foldKeymap,
          indentWithTab,
        ]),
        EditorState.tabSize.of(4),
        wrapping.of(EditorView.lineWrapping),
        language.of(languageFor(filename)),
        highlight.of(syntaxHighlighting(defaultHighlightStyle, { fallback: true })),
        chrome, updates,
      ],
    }),
  });
}

window.panely = {
  load({ content, filename, line, column }) {
    dirty = false;
    create(content, filename);
    if (line) this.goto(line, column || 1);
    view.focus();
    post({ type: "loaded" });
  },
  // Replaces the text after the file changed on disk, keeping the cursor where it was.
  reload(content) {
    if (!view) return;
    const head = Math.min(view.state.selection.main.head, content.length);
    view.dispatch({
      changes: { from: 0, to: view.state.doc.length, insert: content },
      selection: { anchor: head },
    });
    setDirty(false);
  },
  goto(line, column) {
    if (!view) return;
    const doc = view.state.doc;
    const target = doc.line(Math.max(1, Math.min(line, doc.lines)));
    const pos = Math.min(target.from + Math.max(0, (column || 1) - 1), target.to);
    view.dispatch({ selection: { anchor: pos }, effects: EditorView.scrollIntoView(pos, { y: "center" }) });
  },
  content() { return view ? view.state.doc.toString() : ""; },
  markSaved() { setDirty(false); },
  focus() { view?.focus(); },
  find() { if (view) { view.focus(); openSearchPanel(view); } },
  setWrap(on) {
    view?.dispatch({ effects: wrapping.reconfigure(on ? EditorView.lineWrapping : []) });
  },
  setTheme(t) {
    const root = document.documentElement.style;
    root.setProperty("--bg", t.bg);
    root.setProperty("--chrome", t.chrome);
    root.setProperty("--fg", t.fg);
    root.setProperty("--dim", t.dim);
    root.setProperty("--border", t.border);
    root.setProperty("--hover", t.hover);
    root.setProperty("--selection", t.selection);
    root.setProperty("--accent", t.accent);
    root.setProperty("--accent-fg", t.accentForeground);
    root.setProperty("--font", t.font);
    root.setProperty("--font-size", t.fontSize + "px");
    document.documentElement.style.colorScheme = t.dark ? "dark" : "light";
    view?.dispatch({
      effects: highlight.reconfigure(
        syntaxHighlighting(t.dark ? oneDarkHighlightStyle : defaultHighlightStyle, { fallback: true })
      ),
    });
  },
};

post({ type: "ready" });
