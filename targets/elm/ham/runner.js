// runner.js
const { Elm } = require('./ham.js'); // Load the compiled Elm output

// Initialize the worker program, which will run the logging...
const app = Elm.Hamming.init();