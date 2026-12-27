{-# OPTIONS_GHC -Wall #-}
{-# LANGUAGE PatternGuards #-}
module Firmiana.Mono.ReadOrderBase
  ( Fx(..)
  , Env
  , Place
  , readName
  , isReadName
  , reads_
  , readsHere
  , overlap
  , placeOf
  , rootOf
  , placed
  , uses
  , consumed
  , consumedAt
  , blank
  , heldBy
  , diesAfter
  , isLazy
  , firstJust
  , total
  )
  where


-- READ-ORDER (docs/notes/READ-ORDER.md) and NEST-1 (docs/notes/NEST-1.md): what Firmiana.Mono.ReadOrder and Firmiana.Mono.NestRead ask of an
-- expression: the places it uses and consumes, and whether it is `total`. The checker, Firmiana.Mono.ReadOrderCheck, uses nothing of this.


import qualified Data.List as List
import qualified Data.Map.Strict as Map
import qualified Data.Set as Set

import Firmiana.Mono.Borrow (OwnCtx, ownedVars, viewRoot)
import Firmiana.Mono.Class
import Firmiana.Mono.Free (patBinders, refClass)
import Firmiana.Mono.Ir
import Firmiana.Mono.IterState (mapNode)
import Firmiana.Mono.Kernel (vectorKernelId)
import qualified Firmiana.Mono.Sized as Sized


-- | the variable of the n-th read that is moved in a clone
readName :: Int -> String
readName n = "_ro" ++ show n


isReadName :: String -> Bool
isReadName = List.isPrefixOf "_ro"


data Fx =
  Fx
    { fxCaps :: Map.Map CloneId [(String, Class)]
    , fxOwn :: OwnCtx
    , fxValues :: Set.Set CloneId            -- the clones that are values
    , fxTotal :: Set.Set CloneId             -- the functions without captured variables whose body is total
    , fxReaders :: Set.Set CloneId           -- those of them that ask for a length or look into a value
    , fxNest :: Bool                         -- NEST-1 (Firmiana.Mono.NestRead): the fields next to a boxed inner record, within one expression
    , fxLets :: Bool                         -- NEST-1: the reads after a `let` or a match whose value consumes
    }


-- | does the expression contain a read that is worth moving: a length, or a `case` on a variable (`Array.length` is one)?
reads_ :: Fx -> MExpr -> Bool
reads_ fx e = readsHere fx e || any (reads_ fx) (children e)


readsHere :: Fx -> MExpr -> Bool
readsHere fx e =
  case mNode e of
    MKernel k _ -> isLength k
    MGlobal c -> Set.member c (fxReaders fx)
    MCase s _ -> heldBy s
    _ -> False


isLength :: String -> Bool
isLength k = k `elem` [vectorKernelId "length", "elm/core:Elm.JsArray.length", "elm/core:String.length"]


-- PLACES

-- A place is a variable or a field of one, as a string: `m` is "m", its field 2 is "m 2", field 0 of that "m 2 0" (no name of a
-- variable has a space). Two places overlap when one is the other or a part of it.
type Place = String


overlap :: Place -> Place -> Bool
overlap a b = a == b || List.isPrefixOf (a ++ " ") b || List.isPrefixOf (b ++ " ") a


placeOf :: MExpr -> Maybe Place
placeOf e =
  case mNode e of
    MLocal n -> Just n
    MAccess r _ i -> fmap (\p -> p ++ " " ++ show i) (placeOf r)
    _ -> Nothing


rootOf :: Place -> String
rootOf = takeWhile (/= ' ')


-- | the expression with each field of a variable as a variable of its own, named by its place
placed :: MExpr -> MExpr
placed e =
  case placeOf e of
    Just p -> e { mNode = MLocal p }
    Nothing -> e { mNode = mapNode placed (mNode e) }


-- | does the expression use the place, a part of it, or what it is a part of?
-- (`any (overlap p) (Map.keys (freeVars caps (placed e)))`, without the map, and only as far as the first use). Places that overlap have the
-- same variable; `hidden`: a variable of this name is bound around, which hides the name but, as in `freeVars`, not a field of it
uses :: Fx -> Place -> MExpr -> Bool
uses fx p = go False
  where
    root = rootOf p
    go :: Bool -> MExpr -> Bool
    go hidden e =
      case mNode e of
        MLocal n -> not hidden && n == root
        MGlobal c -> not hidden && any ((== root) . fst) (Map.findWithDefault [] c (fxCaps fx))
        MAccess r _ _ ->
          case viewRoot r of
            Just n | n /= root -> False
            _ -> case placeOf e of
                   Just q -> overlap p q
                   Nothing -> go hidden r
        MLetVal n v b -> go hidden v || go (hidden || n == root) b
        MCase s bs -> go hidden s || any (\(q, b) -> go (hidden || any ((== root) . fst) (patBinders q)) b) bs
        MLam ps b -> go (hidden || any ((== root) . fst) ps) b
        _ -> any (go hidden) (children e)


-- | the places that the expression consumes
consumed :: Fx -> MExpr -> [Place]
consumed fx e = Set.toList (ownedVars (fxOwn fx) (placed e))


-- | the places that an operand consumes, where it is: a variable that a function only borrows is not consumed. `whole` makes the
-- expression from its operands
consumedAt :: Fx -> ([MExpr] -> MExpr) -> [MExpr] -> MExpr -> [MExpr] -> [Place]
consumedAt fx whole before x rest = filter (\p -> uses fx p x) (consumed fx (whole (map blank before ++ x : map blank rest)))


-- | an expression of the same class that uses nothing
blank :: MExpr -> MExpr
blank y = y { mNode = MLit LUnit }


-- | a reference that the node uses as it is: read (or taken) when the call happens, after all operands
heldBy :: MExpr -> Bool
heldBy e = refClass (mRep e) && viewRoot e /= Nothing


-- the variables in scope that own a count, each with the variable that it is a part or another name of
type Env = Map.Map String (Maybe String)


-- | is the variable of the place gone after the expression, when the uses in `rest` are away? It and everything it is a part of own their
-- counts, and nothing in `after` uses them
diesAfter :: Fx -> Env -> [MExpr] -> [MExpr] -> Place -> Bool
diesAfter fx env after rest p =
  Map.member (rootOf p) env && not (any (uses fx p) after) && parentDies env (Map.findWithDefault Nothing (rootOf p) env)
  where
    parentDies scope parent =
      case parent of
        Nothing -> True
        Just q -> Map.member q scope && not (any (uses fx q) (rest ++ after))
                  && parentDies (Map.delete q scope) (Map.findWithDefault Nothing q scope)


isLazy :: MExpr -> Bool
isLazy h =
  case mNode h of
    MKernel k _ -> k == "elm/core:Basics.and" || k == "elm/core:Basics.or"
    _ -> False


firstJust :: [Maybe a] -> Maybe a
firstJust ms =
  case ms of
    [] -> Nothing
    Just x : _ -> Just x
    Nothing : rest -> firstJust rest


-- TOTAL

-- what the tests around an expression say: the index is not negative; the index is below the length of the vector
data Fact
  = NotNegative String
  | Below String Place
  deriving (Eq)


-- | does the expression give a value whenever it is evaluated, and do nothing else?
total :: Fx -> [Fact] -> MExpr -> Bool
total fx facts e =
  case mNode e of
    MLit _ -> True
    MLocal _ -> True
    MGlobal c -> Set.member c (fxValues fx)
    MCtor _ _ _ -> True
    MCall h args -> callee h args && all (total fx facts) args
    MIf bs f -> all (\(c, b) -> total fx facts c && total fx (factsOf c ++ facts) b) bs && total fx facts f
    MLetVal x v b -> total fx facts v && total fx (without [x]) b
    MCase s bs -> total fx facts s && all (\(p, b) -> total fx (without (map fst (patBinders p))) b) bs
    MAccess r _ _ -> total fx facts r
    MRecord fs -> all (total fx facts . snd) fs
    MTuple xs -> all (total fx facts) xs
    _ -> False
  where
    callee h args =
      case mNode h of
        MCtor _ _ _ -> True
        MGlobal c -> Set.member c (fxTotal fx)
        MKernel k _
          | k == vectorKernelId "unsafeGet", [i, v] <- args, Just ix <- indexText i, Just p <- placeOf v ->
              (NotNegative ix `elem` facts || isNatural i) && Below ix p `elem` facts
          | otherwise -> totalKernel k args
        _ -> False
    -- a name that is bound again is another value
    without names = [ x | x <- facts, not (any (named x) names) ]
    named x n =
      case x of
        NotNegative i -> i == n
        Below i p -> i == n || rootOf p == n


factsOf :: MExpr -> [Fact]
factsOf c =
  case mNode c of
    MCall h [a, b] | MKernel k _ <- mNode h ->
      case k of
        "elm/core:Basics.and" -> factsOf a ++ factsOf b
        "elm/core:Basics.le" -> atLeast b a
        "elm/core:Basics.ge" -> atLeast a b
        "elm/core:Basics.lt" -> below a b
        "elm/core:Basics.gt" -> below b a
        _ -> []
    _ -> []
  where
    atLeast i low = [ NotNegative ix | isNatural low, Just ix <- [indexText i] ]
    below i len =
      case mNode len of
        MCall h [v] | MKernel k _ <- mNode h, k == vectorKernelId "length", Just ix <- indexText i, Just p <- placeOf v -> [Below ix p]
        _ -> []


-- an index that a test can speak of: a variable or a literal
indexText :: MExpr -> Maybe String
indexText i =
  case mNode i of
    MLocal n -> Just n
    MLit (LInt k) -> Just (show k)
    _ -> Nothing


isNatural :: MExpr -> Bool
isNatural i =
  case mNode i of
    MLit (LInt k) -> k >= 0
    _ -> False


-- | the kernels that a read may use: total, without effect, and nothing kept
totalKernel :: String -> [MExpr] -> Bool
totalKernel k args
  | isLength k = True
  | Just op <- List.stripPrefix "elm/core:Basics." k =
      op `elem` ["add", "sub", "mul", "fdiv", "idiv", "negate", "toFloat", "round", "floor", "ceiling", "truncate", "not", "and", "or", "xor"]
      || (op `elem` comparisons && scalars)
      || (op `elem` ["modBy", "remainderBy"] && any (\m -> isNatural m && indexText m /= Just "0") (take 1 args))      -- by a literal
  | Just op <- List.stripPrefix "elm/core:Bitwise." k = op `elem` bitwise
  | Just (_, op) <- Sized.parseKernelId k =
      op `elem` (["add", "sub", "mul", "neg", "fromInt", "toInt", "toFloat"] ++ bitwise) || (op `elem` comparisons && scalars)
  | otherwise = k `elem` ["elm/core:Char.toCode", "elm/core:Char.fromCode"]
  where
    comparisons = ["eq", "neq", "lt", "gt", "le", "ge", "compare"]
    bitwise = ["and", "or", "xor", "complement", "shiftLeftBy", "shiftRightBy", "shiftRightZfBy"]
    -- `==` and `compare` crash on functions, and may walk a large value: only at scalars
    scalars = all (\a -> mRep a `elem` [CI64, CF64, CU32, CEnum, CUnit]) args
