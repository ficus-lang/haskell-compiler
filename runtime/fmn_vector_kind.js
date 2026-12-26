// Firmiana JS-c2 (docs/JS-VECTOR-DESIGN.md sections 1 and 4): the kernels of ONE typed element kind of `Vector`, a template. Firmiana.JsVector
// instantiates it once per kind the program reaches, replacing $K by the kind's name (f64, f32, i8, i16, i32, u8, u16, u32, u64), $T by
// its typed array constructor and $SHOW by its element printer, and emits each instance once, after runtime/fmn_vector.js. Every kind
// gets its own source text, so V8 keeps separate feedback per kind (a kernel shared by three buffer kinds measured 6.4x slower, a factory
// of closures 2.9x).
//
// Firmiana.JsVecElab picks these kernels where the element type is known. A vector built by polymorphic code (a building function at a
// type variable) is of kind `any` (a plain Array) even when its element type is this kind's, so every kernel that reads a vector first
// tests `v.k === _FmnVec_$K` and otherwise takes the `any` kernel (which works on every buffer). The building kernels (and the result
// side of map/indexedMap) make this kind. Elements are stored normalized (fmn_sized.js), so the typed array's own conversion on a
// store is the identity.
//
// A typed buffer has a capacity (`a.length`): push and append store in place on the root while there is room; a full buffer moves to
// a fresh one of twice the capacity, the root of a new family. The rules of fmn_vector.js hold: no buffer is held across a call into
// Elm code, an update calls Elm code first, then allocates, then only stores.

var _FmnVec_$K = { name: '$K', mk: function(c) { return new $T(c); }, show: $SHOW, bytes: $T.BYTES_PER_ELEMENT };

var _FmnVec_$K_empty = _FmnVec_new(_FmnVec_$K, new $T(0), 0);

function _FmnVec_$K_withCapacity(n) { return _FmnVec_new(_FmnVec_$K, new $T(n > 0 ? n : 0), 0); }

function _FmnVec_$K_singleton(x)
{
	var a = new $T(1);
	a[0] = x;
	return _FmnVec_new(_FmnVec_$K, a, 1);
}

var _FmnVec_$K_unsafeGet = F2(function(i, v)
{
	if (v.k !== _FmnVec_$K) { return _FmnVec_any_unsafeGet.f(i, v); }
	return (v.a !== null ? v.a : _FmnVec_reroot(v))[i];
});

var _FmnVec_$K_get = F2(function(i, v)
{
	if (v.k !== _FmnVec_$K) { return _FmnVec_any_get.f(i, v); }
	return 0 <= i && i < v.n ? $elm$core$Maybe$Just((v.a !== null ? v.a : _FmnVec_reroot(v))[i]) : $elm$core$Maybe$Nothing;
});

// the new version of the root v (buffer a) with x at index i (i <= v.n) and length n: allocate, then only stores
function _FmnVec_$K_store(v, a, i, x, n)
{
	if (v.c <= 0) { a = a.slice(); a[i] = x; return _FmnVec_new(_FmnVec_$K, a, n); }     // (JS-c4) the family cut (fmn_vector.js)
	var r = new _FmnVec(_FmnVec_$K, a, n, null, 0, undefined, v.w, v.c - 1);
	v.a = null; v.p = r; v.i = i; v.x = a[i];
	a[i] = x;
	return r;
}

function _FmnVec_$K_set1(i, x, v)
{
	if (!(0 <= i && i < v.n)) { return v; }
	return _FmnVec_$K_store(v, v.a !== null ? v.a : _FmnVec_reroot(v), i, x, v.n);
}

var _FmnVec_$K_set = F3(function(i, x, v)
{
	if (v.k !== _FmnVec_$K) { return _FmnVec_any_set.f(i, x, v); }
	return _FmnVec_$K_set1(i, x, v);
});

var _FmnVec_$K_unsafeSet = _FmnVec_$K_set;

