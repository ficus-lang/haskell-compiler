// node harness.js <compiled.js>: sends that come before and after the program's Cli.exit
const app = require(require('path').resolve(process.argv[2])).Elm.Main.init();
const send = (text) => app.ports.input.send(text);
send('one');
send('stop');
send('sent at once: never');
Promise.resolve().then(() => send('microtask: never'));
process.nextTick(() => send('tick: never'));
setTimeout(() => send('timer: never'), 0);
setImmediate(() => send('immediate: never'));
