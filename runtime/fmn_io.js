// fmn_io.js -- Firmiana IO-a (docs/IO-DESIGN.md IO-D2, IO-D3, IO-D9, IO-D14): the JavaScript twins of the C shims of runtime/fmn_io.h,
// for node. Emitted once by the JavaScript generator (Firmiana.JsOverlay rows Cli and Console) in a program that reaches one of the
// externs of overlay/Cli.fmn or overlay/Console.fmn; each becomes `var $author$project$<Module>$<name>Raw = _FmnIo_<name>;`.
// As in C (FFI-e1), a synchronous operation is `andThen op (succeed ())`: it runs inside the step of its process, without a yield.
// Output uses fs.writeSync on fds 1 and 2 (synchronous for files, pipes and terminals); a closed pipe (EPIPE) ends the program with
// 141, as the C program's SIGPIPE handler; EAGAIN (a non-blocking pipe that is full) is retried. Cli.exit sets process.exitCode and
// ends with process.exit: every write before it was synchronous, so nothing is lost. A program whose main is Cli.program starts by
// itself when the file is node's main module (`node main.js`); a harness that requires the file calls `Elm.Main.init()` itself.
// In a browser (no `process`) the first call crashes with a message. A program started by itself gets argv[2..] as its flags, as the C
// runner (IO-D4 item 1; `()` flags accept anything).

var _FmnIo_fs = null;

function _FmnIo_node()
{
	if (typeof process === 'undefined' || typeof require === 'undefined')
	{
		throw new Error('Console and FileSystem need node');
	}
	if (_FmnIo_fs === null) { _FmnIo_fs = require('fs'); }
	return _FmnIo_fs;
}

function _FmnIo_write(fd, text)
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
			if (e.code === 'EPIPE') { process.exit(141); }
			if (e.code !== 'EAGAIN') { throw e; }
		}
	}
}

function _FmnIo_op(f)
{
	return A2(_Scheduler_andThen, function(_) { f(); return _Scheduler_succeed(_Utils_Tuple0); }, _Scheduler_succeed(_Utils_Tuple0));
}

var _FmnIo_print = function(text) { return _FmnIo_op(function() { _FmnIo_write(1, text); }); };
var _FmnIo_eprint = function(text) { return _FmnIo_op(function() { _FmnIo_write(2, text); }); };
var _FmnIo_flush = _FmnIo_op(function() { _FmnIo_node(); });
var _FmnIo_exit = function(code)
{
	return _FmnIo_op(function() {
		_FmnIo_node();
		process.exitCode = code & 255;
		process.exit(code & 255);
	});
};

// IO-b (IO-D6, IO-D12, IO-D13): a list crosses as one String, each item followed by NUL (as in C); argv and the environment are
// node's own decoding (invalid UTF-8 becomes U+FFFD); an unset variable is a single NUL; isTerminal is tty.isatty on the fd (no
// stream object is opened); monotonic is performance.now().
function _FmnIo_val(f)
{
	return A2(_Scheduler_andThen, function(_) { return _Scheduler_succeed(f()); }, _Scheduler_succeed(_Utils_Tuple0));
}

function _FmnIo_join(items)
{
	return items.map(function(s) { return s + '\0'; }).join('');
}

var _FmnIo_arguments = _FmnIo_val(function() { _FmnIo_node(); return _FmnIo_join(process.argv.slice(2)); });
var _FmnIo_programName = _FmnIo_val(function() { _FmnIo_node(); return process.argv[1] || ''; });
var _FmnIo_getEnv = function(name)
{
	return _FmnIo_val(function() {
		_FmnIo_node();
		if (name === '' || name.indexOf('=') >= 0 || name.indexOf('\0') >= 0) { return '\0'; }
		var v = process.env[name];
		return v === undefined ? '\0' : v;
	});
};
var _FmnIo_environment = _FmnIo_val(function() {
	_FmnIo_node();
	return _FmnIo_join(Object.keys(process.env).map(function(k) { return k + '=' + process.env[k]; }));
});
var _FmnIo_isTerminal = function(fd)
{
	return _FmnIo_val(function() { _FmnIo_node(); return fd >= 0 && fd <= 2 && require('tty').isatty(fd); });
};
var _FmnIo_monotonic = _FmnIo_val(function() { return performance.now(); });

if (typeof require !== 'undefined' && typeof module !== 'undefined' && require.main === module)
{
	Promise.resolve().then(function() {
		var elm = scope['Elm'];
		var names = elm ? Object.keys(elm) : [];
		if (names.length === 1 && elm[names[0]].init) { elm[names[0]].init(process.env.FMN_NO_FLAGS === '1' ? undefined : { flags: process.argv.slice(2) }); }     // IO-b: argv as flags (IO-D4 1); FMN_NO_FLAGS=1: absent
	});
}
