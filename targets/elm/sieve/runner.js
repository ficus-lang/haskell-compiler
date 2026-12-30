// runner.js
const { Elm } = require('./sieve.js'); // Load the compiled Elm output

// Initialize the worker program, which will run the logging...
const app = Elm.Sieve.init();
