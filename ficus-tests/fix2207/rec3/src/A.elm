module A exposing (p, q, r)


p rec =
    q { rec | v = rec.v }


q rec =
    Tuple.first ( r rec, rec.w )


r rec =
    p rec
