// runner.js
const { Elm } = require('./prm.js'); // Load the compiled Elm output

// Initialize the worker program, which will run the logging...
const app = Elm.SieveStream.init();