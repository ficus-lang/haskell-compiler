{-# OPTIONS_GHC -Wall #-}
module Firmiana.Mono.GuiAllow
  ( HostCalls(..)
  , hostCalls
  , missing
  , notAllowedProblem
  , computedNote
  )
  where


-- Firmiana GUI-R3c (gui-host docs/GUI-E-DESIGN.md, section 3): for `--output=NAME.gui`, the services that the program can reach.
--
-- The collector reads the specialised program (Firmiana.Mono.Spec), which holds only the clones that main can reach, dependencies too, and
-- takes the first argument of every call of the kernel `Firmiana.Host.call`. A string literal is a service the program asks for; anything
-- else (a parameter, a concatenation, `call` passed as a value or applied to no argument) is a computed name, which make cannot check.
-- The wrappers of Firmiana.Mono.HostServices call `Host.call` with a literal inside their own clones, so a program that uses a wrapper (called,
-- inlined later, or passed as a value) reaches that literal.


import qualified Data.List as List
import qualified Data.Map.Strict as Map

import Firmiana.Mono.HostApi (hostCallKernelId)
import Firmiana.Mono.HostServices (knownServices)
import Firmiana.Mono.Ir


data HostCalls =
  HostCalls
    { hcLiterals :: [(String, String)]     -- ^ (definition, service) of each call with a literal name, in program order, without repeats
    , hcComputed :: [String]               -- ^ the definitions that call with a name that is not a literal, without repeats
    }
  deriving (Eq, Show)


data Found = Literal String | Computed


hostCalls :: MProgram -> HostCalls
hostCalls program =
  HostCalls
    { hcLiterals = List.nub [ (reported d, s) | (d, Literal s) <- found ]
    , hcComputed = List.nub [ reported d | (d, Computed) <- found, name d /= "Firmiana.Host.call" ]
    }
  where
    clones = mpClones program
    byId = Map.fromList [ (mdClone d, d) | d <- clones ]
    found = [ (d, f) | d <- clones, name d /= "Firmiana.Host.call", Just body <- [mdBody d], f <- inExpr body ]

    -- a lifted function or lambda stands for the definition it was lifted out of
    owner :: Int -> MDef -> MDef
    owner 0 x = x
    owner n x = case mdLifted x >>= \c -> Map.lookup c byId of
                  Just o -> owner (n - 1) o
                  Nothing -> x

    name d = drop 1 (dropWhile (/= ':') (mdName (owner 8 d)))
    runtimeOwned d = "Firmiana.Host." `List.isPrefixOf` name d

    -- the definitions that refer to each definition (by owner)
    users :: Map.Map String [MDef]
    users = Map.fromListWith (flip (++))
              [ (name r, [d]) | d <- clones, Just body <- [mdBody d], c <- exprRefs body, Just r <- [Map.lookup c byId], name r /= name d ]

    -- a call inside a wrapper of the runtime (Firmiana.Host.Dialog.open, ...) is reported under the program's definition that uses it
    reported d
      | runtimeOwned d = case climb [name d] [d] of
                           Just u -> name u
                           Nothing -> name d
      | otherwise = name d

    climb _ [] = Nothing
    climb seen (d : queue) =
      case [ u | u <- Map.findWithDefault [] (name d) users, name u `notElem` seen ] of
        us ->
          case [ u | u <- us, not (runtimeOwned u) ] of
            u : _ -> Just u
            [] -> climb (seen ++ map name us) (queue ++ us)


inExpr :: MExpr -> [Found]
inExpr e =
  case mNode e of
    MCall (MExpr _ (MKernel k _)) args | k == hostCallKernelId ->
      (case args of
         MExpr _ (MLit (LString s)) : _ -> Literal s
         _ -> Computed)
      : concatMap inExpr args
    MKernel k _ | k == hostCallKernelId -> [Computed]
    _ -> concatMap inExpr (children e)


-- | the services asked for with a literal that `allow` lacks, each with the first definition that asks for it
missing :: [String] -> HostCalls -> [(String, String)]
missing allow calls =
  [ (name, service)
  | service <- List.nub (map snd lits), service `notElem` allow, name <- take 1 [ n | (n, s) <- lits, s == service ] ]
  where
    lits = hcLiterals calls


-- | the build stops: `manifest` is `elm.json` or `firmiana.json`; `allow` is what the "gui" settings have now
notAllowedProblem :: String -> [String] -> [(String, String)] -> String
notAllowedProblem manifest allow lacks =
  "@@ GUI SERVICE NOT ALLOWED\n" ++ concatMap one lacks ++ add
  where
    absent = List.nub [ s | (_, s) <- lacks, s `elem` knownServices ]
    one (name, service) =
      name ++ " calls the host service " ++ show service ++ ", which the \"gui\" settings of " ++ manifest ++ " do not allow.\n"
      ++ (if service `elem` knownServices then "" else "The GUI host has no such service. Its services: " ++ List.intercalate ", " knownServices ++ "\n")
      ++ "\n"
    add = case absent of
            [] -> ""
            [_] -> "Add it:    " ++ settings
            _ -> "Add them:  " ++ settings
    settings = "\"gui\": { \"allow\": [" ++ List.intercalate ", " (map show (allow ++ absent)) ++ "] }"


-- | printed, the build goes on
computedNote :: String -> String
computedNote name =
  "Note: " ++ name ++ " calls Firmiana.Host.call with a service name that is not a literal, so I cannot check it against \"allow\" in\n"
  ++ "the \"gui\" settings. If the service is not allowed, the call fails when it runs, with NotAllowed."
