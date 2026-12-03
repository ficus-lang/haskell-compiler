module WasmYieldO9
  ( patchConc
  )
  where

-- R2 #1: Concurrent's O9 under WASM-yield. fic_conc_fx_pending (runtime/fic_conc.h) keeps a channel message that finds no listen
-- while an effects dispatch of the Concurrent manager is under way: natively the manager's `cmds` is set, or its FX mail waits in
-- its mailbox. In a reactor build WASM-yield defers the dispatch's mails (fic_wasm_yield_defer): every manager's `cmds` is already
-- none and the mail waits among the deferred actions, in no mailbox, so the message was dropped where native C and JS keep it.
-- The reactor's program C (only that: native and WASI command builds keep their text) also asks the deferred actions
-- (fic_wasm_yield_fx_to, runtime/fic_wasm_yield.h).

import qualified Data.List as List


-- | the program's C for a reactor: unchanged without Concurrent, Left when the anchor is not found exactly once
patchConc :: String -> Either String String
patchConc text
  | not (header `List.isInfixOf` text) = Right text
  | otherwise =
      case breakOn anchor text of
        Just (a, b) | breakOn anchor b == Nothing && breakOn header b == Nothing && header `List.isSuffixOf` a ->
          Right (take (length a - length header) a ++ proto ++ header ++ anchor ++ extra ++ b)
        _ -> Left "internal: WASM-yield: the program's C has not exactly one test of fic_conc_fx_pending"
  where
    header = "static int fic_conc_fx_pending(void) {\n  fic_router *r = (fic_router *)fic_conc_router_ref;\n  fic_ref q;\n"
    anchor = "  if (fic_mgrs[r->mgr].cmds != FIC_NONE) return 1;\n"
    proto = "static int fic_wasm_yield_fx_to(fic_ref proc);     /* R2 #1: runtime/fic_wasm_yield.h */\n"
    extra = "  if (fic_wasm_yield_fx_to(r->proc)) return 1;      /* R2 #1: the dispatch's FX mail waits among WASM-yield's deferred actions */\n"


breakOn :: String -> String -> Maybe (String, String)
breakOn pat = go ""
  where
    go acc r
      | pat `List.isPrefixOf` r = Just (reverse acc, drop (length pat) r)
      | otherwise = case r of { [] -> Nothing; c : r' -> go (c : acc) r' }
