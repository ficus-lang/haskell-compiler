// L5: starts VS Code with the extension (EXTENSION) and runs suite.js on a copy of PROJECTS/B (firmiana-tests/lsp/projects). See run.sh.
const fs = require('fs');
const os = require('os');
const path = require('path');
const { runTests } = require(path.join(process.env.EXTENSION, 'node_modules/@vscode/test-electron'));

const cdpPort = String(30000 + process.pid % 10000);

(async () => {
  const work = fs.mkdtempSync(path.join(os.tmpdir(), 'bulb-'));
  try {
    const workspace = path.join(work, 'B');
    fs.cpSync(path.join(process.env.PROJECTS, 'B'), workspace, { recursive: true, filter: p => !/elm-stuff|\.vscode/.test(p) });
    const main = path.join(workspace, 'src/Main.elm');
    fs.writeFileSync(main, fs.readFileSync(main, 'utf8').replace(/^TYPE ERROR.*$/m, '-- TYPE ERROR: uncomment me'));
    const user = path.join(work, 'user');
    fs.mkdirSync(path.join(user, 'User'), { recursive: true });
    fs.writeFileSync(path.join(user, 'User/settings.json'), JSON.stringify({
      'firmiana.path': path.resolve(process.env.FIRMIANA),
      'firmiana.serveElmFiles': 'always',
      'security.workspace.trust.enabled': false,
      'telemetry.telemetryLevel': 'off',
      'update.mode': 'none',
    }));
    await runTests({
      vscodeExecutablePath: process.env.VSCODE || undefined,
      extensionDevelopmentPath: [process.env.EXTENSION],
      extensionTestsPath: path.join(__dirname, 'suite.js'),
      extensionTestsEnv: { CDP_PORT: cdpPort },
      launchArgs: [workspace, '--user-data-dir=' + user, '--extensions-dir=' + path.join(work, 'extensions'),
        '--disable-extensions', '--skip-welcome', '--skip-release-notes', '--remote-debugging-port=' + cdpPort,
        ...(process.env.CODE_ARGS || '').split(' ').filter(Boolean)],
    });
  } catch (e) {
    console.error(String(e));
    process.exitCode = 1;
  } finally {
    fs.rmSync(work, { recursive: true, force: true });
  }
})();
