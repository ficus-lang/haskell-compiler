// runner.js
const { Elm } = require('./fib.js'); // Load the compiled Elm output

// Initialize the worker program, which will run the logging...
const app = Elm.Fibonacci.init();