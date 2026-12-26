// Firmiana JS-c1 (docs/JS-VECTOR-DESIGN.md sections 1 to 4): the built-in `Vector` (overlay/Vector.elm) on JavaScript, kind `any`; JS-c2 adds
// the typed kinds (runtime/fmn_vector_kind.js, one instance per kind).
//
// A vector is a HANDLE (_FmnVec, one class, one shape). The newest version of a family is the ROOT: it holds the buffer `a` (here a plain
// Array). Every other version has `a === null`, a link `p` to a newer handle of the same family and one undo entry: `i >= 0` with `x` the
// old element at index i, or a BLOCK entry `i = -(start + 1)` with `x` an Array of the old slots from `start` (append). Every handle
// keeps its own length `n`. Content(h) is the root's buffer with the entries along h, h.p, .. applied newest first, cut to h.n; it never
// changes. Pointers run from old to new only, so an unreachable version and its entry are garbage.
//
// An update (set, swap, push, append) on the root stores in place: a new root handle takes the buffer and the old handle gets the entry
// that undoes the store. An update or read of an old version first REROOTS it (iteratively: the buffer moves along the path, each step
// swapping one entry and leaving the inverse entry behind). The root's budget `w` (max(64, n), one more per pushed element) pays for
// rerooting; a reroot farther than the budget FLATTENS instead: the version gets a copy of the buffer with the path's entries applied
// and becomes the root of a new family (the old family is untouched), so alternating reads of two distant versions stay amortized O(1)
// per element copied.
//
// An `any` buffer is a JavaScript Array, which grows in place: push and append never start a new family. A typed buffer (JS-c2,
// fmn_vector_kind.js) has a capacity: a full one moves to a fresh buffer of twice the size, a new family.
//
// The kernels below are those of kind `any`: the ones polymorphic code calls, and the fallback of every typed kernel. They work on a
// vector of every kind (they keep its kind: push, append, filter, slice and the sorts give a vector of the argument's kind). A version of length 0 never stores into its buffer (push and append on it start a new family), so the shared `empty` is
// never part of another family.
//
// Rules every kernel keeps (the reviewer's invariants of section 3): no kernel holds a buffer across a call into Elm code (callbacks may
// touch any version of the same family and reroot it, so the buffer is fetched again after each call, `_FmnVec_buf`); an update first
// calls the Elm code it needs, then allocates, then only stores; sorts work on a copy. `==` and `Debug.toString` see the content only:
// Elm's _Utils_eqHelp and _Debug_toAnsiString are wrapped below (as fmn_sized.js wraps the printer for a bigint).

function _FmnVec(k, a, n, p, i, x, w, c)
{
	this.k = k;     // the kind: _FmnVec_any (a plain Array) or a typed kind (fmn_vector_kind.js)
	this.a = a;     // the buffer (root) or null
	this.n = n;     // this version's length
	this.p = p;     // a newer handle (null on the root)
	this.i = i;     // the undo entry: index, or -(start + 1) for a block
	this.x = x;     // the old element, or an Array of old elements
	this.w = w;     // the reroot budget (root only)
	this.c = c;     // (JS-c4, JS-c5) the derivation budget: the stores a version derived from this one may still take before a cut
}

// a kind: `mk(c)` a buffer of capacity c, `show` the element printer of Debug.toString (null: Elm's). The typed kinds (JS-c2) are the
// instances of runtime/fmn_vector_kind.js.
var _FmnVec_any = { name: 'any', mk: function(c) { return []; }, show: null, bytes: 8 };

// (JS-c5) the derivation budget of a new family: max(64, ceil(capacity * element bytes / 64)), so the undo entries a version keeps
// alive hold about as many bytes as its buffer (docs/JS-VECTOR-DESIGN.md section 6)
function _FmnVec_budget(k, a)
{
	var c = Math.ceil(a.length * k.bytes / 64);
	return c > 64 ? c : 64;
}

// a vector of kind k holding the elements of the Array or typed array xs (a fresh buffer)
function _FmnVec_fromArray(k, xs)
{
	var n = xs.length, a = k.mk(n);
	for (var i = 0; i < n; i++) { a[i] = xs[i]; }
	return _FmnVec_new(k, a, n);
}

