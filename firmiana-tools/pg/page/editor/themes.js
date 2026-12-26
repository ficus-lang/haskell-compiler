// themes.js (PG-4): the editor's light and dark colours, our own (no theme package). Each text colour is at least 4.5:1
// (WCAG AA) against the editor's background and the active line: page/test/contrast.mjs checks these tables.
// The light colours are those of CodeMirror's defaultHighlightStyle, with the error red darkened.
import { EditorView } from "@codemirror/view";
import { HighlightStyle, syntaxHighlighting } from "@codemirror/language";
import { tags as t } from "@lezer/highlight";
import { PALETTES } from "./palettes.mjs";

const highlight = (p) => HighlightStyle.define([
  { tag: t.meta, color: p.meta },
  { tag: t.link, textDecoration: "underline" },
  { tag: t.heading, textDecoration: "underline", fontWeight: "bold" },
  { tag: t.emphasis, fontStyle: "italic" },
  { tag: t.strong, fontWeight: "bold" },
  { tag: t.keyword, color: p.keyword },
  { tag: [t.atom, t.bool, t.url, t.contentSeparator, t.labelName], color: p.atom },
  { tag: [t.literal, t.inserted], color: p.number },
  { tag: [t.string, t.deleted], color: p.string },
  { tag: [t.regexp, t.escape, t.special(t.string)], color: p.special },
  { tag: t.definition(t.variableName), color: p.definition },
  { tag: t.local(t.variableName), color: p.local },
  { tag: [t.typeName, t.namespace], color: p.type },
  { tag: t.className, color: p.class },
  { tag: [t.special(t.variableName), t.macroName], color: p.local },
  { tag: t.definition(t.propertyName), color: p.definition },
  { tag: t.comment, color: p.comment },
  { tag: t.invalid, color: p.invalid },
]);

const make = (p, dark) => [
  EditorView.theme({
    "&": { backgroundColor: p.background, color: p.text },
    ".cm-content": { caretColor: p.caret },
    ".cm-cursor, .cm-dropCursor": { borderLeftColor: p.caret },
    "&.cm-focused > .cm-scroller > .cm-selectionLayer .cm-selectionBackground, .cm-selectionBackground": { backgroundColor: p.selection },
    ".cm-gutters": { backgroundColor: p.gutter, color: p.gutterText, borderRightColor: p.border },
    ".cm-activeLine": { backgroundColor: p.activeLine },
    ".cm-activeLineGutter": { backgroundColor: p.activeGutter },
    ".cm-panels": { backgroundColor: p.gutter, color: p.text },
    ".cm-textfield": { backgroundColor: p.background, color: p.text },
    ".cm-button": { backgroundImage: "none", backgroundColor: p.gutter, color: p.text },
  }, { dark }),
  syntaxHighlighting(highlight(p)),
];

const themes = { light: make(PALETTES.light, false), dark: make(PALETTES.dark, true) };
export const themeFor = (dark) => (dark ? themes.dark : themes.light);
