// palettes.mjs (PG-4): the editor's colours, apart from themes.js so that test/contrast.mjs can read them in node.
export const PALETTES = {
  light: {
    background: "#ffffff", text: "#1d1f21", caret: "#000000", selection: "#e4e2f6",
    gutter: "#f5f5f5", gutterText: "#5f5f5f", activeGutter: "#e2f2ff", activeLine: "#eef8ff", border: "#dddddd",
    meta: "#404740", keyword: "#770088", atom: "#221199", number: "#116644", string: "#aa1111", special: "#aa3f00",
    definition: "#0000ff", local: "#3300aa", type: "#00754a", class: "#116677", comment: "#994400", invalid: "#c40000",
  },
  dark: {
    background: "#1e2124", text: "#e0e2e4", caret: "#ffffff", selection: "#313b50",
    gutter: "#24282c", gutterText: "#9aa3ab", activeGutter: "#2c333a", activeLine: "#272c31", border: "#3a4046",
    meta: "#aab4bc", keyword: "#d7a0ff", atom: "#a9a4ff", number: "#8fd6a8", string: "#f5a08c", special: "#f0b070",
    definition: "#8ab4ff", local: "#b7a6ff", type: "#63d1b0", class: "#7fd0e0", comment: "#d9a066", invalid: "#ff8080",
  },
};
