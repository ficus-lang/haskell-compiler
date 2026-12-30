const { Elm } = require('./wf.js');
const t0 = Date.now();
const app = Elm.WordFreq.init();
app.ports.out.subscribe(ls => { ls.forEach(l => console.log(l)); console.error('elm optimized: ' + (Date.now() - t0) + ' ms'); });