function _FmnVec_new(k, a, n)
{
	return new _FmnVec(k, a, n, null, 0, undefined, n > 64 ? n : 64, _FmnVec_budget(k, a));
}

// the buffer of h, h made the root first; makes no call into Elm code
function _FmnVec_buf(h)
{
	return h.a !== null ? h.a : _FmnVec_reroot(h);
}

function _FmnVec_reroot(h)
{
	var path = [], r = h, d, a, j, c, t, s, xs, q;
	while (r.a === null) { path.push(r); r = r.p; }
	d = path.length;
	a = r.a;
	if (d > r.w)
	{
		// flatten: h becomes the root of a copy; older handles that link to h still read their content through it
		a = a.slice();
		for (j = d - 1; j >= 0; j--)
		{
			c = path[j];
			if (c.i >= 0) { a[c.i] = c.x; }
			else { s = -c.i - 1; xs = c.x; for (q = 0; q < xs.length; q++) { a[s + q] = xs[q]; } }
		}
		h.a = a; h.p = null; h.i = 0; h.x = undefined; h.w = a.length > 64 ? a.length : 64; h.c = _FmnVec_budget(h.k, a);
		return a;
	}
	var w = r.w - d;
	for (j = d - 1; j >= 0; j--)
	{
		// c.p === r: apply c's entry, r keeps the inverse one and links to c, the buffer moves to c
		c = path[j];
		if (c.i >= 0) { t = a[c.i]; a[c.i] = c.x; r.x = t; }
		else { s = -c.i - 1; xs = c.x; for (q = 0; q < xs.length; q++) { t = a[s + q]; a[s + q] = xs[q]; xs[q] = t; } r.x = xs; }
		r.i = c.i; r.p = c; r.a = null;
		c.a = a; c.p = null; c.i = 0; c.x = undefined;
		r = c;
	}
	h.w = w;        // (JS-c5) h keeps its own derivation budget `c`: it does not move with the buffer
	return a;
}

// the new version of the root v (buffer a) with x at index i (i <= v.n) and length n: allocate, then only stores.
// (JS-c4) The FAMILY CUT: `c` is a per-version derivation budget (JS-c5): a new version gets v.c - 1, so every version is at most c0
// stores from its family's first version (c0 = _FmnVec_budget). When v.c is 0 the new version is the root of a new family, a copy of
// the buffer, and v is left as it is (the root of the old family, with its buffer); a held version reaches at most 2 * c0 handles of
// its family (up to the common ancestor, then down). An exhausted version (c = 0) copies on every update of it (S1, section 6).
function _FmnVec_store(v, a, i, x, n)
{
	if (v.c <= 0) { a = a.slice(); a[i] = x; return _FmnVec_new(v.k, a, n); }
	var r = new _FmnVec(v.k, a, n, null, 0, undefined, v.w, v.c - 1);
	v.a = null; v.p = r; v.i = i; v.x = a[i];
	a[i] = x;
	return r;
}

// a copy of the content
function _FmnVec_content(v)
{
	return _FmnVec_buf(v).slice(0, v.n);
}

// the index rule of Array.slice (fmn_vector_index): a negative index counts from the end, both ends are clamped
function _FmnVec_index(i, len)
{
	if (i < 0) { i += len; return i < 0 ? 0 : i; }
	return i > len ? len : i;
}


// POWERSORT (runtime/fmn_sort.h fmn_ps_sort_inl, the same comparisons in the same order): natural runs (a strictly descending one
// reversed), extended to the minimum run by binary insertion, merged in the order of the boundary powers. Stable. `gt(x, y)` is true when
// x > y strictly; it may call Elm code, so it sorts a private Array.

function _FmnVec_minrun(n)
{
	var r = 0;
	while (n >= 64) { r |= n & 1; n = Math.floor(n / 2); }
	return n + r;
}

function _FmnVec_power(n, s1, e1, s2, e2)
{
	var nn = 2 * n, a = s1 + e1, b = s2 + e2, k = 0, da, db;
	for (;;)
	{
		k++; a *= 2; b *= 2;
		da = a >= nn; db = b >= nn;
		if (da !== db) { return k; }
		if (da) { a -= nn; b -= nn; }
	}
}

