# The red-black tree of Morphic bench_rbtree.mor (based on Koka's rbtree-ck.kk), as common/src/RbTree.fmn: the same
# constructors and the same order of the cases.
Color : [Red, Black]

RbTree := [Leaf, Node(Color, RbTree, I64, Bool, RbTree)].{
	fold : RbTree, a, (I64, Bool, a -> a) -> a
	fold = |t, b, f|
		match t {
			Leaf => b
			Node(_, l, k, v, r) => fold(r, f(k, v, fold(l, b, f)), f)
		}

	balance1 : I64, Bool, RbTree, RbTree -> RbTree
	balance1 = |kv, vv, t, s|
		match s {
			Leaf => Leaf
			Node(_, Node(Red, l, kx, vx, r1), ky, vy, r2) => Node(Red, Node(Black, l, kx, vx, r1), ky, vy, Node(Black, r2, kv, vv, t))
			Node(_, l1, ky, vy, Node(Red, l2, kx, vx, r)) => Node(Red, Node(Black, l1, ky, vy, l2), kx, vx, Node(Black, r, kv, vv, t))
			Node(_, l, ky, vy, r) => Node(Black, Node(Red, l, ky, vy, r), kv, vv, t)
		}

	balance2 : RbTree, I64, Bool, RbTree -> RbTree
	balance2 = |t, kv, vv, s|
		match s {
			Leaf => Leaf
			Node(_, Node(Red, l, kx1, vx1, r1), ky, vy, r2) => Node(Red, Node(Black, t, kv, vv, l), kx1, vx1, Node(Black, r1, ky, vy, r2))
			Node(_, l1, ky, vy, Node(Red, l2, kx2, vx2, r2)) => Node(Red, Node(Black, t, kv, vv, l1), ky, vy, Node(Black, l2, kx2, vx2, r2))
			Node(_, l, ky, vy, r) => Node(Black, t, kv, vv, Node(Red, l, ky, vy, r))
		}

	is_red : RbTree -> Bool
	is_red = |t|
		match t {
			Node(Red, _, _, _, _) => Bool.True
			_ => Bool.False
		}

	ins : RbTree, I64, Bool -> RbTree
	ins = |t, kx, vx|
		match t {
			Leaf => Node(Red, Leaf, kx, vx, Leaf)
			Node(Red, a, ky, vy, b) =>
				if (kx < ky) {
					Node(Red, ins(a, kx, vx), ky, vy, b)
				} else if (kx == ky) {
					Node(Red, a, kx, vx, b)
				} else {
					Node(Red, a, ky, vy, ins(b, kx, vx))
				}
			Node(Black, a, ky, vy, b) =>
				if (kx < ky) {
					if (is_red(a)) {
						balance1(ky, vy, b, ins(a, kx, vx))
					} else {
						Node(Black, ins(a, kx, vx), ky, vy, b)
					}
				} else if (kx == ky) {
					Node(Black, a, kx, vx, b)
				} else if (is_red(b)) {
					balance2(a, ky, vy, ins(b, kx, vx))
				} else {
					Node(Black, a, ky, vy, ins(b, kx, vx))
				}
		}

	set_black : RbTree -> RbTree
	set_black = |t|
		match t {
			Node(_, l, k, v, r) => Node(Black, l, k, v, r)
			_ => t
		}

	insert : RbTree, I64, Bool -> RbTree
	insert = |t, k, v|
		if (is_red(t)) set_black(ins(t, k, v)) else ins(t, k, v)

	modulo : I64, I64 -> I64
	modulo = |a, b| a - b * (a // b)
}
