// run_wasi.mjs: run a wasm32-wasi command module under node's WASI (preview1).
// usage: node --no-warnings run_wasi.mjs prog.wasm [args...]   (exit status = the program's)
import { readFile } from 'node:fs/promises';
import { WASI } from 'node:wasi';
import { argv, env, exit } from 'node:process';
import { setFlagsFromString } from 'node:v8';

// node (20.20 and 21.5) crashes with SIGSEGV, whatever the program, once its memory is over about 32 MB: a WASI call from wasm is a V8
// fast API call, uvwasi reports its malloc to V8 there, and that can run a GC that does not see the stack, so that it leaves the JavaScript
// frames with the old addresses of the objects it moved. Without fast API calls it does (test: firmiana-tests/runall/node_gc.py).
setFlagsFromString('--no-turbo-fast-api-calls');

const file = argv[2];
const wasi = new WASI({ version: 'preview1', args: [file, ...argv.slice(3)], env, returnOnExit: true });
const module = await WebAssembly.compile(await readFile(file));
const instance = await WebAssembly.instantiate(module, wasi.getImportObject());
exit(wasi.start(instance));