function _FmnVec_insertion(v, lo, start, hi, gt)
{
	for (var i = start; i < hi; i++)
	{
		var l = lo, r = i, tmp, m, q;
		if (i > lo && !gt(v[i - 1], v[i])) { continue; }
		tmp = v[i];
		while (l < r) { m = l + Math.floor((r - l) / 2); if (gt(v[m], tmp)) { r = m; } else { l = m + 1; } }
		for (q = i; q > l; q--) { v[q] = v[q - 1]; }
		v[l] = tmp;
	}
}

function _FmnVec_extend(v, n, s, minrun, gt)
{
	var e = s + 1, lo, hi, t, end;
	if (e < n)
	{
		if (gt(v[s], v[e]))
		{
			lo = s;
			e++;
			while (e < n && gt(v[e - 1], v[e])) { e++; }
			hi = e - 1;
			while (lo < hi) { t = v[lo]; v[lo] = v[hi]; v[hi] = t; lo++; hi--; }
		}
		else
		{
			e++;
			while (e < n && !gt(v[e - 1], v[e])) { e++; }
		}
	}
	if (e - s < minrun)
	{
		end = s + minrun;
		if (end > n) { end = n; }
		_FmnVec_insertion(v, s, e, end, gt);
		e = end;
	}
	return e;
}

function _FmnVec_merge(v, lo, mid, hi, gt)
{
	var a = mid - lo, b = hi - mid, i, j, k, t, scr;
	if (!gt(v[mid - 1], v[mid])) { return; }
	if (a <= b)
	{
		scr = v.slice(lo, mid);
		i = 0; j = mid; k = lo;
		while (i < a && j < hi)
		{
			if (gt(scr[i], v[j])) { v[k] = v[j]; j++; }
			else { v[k] = scr[i]; i++; }
			k++;
		}
		while (i < a) { v[k++] = scr[i++]; }
	}
	else
	{
		scr = v.slice(mid, hi);
		i = mid - 1; t = b - 1; k = hi - 1;
		while (i >= lo && t >= 0)
		{
			if (gt(v[i], scr[t])) { v[k] = v[i]; i--; }
			else { v[k] = scr[t]; t--; }
			k--;
		}
		for (j = 0; j <= t; j++) { v[lo + j] = scr[j]; }
	}
}

function _FmnVec_powersort(v, gt)
{
	var n = v.length, sb = [], sp = [], b1, e1, b2, e2, p, minrun;
	if (n < 2) { return; }
	minrun = _FmnVec_minrun(n);
	b1 = 0;
	e1 = _FmnVec_extend(v, n, 0, minrun, gt);
	while (e1 < n)
	{
		b2 = e1; e2 = _FmnVec_extend(v, n, b2, minrun, gt);
		p = _FmnVec_power(n, b1, e1, b2, e2);
		while (sp.length > 0 && sp[sp.length - 1] > p) { sp.pop(); _FmnVec_merge(v, sb[sb.length - 1], b1, e1, gt); b1 = sb.pop(); }
		sb.push(b1); sp.push(p);
		b1 = b2; e1 = e2;
	}
	while (sb.length > 0) { sp.pop(); _FmnVec_merge(v, sb[sb.length - 1], b1, e1, gt); b1 = sb.pop(); }
}

function _FmnVec_gtCompare(x, y) { return _Utils_cmp(x, y) > 0; }

function _FmnVec_gtOrder(f) { return function(x, y) { return A2(f, x, y) === $elm$core$Basics$GT; }; }


// THE KERNELS OF KIND `any` (Firmiana.JsVector: one per kernel function of overlay/Vector.elm, and the Elm-written loops; each also takes a
// typed vector)

var _FmnVec_any_empty = _FmnVec_new(_FmnVec_any, [], 0);

function _FmnVec_any_withCapacity(n) { return _FmnVec_new(_FmnVec_any, [], 0); }

function _FmnVec_any_length(v) { return v.n; }

function _FmnVec_any_isEmpty(v) { return v.n === 0; }

function _FmnVec_any_singleton(x) { return _FmnVec_new(_FmnVec_any, [x], 1); }

var _FmnVec_any_unsafeGet = F2(function(i, v) { return _FmnVec_buf(v)[i]; });

var _FmnVec_any_get = F2(function(i, v)
{
	return 0 <= i && i < v.n ? $elm$core$Maybe$Just(_FmnVec_buf(v)[i]) : $elm$core$Maybe$Nothing;
});

