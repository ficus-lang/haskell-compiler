// fmn_lazy.js -- Firmiana LAZY-1b: the JavaScript kernels of the `Lazy` module (overlay/Lazy.elm; docs/LAZY-DESIGN.md), the twin of
// runtime/fmn_lazy.h. Emitted once by the JavaScript generator (Firmiana.JsOverlay, row `Lazy`) in a program that reaches a kernel of the
// overlay; each kernel definition becomes `var $author$project$Lazy$<name> = _FmnLazy_<name>;`.
// A cell is a closure, so elm/core's kernels treat it as a function, as the C twin does by rule: `==` of two different cells is the
// crash of `==` on functions (after the identity test), Debug.toString prints <function>. The cell keeps its state in the closure:
// 0 the thunk is there, 1 it is being forced (forcing it again is the crash), 2 the value is there (the thunk is let go).

var _FmnLazy_crashText = 'Lazy.lazyValue: the value was needed while it was being computed (its thunk forces itself)';

function _FmnLazy_makeLazy(thunk)
{
	var state = 0, value;
	return function() {
		if (state === 2) return value;
		if (state === 1) throw new Error(_FmnLazy_crashText);
		state = 1;
		value = thunk(_Utils_Tuple0);
		thunk = null;
		state = 2;
		return value;
	};
}

function _FmnLazy_lazyValue(cell)
{
	return cell();
}
