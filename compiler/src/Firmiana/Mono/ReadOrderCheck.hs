{-# OPTIONS_GHC -Wall #-}
{-# LANGUAGE PatternGuards #-}
module Firmiana.Mono.ReadOrderCheck
  ( readOrderCheck
  )
  where


-- READ-ORDER (docs/notes/READ-ORDER.md): the independent checker of Firmiana.Mono.ReadOrder. It believes nothing of what the pass says and
-- shares no code with it but the name of a moved read (`_ro<N>`). For every clone that the pass changed:
--
--   1. each moved read, the value of a `let _ro<N>`, is total: it gives a value whenever it is evaluated, and does nothing else (no
--      crash, no loop, no effect, no Debug, no mutable cell). `unsafeGet i v` counts only under a test that says 0 <= i < length v;
--   2. it is used exactly once in the body of its `let`, at a place that is evaluated whenever the body is: so it was computed before
--      too, and once;
--      A PATH (fields of a variable and nothing else, NEST-1) may be used more than once and in a branch: it is a load that cannot fail,
--      and it is still computed once;
--   3. no variable that it reads is bound again between the `let` and that place: it means the same there;
--   4. a moved read may have an earlier one in it (`if _ro0 > 3 then length v else 0`), but only one whose `let` is around it: never itself,
--      nor a later one. The reads go back from the last to the first, so each step is that of 1 to 3 for one `let`;
--   5. with every moved read put back at its place, the clone is the one that the pass was given, node by node, but for the evaluation of
--      a variable or a path for nothing (`MSeq r b` is `b`, NEST-1) and the second name of a variable (`let x = y in b` is b with y for x):
--      `normal` takes both away in both programs, from the inside out, since one can bring out the other.
--
-- From 5 the program is the old one but for the moment at which the reads are evaluated, and from 1 to 4 that moment cannot be seen.
-- That the value read is still alive at the `let`, and what is consumed after it, is the affair of Firmiana.Mono.RcCheck: it checks the
-- counts of the result. Runs in every compile with counts, and with the faults of Firmiana.Mono.ReadOrderFault.


import qualified Data.List as List
import qualified Data.Map.Strict as Map

import Firmiana.Mono.Class
import Firmiana.Mono.Free (freeVars, patVars)
import Firmiana.Mono.Ir
import qualified Firmiana.Mono.Sized as Sized


type Clones = Map.Map CloneId MDef
type Captured = Map.Map CloneId [(String, Class)]


-- | the errors in the changed clones (empty: every read may be where it is). `caps`: the captured variables of the given clones
readOrderCheck :: Captured -> [MDef] -> Map.Map CloneId MDef -> [String]
readOrderCheck caps before changed =
  [ "rc check: " ++ mdName d ++ ": read order: " ++ err | (c, d) <- Map.toList changed, Left err <- [checkClone (Map.lookup c byId) d] ]
  where
    byId = Map.fromList [ (mdClone d, d) | d <- before ]
    checkClone old new =
      case (fmap mdBody old, mdBody new) of
        (Just (Just b), Just b') ->
          if any isMoved (bound b) then Left "the program already has a variable with the name of a moved read"
          else if not (null (lost new b')) then Left ("the captured variable " ++ concat (take 1 (lost new b')) ++ " is used no more")
          else
            do  back <- putBack byId caps [] b'
                if same (normal caps b) (normal caps back) then Right () else Left "with the reads put back it is not the program that was given"
        _ -> Left "a clone that was not there, or had no body"
    -- FIX-PVSCOPE: a lifted function keeps every captured variable. The counts are inserted with `caps`, and its twin (Firmiana.Mono.Twin),
    -- which may hand the variable to another function, must capture what it captures: the closure object is laid out once for both
    lost d b = let used = freeVars caps b in [ n | (n, _) <- Map.findWithDefault [] (mdClone d) caps, Map.notMember n used ]


isMoved :: String -> Bool
isMoved = List.isPrefixOf "_ro"


-- every variable that is bound in the expression
bound :: MExpr -> [String]
bound e =
  (case mNode e of
     MLetVal x _ _ -> [x]
     MCase _ bs -> concatMap (patVars . fst) bs
     MLam ps _ -> map fst ps
     _ -> [])
  ++ concatMap bound (children e)


-- PUTTING THE READS BACK

-- | `scope`: the moved reads around the expression
putBack :: Clones -> Captured -> [String] -> MExpr -> Either String MExpr
putBack clones caps scope e =
  case mNode e of
    MLetVal x r b
      | isMoved x ->
          if x `elem` scope then Left (x ++ " is bound twice")
          else if any isMoved (bound r) then Left (x ++ " has the binding of a moved read in it")
          else if any (\n -> isMoved n && n `notElem` scope) (Map.keys (freeVars caps r)) then Left (x ++ " reads itself or a later moved read")
          else if not (isTotal clones [] [] r) then Left (x ++ " is not a read that always gives a value and does nothing else")
          else
            do  b' <- putBack clones caps (x : scope) b
                (n, b'') <- place caps x r (Map.keys (freeVars caps r)) b'
                if n == 1 || (n > 1 && isPath r) then Right b'' else Left (x ++ " is used " ++ show n ++ " times")
    _ -> fmap (rebuild e) (mapM (putBack clones caps scope) (children e))


-- | the expression with the read in the place of its variable, and how many there were. `names`: the variables of the read
place :: Captured -> String -> MExpr -> [String] -> MExpr -> Either String (Int, MExpr)
place caps x r names = go
  where
    go e =
      case mNode e of
        MLocal n | n == x -> if mRep e == mRep r then Right (1, r) else Left (x ++ " is used at another class")
        MCall h [a, b] | isLazy h -> do { (n, a') <- go a; (m, b') <- sometimes b; Right (n + m, e { mNode = MCall h [a', b'] }) }
        MIf ((c, b) : rest) f ->
          do  (n, c') <- go c
              rs <- mapM sometimes (b : f : concat [ [p, q] | (p, q) <- rest ])
              case map snd rs of
                b' : f' : others -> Right (n + sum (map fst rs), e { mNode = MIf ((c', b') : pairs others) f' })
                _ -> Left "a chain of conditions without an end"
        MCase s bs ->
          do  (n, s') <- go s
              -- the branch of a match that has one is always evaluated
              rs <- mapM (\(p, b) -> (if null (drop 1 bs) then go b else sometimes b) >>= under (patVars p)) bs
              Right (n + sum (map fst rs), e { mNode = MCase s' (zip (map fst bs) (map snd rs)) })
        MLetVal y v b ->
          do  (n, v') <- go v
              (m, b') <- go b >>= under [y]
              Right (n + m, e { mNode = MLetVal y v' b' })
        MLam _ b -> do { _ <- never b; Right (0, e) }
        _ ->
          do  rs <- mapM go (children e)
              Right (sum (map fst rs), rebuild e (map snd rs))
    sometimes b = if isPath r then go b else never b >>= \b' -> Right (0, b')
    -- what stands in the scope of these variables
    under vs (m, b) =
      case [ y | m > 0, y <- vs, y `elem` names ] of
        [] -> Right (m, b)
        y : _ -> Left (y ++ " is bound again between " ++ x ++ " and its use")
    never b = if Map.member x (freeVars caps b) then Left (x ++ " is used where it is not always evaluated") else Right b


-- | fields of a variable: a load, which cannot fail
isPath :: MExpr -> Bool
isPath e =
  case mNode e of
    MAccess r _ _ -> isVar r || isPath r
    _ -> False
  where
    isVar r = case mNode r of { MLocal _ -> True; _ -> False }


isLazy :: MExpr -> Bool
isLazy h =
  case mNode h of
    MKernel k _ -> k `elem` ["elm/core:Basics.and", "elm/core:Basics.or"]
    _ -> False


-- | the node with other sub-expressions, in the order of `children`
rebuild :: MExpr -> [MExpr] -> MExpr
rebuild e kids =
  case (mNode e, kids) of
    (MCall _ _, h : as) -> e { mNode = MCall h as }
    (MLam ps _, [b]) -> e { mNode = MLam ps b }
    (MIf bs _, _) -> e { mNode = MIf (pairs (take (2 * length bs) kids)) (last kids) }
    (MLetVal x _ _, [v, b]) -> e { mNode = MLetVal x v b }
    (MSeq _ _, [a, b]) -> e { mNode = MSeq a b }
    (MCase _ bs, s : as) -> e { mNode = MCase s (zip (map fst bs) as) }
    (MAccess _ f i, [r]) -> e { mNode = MAccess r f i }
    (MUpdate _ fs, r : vs) -> e { mNode = MUpdate r (zip (map fst fs) vs) }
    (MRecord fs, vs) -> e { mNode = MRecord (zip (map fst fs) vs) }
    (MTuple _, vs) -> e { mNode = MTuple vs }
    (MList _, vs) -> e { mNode = MList vs }
    _ -> e                               -- a leaf (the nodes of the Rc pass do not occur before it: `same` refuses them)


pairs :: [MExpr] -> [(MExpr, MExpr)]
pairs es =
  case es of
    c : b : rest -> (c, b) : pairs rest
    _ -> []


-- THE SAME EXPRESSION

same :: MExpr -> MExpr -> Bool
same a b =
  mRep a == mRep b && sameNode (mNode a) (mNode b) && sameAll (children a) (children b)


-- | the expression without evaluations for nothing and without second names. The parts first: `let x = MSeq r y in b` has a second name only
-- when `r` is away, and an evaluation `MSeq r b` is for nothing only when what is left of `r` is a variable or a path
normal :: Captured -> MExpr -> MExpr
normal caps e = oneName caps (evaluated (rebuild e (map (normal caps) (children e))))


-- | without a second name at the top: b with y for x in the place of `let x = y in b`, where nothing in b binds x or y again and no
-- function in it captures x, and every use of x has the class that y is read at. Both programs go through it: a name that stays, stays in both
oneName :: Captured -> MExpr -> MExpr
oneName caps e =
  case mNode e of
    MLetVal x (MExpr k (MLocal y)) b
      | x /= y, not (any (`elem` [x, y]) (bound b)), not (captures b), atClass b -> swap b
      where
        captures z = case mNode z of { MGlobal c -> x `elem` map fst (Map.findWithDefault [] c caps); _ -> any captures (children z) }
        atClass z = case mNode z of { MLocal n | n == x -> mRep z == k; _ -> all atClass (children z) }
        swap z = case mNode z of { MLocal n | n == x -> z { mNode = MLocal y }; _ -> rebuild z (map swap (children z)) }
    _ -> e


-- | without the evaluation of a variable or a path for nothing in front
evaluated :: MExpr -> MExpr
evaluated e =
  case mNode e of
    MSeq r b | mRep b == mRep e, isPath r || nothing r -> evaluated b
    _ -> e
  where
    nothing r = case mNode r of { MLocal _ -> True; _ -> False }


sameAll :: [MExpr] -> [MExpr] -> Bool
sameAll xs ys =
  case (xs, ys) of
    ([], []) -> True
    (x : xs', y : ys') -> same x y && sameAll xs' ys'
    _ -> False


-- the nodes without their sub-expressions
sameNode :: MNode -> MNode -> Bool
sameNode x y =
  case (x, y) of
    (MLit a, MLit b) -> sameLit a b
    (MLocal a, MLocal b) -> a == b
    (MGlobal a, MGlobal b) -> a == b
    (MKernel a k, MKernel b l) -> a == b && k == l
    (MCtor a t k, MCtor b u l) -> a == b && t == u && k == l
    (MCall _ _, MCall _ _) -> True
    (MLam ps _, MLam qs _) -> ps == qs
    (MIf _ _, MIf _ _) -> True
    (MLetVal a _ _, MLetVal b _ _) -> a == b
    (MSeq _ _, MSeq _ _) -> True
    (MCase _ ps, MCase _ qs) -> samePats (map fst ps) (map fst qs)
    (MAccess _ f i, MAccess _ g j) -> f == g && i == j
    (MUpdate _ fs, MUpdate _ gs) -> map fst fs == map fst gs
    (MRecord fs, MRecord gs) -> map fst fs == map fst gs
    (MTuple _, MTuple _) -> True
    (MList _, MList _) -> True
    _ -> False


-- a NaN is not equal to itself: floats are the same when they print the same
sameLit :: MLit -> MLit -> Bool
sameLit a b =
  case (a, b) of
    (LFloat x, LFloat y) -> show x == show y
    _ -> a == b


samePats :: [MPat] -> [MPat] -> Bool
samePats ps qs =
  case (ps, qs) of
    ([], []) -> True
    (p : ps', q : qs') -> samePat p q && samePats ps' qs'
    _ -> False


samePat :: MPat -> MPat -> Bool
samePat p q =
  mpRep p == mpRep q &&
  case (mpNode p, mpNode q) of
    (PWild, PWild) -> True
    (PVar a, PVar b) -> a == b
    (PLit a, PLit b) -> sameLit a b
    (PCtor a t xs, PCtor b u ys) -> a == b && t == u && samePats xs ys
    (PRecord a, PRecord b) -> a == b
    (PTuple xs, PTuple ys) -> samePats xs ys
    (PCons a b, PCons c d) -> samePat a c && samePat b d
    (PNil, PNil) -> True
    (PAlias a v, PAlias b w) -> v == w && samePat a b
    _ -> False


-- TOTAL

-- | `callers`: the functions whose bodies are being looked at (one that comes again may loop); `known`: the tests that hold here
isTotal :: Clones -> [CloneId] -> [MExpr] -> MExpr -> Bool
isTotal clones callers known e =
  case mNode e of
    MLit _ -> True
    MLocal _ -> True
    MGlobal c -> maybe False ((== Value) . mdKind) (Map.lookup c clones)
    MCtor _ _ _ -> True
    MAccess r _ _ -> here r
    MRecord fs -> all (here . snd) fs
    MTuple xs -> all here xs
    MLetVal x v b -> here v && isTotal clones callers (forget [x]) b
    MCase s bs -> here s && and [ isTotal clones callers (forget (patVars p)) b | (p, b) <- bs ]
    MIf bs f -> here f && and [ here c && isTotal clones callers (conjuncts c ++ known) b | (c, b) <- bs ]
    MCall h args ->
      all here args &&
      case mNode h of
        MCtor _ _ _ -> True
        MKernel "elm/core:Vector.unsafeGet" _ -> inRange args
        MKernel k _ -> harmless k (map mRep args) || (k `elem` ["elm/core:Basics.modBy", "elm/core:Basics.remainderBy"] && any positive (take 1 args))
        MGlobal c
          | c `elem` callers -> False
          | otherwise ->
              case Map.lookup c clones of
                Just d | mdKind d == Function, length (mdParams d) == length args, Just b <- mdBody d
                       , all (`elem` map fst (mdParams d)) (Map.keys (freeVars Map.empty b)) -> isTotal clones (c : callers) [] b
                _ -> False
        _ -> False
    _ -> False
  where
    here = isTotal clones callers known
    forget names = [ k | k <- known, not (any (`Map.member` freeVars Map.empty k) names) ]
    -- one known test says that the index is not negative, another that it is below the length of this vector
    inRange args =
      case args of
        [i, v] -> (nonNegative i || any (saysNotNegative i) known) && any (saysBelow i v) known
        _ -> False
    positive x = case mNode x of { MLit (LInt k) -> k > 0; _ -> False }
    nonNegative x = case mNode x of { MLit (LInt k) -> k >= 0; _ -> False }
    saysNotNegative i t =
      case test t of
        Just ("le", a, b) -> nonNegative a && same b i
        Just ("ge", a, b) -> nonNegative b && same a i
        _ -> False
    saysBelow i v t =
      case test t of
        Just ("lt", a, b) -> same a i && isLengthOf v b
        Just ("gt", a, b) -> same b i && isLengthOf v a
        _ -> False
    isLengthOf v x =
      case mNode x of
        MCall (MExpr _ (MKernel "elm/core:Vector.length" _)) [w] -> same v w
        _ -> False
    test t =
      case mNode t of
        MCall (MExpr _ (MKernel k _)) [a, b] | Just op <- List.stripPrefix "elm/core:Basics." k -> Just (op, a, b)
        _ -> Nothing


conjuncts :: MExpr -> [MExpr]
conjuncts c =
  case mNode c of
    MCall (MExpr _ (MKernel "elm/core:Basics.and" _)) [a, b] -> conjuncts a ++ conjuncts b
    _ -> [c]


-- | the kernels that a moved read may call: they read their arguments and compute a number, a Bool or an Order
harmless :: String -> [Class] -> Bool
harmless k classes =
  k `elem` ["elm/core:Vector.length", "elm/core:Elm.JsArray.length", "elm/core:String.length", "elm/core:Char.toCode", "elm/core:Char.fromCode"]
  || case Sized.parseKernelId k of
       Just (_, op) -> op `elem` ["fromInt", "toInt", "toFloat", "neg"] || arithmetic op || bits op || compares op
       Nothing ->
         case List.stripPrefix "elm/core:Basics." k of
           -- `//` by 0 is 0
           Just op -> op `elem` ["fdiv", "idiv", "negate", "toFloat", "round", "floor", "ceiling", "truncate", "not", "and", "or", "xor"] || arithmetic op || compares op
           Nothing -> maybe False bits (List.stripPrefix "elm/core:Bitwise." k)
  where
    arithmetic op = op `elem` ["add", "sub", "mul"]
    bits op = op `elem` ["and", "or", "xor", "complement", "shiftLeftBy", "shiftRightBy", "shiftRightZfBy"]
    -- only of numbers, characters and constants: of functions it crashes
    compares op = op `elem` ["eq", "neq", "lt", "le", "gt", "ge", "compare"] && all small classes
    small c =
      case c of
        CRef -> False
        CStruct _ -> False
        _ -> True