function _FmnVec_set(i, x, v)
{
	return 0 <= i && i < v.n ? _FmnVec_store(v, _FmnVec_buf(v), i, x, v.n) : v;
}

var _FmnVec_any_set = F3(_FmnVec_set);
var _FmnVec_any_unsafeSet = _FmnVec_any_set;

var _FmnVec_any_update = F3(function(i, f, v)
{
	if (!(0 <= i && i < v.n)) { return v; }
	var y = f(_FmnVec_buf(v)[i]);
	return _FmnVec_set(i, y, v);
});

function _FmnVec_swap(i, j, v)
{
	if (!(0 <= i && i < v.n && 0 <= j && j < v.n) || i === j) { return v; }
	var a = _FmnVec_buf(v), xi = a[i], xj = a[j];
	var r = _FmnVec_store(v, a, i, xj, v.n);
	return _FmnVec_store(r, r.a, j, xi, v.n);     // r.a: a cut gives r a copy
}

var _FmnVec_any_swap = F3(_FmnVec_swap);
var _FmnVec_any_unsafeSwap = _FmnVec_any_swap;

var _FmnVec_any_push = F2(function(x, v)
{
	var n = v.n, a, b, r;
	if (n === 0) { a = v.k.mk(1); a[0] = x; return _FmnVec_new(v.k, a, 1); }
	a = _FmnVec_buf(v);
	if (n < a.length || v.k === _FmnVec_any)
	{
		r = _FmnVec_store(v, a, n, x, n + 1);
		r.w++;
		return r;
	}
	b = v.k.mk(2 * n);
	b.set(a.subarray(0, n));
	b[n] = x;
	return _FmnVec_new(v.k, b, n + 1);
});

var _FmnVec_any_append = F2(function(x, y)
{
	if (y.n === 0) { return x; }
	var ys = _FmnVec_content(y);              // first: x and y may be versions of one family
	if (x.n === 0) { return _FmnVec_fromArray(x.k, ys); }
	var a = _FmnVec_buf(x), n = x.n, m = ys.length, old, b, q, r;
	if (x.k !== _FmnVec_any && n + m > a.length)
	{
		b = x.k.mk(2 * (n + m));
		b.set(a.subarray(0, n));
		for (q = 0; q < m; q++) { b[n + q] = ys[q]; }
		return _FmnVec_new(x.k, b, n + m);
	}
	if (x.c < m)                               // (JS-c4) the family cut, as in _FmnVec_store; (JS-c5) m elements count m stores
	{
		b = a.slice();
		for (q = 0; q < m; q++) { b[n + q] = ys[q]; }
		return _FmnVec_new(x.k, b, n + m);
	}
	old = a.slice(n, n + m);
	while (old.length < m) { old.push(undefined); }
	r = new _FmnVec(x.k, a, n + m, null, 0, undefined, x.w + m, x.c - m);
	x.a = null; x.p = r; x.i = -n - 1; x.x = old;
	for (q = 0; q < m; q++) { a[n + q] = ys[q]; }
	return r;
});

var _FmnVec_any_slice = F3(function(from, to, v)
{
	var n = v.n, s = _FmnVec_index(from, n), e = _FmnVec_index(to, n);
	if (e < s) { e = s; }
	return _FmnVec_new(v.k, _FmnVec_buf(v).slice(s, e), e - s);
});

function _FmnVec_any_fromList(xs)
{
	var a = _List_toArray(xs);
	return _FmnVec_new(_FmnVec_any, a, a.length);
}

function _FmnVec_any_toList(v)
{
	var a = _FmnVec_buf(v), out = _List_Nil;
	for (var i = v.n - 1; i >= 0; i--) { out = _List_Cons(a[i], out); }
	return out;
}

function _FmnVec_any_toIndexedList(v)
{
	var a = _FmnVec_buf(v), out = _List_Nil;
	for (var i = v.n - 1; i >= 0; i--) { out = _List_Cons(_Utils_Tuple2(i, a[i]), out); }
	return out;
}

var _FmnVec_any_repeat = F2(function(n, x)
{
	var a = [];
	for (var i = 0; i < n; i++) { a.push(x); }
	return _FmnVec_new(_FmnVec_any, a, a.length);
});

var _FmnVec_any_initialize = F2(function(n, f)
{
	var a = [];
	for (var i = 0; i < n; i++) { a.push(f(i)); }
	return _FmnVec_new(_FmnVec_any, a, a.length);
});

