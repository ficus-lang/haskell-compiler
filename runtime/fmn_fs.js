// fmn_fs.js -- Firmiana IO-d (docs/IO-DESIGN.md IO-D7, IO-D8, IO-D11, IO-D14): the node twins of the C shims of runtime/fmn_fs.h, for
// the runtime owned module FileSystem (overlay/FileSystem.fmn). Emitted once by the JavaScript generator (Firmiana.JsOverlay row
// FileSystem) in a program that reaches one of its externs; each becomes `var $author$project$FileSystem$<name>Raw = _FmnFs_<name>;`.
// Every operation is synchronous (fs.*Sync), inside the step of its process, as in C. A failure is the index of err.code in the errno
// table (_FmnFs_codes: the indexes of fmn_fs_errno and Io.fmnFromCode), or -1 - offset for a text read of bytes that are not UTF-8
// (checked here by the rules of runtime/fmn_ffi_impl.h, so the offset is the C one). A path holding NUL fails with EINVAL (node
// would throw ERR_INVALID_ARG_VALUE). Names are listed sorted by their bytes (Buffer.compare), then decoded with U+FFFD repair, as
// fmn_ffi_string. Bytes are elm/bytes DataViews (a read gives a fresh ArrayBuffer). In a browser the first call crashes.

var _FmnFs_codes = ['UNKNOWN', 'ENOENT', 'EACCES', 'EPERM', 'EEXIST', 'ENOTDIR', 'EISDIR', 'ENOTEMPTY', 'EINVAL', 'EBADF', 'EIO',
	'ENOSPC', 'EROFS', 'ELOOP', 'ENAMETOOLONG', 'EMFILE', 'ENFILE', 'EBUSY', 'EXDEV', 'EFBIG', 'ENOMEM', 'EAGAIN', 'EINTR', 'ETXTBSY',
	'EDQUOT', 'ESPIPE', 'ENXIO', 'ENODEV', 'EOVERFLOW', 'EMLINK'];

var _FmnFs_fsMod = null;

function _FmnFs_fs()
{
	if (typeof process === 'undefined' || typeof require === 'undefined')
	{
		throw new Error('Console and FileSystem need node');
	}
	if (_FmnFs_fsMod === null) { _FmnFs_fsMod = require('fs'); }
	return _FmnFs_fsMod;
}

function _FmnFs_Fail(code) { this.code = code; }

function _FmnFs_path(p)
{
	if (p.indexOf('\0') >= 0) { throw new _FmnFs_Fail(8); }
	return p;
}

// f() is the value; a thrown node error is the task's failure (its err.code in the table), any other exception stays one
function _FmnFs_op(f)
{
	return A2(_Scheduler_andThen, function(_) {
		var fs = _FmnFs_fs();
		try
		{
			return _Scheduler_succeed(f(fs));
		}
		catch (e)
		{
			if (e instanceof _FmnFs_Fail) { return _Scheduler_fail(e.code); }
			if (e && typeof e.code === 'string' && /^E[A-Z0-9]+$/.test(e.code))
			{
				var i = _FmnFs_codes.indexOf(e.code);
				return _Scheduler_fail(i < 0 ? 0 : i);
			}
			throw e;
		}
	}, _Scheduler_succeed(_Utils_Tuple0));
}

// the offset of the first byte that does not start a valid UTF-8 sequence, or -1 (fmn_ffi_utf8_at's rules)
function _FmnFs_badUtf8(b)
{
	var i = 0, n = b.length;
	while (i < n)
	{
		var c = b[i], need, lo = 0x80, hi = 0xBF;
		if (c < 0x80) { i++; continue; }
		if (c >= 0xC2 && c <= 0xDF) { need = 2; }
		else if (c >= 0xE0 && c <= 0xEF) { need = 3; if (c === 0xE0) { lo = 0xA0; } if (c === 0xED) { hi = 0x9F; } }
		else if (c >= 0xF0 && c <= 0xF4) { need = 4; if (c === 0xF0) { lo = 0x90; } if (c === 0xF4) { hi = 0x8F; } }
		else { return i; }
		for (var k = 1; k < need; k++)
		{
			var l = k === 1 ? lo : 0x80, h = k === 1 ? hi : 0xBF;
			if (i + k >= n || b[i + k] < l || b[i + k] > h) { return i; }
		}
		i += need;
	}
	return -1;
}

