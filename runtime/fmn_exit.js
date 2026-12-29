// fmn_exit.js -- Firmiana IO-a: Cli.exit under node, a chunk of the Cli row of Firmiana.JsOverlay: emitted after runtime/fmn_io.js, only in a
// program that reaches Cli.exit (every Cli.program does). It replaces the exit of fmn_io.js, whose process.exit inside a step can hang: node 26
// joins its worker threads there, and one of them may be compiling and wait for a garbage collection that only the main thread can do
// (nodejs/node 67596). The event loop does that collection, so process.exit is called 10 ms later (from setImmediate 3 of 470 runs still hung).
// The program ends where Cli.exit is, all the same: from then on the scheduler hands out no process (its queue answers `shift` with
// nothing, so neither the running loop nor a timer, a read or a message that wakes a process makes a step), the process that called it never
// goes on, and a value that JavaScript sends into a port reaches no `update`. A closed pipe (EPIPE, exit code 141) ends it the same way.

var _FmnIo_ended = false;

function _FmnIo_end(code)
{
	if (_FmnIo_ended) { return; }
	_FmnIo_ended = true;
	_Scheduler_queue.length = 0;
	_Scheduler_queue.shift = function() { return undefined; };
	process.exitCode = code;
	setTimeout(function() { process.exit(code); }, 10);
}

// a task that never ends, for the process that ended the program
var _FmnIo_halted = _Scheduler_binding(function(_) {});

_FmnIo_op = function(f)
{
	return A2(_Scheduler_andThen, function(_) { f(); return _FmnIo_ended ? _FmnIo_halted : _Scheduler_succeed(_Utils_Tuple0); }, _Scheduler_succeed(_Utils_Tuple0));
};

_FmnIo_write = function(fd, text)
{
	var fs = _FmnIo_node();
	var buf = Buffer.from(text, 'utf8');
	var off = 0;
	while (off < buf.length)
	{
		try
		{
			off += fs.writeSync(fd, buf, off, buf.length - off);
		}
		catch (e)
		{
			if (e.code === 'EPIPE') { _FmnIo_end(141); return; }
			if (e.code !== 'EAGAIN') { throw e; }
		}
	}
};

_FmnIo_exit = function(code)
{
	return _FmnIo_op(function() { _FmnIo_node(); _FmnIo_end(code & 255); });
};

// a port's `send` calls `update` outside the scheduler
_Platform_initialize = (function(initialize)
{
	return function(flagDecoder, args, init, update, subscriptions, stepperBuilder)
	{
		return initialize(flagDecoder, args, init,
			F2(function(msg, model) { return _FmnIo_ended ? _Utils_Tuple2(model, _Platform_batch(_List_Nil)) : A2(update, msg, model); }),
			function(model) { return _FmnIo_ended ? _Platform_batch(_List_Nil) : subscriptions(model); },
			stepperBuilder);
	};
})(_Platform_initialize);
