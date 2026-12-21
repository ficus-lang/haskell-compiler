// entry.js (PG-2): CodeMirror 6 as the custom element <fic-editor>, bundled by build_editor.sh into ../vendor/codemirror.js.
// The Elm page uses it as a plain node:
//   property "doc"  {id, text}                              replaces the text when id differs from the last one seen
//   property "locked" bool                                  read-only (PG-4: the project is edited in another tab)
//   property "goto" {id, line, column, endLine, endColumn}  selects that region (1-based) and focuses the editor
//   event "edit"    detail.text                             after every change of the text
//   event "compile"                                          Ctrl+Enter (Cmd+Enter on a Mac)
// PG-4: light or dark follows data-theme on <html>, changed with a "fic-theme" event on the document (index.html).
// Elm sets a property on every render with a fresh object, so the ids keep a render from undoing the user's edits.
import { EditorState, Compartment } from "@codemirror/state";
import { EditorView, keymap, lineNumbers, highlightActiveLine, highlightActiveLineGutter, drawSelection, highlightSpecialChars } from "@codemirror/view";
import { defaultKeymap, history, historyKeymap, indentWithTab } from "@codemirror/commands";
import { StreamLanguage, bracketMatching, indentUnit } from "@codemirror/language";
import { searchKeymap, highlightSelectionMatches } from "@codemirror/search";
import { elm } from "@codemirror/legacy-modes/mode/elm";
import { themeFor } from "./themes.js";

const isDark = () => document.documentElement.dataset.theme === "dark";

class FicEditor extends HTMLElement {
  constructor() {
    super();
    this._docId = null;
    this._gotoId = null;
    this._pending = "";
    this._locked = false;
    this._theme = new Compartment();
    this._readOnly = new Compartment();
    this._onTheme = () => this.view && this.view.dispatch({ effects: this._theme.reconfigure(themeFor(isDark())) });
  }

  static readOnly(on) { return [EditorState.readOnly.of(on), EditorView.editable.of(!on)]; }

  connectedCallback() {
    document.addEventListener("fic-theme", this._onTheme);
    if (this.view) { this._onTheme(); return; }
    const send = (name, detail) => this.dispatchEvent(new CustomEvent(name, { detail, bubbles: true }));
    this.view = new EditorView({
      parent: this,
      state: EditorState.create({
        doc: this._pending,
        extensions: [
          lineNumbers(), highlightActiveLineGutter(), highlightSpecialChars(), history(), drawSelection(),
          bracketMatching(), highlightActiveLine(), highlightSelectionMatches(),
          StreamLanguage.define(elm), this._theme.of(themeFor(isDark())), this._readOnly.of(FicEditor.readOnly(this._locked)),
          indentUnit.of("    "), EditorState.tabSize.of(4),
          keymap.of([{ key: "Mod-Enter", run: () => { send("compile", {}); return true; } },
                     ...defaultKeymap, ...historyKeymap, ...searchKeymap, indentWithTab]),
          EditorView.updateListener.of((u) => { if (u.docChanged) send("edit", { text: u.state.doc.toString() }); }),
          EditorView.theme({ "&": { height: "100%" }, ".cm-scroller": { fontFamily: "ui-monospace, 'DejaVu Sans Mono', monospace" } }),
        ],
      }),
    });
  }

  disconnectedCallback() { document.removeEventListener("fic-theme", this._onTheme); }

  set locked(v) {
    if (!!v === this._locked) return;
    this._locked = !!v;
    if (this.view) this.view.dispatch({ effects: this._readOnly.reconfigure(FicEditor.readOnly(this._locked)) });
  }

  get text() { return this.view ? this.view.state.doc.toString() : this._pending; }

  set doc(v) {
    if (!v || v.id === this._docId) return;
    this._docId = v.id;
    if (!this.view) { this._pending = v.text; return; }
    this.view.dispatch({ changes: { from: 0, to: this.view.state.doc.length, insert: v.text }, selection: { anchor: 0 } });
  }

  set goto(v) {
    if (!v || v.id === this._gotoId || !this.view) return;
    this._gotoId = v.id;
    const d = this.view.state.doc;
    const at = (line, column) => { const l = d.line(Math.min(Math.max(line, 1), d.lines)); return Math.min(l.from + Math.max(column - 1, 0), l.to); };
    const from = at(v.line, v.column), to = Math.max(from, at(v.endLine || v.line, v.endColumn || v.column));
    this.view.dispatch({ selection: { anchor: from, head: to }, scrollIntoView: true });
    this.view.focus();
  }
}

customElements.define("fic-editor", FicEditor);
