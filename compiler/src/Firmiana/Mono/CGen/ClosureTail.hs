{-# OPTIONS_GHC -Wall #-}
{-# LANGUAGE PatternGuards #-}
module Firmiana.Mono.CGen.ClosureTail
  ( viaOut
  , outClones
  , outSignature
  , outWrapper
  , outCall
  , storeOut
  , entryInto
  , entryReturn
  , entryBody
  , testedReturn
  )
  where


-- CLO-FIX1 (docs/notes/CLO-REVIEW.md, finding 2): calls of function values in tail position, with a result that is a C struct (CLO-RET).
--
-- A struct of more than 16 bytes comes back in memory, and neither GCC nor clang makes a jump of a call with such a result, also not of
-- `return f(..);`. So continuation passing needed stack at every step. Results of that size (`viaOut`) are written to a place that the
-- caller gives instead; a function that is itself called so hands its own place on, and then the call is a jump:
--
--   static void f12_k_o(.., T *fmn_out)                      the body: `*fmn_out = ..; return;`, and in tail position
--     if (c->rsig == N) { ((void (*)(.., T *))c->fnr)(f, a0, .., fmn_out); return; }
--   static inline T f12_k(..) { T r; f12_k_o(.., &r); return r; }      for the calls of every other place
--
-- `outClones`: the functions with this form: those that typed entries call, those that end in a call of a function value with such a
-- result, and those that end in a call of one of these. No typed entry in the program: none, and the C is that of before.
--
-- Smaller results are returned in registers: `return fnr(..)` inside the test is enough for them.
--
-- A call that consumes the function value is a jump to `ownr` when nobody else holds the closure (the entry frees it). Otherwise the
-- closure is dropped after the call, which stays a call: something else holds it too, or it has no `ownr` (nothing captured, no twin).
-- So does a call that borrows the function value from a variable that the caller drops afterwards (its `let r = f x in drop f; r`).


import Control.Monad.State.Strict (gets)
import Data.Char (isAlphaNum)
import qualified Data.List as List
import qualified Data.Map.Strict as Map
import qualified Data.Set as Set

import Firmiana.Mono.Class
import Firmiana.Mono.Ir
import Firmiana.Mono.Layout (classType, leavesOf)
import qualified Firmiana.Mono.MtMode as MtMode

import Firmiana.Mono.CGen.Base (G(..), CG, Info(..), emit, indented, fresh, isFunction)
import Firmiana.Mono.CGen.CText (functionName, parameters)



-- WHICH FUNCTIONS


-- | a struct of more than 16 bytes: the C ABIs return it in memory
viaOut :: Class -> Bool
viaOut c =
  case c of
    CStruct _ -> List.foldl' place 0 (leavesOf c) > (16 :: Int)
    _ -> False
  where
    place off leaf = let a = size leaf in ((off + a - 1) `div` a) * a + a
    size leaf = case leaf of { CRef -> 8; CI64 -> 8; CF64 -> 8; CU32 -> 4; _ -> 1 }


-- | from the functions that the typed entries call, and the typed entries of the program (ClosureRet.signatures, ClosureSlots.signatures)
outClones :: Info -> [MDef] -> Map.Map (Int, Class) Int -> Map.Map (Int, Int) Int -> Set.Set CloneId
outClones info entered rets slots
  | null seeds && null enders = Set.empty
  | otherwise = grow (Set.fromList (seeds ++ enders))
  where
    clones = iClones info
    seeds = [ mdClone d | d <- entered, viaOut (mdResult d) ]
    large = [ (mdClone d, maybe [] ends (mdBody d)) | d <- Map.elems clones, isFunction d, viaOut (mdResult d) ]
    enders = [ c | (c, es) <- large, any typedCall es ]
    grow s =
      let s' = Set.union s (Set.fromList [ c | (c, es) <- large, or [ Set.member g s | Just g <- map callee es ] ])
      in if Set.size s' == Set.size s then s else grow s'
    types = Set.fromList (map snd (Map.keys slots))
    classes = Set.fromList (map snd (Map.keys rets))
    typedCall e =
      case callee e of
        Just u | Just ty <- Map.lookup u (scUnflat (iSlots info)) -> Set.member ty types
        Just c | Just d <- Map.lookup c clones, isFunction d -> False
        _ -> case mNode e of { MCall _ _ -> Set.member (mRep e) classes; _ -> False }
    callee e = case mNode e of { MCall (MExpr _ (MGlobal c)) _ -> Just c; _ -> Nothing }


-- | the expressions whose value a body returns (as CGen.Functions.genRet)
ends :: MExpr -> [MExpr]
ends e =
  case mNode e of
    MIf bs f -> concatMap (ends . snd) bs ++ ends f
    MCase _ bs -> concatMap (ends . snd) bs
    MDup _ b -> ends b
    MDrop _ b -> ends b
    MUnpack _ _ _ b -> ends b
    MSpec _ _ _ _ b -> ends b
    MFreeTok _ b -> ends b
    MLetVal _ _ b -> ends b
    MSeq _ b -> ends b
    _ -> [e]



-- THEIR TEXT


outName :: MDef -> String
outName d = functionName d ++ "_o"


outSignature :: Info -> MDef -> String
outSignature info d =
  "static void " ++ outName d ++ "(" ++ List.intercalate ", " ([ t ++ " " ++ n | (t, n) <- parameters info d ] ++ [classType (mdResult d) ++ " *fmn_out"]) ++ ")"


-- | the function under its own name, for a caller that wants the struct as a value
outWrapper :: Info -> MDef -> [String]
outWrapper info d =
  [ "static inline FMN_ALWAYS_INLINE " ++ res ++ " " ++ functionName d ++ "(" ++ (if null ps then "void" else List.intercalate ", " [ t ++ " " ++ n | (t, n) <- ps ]) ++ ") {"
  , "  " ++ res ++ " fmn_r;"
  , "  " ++ outCall d (map snd ps) "&fmn_r"
  , "  return fmn_r;"
  , "}" ]
  where
    ps = parameters info d
    res = classType (mdResult d)


outCall :: MDef -> [String] -> String -> String
outCall d args place =
  outName d ++ "(" ++ List.intercalate ", " (args ++ [place]) ++ ");"


-- | the value goes to the caller's place. What a function returned is copied field by field: GCC would copy it with 16 byte loads over the
-- 8 byte stores of the function called (see CGen.ClosureSlots.returned)
storeOut :: Class -> String -> CG ()
storeOut cls v
  | ("(" ++ classType cls ++ "){") `List.isPrefixOf` v = emit ("*fmn_out = " ++ v ++ ";")
  | all (\ch -> isAlphaNum ch || ch == '_') v = fields v
  | otherwise =
      do  r <- fresh "ro"
          emit (classType cls ++ " " ++ r ++ " = " ++ v ++ ";")
          fields r
  where
    fields r =
      case cls of
        CStruct fs -> mapM_ (\(i, _) -> emit ("fmn_out->f" ++ show i ++ " = " ++ r ++ ".f" ++ show i ++ ";")) (zip [0 :: Int ..] fs)
        _ -> emit ("*fmn_out = " ++ r ++ ";")



-- THE TYPED ENTRIES


-- | the call of a typed entry (`field`: fnr or ownr) of the code `c`, its struct put in the variable `r`
entryInto :: Class -> String -> String -> String -> [String] -> String -> String
entryInto cls c field h ws r
  | viaOut cls = entryOut cls c field h ws ("&" ++ r)
  | otherwise = r ++ " = " ++ entryText cls c field h ws ++ ";"


entryOut :: Class -> String -> String -> String -> [String] -> String -> String
entryOut cls c field h ws place =
  "((void (*)(fmn_ref" ++ concatMap (const ", fmn_word") ws ++ ", " ++ classType cls ++ " *))" ++ c ++ "->" ++ field ++ ")(" ++ List.intercalate ", " (h : ws ++ [place]) ++ ");"


entryText :: Class -> String -> String -> String -> [String] -> String
entryText cls c field h ws =
  "((" ++ classType cls ++ " (*)(fmn_ref" ++ concatMap (const ", fmn_word") ws ++ "))" ++ c ++ "->" ++ field ++ ")(" ++ List.intercalate ", " (h : ws) ++ ")"


-- | the result type of a typed entry and its last parameter
entryReturn :: Class -> (String, String)
entryReturn cls
  | viaOut cls = ("void ", ", " ++ classType cls ++ " *fmn_out")
  | otherwise = (classType cls ++ " ", "")


-- | the end of a typed entry that writes its result to `fmn_out`: the call of `d`, then the drops of the arguments that `d` borrows
entryBody :: MDef -> [String] -> [String] -> CG ()
entryBody d args drops =
  do  outs <- gets gOuts
      if Set.member (mdClone d) outs
        then emit (outCall d args "fmn_out")
        else storeOut (mdResult d) (functionName d ++ "(" ++ List.intercalate ", " args ++ ")")
      mapM_ emit drops


-- | ClosureRet.testedCall where nothing comes after it: the statements return when the closure has the typed entry, and the text is what to
-- return else. `inPlace` is ClosureRet.testedCall, for a value of the program with a result that goes to a place: it has none
testedReturn :: (Bool -> Class -> Int -> String -> [String] -> CG String -> CG String) -> Bool -> Class -> Int -> String -> [String] -> CG String -> CG String
testedReturn inPlace own cls sig h ws fallback =
  do  mt <- gets gMt
      toOut <- gets gRetOut
      if viaOut cls && not toOut then inPlace own cls sig h ws fallback else
        do  c <- fresh "cc"
            let unique = h ++ "->tag == FMN_TAG_CLOSURE && " ++ MtMode.rcIsOne mt h ++ " && " ++ c ++ "->ownr != 0"
                jump field = if toOut then "{ " ++ entryOut cls c field h ws "fmn_out" ++ " return; }" else "return " ++ entryText cls c field h ws ++ ";"
                thenDrop
                  | toOut = emit (entryOut cls c "fnr" h ws "fmn_out") >> emit ("fmn_drop(" ++ h ++ ");") >> emit "return;"
                  | otherwise =
                      do  r <- fresh "cr"
                          emit (classType cls ++ " " ++ r ++ " = " ++ entryText cls c "fnr" h ws ++ ";")
                          emit ("fmn_drop(" ++ h ++ ");")
                          emit ("return " ++ r ++ ";")
            emit ("const fmn_code *" ++ c ++ " = FMN_CLO(" ++ h ++ ")->code;")
            if own
              then
                do  emit ("if (" ++ c ++ "->rsig == " ++ show sig ++ "u) {")
                    indented (emit ("if (" ++ unique ++ ") " ++ jump "ownr") >> thenDrop)
                    emit "}"
              else emit ("if (" ++ c ++ "->rsig == " ++ show sig ++ "u) " ++ jump "fnr")
            fallback
