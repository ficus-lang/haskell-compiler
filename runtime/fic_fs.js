// fic_fs.js -- Ficus IO-d (docs/IO-DESIGN.md IO-D7, IO-D8, IO-D11, IO-D14): the node twins of the C shims of runtime/fic_fs.h, for
// the runtime owned module FileSystem (overlay/FileSystem.fic). Emitted once by the JavaScript generator (Ficus.JsOverlay row
// FileSystem) in a program that reaches one of its externs; each becomes `var $author$project$FileSystem$<name>Raw = _FicFs_<name>;`.
// Every operation is synchronous (fs.*Sync), inside the step of its process, as in C. A failure is the index of err.code in the errno
// table (_FicFs_codes: the indexes of fic_fs_errno and Io.ficFromCode), or -1 - offset for a text read of bytes that are not UTF-8
// (checked here by the rules of runtime/fic_ffi_impl.h, so the offset is the C one). A path holding NUL fails with EINVAL (node
// would throw ERR_INVALID_ARG_VALUE). Names are listed sorted by their bytes (Buffer.compare), then decoded with U+FFFD repair, as
// fic_ffi_string. Bytes are elm/bytes DataViews (a read gives a fresh ArrayBuffer). In a browser the first call crashes.

var _FicFs_codes = ['UNKNOWN', 'ENOENT', 'EACCES', 'EPERM', 'EEXIST', 'ENOTDIR', 'EISDIR', 'ENOTEMPTY', 'EINVAL', 'EBADF', 'EIO',
	'ENOSPC', 'EROFS', 'ELOOP', 'ENAMETOOLONG', 'EMFILE', 'ENFILE', 'EBUSY', 'EXDEV', 'EFBIG', 'ENOMEM', 'EAGAIN', 'EINTR', 'ETXTBSY',
	'EDQUOT', 'ESPIPE', 'ENXIO', 'ENODEV', 'EOVERFLOW', 'EMLINK'];

var _FicFs_fsMod = null;

function _FicFs_fs()
{
	if (typeof process === 'undefined' || typeof require === 'undefined')
	{
		throw new Error('Console and FileSystem need node');
	}
	if (_FicFs_fsMod === null) { _FicFs_fsMod = require('fs'); }
	return _FicFs_fsMod;
}

function _FicFs_Fail(code) { this.code = code; }

function _FicFs_path(p)
{
	if (p.indexOf('\0') >= 0) { throw new _FicFs_Fail(8); }
	return p;
}

// f() is the value; a thrown node error is the task's failure (its err.code in the table), any other exception stays one
function _FicFs_op(f)
{
	return A2(_Scheduler_andThen, function(_) {
		var fs = _FicFs_fs();
		try
		{
			return _Scheduler_succeed(f(fs));
		}
		catch (e)
		{
			if (e instanceof _FicFs_Fail) { return _Scheduler_fail(e.code); }
			if (e && typeof e.code === 'string' && /^E[A-Z0-9]+$/.test(e.code))
			{
				var i = _FicFs_codes.indexOf(e.code);
				return _Scheduler_fail(i < 0 ? 0 : i);
			}
			throw e;
		}
	}, _Scheduler_succeed(_Utils_Tuple0));
}

// the offset of the first byte that does not start a valid UTF-8 sequence, or -1 (fic_ffi_utf8_at's rules)
function _FicFs_badUtf8(b)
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

function _FicFs_view(dv)
{
	return Buffer.from(dv.buffer, dv.byteOffset, dv.byteLength);
}

var _FicFs_readText = function(p)
{
	return _FicFs_op(function(fs) {
		var b = fs.readFileSync(_FicFs_path(p));
		var bad = _FicFs_badUtf8(b);
		if (bad >= 0) { throw new _FicFs_Fail(-1 - bad); }
		return b.toString('utf8');
	});
};
var _FicFs_writeText = F2(function(p, text) { return _FicFs_op(function(fs) { fs.writeFileSync(_FicFs_path(p), text); return _Utils_Tuple0; }); });
var _FicFs_appendText = F2(function(p, text) { return _FicFs_op(function(fs) { fs.appendFileSync(_FicFs_path(p), text); return _Utils_Tuple0; }); });
var _FicFs_readBytes = function(p)
{
	return _FicFs_op(function(fs) { return new DataView(new Uint8Array(fs.readFileSync(_FicFs_path(p))).buffer); });
};
var _FicFs_writeBytes = F2(function(p, dv) { return _FicFs_op(function(fs) { fs.writeFileSync(_FicFs_path(p), _FicFs_view(dv)); return _Utils_Tuple0; }); });
var _FicFs_appendBytes = F2(function(p, dv) { return _FicFs_op(function(fs) { fs.appendFileSync(_FicFs_path(p), _FicFs_view(dv)); return _Utils_Tuple0; }); });
var _FicFs_exists = function(p)
{
	return _FicFs_op(function(fs) { return p.indexOf('\0') < 0 && fs.existsSync(p); });
};
var _FicFs_metadata = function(p)
{
	return _FicFs_op(function(fs) {
		var st = fs.statSync(_FicFs_path(p), { bigint: true });
		var ns = st.mtimeNs, ms = ns / 1000000n;
		if (ns < 0n && ms * 1000000n !== ns) { ms -= 1n; }     // floor, as C's tv_sec * 1000 + tv_nsec / 1e6
		var kind = st.isFile() ? 1 : st.isDirectory() ? 2 : 3;
		return kind + ' ' + st.size + ' ' + ms + ' ' + Number(st.mode & 4095n);
	});
};
var _FicFs_listDirectory = function(p)
{
	return _FicFs_op(function(fs) {
		var names = fs.readdirSync(_FicFs_path(p), { encoding: 'buffer' });
		names.sort(Buffer.compare);
		var dec = new TextDecoder('utf-8', { ignoreBOM: true });   // as C: a name keeps a leading U+FEFF
		return names.map(function(b) { return dec.decode(b) + '\0'; }).join('');
	});
};
var _FicFs_createDirectory = function(p) { return _FicFs_op(function(fs) { fs.mkdirSync(_FicFs_path(p)); return _Utils_Tuple0; }); };
var _FicFs_createDirectoryAll = function(p)
{
	return _FicFs_op(function(fs) { fs.mkdirSync(_FicFs_path(p), { recursive: true }); return _Utils_Tuple0; });
};
var _FicFs_removeFile = function(p)
{
	return _FicFs_op(function(fs) {
		try { fs.unlinkSync(_FicFs_path(p)); }
		catch (e)
		{
			// MAC-1: for a directory macOS says EPERM; answer EISDIR, as Linux does (fic_fs_unlink in C)
			if (e.code === 'EPERM' && process.platform === 'darwin' && fs.lstatSync(p).isDirectory()) { throw new _FicFs_Fail(6); }
			throw e;
		}
		return _Utils_Tuple0;
	});
};
var _FicFs_removeDirectory = function(p) { return _FicFs_op(function(fs) { fs.rmdirSync(_FicFs_path(p)); return _Utils_Tuple0; }); };
var _FicFs_rename = F2(function(p, q) { return _FicFs_op(function(fs) { fs.renameSync(_FicFs_path(p), _FicFs_path(q)); return _Utils_Tuple0; }); });
