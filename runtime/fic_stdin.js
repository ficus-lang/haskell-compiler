// fic_stdin.js -- Ficus IO-c (docs/IO-DESIGN.md IO-D7, IO-D10, "Lines"): the node twins of Console's reads (runtime/fic_stdin.h),
// a chunk of the Console row of Ficus.JsOverlay, emitted only in a program that reaches a read. One buffer serves every read; a read
// the buffer answers finishes at once; otherwise the request is queued (answered in order) and fd 0 is read with fs.read (one at a
// time, 64 KiB, asynchronous: the other processes and timers go on). The rules are the C ones: readLine strips `\n` and one `\r`
// before it, a last line without `\n` is returned, then the end; a line that is not UTF-8 fails with -1 - offset (consumed); readChunk
// gives what the buffer holds, at most n (n < 1: EINVAL); readAll / readAllBytes wait for the end. The end of input is the error code
// 1000 (overlay/Console.fic eofCode). A kill removes the request; a read already started still lands in the buffer (and keeps node
// alive until it returns: a difference from C, where the watch ends with the last request).

var _FicIn_b = null, _FicIn_s = 0, _FicIn_e = 0, _FicIn_scan = 0, _FicIn_eof = false, _FicIn_reading = false, _FicIn_q = [];
var _FicIn_EOF = 1000;
var _FicIn_errs = { EISDIR: 6, EINVAL: 8, EBADF: 9, EIO: 10, EAGAIN: 21, EINTR: 22, ENXIO: 26 };

// the offset of the first byte of b[from, to) that does not start a valid UTF-8 sequence, or -1 (fic_ffi_utf8_at's rules)
function _FicIn_badUtf8(b, from, to)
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

function _FicIn_bytes(from, to)
{
	var u = new Uint8Array(to - from);
	u.set(_FicIn_b.subarray(from, to));
	return new DataView(u.buffer);
}

// the answer of the buffer to a request: a task, or null (not yet)
function _FicIn_answer(kind, want)
{
	var b = _FicIn_b, s = _FicIn_s, avail = _FicIn_e - _FicIn_s, bad;
	if (kind === 0)
	{
		var nl = b === null || _FicIn_scan >= _FicIn_e ? -1 : b.indexOf(10, _FicIn_scan);
		var len, take;
		if (nl >= 0 && nl < _FicIn_e) { take = nl - s + 1; len = nl - s; if (len > 0 && b[nl - 1] === 13) { len--; } }
		else if (_FicIn_eof) { if (avail === 0) { return _Scheduler_fail(_FicIn_EOF); } take = len = avail; }
		else { _FicIn_scan = _FicIn_e; return null; }
		_FicIn_s += take; _FicIn_scan = _FicIn_s;
		bad = _FicIn_badUtf8(b, s, s + len);
		return bad >= 0 ? _Scheduler_fail(-1 - bad) : _Scheduler_succeed(b.toString('utf8', s, s + len));
	}
	if (kind === 1)
	{
		if (want < 1) { return _Scheduler_fail(8); }
		if (avail === 0) { return _FicIn_eof ? _Scheduler_fail(_FicIn_EOF) : null; }
		var n = Math.min(want, avail);
		_FicIn_s += n;
		if (_FicIn_scan < _FicIn_s) { _FicIn_scan = _FicIn_s; }
		return _Scheduler_succeed(_FicIn_bytes(s, s + n));
	}
	if (!_FicIn_eof) { return null; }
	_FicIn_s = _FicIn_scan = _FicIn_e;
	if (kind === 2)
	{
		if (b === null) { return _Scheduler_succeed(''); }
		bad = _FicIn_badUtf8(b, s, s + avail);
		return bad >= 0 ? _Scheduler_fail(-1 - bad) : _Scheduler_succeed(b.toString('utf8', s, s + avail));
	}
	return _Scheduler_succeed(b === null ? new DataView(new ArrayBuffer(0)) : _FicIn_bytes(s, s + avail));
}

function _FicIn_serve()
{
	while (_FicIn_q.length > 0)
	{
		var r = _FicIn_q[0];
		var a = _FicIn_answer(r.kind, r.n);
		if (a === null) { return; }
		_FicIn_q.shift();
		r.cb(a);
	}
}

function _FicIn_append(chunk, n)
{
	if (_FicIn_b === null) { _FicIn_b = Buffer.alloc(Math.max(131072, n)); }
	if (_FicIn_s === _FicIn_e) { _FicIn_s = _FicIn_e = _FicIn_scan = 0; }
	if (_FicIn_b.length - _FicIn_e < n)
	{
		var keep = _FicIn_e - _FicIn_s, cap = _FicIn_b.length;
		while (cap - keep < n) { cap *= 2; }
		var nb = cap === _FicIn_b.length ? _FicIn_b : Buffer.alloc(cap);
		_FicIn_b.copy(nb, 0, _FicIn_s, _FicIn_e);
		_FicIn_b = nb; _FicIn_scan -= _FicIn_s; _FicIn_e = keep; _FicIn_s = 0;
	}
	chunk.copy(_FicIn_b, _FicIn_e, 0, n);
	_FicIn_e += n;
}

// one fs.read at a time while a request waits
function _FicIn_pump()
{
	if (_FicIn_reading || _FicIn_q.length === 0) { return; }
	var fs = _FicIo_node();
	var chunk = Buffer.alloc(65536);
	_FicIn_reading = true;
	fs.read(0, chunk, 0, 65536, null, function(err, n) {
		_FicIn_reading = false;
		if (err)
		{
			if (err.code === 'EAGAIN' || err.code === 'EINTR') { setTimeout(_FicIn_pump, 5); return; }
			if (_FicIn_q.length > 0)
			{
				var code = _FicIn_errs[err.code];
				_FicIn_q.shift().cb(_Scheduler_fail(code === undefined ? 0 : code));
			}
			_FicIn_pump();
			return;
		}
		if (n === 0) { _FicIn_eof = true; } else { _FicIn_append(chunk, n); }
		_FicIn_serve();
		_FicIn_pump();
	});
}

function _FicIn_op(kind, want)
{
	return _Scheduler_binding(function(callback) {
		if (_FicIn_q.length === 0)
		{
			var a = _FicIn_answer(kind, want);
			if (a !== null) { callback(a); return; }
		}
		var r = { kind: kind, n: want, cb: callback };
		_FicIn_q.push(r);
		_FicIn_pump();
		return function() { var i = _FicIn_q.indexOf(r); if (i >= 0) { _FicIn_q.splice(i, 1); } };
	});
}

var _FicIn_readLine = _FicIn_op(0, 0);
var _FicIn_readChunk = function(n) { return _FicIn_op(1, n); };
var _FicIn_readAll = _FicIn_op(2, 0);
var _FicIn_readAllBytes = _FicIn_op(3, 0);
