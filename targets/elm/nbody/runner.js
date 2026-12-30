// runner.js
const { Elm } = require('./nbody.js'); // Load the compiled Elm output

// Initialize the worker program, which will run the logging...
const app = Elm.NBody.init();