var _FmnVec_$K_update = F3(function(i, f, v)
{
	if (v.k !== _FmnVec_$K) { return _FmnVec_any_update.f(i, f, v); }
	if (!(0 <= i && i < v.n)) { return v; }
	var y = f((v.a !== null ? v.a : _FmnVec_reroot(v))[i]);
	return _FmnVec_$K_set1(i, y, v);
});

var _FmnVec_$K_swap = F3(function(i, j, v)
{
	if (v.k !== _FmnVec_$K) { return _FmnVec_any_swap.f(i, j, v); }
	if (!(0 <= i && i < v.n && 0 <= j && j < v.n) || i === j) { return v; }
	var a = v.a !== null ? v.a : _FmnVec_reroot(v), xi = a[i], xj = a[j];
	var r = _FmnVec_$K_store(v, a, i, xj, v.n);
	return _FmnVec_$K_store(r, r.a, j, xi, v.n);     // r.a: a cut gives r a copy
});

var _FmnVec_$K_unsafeSwap = _FmnVec_$K_swap;

var _FmnVec_$K_push = F2(function(x, v)
{
	if (v.k !== _FmnVec_$K) { return _FmnVec_any_push.f(x, v); }
	var n = v.n, a, b, r;
	if (n === 0) { return _FmnVec_$K_singleton(x); }
	a = v.a !== null ? v.a : _FmnVec_reroot(v);
	if (n < a.length)
	{
		r = _FmnVec_$K_store(v, a, n, x, n + 1);
		r.w++;
		return r;
	}
	// full: a fresh buffer of twice the capacity, a new family
	b = new $T(2 * n);
	b.set(a.subarray(0, n));
	b[n] = x;
	return _FmnVec_new(_FmnVec_$K, b, n + 1);
});

var _FmnVec_$K_append = F2(function(x, y)
{
	if (x.k !== _FmnVec_$K) { return _FmnVec_any_append.f(x, y); }
	if (y.n === 0) { return x; }
	var ys = _FmnVec_content(y);              // first: x and y may be versions of one family
	var n = x.n, m = ys.length, a, b, old, q, r;
	if (n === 0) { b = new $T(m); for (q = 0; q < m; q++) { b[q] = ys[q]; } return _FmnVec_new(_FmnVec_$K, b, m); }
	a = x.a !== null ? x.a : _FmnVec_reroot(x);
	if (n + m > a.length)
	{
		b = new $T(2 * (n + m));
		b.set(a.subarray(0, n));
		for (q = 0; q < m; q++) { b[n + q] = ys[q]; }
		return _FmnVec_new(_FmnVec_$K, b, n + m);
	}
	if (x.c < m)                               // (JS-c4) the family cut (fmn_vector.js); (JS-c5) m elements count m stores
	{
		b = a.slice();
		for (q = 0; q < m; q++) { b[n + q] = ys[q]; }
		return _FmnVec_new(_FmnVec_$K, b, n + m);
	}
	old = a.slice(n, n + m);
	r = new _FmnVec(_FmnVec_$K, a, n + m, null, 0, undefined, x.w + m, x.c - m);
	x.a = null; x.p = r; x.i = -n - 1; x.x = old;
	for (q = 0; q < m; q++) { a[n + q] = ys[q]; }
	return r;
});

var _FmnVec_$K_slice = F3(function(from, to, v)
{
	if (v.k !== _FmnVec_$K) { return _FmnVec_any_slice.f(from, to, v); }
	var n = v.n, s = _FmnVec_index(from, n), e = _FmnVec_index(to, n);
	if (e < s) { e = s; }
	return _FmnVec_new(_FmnVec_$K, (v.a !== null ? v.a : _FmnVec_reroot(v)).slice(s, e), e - s);
});

function _FmnVec_$K_fromList(xs)
{
	var n = 0, l = xs, a, i;
	for (; l.b; l = l.b) { n++; }
	a = new $T(n);
	for (i = 0; xs.b; xs = xs.b) { a[i++] = xs.a; }
	return _FmnVec_new(_FmnVec_$K, a, n);
}

function _FmnVec_$K_toList(v)
{
	if (v.k !== _FmnVec_$K) { return _FmnVec_any_toList(v); }
	var a = v.a !== null ? v.a : _FmnVec_reroot(v), out = _List_Nil;
	for (var i = v.n - 1; i >= 0; i--) { out = _List_Cons(a[i], out); }
	return out;
}

