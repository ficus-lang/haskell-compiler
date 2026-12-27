{-# OPTIONS_GHC -Wall #-}
{-# LANGUAGE PatternGuards #-}
module Firmiana.Mono.Cte
  ( ctePass
  , cteProgram
  , CteOpts(..)
  , verifySuffix
  , isVerifyCopy
  )
  where


-- Firmiana H22-2 (docs/H22-DESIGN.md sections 2.3, 3.1, 3.3): compile time results become residuals.
--
-- After ReprCheck and before KnownAlt, every top level value except `main` that the evaluator (Firmiana.Mono.Eval) finishes is
-- replaced by its RESIDUAL: a closed Mono expression of existing node kinds that builds the same value (note 3.1):
--   * literals (Int, Float, Char, String, Bool as the literal 0 or 1 at class enum, unit), constructor calls, tuples, records, lists;
--   * a closure as `MGlobal` of its lifted clone under `MLetVal`s that bind the variables it captures (the names that
--     Firmiana.Mono.Free.captures gives for the clone); a capture that holds a closure with captures of its own is bound to a
--     temporary first, so that no let is ever in the scope of another let of the same name.
-- A result that holds a closure is used only with FIRMIANA_CTE_CLOSURES=1: Known specialises on the closures it then sees, which made
-- the compiler's own C 20% larger and its build 1.5 GB bigger (docs/notes/H22-2.md); the default leaves such a value as it was.
-- A Vector (H22-3) is the call of `Vector.fromList` with its element key and the list of its elements; CGen.StaticData makes the
-- static vector of that shape (CGen.StaticVector).
--
-- The classes of a residual are not in the evaluator's values; they are derived from the value's shape, the way the specializer
-- assigns them (Firmiana.Mono.Spec.Types.classOfM): Int and every sized integer i64, Float f64, Char u32, Bool enum, unit; strings,
-- lists, closures and constructors with fields are references; a nullary constructor is an enum when its type has only nullary
-- constructors (looked up by name and tag in mpUnions; a name that is ambiguous between an enum and another type is refused); a tuple
-- or a record is a struct whose fields are boxed (a struct inside a struct, a constructor or a list is a reference). The class of the
-- whole residual must be the value's own class (mdResult), and the class of each capture the class the clone reads it at: anything
-- else is refused, and the value stays as it was.
--
-- A result is used only when the strings it would add to the C are within FIRMIANA_CTE_STRINGS bytes (H22-3:
-- Firmiana.Mono.CteStrings), it is within the size budget (FIRMIANA_CTE_BYTES, default 1 MiB: the bytes of the objects it builds, 8 for
-- each header and word, plus the bytes of its strings) and worth it (note 2.3): it holds a reference, or it removes more than a few
-- (3) nodes. A NaN or an infinite Float is refused (`==` has an identity shortcut; a literal of them has no C text).
--
-- Verify mode (FIRMIANA_CTE_VERIFY=1, note 3.3): each replaced value also keeps its original initialiser, as a copy of the clone with
-- a fresh id and the name `NAME@cte-verify` right before it in the initialisation order (the value lists it in its mdNeeds, which
-- keeps every pass from removing it); the C generator (Firmiana.Mono.CGen.StaticData)
-- compares the two at start up and aborts with the value's name when they differ. FIRMIANA_NO_CTE=1 turns the pass (and the static data
-- of the C generator) off. FIRMIANA_CTE_STATS=1 prints the evaluator's lines (Firmiana.Mono.Eval) and one line per value of this pass:
-- `residual NAME BYTES` or `kept NAME: REASON`.


import qualified Data.List as List
import qualified Data.Map.Strict as Map
import qualified Data.Set as Set
import System.Environment (lookupEnv)
import System.IO (hPutStrLn, stderr)

import qualified Firmiana.DevBuild as DevBuild
import Firmiana.Mono.Class (Class(..), Key(..), KeyPart(..))
import Firmiana.Mono.CteStrings (addedBytes, sourceStrings)
import Firmiana.Mono.Eval (Outcome(..), budgetsFromEnv, evalValues, outcomeLines)
import Firmiana.Mono.Eval.Value (Value(..))
import Firmiana.Mono.Free (captures)
import Firmiana.Mono.Ir



-- OPTIONS


data CteOpts =
  CteOpts
    { coVerify :: Bool
    , coBytes :: Int          -- the size budget of one residual
    , coStrings :: Int        -- the string bytes one residual may add to the C
    , coStats :: Bool
    , coClosures :: Bool      -- FIRMIANA_CTE_CLOSURES=1: a result that holds a closure is used too (off by default)
    }


-- | the name of the copy that keeps a value's original initialiser in verify mode
verifySuffix :: String
verifySuffix = "@cte-verify"


isVerifyCopy :: MDef -> Bool
isVerifyCopy d = verifySuffix `List.isSuffixOf` mdName d


-- | the pass with the switches of the environment; the evaluator's lines and this pass's lines with FIRMIANA_CTE_STATS=1
ctePass :: MProgram -> IO MProgram
ctePass prog =
  do  off <- lookupEnv "FIRMIANA_NO_CTE"
      dev <- DevBuild.get     -- DEV-1
      stats <- lookupEnv "FIRMIANA_CTE_STATS"
      verify <- lookupEnv "FIRMIANA_CTE_VERIFY"
      bytes <- lookupEnv "FIRMIANA_CTE_BYTES"
      strings <- lookupEnv "FIRMIANA_CTE_STRINGS"
      clos <- lookupEnv "FIRMIANA_CTE_CLOSURES"
      budgets <- budgetsFromEnv
      let statsOn = stats == Just "1"
          opts = CteOpts (verify == Just "1") (maybe 1048576 id (bytes >>= digits)) (maybe defaultStrings id (strings >>= digits)) statsOn
                   (clos == Just "1")
          (outs, used) = evalValues budgets prog
      if statsOn then mapM_ (hPutStrLn stderr) (outcomeLines budgets outs used) else return ()
      if off == Just "1" || dev
        then return prog
        else
          do  let (prog', lines') = cteProgram opts outs prog
              if statsOn then mapM_ (hPutStrLn stderr . ("FIRMIANA_CTE_STATS: " ++)) lines' else return ()
              return prog'


-- | FIRMIANA_CTE_STRINGS
defaultStrings :: Int
defaultStrings = 256


digits :: String -> Maybe Int
digits s =
  if not (null s) && length s < 19 && all (`elem` "0123456789") s
    then Just (List.foldl' (\acc ch -> acc * 10 + (fromEnum ch - 48)) 0 s)
    else Nothing


-- THE PASS


-- | the program with every value that finished (and is worth it) replaced by its residual, and the lines of the decisions
cteProgram :: CteOpts -> [Outcome] -> MProgram -> (MProgram, [String])
cteProgram opts outs prog =
  let clones = mpClones prog
      cx = RCx (enumTable (mpUnions prog)) (captures clones) (sourceStrings clones)
      results = Map.fromList [ (mdClone (oDef o), v) | o <- outs, Right v <- [oResult o] ]
      start = 1 + maximum (0 : [ n | d <- clones, let CloneId n = mdClone d ])
      (revOut, _, _, notes) = List.foldl' (visit cx results) ([], 0, start, []) clones
  in (prog { mpClones = reverse revOut }, reverse notes)
  where
    visit cx results (acc, tmp, next, notes) d =
      case Map.lookup (mdClone d) results of
        Nothing -> (d : acc, tmp, next, notes)
        Just v ->
          case decide cx tmp d v of
            Left why -> (d : acc, tmp, next, ("kept " ++ mdName d ++ ": " ++ why) : notes)
            Right (r, tmp', size) ->
              let d' = d { mdBody = Just r, mdNeeds = [] }
                  note = "residual " ++ mdName d ++ " " ++ show size
              in if coVerify opts
                   then
                     -- the copy goes first (its initialiser runs where the value's did), and the value lists it in its needs, so that
                     -- no pass removes it as unreferenced (Known rule V makes a copy whose body is a closure an alias and drops it)
                     let copy = d { mdClone = CloneId next, mdName = mdName d ++ verifySuffix }
                     in (d' { mdNeeds = [CloneId next] } : copy : acc, tmp', next + 1, note : notes)
                   else (d' : acc, tmp', next, note : notes)
    decide cx tmp d v =
      do  body <- maybe (Left "no body") Right (mdBody d)
          if coClosures opts || not (holdsClo v) then Right () else Left "it holds a closure (FIRMIANA_CTE_CLOSURES=1 uses it)"
          (r, tmp') <- residual cx tmp v
          if mRep r /= mdResult d
            then Left ("the residual's class is not the value's (" ++ show (mRep r) ++ ", " ++ show (mdResult d) ++ ")")
            else Right ()
          let added = addedBytes (rStrings cx) (rCaps cx) v
          if added > coStrings opts then Left ("new string bytes (FIRMIANA_CTE_STRINGS): " ++ show added) else Right ()
          let size = sizeOf cx v
          if size > coBytes opts then Left ("the size budget (FIRMIANA_CTE_BYTES): " ++ show size ++ " bytes") else Right ()
          if holdsRef (mRep r) || nodes body > nodes r + 3 then Right () else Left "not worth it (no reference, a few nodes)"
          return (r, tmp', size)



-- | the value holds a closure somewhere
holdsClo :: Value -> Bool
holdsClo v =
  case v of
    VClo _ _ _ -> True
    VCtor _ _ vs -> any holdsClo vs
    VTuple vs -> any holdsClo vs
    VRecord fs -> any (holdsClo . snd) fs
    VList vs -> any holdsClo vs
    VVec _ _ m -> any holdsClo (Map.elems m)
    _ -> False



-- RESIDUALS


data RCx =
  RCx
    { rEnums :: Map.Map (String, Int) [Bool]            -- nullary constructors by name and tag: is each type of that name an enum?
    , rCaps :: Map.Map CloneId [(String, Class)]        -- the variables each lifted clone reads from where it was made
    , rStrings :: Set.Set String                        -- the program's own string literals
    }


enumTable :: Map.Map String UnionShape -> Map.Map (String, Int) [Bool]
enumTable unions =
  Map.fromListWith (++) [ ((c, t), [usEnum u]) | u <- Map.elems unions, (c, t, []) <- usCtors u ]


boxed :: Class -> Class
boxed c = case c of { CStruct _ -> CRef; _ -> c }


holdsRef :: Class -> Bool
holdsRef c =
  case c of
    CRef -> True
    CStruct fs -> any holdsRef fs
    _ -> False


-- | the class of a value as the specializer would give it (its own class: a struct is not boxed)
classOf :: RCx -> Value -> Either String Class
classOf cx v =
  case v of
    VInt _ -> Right CI64
    VFloat d -> if isNaN d || isInfinite d then Left "a NaN or infinite Float" else Right CF64
    VChar _ -> Right CU32
    VBool _ -> Right CEnum
    VUnit -> Right CUnit
    VStr _ -> Right CRef
    VList _ -> Right CRef
    VVec _ _ _ -> Right CRef
    VClo _ _ _ -> Right CRef
    VCtor _ _ (_ : _) -> Right CRef
    VCtor name tag [] ->
      case Map.lookup (name, tag) (rEnums cx) of
        Just flags
          | and flags -> Right CEnum
          | not (or flags) -> Right CRef
        _ -> Left ("the constructor " ++ name ++ " is not known or is ambiguous")
    VTuple vs -> (CStruct . map boxed) <$> mapM (classOf cx) vs
    VRecord fs -> (CStruct . map boxed) <$> mapM (classOf cx . snd) fs


-- | the residual of a value at its own class, and the next number for a temporary
residual :: RCx -> Int -> Value -> Either String (MExpr, Int)
residual cx tmp v =
  do  cls <- classOf cx v
      case v of
        VInt n -> Right (MExpr cls (MLit (LInt (toInteger n))), tmp)
        VFloat d -> Right (MExpr cls (MLit (LFloat d)), tmp)
        VChar c -> Right (MExpr cls (MLit (LChar c)), tmp)
        VBool b -> Right (MExpr cls (MLit (LInt (if b then 1 else 0))), tmp)
        VUnit -> Right (MExpr cls (MLit LUnit), tmp)
        VStr s -> Right (MExpr cls (MLit (LString s)), tmp)
        VCtor name tag [] -> Right (MExpr cls (MCtor name tag (Key [])), tmp)
        VCtor name tag args ->
          do  (rs, tmp') <- residuals tmp args
              let key = Key [ ByClass (boxed (mRep r)) | r <- rs ]
              Right (MExpr cls (MCall (MExpr CRef (MCtor name tag key)) rs), tmp')
        VTuple vs ->
          do  (rs, tmp') <- residuals tmp vs
              Right (MExpr cls (MTuple rs), tmp')
        VRecord fs ->
          do  (rs, tmp') <- residuals tmp (map snd fs)
              Right (MExpr cls (MRecord (zip (map fst fs) rs)), tmp')
        VList vs ->
          do  (rs, tmp') <- residuals tmp vs
              Right (MExpr cls (MList rs), tmp')
        VVec key _ m ->
          do  (rs, tmp') <- residuals tmp (Map.elems m)
              -- the list through a temporary: Firmiana.Mono.Inline writes a `fromList` of a list literal out as pushes
              let name = "_cte" ++ show tmp'
                  call = MCall (MExpr CRef (MKernel "elm/core:Vector.fromList" key)) [MExpr CRef (MLocal name)]
              Right (MExpr cls (MLetVal name (MExpr CRef (MList rs)) (MExpr cls call)), tmp' + 1)
        VClo c env held
          | not (null held) -> Left "a partial application"
          | otherwise -> closure c env tmp
  where
    residuals t vs =
      case vs of
        [] -> Right ([], t)
        x : xs ->
          do  (r, t1) <- residual cx t x
              (rs, t2) <- residuals t1 xs
              Right (r : rs, t2)
    closure c env t0 =
      do  let caps = Map.findWithDefault [] c (rCaps cx)
          bound <- mapM (\(n, k) -> maybe (Left ("the capture " ++ n ++ " has no value")) (\x -> Right (n, k, x)) (Map.lookup n env)) caps
          (rs, t1) <- residuals t0 [ x | (_, _, x) <- bound ]
          if and [ mRep r == k | ((_, k, _), r) <- zip bound rs ] then Right () else Left "a capture's class is not the class the clone reads it at"
          let global = MExpr CRef (MGlobal c)
              named = [ (n, r) | ((n, _, _), r) <- zip bound rs ]
          if any (hasLet . snd) named
            then
              -- each capture to a temporary first, then the names: no let in the scope of another let of the same name
              let temps = [ ("_cte" ++ show i, r) | (i, (_, r)) <- zip [t1 .. t1 + length named - 1] named ]
                  inner = foldr (\((n, r), (tn, _)) acc -> MExpr CRef (MLetVal n (MExpr (mRep r) (MLocal tn)) acc)) global (zip named temps)
                  outer = foldr (\(tn, r) acc -> MExpr CRef (MLetVal tn r acc)) inner temps
              in Right (outer, t1 + length temps)
            else Right (foldr (\(n, r) acc -> MExpr CRef (MLetVal n r acc)) global named, t1)


hasLet :: MExpr -> Bool
hasLet e =
  case mNode e of
    MLetVal _ _ _ -> True
    _ -> any hasLet (children e)


nodes :: MExpr -> Int
nodes e = 1 + sum (map nodes (children e))


-- | the bytes of the objects a value builds (8 for a header and for each word) and of its strings
sizeOf :: RCx -> Value -> Int
sizeOf cx v =
  case v of
    VStr s -> 32 + length s
    VCtor _ _ [] -> 0
    VCtor _ _ args -> 8 + sum (map (\a -> 8 + inner a) args)
    VTuple vs -> sum (map inner vs)
    VRecord fs -> sum (map (inner . snd) fs)
    VList vs -> sum (map (\x -> 24 + inner x) vs)
    VVec _ n m -> 40 + 8 * n + sum (map (sizeOf cx) (Map.elems m))
    VClo c env _ -> 16 + sum [ 8 + maybe 0 inner (Map.lookup n env) | (n, _) <- Map.findWithDefault [] c (rCaps cx) ]
    _ -> 0
  where
    -- a struct inside an object is a box of its own
    inner x =
      case x of
        VTuple vs -> 8 + 8 * length vs + sizeOf cx x
        VRecord fs -> 8 + 8 * length fs + sizeOf cx x
        _ -> sizeOf cx x
