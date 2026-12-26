// L5: runs in VS Code's extension host (runTest.js). The light bulb is read from the window's page over the debugging port.
const assert = require('assert');
const path = require('path');
const vscode = require('vscode');

const sleep = ms => new Promise(r => setTimeout(r, ms));
async function until(what, test, ms = 30000) {
  const end = Date.now() + ms;
  for (;;) {
    const value = await test();
    if (value) return value;
    if (Date.now() > end) throw new Error('timed out waiting for ' + what);
    await sleep(100);
  }
}

const hints = uri => vscode.languages.getDiagnostics(uri).filter(d => d.severity === vscode.DiagnosticSeverity.Information);

const read = `JSON.stringify([...document.querySelectorAll('.lightBulbWidget')].map(e => {
  const r = e.getBoundingClientRect();
  return { cls: e.className + ' ' + [...e.querySelectorAll('*')].map(c => c.className).join(' '),
           shown: e.offsetParent !== null && getComputedStyle(e).visibility !== 'hidden' && r.width > 0 };
}))`;

async function page() {
  const targets = await (await fetch(`http://127.0.0.1:${process.env.CDP_PORT}/json`)).json();
  const target = targets.find(t => t.type === 'page' && /workbench/.test(t.url));
  const socket = new WebSocket(target.webSocketDebuggerUrl);
  try {
    return await new Promise((resolve, reject) => {
      socket.onerror = () => reject(new Error('debugging port failed'));
      socket.onopen = () => socket.send(JSON.stringify({ id: 1, method: 'Runtime.evaluate', params: { expression: read, returnByValue: true } }));
      socket.onmessage = m => resolve(JSON.parse(JSON.parse(m.data).result.result.value));
    });
  } finally {
    socket.close();
  }
}

const bulb = async () => (await page()).some(b => b.shown);

let checks = 0, failed = 0;
function check(name, ok, detail) {
  checks++;
  if (ok) console.log('ok   ' + name);
  else { failed++; console.log('FAIL ' + name + (detail === undefined ? '' : '\n     ' + JSON.stringify(detail))); }
}

/** the light bulb, and the action, with the cursor at each column of the name on the line, and just after it */
async function bulbs(editor, uri, line, name, label) {
  for (let column = 0; column <= name.length; column++) {
    editor.selection = new vscode.Selection(line, column, line, column);
    // the bulb is drawn only where the editor shows the line
    editor.revealRange(new vscode.Range(line, 0, line, 0), vscode.TextEditorRevealType.InCenter);
    await sleep(300);
    let shown = false;
    try { shown = await until('the light bulb', bulb, 5000); } catch (e) { }
    check(`${label}: light bulb with the cursor at column ${column} of ${name}`, shown, await page());
    const actions = await vscode.commands.executeCommand('vscode.executeCodeActionProvider', uri, new vscode.Range(line, column, line, column));
    check(`${label}: code action at column ${column} of ${name}`, actions.some(a => a.title === 'Add type annotation'), actions.map(a => a.title));
  }
}

exports.run = async function () {
  const api = await vscode.extensions.getExtension('firmiana-lang.firmiana').activate();
  const uri = vscode.Uri.file(path.join(vscode.workspace.workspaceFolders[0].uri.fsPath, 'src', 'Main.elm'));
  const doc = await vscode.workspace.openTextDocument(uri);
  const editor = await vscode.window.showTextDocument(doc, { preview: false });
  await until('the server', () => api.isRunning());
  const good = doc.getText();
  const edit = new vscode.WorkspaceEdit();
  edit.replace(uri, new vscode.Range(0, 0, doc.lineCount, 0), good + '\n\ntwice n =\n    n * 2\n\n\nthrice n =\n    n * 3\n');
  await vscode.workspace.applyEdit(edit);
  await doc.save();
  const hint = await until('the hint', () => hints(uri).find(d => /`twice` has no type annotation/.test(d.message)));
  const line = hint.range.start.line;
  await vscode.commands.executeCommand('workbench.action.focusActiveEditorGroup');
  check('hint: the range is the whole name', hint.range.start.character === 0 && hint.range.end.line === line
        && hint.range.end.character === 5, hint.range);
  await bulbs(editor, uri, line, 'twice', 'saved');
  // the annotation typed into the buffer, not saved: the hint goes, the other one stays
  const typed = new vscode.WorkspaceEdit();
  typed.insert(uri, new vscode.Position(line, 0), 'twice : number -> number\n');
  await vscode.workspace.applyEdit(typed);
  let gone = false;
  try { gone = await until('the hint to go', () => !hints(uri).some(d => /`twice`/.test(d.message)), 10000); } catch (e) { }
  check('hint: gone when the buffer has the annotation, before a save', gone, hints(uri).map(d => d.message));
  const other = hints(uri).find(d => /`thrice`/.test(d.message));
  check('hint: the other one stays, on its moved line', other && doc.lineAt(other.range.start.line).text.startsWith('thrice n ='),
        other && other.range);
  if (other) await bulbs(editor, uri, other.range.start.line, 'thrice', 'unsaved, below the typed annotation');
  check('not saved', doc.isDirty);
  await vscode.commands.executeCommand('workbench.action.files.revert');
  console.log(`bulb: ${checks} checks, ${failed} failed`);
  if (failed) throw new Error(failed + ' failed');
};
