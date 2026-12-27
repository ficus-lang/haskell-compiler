{-# OPTIONS_GHC -Wall #-}
{-# LANGUAGE PatternGuards #-}
module Firmiana.Mono.CGen.ClosureRet
  ( Sigs
  , signatures
  , sigOf
  , descriptor
  , boxEntry
  , testedCall
  , entryCall
  )
  where


-- CLO-RET slice 1 (docs/notes/CLO-RET.md): a closure whose result is a tuple or a record also has a typed entry that returns
-- the C struct, and a call of a function value with such a result tests for it:
--
--   fmn_code { fn, arity, own, rsig, fnr, ownr }       (without counts: { fn, arity, rsig, fnr }; runtime/fmn_rt.h, always)
--
--   if (c->rsig == N) s = ((T (*)(fmn_ref, fmn_word, ..))c->fnr)(f, a0, ..);   else   s = the struct out of fmn_ap<n>'s box
--
-- `rsig` numbers the pairs (arity, result class) for which the program has both a closure with such a result and a call of a
-- function value that expects it; 0 (every other initialiser) means no typed entry. Equal numbers mean one C type. `fn` is
-- the box of `fnr` by construction (boxEntry), so both ways give the same value. Arguments stay fmn_word.
--
-- A program without such a pair gets the program text of before, byte for byte; so does every program with FIRMIANA_NO_CLORET=1.
-- (The fields are in the runtime text of every program; initialisers that stop at `own` leave them 0.)


import Control.Monad.State.Strict (gets)
import qualified Data.List as List
import qualified Data.Map.Strict as Map
import qualified Data.Set as Set
import System.Environment (lookupEnv)
import System.IO.Unsafe (unsafePerformIO)

import Firmiana.Mono.Class
import Firmiana.Mono.Ir
import Firmiana.Mono.Layout
import qualified Firmiana.Mono.MtMode as MtMode

import Firmiana.Mono.CGen.Base (G(..), CG, emit, indented, fresh, isFunction)
import Firmiana.Mono.CGen.Values (adaptOwn)


-- | the typed entries of a program: (number of arguments, result class) to rsig
type Sigs = Map.Map (Int, Class) Int


{-# NOINLINE cloRetOn #-}
cloRetOn :: Bool
cloRetOn = unsafePerformIO (fmap (/= Just "1") (lookupEnv "FIRMIANA_NO_CLORET"))


-- the arity limit of the closure runtime (Closures.maxArity): longer closures are chains, which have no typed entry
maxTyped :: Int
maxTyped = 9


-- | a result that is returned as a C struct: a tuple or record of at most 8 words (the limit of rule 2, Firmiana.Mono.Unbox)
typedResult :: Class -> Bool
typedResult c =
  case c of
    CStruct (_ : _) -> (List.foldl' place 0 (leavesOf c) + 7) `div` 8 <= (8 :: Int)
    _ -> False
  where
    place off leaf = let a = sizeOfLeaf leaf in ((off + a - 1) `div` a) * a + a
    sizeOfLeaf leaf =
      case leaf of
        CRef -> 8
        CI64 -> 8
        CF64 -> 8
        CU32 -> 4
        _ -> 1


-- | from the clones used as values and from all clones: the pairs with both a closure and a call
signatures :: Map.Map CloneId MDef -> [MDef] -> [MDef] -> Sigs
signatures clones closures defs
  | not cloRetOn = Map.empty
  | Set.null offered = Map.empty
  | otherwise = Map.fromList (zip (Set.toList (Set.intersection offered wanted)) [1 ..])
  where
    offered = Set.fromList [ (n, mdResult d) | d <- closures, let n = length (mdParams d), n <= maxTyped, typedResult (mdResult d) ]
    wanted = Set.fromList [ s | d <- defs, Just b <- [mdBody d], s <- calls b [] ]
    calls e acc =
      let rest = foldr calls acc (children e)
      in case unknownArgs e of
           Just args | typedResult (mRep e), length args <= maxTyped -> (length args, mRep e) : rest
           _ -> rest
    -- the arguments of a call of a function value (CGen.Expr: genExpr and `firmiana:applyOwn`)
    unknownArgs e =
      case mNode e of
        MCall (MExpr _ (MKernel "firmiana:applyOwn" _)) (_ : args) -> Just args
        MCall (MExpr _ (MKernel _ _)) _ -> Nothing
        MCall (MExpr _ (MCtor _ _ _)) _ -> Nothing
        MCall (MExpr _ (MGlobal c)) args
          | Just d <- Map.lookup c clones, isFunction d, length args == length (mdParams d) -> Nothing
        MCall _ args -> Just args
        _ -> Nothing


sigOf :: Int -> Class -> Sigs -> Maybe Int
sigOf n c = Map.lookup (n, c)


-- | the static `fmn_code` of a closure; `own` is "0" or the second entry; `typed` the rsig and the typed entries
descriptor :: Bool -> String -> String -> Int -> String -> Maybe (Int, String, String) -> String
descriptor rcMode name fn arity own typed =
  "static const fmn_code " ++ name ++ " = { " ++ ptr fn ++ ", " ++ show arity ++ "u" ++ (if rcMode then ", " ++ own else "")
  ++ rest ++ " };"
  where
    ptr f = "(void (*)(void))" ++ f
    rest =
      case typed of
        Nothing -> ""
        Just (sig, fnr, ownr) ->
          ", " ++ show sig ++ "u, " ++ ptr fnr ++ (if rcMode then ", " ++ (if ownr == "0" then "0" else ptr ownr) else "")


-- | the entry `name` of the uniform ABI: the typed entry `typedName`, its struct put in a box (so `fn` = box of `fnr`); `cellBy`: the C
-- function that makes the cell of slots (CLO-RET 2, CGen.ClosureSlots)
boxEntry :: Maybe String -> String -> String -> Int -> Class -> CG ()
boxEntry cellBy name typedName n res =
  do  let as = [ "a" ++ show i | i <- [0 .. n - 1] ]
      emit ("static fmn_word " ++ name ++ "(fmn_ref self" ++ concatMap (", fmn_word " ++) as ++ ") {")
      indented $
        do  r <- fresh "rs"
            emit (classType res ++ " " ++ r ++ " = " ++ typedName ++ "(self" ++ concatMap (", " ++) as ++ ");")
            box <- maybe (adaptOwn res CRef r) (\f -> return (f ++ "(" ++ r ++ ")")) cellBy
            emit ("return fmn_w_p(" ++ box ++ ");")
      emit "}"


-- | the call of a typed entry (`field`: fnr or ownr) of the code `c`
entryCall :: Class -> String -> String -> String -> [String] -> String
entryCall cls c field h ws =
  "((" ++ classType cls ++ " (*)(fmn_ref" ++ concatMap (const ", fmn_word") ws ++ "))" ++ c ++ "->" ++ field ++ ")(" ++ List.intercalate ", " (h : ws) ++ ")"


-- | a call of the function value `h` (a variable) with the argument words `ws`, expecting the struct `cls`: the typed entry if the closure
-- has it, else `fallback` (the call of before). `own`: the call consumes the function value (fmn_ap<n>_own).
testedCall :: Bool -> Class -> Int -> String -> [String] -> CG String -> CG String
testedCall own cls sig h ws fallback =
  do  mt <- gets gMt
      r <- fresh "cr"
      c <- fresh "cc"
      let call field = entryCall cls c field h ws
      emit (classType cls ++ " " ++ r ++ ";")
      emit ("const fmn_code *" ++ c ++ " = FMN_CLO(" ++ h ++ ")->code;")
      emit ("if (" ++ c ++ "->rsig == " ++ show sig ++ "u) {")
      indented $
        if own
          then
            -- as fmn_ap<n>_own: a closure nobody else holds gives its captured values away, else it is dropped after the call
            do  emit ("if (" ++ h ++ "->tag == FMN_TAG_CLOSURE && " ++ MtMode.rcIsOne mt h ++ " && " ++ c ++ "->ownr != 0) " ++ r ++ " = " ++ call "ownr" ++ ";")
                emit ("else { " ++ r ++ " = " ++ call "fnr" ++ "; fmn_drop(" ++ h ++ "); }")
          else emit (r ++ " = " ++ call "fnr" ++ ";")
      emit "} else {"
      indented $
        do  v <- fallback
            emit (r ++ " = " ++ v ++ ";")
      emit "}"
      return r
