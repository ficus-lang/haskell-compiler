{-# LANGUAGE PatternGuards #-}
module CheckFallback
  ( refuse
  , generatorRefused
  , pending
  , restart
  , report
  , knownFell
  , leave
  , isChild
  )
  where

-- CHECK-FALLBACK (docs/notes/CHECK-FALLBACK.md): one of the compiler's internal checkers refused the result of an optional optimisation
-- pass. The program still compiles: this program is started again as a child process with the switches of that pass (FIRMIANA_NO_..=1) in its
-- environment, until a run is accepted. That run prints one line that names the pass. Nothing is kept for this in an ordinary compile.
--
--   * Make notes the refusal (`refuse`) and ends as with any error; so the lock of elm-stuff is free when `pending` is asked. `Make.run`
--     and `Run.run` then call `restart`.
--   * The passes are tried one group at a time: those that the messages point to, then the others, the last pass first, and at the end all
--     of them together. When that run is refused too, it prints the refusal and stops, as without this module.
--   * FMN_CHECK_RETRY=GROUP:SWITCHES:FILE marks a child, which never starts another. A child that is refused writes to FILE and ends
--     without a message; so no exit code has a second meaning (that of `fmn run` is the program's).
--   * FMN_STRICT_CHECKS=1: a refusal is an error, at once. All gates set it (gates.sh, gatelock.sh, nq/run.sh).
--   * The planted faults of the tests (`faults`) are in the first run only; FMN_KEEP_FAULTS=1 keeps them in the children.


import qualified Control.Exception as E
import Data.IORef (IORef, newIORef, readIORef, writeIORef)
import qualified Data.List as List
import qualified GHC.Environment as Raw
import qualified System.Directory as Dir
import qualified System.Environment as Env
import qualified System.Exit as Exit
import qualified System.IO as IO
import System.IO.Unsafe (unsafePerformIO)
import qualified System.Mem as Mem
import qualified System.Process as Proc

import qualified CommandIO
import qualified Firmiana.DevBuild as DevBuild
import qualified Reporting



-- GROUPS


data Group =
  Group
    { _key :: String
    , _name :: String           -- as in the line that is printed
    , _switches :: [String]     -- without FIRMIANA_
    , _inDev :: Bool            -- a development build leaves the pass out already (Firmiana.DevBuild)
    }


-- | the passes behind the checkers, the last one first
passes :: [Group]
passes =
  [ Group "strideguard" "bounds tests of tail loops (StrideGuard)" [ "NO_STRIDEGUARD" ] True
  , Group "rangeguard" "bounds tests of range loops (RangeGuard)" [ "NO_RANGEGUARD" ] True
  , Group "hoist" "uniqueness tests of loops (Hoist)" [ "NO_HOIST" ] True
  , Group "tokencall" "reuse tokens to callees (TokenCall)" [ "NO_REUSE_CALL" ] True
  , Group "keep" "kept fields of a reuse (Keep)" [ "NO_REUSE_KEEP" ] True
  , Group "take" "takes of elements (TakeSet)" [ "NO_TAKE" ] False
  , Group "reuse" "reuse of cells (Reuse)" [ "NO_REUSE", "NO_SPEC", "NO_LATE_SPEC", "NO_REUSE_TREES", "NO_REUSE_ARMS", "NO_REUSE_YIELD" ] False
  , Group "steal" "consumed closures (Steal, Twin)" [ "NO_STEAL", "NO_HYBRID_CLO", "NO_CLO_STEAL" ] False
  , Group "leafsplit" "split structs (LeafSplit)" [ "NO_LEAFSPLIT" ] False
  , Group "strgrow" "strings that grow in place (StrGrow)" [ "NO_STRGROW", "NO_STRGROW_PARAMS", "NO_STRGROW_PARTS" ] False
  , Group "constlet" "counts of top level names (ConstLet)" [ "NO_CONSTLET" ] False
  , Group "readorder" "moved reads (ReadOrder)" [ "NO_READORDER" ] False
  , Group "borrow" "borrow rules (Borrow)" [ "NO_BORROW_PATH", "NO_REUSE_CALLERS", "NO_UPDATE_RULE", "NO_STEAL_RULE", "NO_ALIAS_LET" ] False
  , Group "model" "unpacked models (ModelUnpack)" [ "NO_MODEL_UNPACK" ] False
  , Group "lift" "lifted constants (LiftConst)" [ "NO_LIFT" ] True
  , Group "unbox" "unboxed results (Unbox)" [ "S2_NO_UNBOX", "NO_RECABI", "NO_CLOSLOTS", "NO_CLORET", "NO_UNBOXC" ] False
  , Group "inline" "inlining (Inline)" [ "NO_INLINE", "NO_INLINE2", "NO_LIFTED_INLINE", "NO_IDENT", "NO_INLINEMATCH" ] False
  , Group "known" knownName [ "NO_KNOWN", "NO_KNOWN_CAPS", "NO_ITERFUSE", "NO_LISTFUSE", "NO_K4" ] True
  , Group "cte" "compile time evaluation (Cte)" [ "NO_CTE" ] True
  , Group "erase" "erased constructors (Erase)" [ "NO_ERASE" ] False
  ]


-- | the rules of the C generator, which only the generator itself can refuse
generator :: Group
generator =
  Group "cgen" "rules of the C generator"
    [ "NO_VECLOOP", "NO_UNROLL", "NO_LEAFINLINE", "NO_QUERYBOUND", "NO_UDIV", "NO_RECCOPY", "NO_COLD_STORE", "NO_VECOPS", "NO_VECVIEW"
    , "NO_CASESW", "NO_VOLATILE_LOADS", "NO_VOLATILE_ARMS", "NO_MAPINLINE" ]
    False


everything :: Group
everything =
  Group "all" "more than one pass" (concatMap _switches (generator : passes)) False


knownName :: String
knownName =
  "known functions (Known)"


-- | planted faults (tests)
faults :: [String]
faults =
  [ "FIRMIANA_RC_MUTATE", "FIRMIANA_TAIL_MUTATE", "FIRMIANA_KNOWN_MUTATE" ]


-- | the groups that the messages point to: a message about the counts alone points to none
suspects :: [String] -> [Group]
suspects msgs =
  filter (\group -> _key group `elem` concatMap keys msgs) (generator : passes)
  where
    keys msg =
      let found = concat [ ks | (text, ks) <- signs, text `List.isInfixOf` msg ] in
      if "steal" `elem` found then [ "steal" ] else found     -- a fault of the twins, which the C generator only finds

    signs =
      [ ("stride guard check: ", [ "strideguard" ])
      , ("range guard check: ", [ "rangeguard" ])
      , ("fast loop: ", [ "strideguard", "rangeguard" ])
      , ("hoist check: ", [ "hoist" ])
      , ("after the take of an element of ", [ "take" ])
      , (": a take ", [ "take" ])
      , ("the keep list of the reuse token ", [ "keep" ])
      , (": the reuse of ", [ "keep" ])
      , (": read order: ", [ "readorder" ])
      , ("rc check: slots: ", [ "unbox" ])
      , ("closed check: ", [ "known" ])
      , ("internal: twin captures", [ "steal" ])
      , (generatorSign, [ "cgen" ])
      ]


generatorSign :: String
generatorSign =
  "C generator: "



-- A REFUSAL


{-# NOINLINE refusal #-}
refusal :: IORef (Maybe [String])
refusal =
  unsafePerformIO (newIORef Nothing)


-- | notes that an internal checker refused the program with these messages. Not a refusal: a test that asks for a fault that is not there
refuse :: [String] -> IO ()
refuse msgs =
  if any ("FIRMIANA_RC_MUTATE: " `List.isPrefixOf`) msgs then return () else writeIORef refusal (Just msgs)


-- | the same for the C generator: only its internal errors, not what it says about a program that it does not support
generatorRefused :: [String] -> IO ()
generatorRefused msgs =
  if any ("internal: " `List.isInfixOf`) msgs then refuse (map (generatorSign ++) msgs) else return ()


-- | after the build: the messages of a refusal that another run may answer (Nothing: stop with the error, as ever)
pending :: IO (Maybe [String])
pending =
  do  noted <- readIORef refusal
      writeIORef refusal Nothing
      strict <- isStrict
      retry <- marker
      return $
        case retry of
          _ | strict -> Nothing
          Just (Marker "all" _ _) -> Nothing
          _ -> noted


isStrict :: IO Bool
isStrict =
  (== Just "1") <$> Env.lookupEnv "FMN_STRICT_CHECKS"



-- THE CHILDREN


data Marker =
  Marker String [String] FilePath     -- the group, the switches that the parent set for it, the file for a refusal


markerName :: String
markerName =
  "FMN_CHECK_RETRY"


marker :: IO (Maybe Marker)
marker =
  do  value <- Env.lookupEnv markerName
      return $
        case fmap (break (== ':')) value of
          Just (key, _ : rest) | (switches, _ : file) <- break (== ':') rest -> Just (Marker key (split switches) file)
          _ -> Nothing
  where
    split text =
      case break (== ',') text of
        ("", "") -> []
        (one, "") -> [ one ]
        (one, _ : more) -> one : split more


isChild :: IO Bool
isChild =
  maybe False (const True) <$> marker


-- | Starts this program again until a run is accepted, and ends as that run. It comes back only when no child could be started: then the
-- caller prints the refusal. The caller holds no lock, and its stdout is the one that the child is to have.
restart :: [String] -> IO ()
restart msgs =
  do  retry <- marker
      case retry of
        Just (Marker _ _ file) ->
          do  writeFile file "refused"
              Exit.exitWith (Exit.ExitFailure 1)

        Nothing ->
          do  IO.hFlush IO.stdout
              keep <- Env.lookupEnv "FMN_KEEP_FAULTS"
              if keep == Just "1" then return () else mapM_ unset faults
              shrink
              dev <- DevBuild.get
              let first = suspects msgs
              let rest = filter (\group -> _key group `notElem` map _key first) passes
              attempts (filter (\group -> not (dev && _inDev group)) (first ++ rest) ++ [ everything ])


-- | this process waits beside a child that needs as much memory as it had itself: what the refused build left is given back to the system.
-- GHC keeps a share of its heap that shrinks with each collection
shrink :: IO ()
shrink =
  do  writeIORef knownRef False
      mapM_ (\() -> Mem.performMajorGC) (replicate 12 ())


attempts :: [Group] -> IO ()
attempts groups =
  case groups of
    [] ->
      return ()

    group : others ->
      do  switches <- missing group
          if null switches then attempts others else     -- off already
            do  result <- E.try (attempt group switches)
                case result of
                  Left e -> const (return ()) (e :: E.IOException)
                  Right (Just code) -> CommandIO.exitAsProgram code
                  Right Nothing -> attempts others


-- | the switches of the group that are not set yet
missing :: Group -> IO [String]
missing group =
  do  let names = map ("FIRMIANA_" ++) (_switches group)
      values <- mapM Env.lookupEnv names
      return [ name | (name, value) <- zip names values, value /= Just "1" ]


-- | one run; Nothing: refused too
attempt :: Group -> [String] -> IO (Maybe Exit.ExitCode)
attempt group switches =
  do  tmp <- Dir.getTemporaryDirectory
      (file, handle) <- IO.openTempFile tmp "firmiana-check"
      IO.hClose handle
      let cleanup =
            do  mapM_ unset (markerName : switches)
                _ <- E.try (Dir.removeFile file) :: IO (Either E.IOException ())
                return ()
      flip E.finally cleanup $
        do  mapM_ (\name -> Env.setEnv name "1") switches
            Env.setEnv markerName (_key group ++ ":" ++ List.intercalate "," switches ++ ":" ++ file)
            exe <- Env.getExecutablePath
            args <- drop 1 <$> Raw.getFullArgs     -- the program's name first; with the arguments of the GHC runtime (+RTS)
            code <- Proc.withCreateProcess ((Proc.proc exe args) { Proc.delegate_ctlc = True }) (\_ _ _ process -> Proc.waitForProcess process)
            text <- readFile file
            return (if length text == 0 then Just code else Nothing)     -- `length`: the file is read to its end, so closed


unset :: String -> IO ()
unset name =
  Env.setEnv name ""     -- it goes, in both compilers



-- THE LINE


-- | the C of the program is accepted: the line for each pass that it was made without
report :: Reporting.Style -> IO ()
report style =
  do  fell <- readIORef knownRef
      if fell then writeIORef knownRef False >> Reporting.note style (line knownName) else return ()
      retry <- marker
      case retry of
        Just (Marker key _ _) -> mapM_ (Reporting.note style . line . _name) (filter ((== key) . _key) (everything : generator : passes))
        Nothing -> return ()


line :: String -> String
line name =
  "Firmiana: an internal check refused an optimisation: " ++ name
  ++ ". Your program was compiled without it. Please report this, with the output of the same command under FMN_STRICT_CHECKS=1."


-- | the pass Known checked its own result and goes on without it: `report` says so when the program is accepted (a refused run says nothing).
-- With FMN_STRICT_CHECKS=1 the result: the errors to stop with
knownFell :: IO [String]
knownFell =
  do  strict <- isStrict
      if strict
        then return [ "closed check: the result of the pass " ++ knownName ++ " has free variables (FIRMIANA_KNOWN_CHECK=1 lists them)" ]
        else writeIORef knownRef True >> return []


{-# NOINLINE knownRef #-}
knownRef :: IORef Bool
knownRef =
  unsafePerformIO (newIORef False)


-- | `fmn run`, before the program starts: its environment is the one that the user gave
leave :: IO ()
leave =
  do  retry <- marker
      case retry of
        Just (Marker _ switches _) -> mapM_ unset (markerName : switches)
        Nothing -> return ()