function _FmnFs_view(dv)
{
	return Buffer.from(dv.buffer, dv.byteOffset, dv.byteLength);
}

var _FmnFs_readText = function(p)
{
	return _FmnFs_op(function(fs) {
		var b = fs.readFileSync(_FmnFs_path(p));
		var bad = _FmnFs_badUtf8(b);
		if (bad >= 0) { throw new _FmnFs_Fail(-1 - bad); }
		return b.toString('utf8');
	});
};
var _FmnFs_writeText = F2(function(p, text) { return _FmnFs_op(function(fs) { fs.writeFileSync(_FmnFs_path(p), text); return _Utils_Tuple0; }); });
var _FmnFs_appendText = F2(function(p, text) { return _FmnFs_op(function(fs) { fs.appendFileSync(_FmnFs_path(p), text); return _Utils_Tuple0; }); });
var _FmnFs_readBytes = function(p)
{
	return _FmnFs_op(function(fs) { return new DataView(new Uint8Array(fs.readFileSync(_FmnFs_path(p))).buffer); });
};
var _FmnFs_writeBytes = F2(function(p, dv) { return _FmnFs_op(function(fs) { fs.writeFileSync(_FmnFs_path(p), _FmnFs_view(dv)); return _Utils_Tuple0; }); });
var _FmnFs_appendBytes = F2(function(p, dv) { return _FmnFs_op(function(fs) { fs.appendFileSync(_FmnFs_path(p), _FmnFs_view(dv)); return _Utils_Tuple0; }); });
var _FmnFs_exists = function(p)
{
	return _FmnFs_op(function(fs) { return p.indexOf('\0') < 0 && fs.existsSync(p); });
};
var _FmnFs_metadata = function(p)
{
	return _FmnFs_op(function(fs) {
		var st = fs.statSync(_FmnFs_path(p), { bigint: true });
		var ns = st.mtimeNs, ms = ns / 1000000n;
		if (ns < 0n && ms * 1000000n !== ns) { ms -= 1n; }     // floor, as C's tv_sec * 1000 + tv_nsec / 1e6
		var kind = st.isFile() ? 1 : st.isDirectory() ? 2 : 3;
		return kind + ' ' + st.size + ' ' + ms + ' ' + Number(st.mode & 4095n);
	});
};
var _FmnFs_listDirectory = function(p)
{
	return _FmnFs_op(function(fs) {
		var names = fs.readdirSync(_FmnFs_path(p), { encoding: 'buffer' });
		names.sort(Buffer.compare);
		var dec = new TextDecoder('utf-8', { ignoreBOM: true });   // as C: a name keeps a leading U+FEFF
		return names.map(function(b) { return dec.decode(b) + '\0'; }).join('');
	});
};
var _FmnFs_createDirectory = function(p) { return _FmnFs_op(function(fs) { fs.mkdirSync(_FmnFs_path(p)); return _Utils_Tuple0; }); };
var _FmnFs_createDirectoryAll = function(p)
{
	return _FmnFs_op(function(fs) { fs.mkdirSync(_FmnFs_path(p), { recursive: true }); return _Utils_Tuple0; });
};
var _FmnFs_removeFile = function(p)
{
	return _FmnFs_op(function(fs) {
		try { fs.unlinkSync(_FmnFs_path(p)); }
		catch (e)
		{
			// MAC-1: for a directory macOS says EPERM; answer EISDIR, as Linux does (fmn_fs_unlink in C)
			if (e.code === 'EPERM' && process.platform === 'darwin' && fs.lstatSync(p).isDirectory()) { throw new _FmnFs_Fail(6); }
			throw e;
		}
		return _Utils_Tuple0;
	});
};
var _FmnFs_removeDirectory = function(p) { return _FmnFs_op(function(fs) { fs.rmdirSync(_FmnFs_path(p)); return _Utils_Tuple0; }); };
var _FmnFs_rename = F2(function(p, q) { return _FmnFs_op(function(fs) { fs.renameSync(_FmnFs_path(p), _FmnFs_path(q)); return _Utils_Tuple0; }); });
