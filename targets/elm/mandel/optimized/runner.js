const t0 = Date.now();   // top level values (the grid) are computed when the script is loaded
const { Elm } = require('./mb.js');
const app = Elm.Mandelbrot.init();
app.ports.out.subscribe(ls => { ls.forEach(l => console.log(l)); console.error('elm optimized: ' + (Date.now() - t0) + ' ms'); });
