// fmn_stdin.js -- Firmiana IO-c (docs/IO-DESIGN.md IO-D7, IO-D10, "Lines"): the node twins of Console's reads (runtime/fmn_stdin.h),
// a chunk of the Console row of Firmiana.JsOverlay, emitted only in a program that reaches a read. One buffer serves every read; a read
// the buffer answers finishes at once; otherwise the request is queued (answered in order) and process.stdin flows (asynchronous: the
// other processes and timers go on); with no request waiting it is paused and unref'd (IO-c review fix: a killed read does not keep
// node alive). The rules are the C ones: readLine strips `\n` and one `\r`
// before it, a last line without `\n` is returned, then the end; a line that is not UTF-8 fails with -1 - offset (consumed); readChunk
// gives what the buffer holds, at most n (n < 1: EINVAL); readAll / readAllBytes wait for the end. The end of input is the error code
// 1000 (overlay/Console.fmn eofCode). A kill removes the request; data that arrives later stays in the buffer.

var _FmnIn_b = null, _FmnIn_s = 0, _FmnIn_e = 0, _FmnIn_scan = 0, _FmnIn_eof = false, _FmnIn_reading = false, _FmnIn_q = [];
var _FmnIn_EOF = 1000;
var _FmnIn_errs = { EISDIR: 6, EINVAL: 8, EBADF: 9, EIO: 10, EAGAIN: 21, EINTR: 22, ENXIO: 26 };

// the offset of the first byte of b[from, to) that does not start a valid UTF-8 sequence, or -1 (fmn_ffi_utf8_at's rules)
function _FmnIn_badUtf8(b, from, to)
{
	var i = from;
	while (i < to)
	{
		var c = b[i], need, lo = 0x80, hi = 0xBF;
		if (c < 0x80) { i++; continue; }
		if (c >= 0xC2 && c <= 0xDF) { need = 2; }
		else if (c >= 0xE0 && c <= 0xEF) { need = 3; if (c === 0xE0) { lo = 0xA0; } if (c === 0xED) { hi = 0x9F; } }
		else if (c >= 0xF0 && c <= 0xF4) { need = 4; if (c === 0xF0) { lo = 0x90; } if (c === 0xF4) { hi = 0x8F; } }
		else { return i - from; }
		for (var k = 1; k < need; k++)
		{
			var l = k === 1 ? lo : 0x80, h = k === 1 ? hi : 0xBF;
			if (i + k >= to || b[i + k] < l || b[i + k] > h) { return i - from; }
		}
		i += need;
	}
	return -1;
}

function _FmnIn_bytes(from, to)
{
	var u = new Uint8Array(to - from);
	u.set(_FmnIn_b.subarray(from, to));
	return new DataView(u.buffer);
}

// the answer of the buffer to a request: a task, or null (not yet)
function _FmnIn_answer(kind, want)
{
	var b = _FmnIn_b, s = _FmnIn_s, avail = _FmnIn_e - _FmnIn_s, bad;
	if (kind === 0)
	{
		var nl = b === null || _FmnIn_scan >= _FmnIn_e ? -1 : b.indexOf(10, _FmnIn_scan);
		var len, take;
		if (nl >= 0 && nl < _FmnIn_e) { take = nl - s + 1; len = nl - s; if (len > 0 && b[nl - 1] === 13) { len--; } }
		else if (_FmnIn_eof) { if (avail === 0) { return _Scheduler_fail(_FmnIn_EOF); } take = len = avail; }
		else { _FmnIn_scan = _FmnIn_e; return null; }
		_FmnIn_s += take; _FmnIn_scan = _FmnIn_s;
		bad = _FmnIn_badUtf8(b, s, s + len);
		return bad >= 0 ? _Scheduler_fail(-1 - bad) : _Scheduler_succeed(b.toString('utf8', s, s + len));
	}
	if (kind === 1)
	{
		if (want < 1) { return _Scheduler_fail(8); }
		if (avail === 0) { return _FmnIn_eof ? _Scheduler_fail(_FmnIn_EOF) : null; }
		var n = Math.min(want, avail);
		_FmnIn_s += n;
		if (_FmnIn_scan < _FmnIn_s) { _FmnIn_scan = _FmnIn_s; }
		return _Scheduler_succeed(_FmnIn_bytes(s, s + n));
	}
	if (!_FmnIn_eof) { return null; }
	_FmnIn_s = _FmnIn_scan = _FmnIn_e;
	if (kind === 2)
	{
		if (b === null) { return _Scheduler_succeed(''); }
		bad = _FmnIn_badUtf8(b, s, s + avail);
		return bad >= 0 ? _Scheduler_fail(-1 - bad) : _Scheduler_succeed(b.toString('utf8', s, s + avail));
	}
	return _Scheduler_succeed(b === null ? new DataView(new ArrayBuffer(0)) : _FmnIn_bytes(s, s + avail));
}

