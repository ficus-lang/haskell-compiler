// fic_io.js -- Ficus IO-a (docs/IO-DESIGN.md IO-D2, IO-D3, IO-D9, IO-D14): the JavaScript twins of the C shims of runtime/fic_io.h,
// for node. Emitted once by the JavaScript generator (Ficus.JsOverlay rows Cli and Console) in a program that reaches one of the
// externs of overlay/Cli.fic or overlay/Console.fic; each becomes `var $author$project$<Module>$<name>Raw = _FicIo_<name>;`.
// As in C (FFI-e1), a synchronous operation is `andThen op (succeed ())`: it runs inside the step of its process, without a yield.
// Output uses fs.writeSync on fds 1 and 2 (synchronous for files, pipes and terminals); a closed pipe (EPIPE) ends the program with
// 141, as the C program's SIGPIPE handler; EAGAIN (a non-blocking pipe that is full) is retried. Cli.exit sets process.exitCode and
// ends with process.exit: every write before it was synchronous, so nothing is lost. A program whose main is Cli.program starts by
// itself when the file is node's main module (`node main.js`); a harness that requires the file calls `Elm.Main.init()` itself.
// In a browser (no `process`) the first call crashes with a message.

var _FicIo_fs = null;

function _FicIo_node()
{
	if (typeof process === 'undefined' || typeof require === 'undefined')
	{
		throw new Error('Console and FileSystem need node');
	}
	if (_FicIo_fs === null) { _FicIo_fs = require('fs'); }
	return _FicIo_fs;
}

function _FicIo_write(fd, text)
{
	var fs = _FicIo_node();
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

function _FicIo_op(f)
{
	return A2(_Scheduler_andThen, function(_) { f(); return _Scheduler_succeed(_Utils_Tuple0); }, _Scheduler_succeed(_Utils_Tuple0));
}

var _FicIo_print = function(text) { return _FicIo_op(function() { _FicIo_write(1, text); }); };
var _FicIo_eprint = function(text) { return _FicIo_op(function() { _FicIo_write(2, text); }); };
var _FicIo_flush = _FicIo_op(function() { _FicIo_node(); });
var _FicIo_exit = function(code)
{
	return _FicIo_op(function() {
		_FicIo_node();
		process.exitCode = code & 255;
		process.exit(code & 255);
	});
};

if (typeof require !== 'undefined' && typeof module !== 'undefined' && require.main === module)
{
	Promise.resolve().then(function() {
		var elm = scope['Elm'];
		var names = elm ? Object.keys(elm) : [];
		if (names.length === 1 && elm[names[0]].init) { elm[names[0]].init(); }
	});
}
