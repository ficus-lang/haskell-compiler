{-# OPTIONS_GHC -Wall #-}
{-# LANGUAGE PatternGuards #-}
module Firmiana.Mono.BorrowGrow
  ( growOwned
  , structParts
  )
  where


-- STR-4, slices 3 and 4 (docs/notes/STR-4.md): the parameters whose text a function's result appends to, or prepends to:
--
--   \x acc -> acc ++ x                       acc
--   wrap s = "(" ++ s ++ ")"                 s
--   concat strings = join "" strings         strings
--   \x ( s, n ) -> ( s ++ x, n + 1 )         the tuple (slice 4)
--   \x r -> { s = r.s ++ x, n = r.n + 1 }    r (slice 4)
--
-- Such a parameter is a CANDIDATE for ownership: Firmiana.Mono.Borrow owns it when some call passes a value that dies there
-- (Firmiana.Mono.BorrowCalls, as for the reuse candidates). Then `++` finds an operand that dies in it (Firmiana.Mono.Rc.StrGrow), and the
-- accumulator of a fold grows in place. Without the rule `++` only looks at the parameter, it stays borrowed, and each step copies the text.
-- Where every caller keeps the string the parameter stays borrowed and nothing changes.
--
-- Only an operand of a `++`, or the list of a `String.join`, in a RESULT position of the body counts: a tail position, or (slice 4) a field of a
-- tuple or a record there, or the value of a `let` whose variable stands in one; also an operand of a `++` that is itself such an operand
-- (`"(" ++ (s ++ ")")`). A text that the same `++` reads in its other operand is left alone: it would have two owners at the append and be
-- copied anyway. What the elements of a list literal are is no question: the list owns them.
--
-- Slice 4: the operand may be a PART of a parameter that is a C struct (a tuple, a triple, a record): a variable of a pattern on it, or a field
-- read from it, through structs only. (A part of a heap cell is not taken: the cell has its own count.) The Rc pass takes an owned struct
-- apart (`MUnpack`), and the part is then an owned variable like any other. The update `{ r | s = r.s ++ x }` never needed the rule: an update
-- consumes its record.
--
-- Slice 4 as well: a parameter, or a part of one, that goes to a candidate of another function in a result position (`\x acc -> step x acc`,
-- `\x ( s, n ) -> step x s n`); hence the rounds. (The ordinary rule, an argument of an owned parameter, does not start by itself: `step`
-- waits for a call that passes an owned value, and this function for `step` to own it.)
--
-- The rule only proposes; the counts follow from the signatures (`mdOwn`), so a wrong answer here costs counts and is never unsound.
-- Switches (Firmiana.Mono.StrAppend): `FIRMIANA_NO_STRGROW_PARTS=1` (slice 4), `FIRMIANA_NO_STRGROW_PARAMS=1` (3 and 4), `FIRMIANA_NO_STRGROW=1`.


import qualified Data.List as List
import qualified Data.Map.Strict as Map
import qualified Data.Set as Set
import Firmiana.Mono.Class
import Firmiana.Mono.Free
import Firmiana.Mono.Ir
import Firmiana.Mono.StrAppend (isStrAppend, isStrJoin, strGrowParamsOn, strGrowPartsOn)


-- | the candidates of every function that has one. `caps`: the captured variables of the clones
growOwned :: Map.Map CloneId [(String, Class)] -> [MDef] -> Map.Map CloneId (Set.Set String)
growOwned caps clones
  | not strGrowParamsOn = Map.empty
  | otherwise = rounds first first
  where
    first = Map.fromList [ (mdClone d, ns) | (d, b) <- bodies, let ns = candidates caps Map.empty d b, not (Set.null ns) ]
    bodies = [ (d, b) | d <- clones, mdKind d == Function, any (asked . snd) (mdParams d), Just b <- [mdBody d] ]
    byId = Map.fromList [ (mdClone d, (d, b)) | (d, b) <- bodies ]
    readers = Map.fromListWith (++) [ (c, [mdClone d]) | strGrowPartsOn, (d, b) <- bodies, c <- Set.toList (Set.fromList (exprRefs b)) ]
    rounds new found
      | Map.null new = found
      | otherwise =
          let taken = Map.mapWithKey positions found
              due = Set.fromList (concat [ Map.findWithDefault [] c readers | c <- Map.keys new ])
              more = Map.fromList [ (c, ns) | c <- Set.toList due, Just (d, b) <- [Map.lookup c byId], let ns = candidates caps taken d b, ns /= Map.findWithDefault Set.empty c found ]
          in rounds more (Map.union more found)
    positions c ns = case Map.lookup c byId of { Just (d, _) -> [ i | (i, (n, _)) <- zip [0 ..] (mdParams d), Set.member n ns ]; Nothing -> [] }


asked :: Class -> Bool
asked c = c == CRef || (strGrowPartsOn && isStruct c && refClass c)


isStruct :: Class -> Bool
isStruct c = case c of { CStruct _ -> True; _ -> False }


-- | the variables of a pattern that are parts of the matched struct, not of a heap cell in it
structParts :: MPat -> [String]
structParts (MPat c node) =
  case node of
    PVar v -> [v]
    PAlias p v -> v : structParts p
    PRecord fs | isStruct c -> [ v | (_, v, _) <- fs ]
    PTuple ps | isStruct c -> concatMap structParts ps
    PCtor _ _ ps | isStruct c -> concatMap structParts ps
    _ -> []


-- | `taken`: the candidates found so far, by position. `open` has the variables that are a parameter or a part of one, with the parameter;
-- one that a binder of the body hides is taken out
candidates :: Map.Map CloneId [(String, Class)] -> Map.Map CloneId [Int] -> MDef -> MExpr -> Set.Set String
candidates caps taken d body0 =
  result (Map.fromList [ (n, n) | (n, c) <- mdParams d, asked c ]) body0
  where
    result open e
      | Map.null open = Set.empty
      | otherwise =
          case mNode e of
            MIf bs f -> Set.unions (result open f : map (result open . snd) bs)
            MCase s bs -> Set.unions [ result (bind (rootOf open s) (structParts p) (List.foldl' (flip (Map.delete . fst)) open (patBinders p))) b | (p, b) <- bs ]
            MLetVal n v b ->
              Set.union (if strGrowPartsOn && inResult n b then result open v else Set.empty)
                        (result (bind (rootOf open v) [n] (Map.delete n open)) b)
            MSeq _ b -> result open b
            MTuple xs | strGrowPartsOn -> Set.unions (map (result open) xs)
            MRecord fs | strGrowPartsOn -> Set.unions (map (result open . snd) fs)
            MCall h args -> call open h args
            _ -> Set.empty
    bind root vs open =
      case root of
        Just p | strGrowPartsOn -> List.foldl' (\m v -> Map.insert v p m) open vs
        _ -> open
    call open h args =
      case (mNode h, args) of
        (MKernel name key, [a, b])
          | isStrAppend name key -> Set.union (operand open b a) (operand open a b)
          | isStrJoin name -> handed open (names' a) b
        (MGlobal c, _)
          | Just is <- Map.lookup c taken ->
              -- for a candidate of another function
              Set.unions [ handed open (\x -> or [ reads' x y | (j, y) <- zip [0 ..] args, j /= i ]) a | (i, a) <- zip [0 ..] args, i `elem` is ]
        _ -> Set.empty
    -- what a consuming parameter or `String.join` gets: a view, or a list literal with views in it (`String.concat [ s, x ]`)
    handed open other a =
      case mNode a of
        MList xs | strGrowPartsOn -> Set.fromList [ p | x <- xs, Just p <- [rootOf open x], not (other x) ]
        _ | Just p <- rootOf open a, not (other a) -> Set.singleton p
        _ -> Set.empty
    names' a x = reads' x a
    operand open other x =
      case mNode x of
        MCall h args
          | [a, b] <- args, MKernel name key <- mNode h, isStrAppend name key -> Set.filter (\p -> not (names p other)) (Set.union (operand open b a) (operand open a b))
          | MGlobal _ <- mNode h -> call open h args
        _ | Just p <- rootOf open x, not (reads' x other) -> Set.singleton p
        _ -> Set.empty
    -- the parameter that a view reads: a variable, or fields of structs
    rootOf open x =
      case mNode x of
        MLocal n -> Map.lookup n open
        MAccess r _ _ | strGrowPartsOn, isStruct (mRep r) -> rootOf open r
        _ -> Nothing
    -- does `e` read what the view `x` reads? Another field of the same struct is no matter: the Rc pass takes the struct apart first
    reads' x e =
      case pathOf x of
        (n, []) -> names n e
        path@(n, _) -> names n e && sameField path e
    sameField path@(n, is) e =
      case pathOf e of
        (m, js) | m == n -> not (differ is js)
        _ -> any (sameField path) (children e)
    differ (i : is) (j : js) = i /= j || differ is js
    differ _ _ = False
    names n e = Map.member n (freeVars caps e)
    -- the variable of a view with the positions of the fields, the outermost struct first; "" for another expression
    pathOf x = go [] x
      where
        go is y =
          case mNode y of
            MLocal n -> (n, is)
            MAccess r _ i -> go (i : is) r
            _ -> ("", is)


-- | does the variable stand in a result position of the expression: is it the result, or a field of a tuple or a record that is?
inResult :: String -> MExpr -> Bool
inResult n e =
  case mNode e of
    MLocal m -> m == n
    MIf bs f -> any (inResult n) (f : map snd bs)
    MCase _ bs -> or [ inResult n b | (p, b) <- bs, n `notElem` map fst (patBinders p) ]
    MLetVal m _ b -> m /= n && inResult n b
    MSeq _ b -> inResult n b
    MTuple xs -> any (inResult n) xs
    MRecord fs -> any (inResult n . snd) fs
    _ -> False
