// IO-a: runs a compiled .elm worker (elm0193's JavaScript) under node and prints each string sent on its port `output` as a line on
// stdout, as the standalone runner of a C program does (runtime/fic_ports.h). Usage: node elmrun.js <compiled.js> [Module]
const path = require("path");
const [, , file, moduleName] = process.argv;
console.warn = () => {};
const mod = require(path.resolve(file));
const app = mod.Elm[moduleName || "Main"].init();
if (app.ports && app.ports.output) app.ports.output.subscribe((s) => process.stdout.write(s + "\n"));