function _FmnVec_$K_toIndexedList(v)
{
	if (v.k !== _FmnVec_$K) { return _FmnVec_any_toIndexedList(v); }
	var a = v.a !== null ? v.a : _FmnVec_reroot(v), out = _List_Nil;
	for (var i = v.n - 1; i >= 0; i--) { out = _List_Cons(_Utils_Tuple2(i, a[i]), out); }
	return out;
}

var _FmnVec_$K_repeat = F2(function(n, x)
{
	var a = new $T(n > 0 ? n : 0);
	for (var i = 0; i < n; i++) { a[i] = x; }
	return _FmnVec_new(_FmnVec_$K, a, a.length);
});

var _FmnVec_$K_initialize = F2(function(n, f)
{
	var a = new $T(n > 0 ? n : 0);
	for (var i = 0; i < n; i++) { a[i] = f(i); }
	return _FmnVec_new(_FmnVec_$K, a, a.length);
});

// the result is of this kind; the argument may be of any kind (the buffer is fetched again after each call)
var _FmnVec_$K_map = F2(function(f, v)
{
	var n = v.n, out = new $T(n);
	for (var i = 0; i < n; i++) { out[i] = f(_FmnVec_buf(v)[i]); }
	return _FmnVec_new(_FmnVec_$K, out, n);
});

var _FmnVec_$K_indexedMap = F2(function(f, v)
{
	var n = v.n, out = new $T(n);
	for (var i = 0; i < n; i++) { out[i] = A2(f, i, _FmnVec_buf(v)[i]); }
	return _FmnVec_new(_FmnVec_$K, out, n);
});

var _FmnVec_$K_foldl = F3(function(f, acc, v)
{
	if (v.k !== _FmnVec_$K) { return _FmnVec_any_foldl.f(f, acc, v); }
	var n = v.n;
	for (var i = 0; i < n; i++) { acc = A2(f, (v.a !== null ? v.a : _FmnVec_reroot(v))[i], acc); }
	return acc;
});

var _FmnVec_$K_foldr = F3(function(f, acc, v)
{
	if (v.k !== _FmnVec_$K) { return _FmnVec_any_foldr.f(f, acc, v); }
	for (var i = v.n - 1; i >= 0; i--) { acc = A2(f, (v.a !== null ? v.a : _FmnVec_reroot(v))[i], acc); }
	return acc;
});

// as Array.filter: the function is called from the last element to the first
var _FmnVec_$K_filter = F2(function(f, v)
{
	if (v.k !== _FmnVec_$K) { return _FmnVec_any_filter.f(f, v); }
	var n = v.n, keep = new $T(n), m = n, x, i;
	for (i = n - 1; i >= 0; i--) { x = (v.a !== null ? v.a : _FmnVec_reroot(v))[i]; if (f(x)) { keep[--m] = x; } }
	return _FmnVec_new(_FmnVec_$K, keep.slice(m), n - m);
});

// x > y as _Utils_cmp orders two numbers (or two bigints): a NaN is greater than everything
function _FmnVec_$K_gt(x, y) { return x !== y && !(x < y); }

function _FmnVec_$K_sort(v)
{
	if (v.k !== _FmnVec_$K) { return _FmnVec_any_sort(v); }
	if (v.n < 2) { return v; }
	var a = _FmnVec_content(v);
	_FmnVec_powersort(a, _FmnVec_$K_gt);
	return _FmnVec_new(_FmnVec_$K, a, a.length);
}

var _FmnVec_$K_sortWith = F2(function(f, v)
{
	if (v.k !== _FmnVec_$K) { return _FmnVec_any_sortWith.f(f, v); }
	if (v.n < 2) { return v; }
	var a = _FmnVec_content(v);
	_FmnVec_powersort(a, _FmnVec_gtOrder(f));
	return _FmnVec_new(_FmnVec_$K, a, a.length);
});

var _FmnVec_$K_sortIdx = _FmnVec_$K_sortWith;
