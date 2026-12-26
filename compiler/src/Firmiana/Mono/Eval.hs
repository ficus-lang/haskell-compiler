{-# OPTIONS_GHC -Wall #-}
{-# LANGUAGE PatternGuards #-}
module Firmiana.Mono.Eval
  ( Budgets(..)
  , defaultBudgets
  , budgetsFromEnv
  , Outcome(..)
  , evalValues
  , cteStatsLines
  , outcomeLines
  , cteStatsHook
  )
  where


-- Firmiana H22-1 (docs/H22-DESIGN.md sections 2 and 7): the compile time evaluator, an interpreter over Mono, DRY RUN ONLY.
--
-- It evaluates the top level values of the specialized program (every `Value` clone except `main`, in initialisation order)
-- with the kernel table of Firmiana.Mono.Eval.Kernels, under budgets of steps, cells and call depth. A value it cannot finish is
-- STUCK, with a reason; that is never an error. In this slice nothing uses the results: with FIRMIANA_CTE_STATS=1 the hook
-- after ReprCheck (terminal/src/Make.hs) prints each result or its stuck reason on stderr, and the generated code is the same
-- with and without the variable.
--
-- The interpreter is strict. Calls in tail position are a loop (a tail call returns `TailCall` to the caller's loop), so a
-- tail recursive Elm loop takes steps but no depth; other calls count against the depth budget, which keeps the translated
-- compiler's C stack safe. A lifted lambda or local function reads its free variables from the environment it was made in
-- (the specializer leaves them free in the lifted clone); a top level function gets an empty one.
--
-- Budgets (FIRMIANA_CTE_STEPS, FIRMIANA_CTE_TOTAL, FIRMIANA_CTE_CELLS, FIRMIANA_CTE_DEPTH): steps of one value (each node evaluated is a
-- step), steps of the whole build, cells made by one value (constructors with arguments, tuples, records, list cells,
-- closures: an upper bound of the live cells), and nested calls that are not tail calls.


import Control.Monad.State.Strict (StateT(..), get, gets, modify', put)
import qualified Data.List as List
import qualified Data.Map.Strict as Map
import qualified Data.Set as Set
import System.Environment (lookupEnv)
import System.IO (hPutStrLn, stderr)

import Firmiana.Mono.Class (Class(..), Key)
import Firmiana.Mono.Eval.Kernels (KCtx(..), applyKernel, kernelTable)
import Firmiana.Mono.Eval.Value
import Firmiana.Mono.Ir



-- BUDGETS


data Budgets =
  Budgets
    { bSteps :: Int        -- steps of one value
    , bTotal :: Int        -- steps of the build
    , bCells :: Int        -- cells made by one value
    , bDepth :: Int        -- nested calls (not tail calls)
    }


-- | H22-2, decided (from H22-1's measurements): 10^6 steps a value, 10^7 a build, 10^6 cells, a depth of 2000 (the C stack of the
-- translated compiler)
defaultBudgets :: Budgets
defaultBudgets = Budgets 1000000 10000000 1000000 2000


budgetsFromEnv :: IO Budgets
budgetsFromEnv =
  do  s <- number "FIRMIANA_CTE_STEPS" (bSteps defaultBudgets)
      t <- number "FIRMIANA_CTE_TOTAL" (bTotal defaultBudgets)
      c <- number "FIRMIANA_CTE_CELLS" (bCells defaultBudgets)
      d <- number "FIRMIANA_CTE_DEPTH" (bDepth defaultBudgets)
      return (Budgets s t c d)
  where
    number name dflt =
      do  v <- lookupEnv name
          return (maybe dflt id (v >>= digits))


digits :: String -> Maybe Int
digits s =
  if not (null s) && length s < 19 && all (`elem` "0123456789") s
    then Just (List.foldl' (\acc ch -> acc * 10 + (fromEnum ch - 48)) 0 s)
    else Nothing



-- THE MONAD


data St =
  St
    { stSteps :: Int
    , stLimit :: Int
    , stLimitIsBuild :: Bool            -- the limit is what is left of the build's budget
    , stCells :: Int
    , stDepth :: Int
    , stMemo :: Map.Map CloneId (Either String Value)    -- the top level values evaluated so far
    , stBusy :: Set.Set CloneId                           -- the values being evaluated (a cycle is stuck)
    , stKernels :: Set.Set String                         -- the kernels this value applied
    }


-- | why a value is stuck, and the steps it took until then (the state is lost with the failure)
data Stuck = Stuck String Int


type EM a = StateT St (Either Stuck) a


data Ctx =
  Ctx
    { cxDefs :: Map.Map CloneId MDef
    , cxK :: KCtx
    , cxBudgets :: Budgets
    }


-- | the result of an expression: a value, or a call in tail position that the caller's loop makes
data Res
  = Done Value
  | TailCall Callee [Value]


-- | a function: the clone, the environment of its free variables, the arguments it holds
data Callee = Callee CloneId Env [Value]


stuck :: String -> EM a
stuck why = StateT (\s -> Left (Stuck why (stSteps s)))


tick :: EM ()
tick =
  do  s <- get
      if stSteps s >= stLimit s
        then stuck (if stLimitIsBuild s then "the step budget of the build (FIRMIANA_CTE_TOTAL)" else "the step budget of a value (FIRMIANA_CTE_STEPS)")
        else put s { stSteps = stSteps s + 1 }


cells :: Ctx -> Int -> EM ()
cells cx n =
  do  s <- get
      if stCells s + n > bCells (cxBudgets cx)
        then stuck "the cell budget of a value (FIRMIANA_CTE_CELLS)"
        else put s { stCells = stCells s + n }


done :: Value -> EM Res
done v = return (Done v)



-- EXPRESSIONS


evalE :: Ctx -> Env -> MExpr -> EM Value
evalE cx env e =
  do  r <- evalT cx env e
      finish cx r


finish :: Ctx -> Res -> EM Value
finish cx r =
  case r of
    Done v -> return v
    TailCall f args -> apply cx f args


evalAll :: Ctx -> Env -> [MExpr] -> EM [Value]
evalAll cx env es = mapM (evalE cx env) es


evalT :: Ctx -> Env -> MExpr -> EM Res
evalT cx env e =
  do  tick
      case mNode e of
        MLit l -> done (literal (mRep e) l)
        MLocal n ->
          case Map.lookup n env of
            Just v -> done v
            Nothing -> stuck ("internal: the local " ++ n ++ " has no value")
        MGlobal c -> Done <$> global cx env c
        MKernel name key -> Done <$> kernel cx name key []
        MCtor name tag _ -> done (VCtor name tag [])
        MCall f args -> call cx env f args
        MLam _ _ -> stuck "a lambda node (the specializer lifts lambdas)"
        MIf branches els -> ifChain cx env branches els
        MLetVal n v b ->
          do  x <- evalE cx env v
              evalT cx (Map.insert n x env) b
        MSeq a b ->
          do  _ <- evalE cx env a
              evalT cx env b
        MCase scrut branches ->
          do  x <- evalE cx env scrut
              caseOf cx env x branches
        MAccess r name _ ->
          do  x <- evalE cx env r
              case x of
                VRecord fs | Just v <- lookup name fs -> done v
                _ -> stuck ("internal: the field " ++ name ++ " of a value that has none")
        MUpdate r fs ->
          do  x <- evalE cx env r
              vs <- mapM (\(k, fe) -> (\v -> (k, v)) <$> evalE cx env fe) fs
              case x of
                VRecord old | all (\(k, _) -> any ((== k) . fst) old) vs ->
                  do  cells cx 1
                      done (VRecord [ (k, maybe v id (lookup k vs)) | (k, v) <- old ])
                _ -> stuck "internal: a record update of a value that is not such a record"
        MRecord fs ->
          do  vs <- mapM (\(k, fe) -> (\v -> (k, v)) <$> evalE cx env fe) fs
              cells cx 1
              done (VRecord (List.sortOn (\(k, _) -> (length k, k)) vs))
        MTuple xs ->
          do  vs <- evalAll cx env xs
              cells cx 1
              done (VTuple vs)
        MList xs ->
          do  vs <- evalAll cx env xs
              cells cx (length vs)
              done (VList vs)
        _ -> stuck "a node of the Rc pass"


-- | Bool is the literal 0 or 1 at class enum (Spec writes True and False so)
literal :: Class -> MLit -> Value
literal cls l =
  case l of
    LInt n -> if cls == CEnum then VBool (n /= 0) else VInt (fromInteger n)
    LFloat d -> VFloat d
    LChar c -> VChar c
    LString s -> VStr s
    LUnit -> VUnit


ifChain :: Ctx -> Env -> [(MExpr, MExpr)] -> MExpr -> EM Res
ifChain cx env branches els =
  case branches of
    [] -> evalT cx env els
    (c, b) : rest ->
      do  v <- evalE cx env c
          case v of
            VBool True -> evalT cx env b
            VBool False -> ifChain cx env rest els
            _ -> stuck "internal: an `if` on a value that is not a Bool"


-- | a clone as a value: a top level value is evaluated once (in this build); a function is a closure, with the
-- environment for a lifted clone
global :: Ctx -> Env -> CloneId -> EM Value
global cx env c =
  case Map.lookup c (cxDefs cx) of
    Nothing -> stuck "internal: a clone that is not in the program"
    Just d
      | mdKind d == Value -> valueOf cx c d
      | otherwise ->
          do  cells cx 1
              return (VClo c (capturesOf d env) [])


capturesOf :: MDef -> Env -> Env
capturesOf d env =
  case mdLifted d of
    Just _ -> env
    Nothing -> Map.empty


valueOf :: Ctx -> CloneId -> MDef -> EM Value
valueOf cx c d =
  do  s <- get
      case Map.lookup c (stMemo s) of
        Just (Right v) -> return v
        Just (Left _) -> stuck ("it reads " ++ mdName d ++ ", which is stuck")
        Nothing
          | Set.member c (stBusy s) -> stuck ("a cycle through " ++ mdName d)
          | otherwise ->
              case mdBody d of
                Nothing -> stuck ("internal: " ++ mdName d ++ " has no body")
                Just body ->
                  do  modify' (\st -> st { stBusy = Set.insert c (stBusy st) })
                      v <- nested cx (evalE cx Map.empty body)
                      modify' (\st -> st { stBusy = Set.delete c (stBusy st), stMemo = Map.insert c (Right v) (stMemo st) })
                      return v


kernel :: Ctx -> String -> Key -> [Value] -> EM Value
kernel cx name key args =
  case applyKernel (cxK cx) name key args of
    Left why -> stuck why
    Right v ->
      do  modify' (\st -> st { stKernels = Set.insert name (stKernels st) })
          case (name, args) of
            ("elm/core:List.reverse", [VList xs]) -> cells cx (length xs)     -- RT-PERF2 4: a new list of the same length
            _ -> if name == "elm/core:List.cons" || isCell v then cells cx 1 else return ()
          return v




-- CALLS


call :: Ctx -> Env -> MExpr -> [MExpr] -> EM Res
call cx env f args =
  case mNode f of
    -- `&&` and `||` evaluate the second operand only when it decides (the C generator's shortCircuit)
    MKernel name _ | name == "elm/core:Basics.and" || name == "elm/core:Basics.or", [a, b] <- args ->
      do  va <- evalE cx env a
          case va of
            VBool x
              | name == "elm/core:Basics.and" && not x -> done (VBool False)
              | name == "elm/core:Basics.or" && x -> done (VBool True)
              | otherwise ->
                  do  modify' (\st -> st { stKernels = Set.insert name (stKernels st) })
                      evalT cx env b
            _ -> stuck ("internal: " ++ name ++ " on a value that is not a Bool")
    MKernel name key ->
      do  vs <- evalAll cx env args
          Done <$> kernel cx name key vs
    MCtor name tag _ ->
      do  vs <- evalAll cx env args
          cells cx 1
          done (VCtor name tag vs)
    MGlobal c | Just d <- Map.lookup c (cxDefs cx), mdKind d == Function ->
      do  vs <- evalAll cx env args
          return (TailCall (Callee c (capturesOf d env) []) vs)
    _ ->
      do  fv <- evalE cx env f
          vs <- evalAll cx env args
          case fv of
            VClo c cenv held -> return (TailCall (Callee c cenv held) vs)
            _ -> stuck "internal: a call of a value that is not a function"


-- | a call that is not in tail position: one level of depth
apply :: Ctx -> Callee -> [Value] -> EM Value
apply cx f args = nested cx (loop cx f args)


nested :: Ctx -> EM Value -> EM Value
nested cx act =
  do  dpt <- gets stDepth
      if dpt >= bDepth (cxBudgets cx)
        then stuck "the depth budget of nested calls (FIRMIANA_CTE_DEPTH)"
        else
          do  modify' (\st -> st { stDepth = stDepth st + 1 })
              v <- act
              modify' (\st -> st { stDepth = stDepth st - 1 })
              return v


-- | the calls of one level: a tail call goes round this loop
loop :: Ctx -> Callee -> [Value] -> EM Value
loop cx (Callee c cenv held) args =
  case Map.lookup c (cxDefs cx) of
    Nothing -> stuck "internal: a call of a clone that is not in the program"
    Just d ->
      let given = held ++ args
          arity = length (mdParams d)
      in if length given < arity
           then
             do  cells cx 1
                 return (VClo c cenv given)
           else
             case mdBody d of
               Nothing -> stuck ("internal: " ++ mdName d ++ " has no body")
               Just body ->
                 do  let (now, rest) = splitAt arity given
                         env' = List.foldl' (\m ((p, _), v) -> Map.insert p v m) cenv (zip (mdParams d) now)
                     r <- evalT cx env' body
                     case (r, rest) of
                       (Done v, []) -> return v
                       (Done v, _) -> again v rest
                       (TailCall g gargs, []) -> loop cx g gargs
                       (TailCall g gargs, _) ->
                         do  v <- loop cx g gargs
                             again v rest
  where
    -- an over-application: the result is a function that takes the rest
    again v rest =
      case v of
        VClo c' e' h' -> loop cx (Callee c' e' h') rest
        _ -> stuck "internal: more arguments than the function takes"



-- PATTERNS


caseOf :: Ctx -> Env -> Value -> [(MPat, MExpr)] -> EM Res
caseOf cx env x branches =
  case branches of
    [] -> stuck "no branch of a `case` matches (a crash at run time)"
    (p, body) : rest ->
      case match p x env of
        Left why -> stuck why
        Right (Just env') -> evalT cx env' body
        Right Nothing -> caseOf cx env x rest


-- | Right Nothing: the pattern does not match; Left: the value does not have the pattern's shape (never silently skipped)
match :: MPat -> Value -> Env -> Either String (Maybe Env)
match (MPat _ p) v env =
  case (p, v) of
    (PWild, _) -> Right (Just env)
    (PVar n, _) -> Right (Just (Map.insert n v env))
    (PAlias q n, _) -> match q v (Map.insert n v env)
    (PLit l, _) -> (\b -> if b then Just env else Nothing) <$> literalMatches l v
    (PCtor _ tag ps, VCtor _ t vs)
      | t /= tag -> Right Nothing
      | length ps == length vs -> matchAll ps vs env
    (PTuple ps, VTuple vs) | length ps == length vs -> matchAll ps vs env
    (PRecord fs, VRecord fields) ->
      case mapM (\(_, n, _) -> (\x -> (n, x)) <$> lookup n fields) fs of
        Just bound -> Right (Just (List.foldl' (\m (n, x) -> Map.insert n x m) env bound))
        Nothing -> Left "internal: a record pattern on a record without the field"
    (PCons h t, VList xs) ->
      case xs of
        [] -> Right Nothing
        y : ys ->
          case match h y env of
            Right (Just env') -> match t (VList ys) env'
            other -> other
    (PNil, VList xs) -> Right (if null xs then Just env else Nothing)
    _ -> Left "internal: a pattern on a value of another shape"


matchAll :: [MPat] -> [Value] -> Env -> Either String (Maybe Env)
matchAll ps vs env =
  case (ps, vs) of
    (q : qs, x : xs) ->
      case match q x env of
        Right (Just env') -> matchAll qs xs env'
        other -> other
    _ -> Right (Just env)


literalMatches :: MLit -> Value -> Either String Bool
literalMatches l v =
  case (l, v) of
    (LInt n, VInt i) -> Right (fromInteger n == i)
    (LInt n, VBool b) -> Right (b == (n /= 0))
    (LChar c, VChar d) -> Right (c == d)
    (LString s, VStr t) -> Right (s == t)
    (LUnit, VUnit) -> Right True
    _ -> Left "internal: a literal pattern on a value of another shape"



-- THE TOP LEVEL VALUES


data Outcome =
  Outcome
    { oDef :: MDef
    , oResult :: Either String Value
    , oSteps :: Int
    }


data Run =
  Run
    { rMemo :: Map.Map CloneId (Either String Value)
    , rUsed :: Int
    , rKernels :: Set.Set String
    , rCells :: Int
    , rOut :: [Outcome]               -- reversed
    }


-- | every top level value except main, in initialisation order, and the kernels that the values which finished applied
evalValues :: Budgets -> MProgram -> ([Outcome], Set.Set String)
evalValues budgets prog =
  let defs = Map.fromList [ (mdClone d, d) | d <- mpClones prog ]
      cx = Ctx defs (KCtx (mpUnions prog) (mpMembers prog) (mpOwnMembers prog)) budgets
      candidates = [ d | d <- mpClones prog, mdKind d == Value, Just (mdClone d) /= mpMain prog ]
      final = List.foldl' (step cx) (Run Map.empty 0 Set.empty 0 []) candidates
  in (reverse (rOut final), rKernels final)
  where
    step cx run d =
      let left = bTotal budgets - rUsed run
          c = mdClone d
      in if left <= 0
           then run { rMemo = Map.insert c (Left buildSpent) (rMemo run), rOut = Outcome d (Left buildSpent) 0 : rOut run }
           else
             let st0 = St 0 (min (bSteps budgets) left) (bSteps budgets > left) 0 0 (rMemo run) Set.empty Set.empty
             in case runStateT (valueOf cx c d) st0 of
                  Right (v, st) ->
                    run { rMemo = stMemo st, rUsed = rUsed run + stSteps st, rKernels = Set.union (rKernels run) (stKernels st)
                        , rCells = rCells run + stCells st, rOut = Outcome d (Right v) (stSteps st) : rOut run }
                  Left (Stuck why used) ->
                    run { rMemo = Map.insert c (Left why) (rMemo run), rUsed = rUsed run + used, rOut = Outcome d (Left why) used : rOut run }
    buildSpent = "the step budget of the build (FIRMIANA_CTE_TOTAL)"


-- | the lines of FIRMIANA_CTE_STATS=1: each value with its steps and result (`value NAME STEPS = TEXT`) or its reason
-- (`stuck NAME STEPS: REASON`), the kernels applied, the table, and a summary
cteStatsLines :: Budgets -> MProgram -> [String]
cteStatsLines budgets prog =
  let (outs, used) = evalValues budgets prog
  in outcomeLines budgets outs used


-- | the same lines from outcomes already computed (H22-2: Firmiana.Mono.Cte evaluates once)
outcomeLines :: Budgets -> [Outcome] -> Set.Set String -> [String]
outcomeLines budgets outs used =
  let line o =
        case oResult o of
          Right v -> "value " ++ mdName (oDef o) ++ " " ++ show (oSteps o) ++ " = " ++ render v
          Left why -> "stuck " ++ mdName (oDef o) ++ " " ++ show (oSteps o) ++ ": " ++ why
      okCount = length [ () | o <- outs, either (const False) (const True) (oResult o) ]
      total = sum (map oSteps outs)
      most = maximum (0 : map oSteps outs)
      summary =
        "summary values=" ++ show (length outs) ++ " evaluated=" ++ show okCount ++ " stuck=" ++ show (length outs - okCount)
        ++ " steps=" ++ show total ++ " maxsteps=" ++ show most
        ++ " budgets steps=" ++ show (bSteps budgets) ++ " total=" ++ show (bTotal budgets) ++ " cells=" ++ show (bCells budgets)
        ++ " depth=" ++ show (bDepth budgets)
  in map ("FIRMIANA_CTE_STATS: " ++)
       (map line outs ++ ["kernels " ++ unwords (Set.toList used), "table " ++ unwords kernelTable, summary])


-- | the hook after ReprCheck: with FIRMIANA_CTE_STATS=1 the lines on stderr; nothing else changes
cteStatsHook :: MProgram -> IO ()
cteStatsHook prog =
  do  on <- lookupEnv "FIRMIANA_CTE_STATS"
      case on of
        Just "1" ->
          do  budgets <- budgetsFromEnv
              mapM_ (hPutStrLn stderr) (cteStatsLines budgets prog)
        _ -> return ()
