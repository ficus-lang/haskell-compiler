// fmn_utf8.js -- Firmiana: the JavaScript twin of runtime/fmn_utf8.h, the kernels of the overlay module Utf8 (overlay/Utf8.fmn,
// docs/notes/UTF8.md). Emitted after fmn_vector.js (Firmiana.JsOverlay, with the chunk of the kind u8). A String is UTF-16: TextEncoder
// writes a half character (a lone surrogate) as U+FFFD and two halves that fit together as one character, as the C runtime does.

// the bytes of a Vector Word8 as a Uint8Array without a copy when it has the kind u8 (a plain Array of the kind any is copied)
function _FmnU8_bytes(v)
{
	var a = _FmnVec_buf(v), n = v.n;
	return a instanceof Uint8Array ? a.subarray(0, n) : Uint8Array.from(n === a.length ? a : a.slice(0, n));
}

// 0, or -1 - the offset of the first byte that does not start a valid UTF-8 sequence (fmn_utf_scan's rules; C gives the units instead
// of 0: a JavaScript string counts its own)
function _FmnU8_scan(v)
{
	var b = _FmnU8_bytes(v), n = b.length, i = 0, c, x;
	while (i < n)
	{
		c = b[i];
		if (c < 0x80) { i++; continue; }
		if (c >= 0xC2 && c <= 0xDF)
		{
			if (n - i < 2 || (b[i + 1] & 0xC0) !== 0x80) { return -1 - i; }
			i += 2;
		}
		else if (c >= 0xE0 && c <= 0xEF)
		{
			if (n - i < 3) { return -1 - i; }
			x = b[i + 1];
			if ((x & 0xC0) !== 0x80 || (b[i + 2] & 0xC0) !== 0x80 || (c === 0xE0 && x < 0xA0) || (c === 0xED && x >= 0xA0)) { return -1 - i; }
			i += 3;
		}
		else if (c >= 0xF0 && c <= 0xF4)
		{
			if (n - i < 4) { return -1 - i; }
			x = b[i + 1];
			if ((x & 0xC0) !== 0x80 || (b[i + 2] & 0xC0) !== 0x80 || (b[i + 3] & 0xC0) !== 0x80 || (c === 0xF0 && x < 0x90) || (c === 0xF4 && x >= 0x90)) { return -1 - i; }
			i += 4;
		}
		else { return -1 - i; }
	}
	return 0;
}

// ignoreBOM: a U+FEFF at the start stays, as in C (without it TextDecoder takes it away)
var _FmnU8_dec = null;
var _FmnU8_fromScanned = F2(function(units, v)
{
	if (_FmnU8_dec === null) { _FmnU8_dec = new TextDecoder('utf-8', { ignoreBOM: true }); }
	return _FmnU8_dec.decode(_FmnU8_bytes(v));
});

var _FmnU8_enc = null;
function _FmnU8_encode(s)
{
	if (_FmnU8_enc === null) { _FmnU8_enc = new TextEncoder(); }
	var b = _FmnU8_enc.encode(s);
	return _FmnVec_new(_FmnVec_u8, b, b.length);
}
