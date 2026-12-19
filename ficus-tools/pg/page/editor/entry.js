// entry.js (PG-2): CodeMirror 6 as the custom element <fic-editor>, bundled by build_editor.sh into ../vendor/codemirror.js.
// The Elm page uses it as a plain node:
//   property "doc"  {id, text}                              replaces the text when id differs from the last one seen
//   property "goto" {id, line, column, endLine, endColumn}  selects that region (1-based) and focuses the editor
//   event "edit"    detail.text                             after every change of the text
//   event "compile"                                          Ctrl+Enter (Cmd+Enter on a Mac)
// Elm sets a property on every render with a fresh object, so the ids keep a render from undoing the user's edits.
import { EditorState } from "@codemirror/state";
import { EditorView, keymap, lineNumbers, highlightActiveLine, highlightActiveLineGutter, drawSelection, highlightSpecialChars } from "@codemirror/view";
import { defaultKeymap, history, historyKeymap, indentWithTab } from "@codemirror/commands";
import { StreamLanguage, syntaxHighlighting, defaultHighlightStyle, bracketMatching, indentUnit } from "@codemirror/language";
import { searchKeymap, highlightSelectionMatches } from "@codemirror/search";
import { elm } from "@codemirror/legacy-modes/mode/elm";

class FicEditor extends HTMLElement {
  constructor() {
    super();
    this._docId = null;
    this._gotoId = null;
    this._pending = "";
  }

  connectedCallback() {
    if (this.view) return;
    const send = (name, detail) => this.dispatchEvent(new CustomEvent(name, { detail, bubbles: true }));
    this.view = new EditorView({
      parent: this,
      state: EditorState.create({
        doc: this._pending,
        extensions: [
          lineNumbers(), highlightActiveLineGutter(), highlightSpecialChars(), history(), drawSelection(),
          bracketMatching(), highlightActiveLine(), highlightSelectionMatches(),
          StreamLanguage.define(elm), syntaxHighlighting(defaultHighlightStyle, { fallback: true }),
          indentUnit.of("    "), EditorState.tabSize.of(4),
          keymap.of([{ key: "Mod-Enter", run: () => { send("compile", {}); return true; } },
                     ...defaultKeymap, ...historyKeymap, ...searchKeymap, indentWithTab]),
          EditorView.updateListener.of((u) => { if (u.docChanged) send("edit", { text: u.state.doc.toString() }); }),
          EditorView.theme({ "&": { height: "100%" }, ".cm-scroller": { fontFamily: "ui-monospace, 'DejaVu Sans Mono', monospace" } }),
        ],
      }),
    });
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