var _FmnVec_any_map = F2(function(f, v)
{
	var n = v.n, out = [];
	for (var i = 0; i < n; i++) { out.push(f(_FmnVec_buf(v)[i])); }
	return _FmnVec_new(_FmnVec_any, out, n);
});

var _FmnVec_any_indexedMap = F2(function(f, v)
{
	var n = v.n, out = [];
	for (var i = 0; i < n; i++) { out.push(A2(f, i, _FmnVec_buf(v)[i])); }
	return _FmnVec_new(_FmnVec_any, out, n);
});

var _FmnVec_any_foldl = F3(function(f, acc, v)
{
	var n = v.n;
	for (var i = 0; i < n; i++) { acc = A2(f, _FmnVec_buf(v)[i], acc); }
	return acc;
});

var _FmnVec_any_foldr = F3(function(f, acc, v)
{
	for (var i = v.n - 1; i >= 0; i--) { acc = A2(f, _FmnVec_buf(v)[i], acc); }
	return acc;
});

// as Array.filter: the function is called from the last element to the first
var _FmnVec_any_filter = F2(function(f, v)
{
	var keep = [], x;
	for (var i = v.n - 1; i >= 0; i--) { x = _FmnVec_buf(v)[i]; if (f(x)) { keep.push(x); } }
	keep.reverse();
	return v.k === _FmnVec_any ? _FmnVec_new(v.k, keep, keep.length) : _FmnVec_fromArray(v.k, keep);
});

function _FmnVec_any_sort(v)
{
	if (v.n < 2) { return v; }
	var a = _FmnVec_content(v);
	_FmnVec_powersort(a, _FmnVec_gtCompare);
	return _FmnVec_new(v.k, a, a.length);
}

var _FmnVec_any_sortWith = F2(function(f, v)
{
	if (v.n < 2) { return v; }
	var a = _FmnVec_content(v);
	_FmnVec_powersort(a, _FmnVec_gtOrder(f));
	return _FmnVec_new(v.k, a, a.length);
});

// the indices that sort the keys (stable), a vector of kind f64 (Firmiana.JsVector emits that kind with this kernel)
function _FmnVec_any_sortPerm(v)
{
	var keys = _FmnVec_content(v), idx = [];
	for (var i = 0; i < keys.length; i++) { idx.push(i); }
	_FmnVec_powersort(idx, function(i, j) { return _Utils_cmp(keys[i], keys[j]) > 0; });
	return _FmnVec_fromArray(_FmnVec_f64, idx);
}

var _FmnVec_any_sortIdx = _FmnVec_any_sortWith;


// `==` and Debug.toString see the content only. Function declarations are hoisted, so this holds wherever the Utils and Debug kernels
// stand in the output; a wrapper calls the global again for the elements (a vector of vectors).
if (typeof _Utils_eqHelp !== 'undefined')
{
	var _FmnVec_eqElm = _Utils_eqHelp;
	_Utils_eqHelp = function(x, y, depth, stack)
	{
		if (!(x instanceof _FmnVec)) { return _FmnVec_eqElm(x, y, depth, stack); }
		if (x === y) { return true; }
		if (x.n !== y.n) { return false; }
		var xs = _FmnVec_content(x);
		for (var i = 0; i < xs.length; i++)
		{
			if (!_Utils_eqHelp(xs[i], _FmnVec_buf(y)[i], depth + 1, stack)) { return false; }
		}
		return true;
	};
}

if (typeof _Debug_toAnsiString !== 'undefined')
{
	var _FmnVec_debugElm = _Debug_toAnsiString;
	_Debug_toAnsiString = function(ansi, value)
	{
		if (!(value instanceof _FmnVec)) { return _FmnVec_debugElm(ansi, value); }
		// the element printer of the kind (f32: as C prints a Float32), else Elm's
		var xs = _FmnVec_content(value), show = value.k.show, out = [];
		for (var i = 0; i < xs.length; i++) { out.push(show !== null ? show(ansi, xs[i]) : _Debug_toAnsiString(ansi, xs[i])); }
		return _Debug_ctorColor(ansi, 'Vector') + _Debug_fadeColor(ansi, '.fromList') + ' [' + out.join(',') + ']';
	};
}
