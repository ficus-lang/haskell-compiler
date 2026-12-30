// runner.js
const { Elm } = require('./wordfreq.js'); // Load the compiled Elm output

// Initialize the worker program, which will run the logging...
const app = Elm.WordFreq.init();