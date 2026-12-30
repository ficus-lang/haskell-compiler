const t0 = Date.now();   // top level values are computed when the script is loaded
const { Elm } = require('./nb.js');
const app = Elm.NBody.init();
app.ports.out.subscribe(ls => { ls.forEach(l => console.log(l)); console.error('elm optimized: ' + (Date.now() - t0) + ' ms'); });
