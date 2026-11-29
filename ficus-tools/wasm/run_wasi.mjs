// run_wasi.mjs: run a wasm32-wasi command module under node's WASI (preview1).
// usage: node --no-warnings run_wasi.mjs prog.wasm [args...]   (exit status = the program's)
import { readFile } from 'node:fs/promises';
import { WASI } from 'node:wasi';
import { argv, env, exit } from 'node:process';

const file = argv[2];
const wasi = new WASI({ version: 'preview1', args: [file, ...argv.slice(3)], env, returnOnExit: true });
const module = await WebAssembly.compile(await readFile(file));
const instance = await WebAssembly.instantiate(module, wasi.getImportObject());
exit(wasi.start(instance));