function _FmnIn_serve()
{
	while (_FmnIn_q.length > 0)
	{
		var r = _FmnIn_q[0];
		var a = _FmnIn_answer(r.kind, r.n);
		if (a === null) { return; }
		_FmnIn_q.shift();
		r.cb(a);
	}
}

function _FmnIn_append(chunk, n)
{
	if (_FmnIn_b === null) { _FmnIn_b = Buffer.alloc(Math.max(131072, n)); }
	if (_FmnIn_s === _FmnIn_e) { _FmnIn_s = _FmnIn_e = _FmnIn_scan = 0; }
	if (_FmnIn_b.length - _FmnIn_e < n)
	{
		var keep = _FmnIn_e - _FmnIn_s, cap = _FmnIn_b.length;
		while (cap - keep < n) { cap *= 2; }
		var nb = cap === _FmnIn_b.length ? _FmnIn_b : Buffer.alloc(cap);
		_FmnIn_b.copy(nb, 0, _FmnIn_s, _FmnIn_e);
		_FmnIn_b = nb; _FmnIn_scan -= _FmnIn_s; _FmnIn_e = keep; _FmnIn_s = 0;
	}
	chunk.copy(_FmnIn_b, _FmnIn_e, 0, n);
	_FmnIn_e += n;
}

// process.stdin flows while a request waits; with none it is paused and unref'd, so a killed read does not keep node alive
var _FmnIn_stream = null;

function _FmnIn_idle()
{
	if (_FmnIn_stream !== null && _FmnIn_q.length === 0)
	{
		_FmnIn_stream.pause();
		if (_FmnIn_stream.unref) { _FmnIn_stream.unref(); }
	}
}

function _FmnIn_pump()
{
	if (_FmnIn_q.length === 0 || _FmnIn_eof) { return; }
	_FmnIo_node();
	if (_FmnIn_stream === null)
	{
		var s = process.stdin;
		s.on('data', function(chunk) { _FmnIn_append(chunk, chunk.length); _FmnIn_serve(); _FmnIn_idle(); });
		s.on('end', function() { _FmnIn_eof = true; _FmnIn_serve(); _FmnIn_idle(); });
		s.on('error', function(err) {
			if (_FmnIn_q.length > 0)
			{
				var code = _FmnIn_errs[err.code];
				_FmnIn_q.shift().cb(_Scheduler_fail(code === undefined ? 0 : code));
			}
			_FmnIn_eof = true;
			_FmnIn_serve();
			_FmnIn_idle();
		});
		_FmnIn_stream = s;
	}
	if (_FmnIn_stream.ref) { _FmnIn_stream.ref(); }
	_FmnIn_stream.resume();
}

function _FmnIn_op(kind, want)
{
	return _Scheduler_binding(function(callback) {
		if (_FmnIn_q.length === 0)
		{
			var a = _FmnIn_answer(kind, want);
			if (a !== null) { callback(a); return; }
		}
		var r = { kind: kind, n: want, cb: callback };
		_FmnIn_q.push(r);
		_FmnIn_pump();
		return function() { var i = _FmnIn_q.indexOf(r); if (i >= 0) { _FmnIn_q.splice(i, 1); } _FmnIn_idle(); };
	});
}

var _FmnIn_readLine = _FmnIn_op(0, 0);
var _FmnIn_readChunk = function(n) { return _FmnIn_op(1, n); };
var _FmnIn_readAll = _FmnIn_op(2, 0);
var _FmnIn_readAllBytes = _FmnIn_op(3, 0);
