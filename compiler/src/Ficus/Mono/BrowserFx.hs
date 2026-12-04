{-# OPTIONS_GHC -Wall #-}
{-# LANGUAGE TemplateHaskell, PatternGuards #-}
module Ficus.Mono.BrowserFx
  ( browserFxKernels
  , decodeEventId
  , isVisibilityInfo
  , visibilityField
  , browserFxRuntime
  , bodyUsesBrowserFx
  , patchSched
  , patchReplay
  )
  where


-- Ficus DOM-d (docs/DOM-DESIGN.md section 8): the kernels of elm/browser's effect modules and of the navigation commands.
--
-- Browser.Events and Browser.AnimationManager are compiled from elm/browser's source (effect managers, Ficus.Mono.Effects); their
-- `Elm.Kernel.Browser.*` calls are kernels of this table by the direct ids `elm/core:Browser.<name>` (Kernel.directKernelIds): `doc` and
-- `window` the strings "d" and "w", `visibilityInfo` (`isVisibilityInfo`) the strings of every current browser, `decodeEvent` (keyed by the class of its
-- message, Spec) decodes the event through DOM-c's misses (runtime/fic_browser.h fic_bx_decode) and builds the Maybe. Browser.Navigation's
-- functions are redirected to overlay/FicOverlayBrowser.elm (Ficus.Mono.Overlay), which calls the kernel `navigate`.
--
-- The bindings (runtime/fic_browser.h) are new kinds of runtime/fic_sched.h's async bindings; `patchSched` adds them to the scheduler
-- text only in programs that call `fic_bx_`, so the C of every other program is unchanged.


import qualified Data.List as List

import qualified AST.Canonical as Can
import qualified AST.Prim.Name as N
import qualified AST.Prim.Module as Module
import qualified String

import qualified Reporting.Annotation as A

import Ficus.Mono.Embed (embedFiles)


-- | (callee id, arity, ownership signature) of the kernels
browserFxKernels :: [(String, Int, String)]
browserFxKernels =
  [ ("elm/core:Browser.on", 3, "bbo"), ("elm/core:Browser.rAF", 1, "s"), ("elm/core:Browser.now", 1, "s")
  , ("author/project:FicOverlayBrowser.locationHref", 1, "s"), ("author/project:FicOverlayBrowser.navKey", 1, "s")
  , ("author/project:FicOverlayBrowser.navigate", 2, "so")
  , ("elm/core:Browser.doc", 0, ""), ("elm/core:Browser.window", 0, "")
  , (decodeEventId, 2, "bb"), ("author/project:FicOverlayBrowser.domCall", 2, "bb")
  ]


-- | Browser.Events' `Elm.Kernel.Browser.decodeEvent decoder event`: keyed by the class of `msg` (the specializer, from the node's type),
-- so that the C generator builds the Maybe
decodeEventId :: String
decodeEventId = "elm/core:Browser.decodeEvent"


-- | Browser.Events.onVisibilityChange: `let info = Elm.Kernel.Browser.visibilityInfo () in .. info.change .. info.hidden ..`. The
-- kernel's type is free, so `info` is let-polymorphic and each access types it as a record of one field (they would read the same
-- slot): the specializer drops the `let` and reads the accesses as the strings of every current browser (and jsdom), which Elm's
-- `_Browser_visibilityInfo` gives there.
isVisibilityInfo :: Can.Expr -> Bool
isVisibilityInfo (A.At _ rhs) =
  case rhs of
    Can.Call (A.At _ (Can.VarKernel home n)) [_] -> String.toChars (Module.kernelToString home) == "Browser" && N.toChars n == "visibilityInfo"
    _ -> False


visibilityField :: String -> String -> String -> Maybe String
visibilityField did local field
  | "elm/browser:Browser.Events." `List.isPrefixOf` did && local == "info" = lookup field [("change", "visibilitychange"), ("hidden", "hidden")]
  | otherwise = Nothing


browserFxRuntime :: String
browserFxRuntime =
  $(embedFiles [ "runtime/fic_bx_live.h", "runtime/fic_browser.h" ])     -- R2 #2: the live events first


bodyUsesBrowserFx :: String -> Bool
bodyUsesBrowserFx body = "fic_bx_" `List.isInfixOf` body


-- | runtime/fic_sched.h with the hooks of runtime/fic_browser.h (anchors that the other patches keep)
patchSched :: String -> Either String String
patchSched text =
  do  t1 <- replaceOnce
              "static void fic_sched_bind_async(fic_proc *p, fic_task_bind *b) {\n"
              "static void fic_sched_bind_async(fic_proc *p, fic_task_bind *b) {\n  if (b == NULL && p->timer == FIC_BX_PARKED) { fic_bx_cancel(p); return; }   /* DOM-d: a listener or a frame request */\n"
              text
      t2 <- replaceOnce
              "  case FIC_BIND_INTERVAL: {"
              "  case FIC_BIND_BX_ON: case FIC_BIND_BX_RAF: case FIC_BIND_BX_NOW: case FIC_BIND_BX_NAV: case FIC_BIND_BX_DOM: fic_bx_start(p, b); break;   /* DOM-d */\n  case FIC_BIND_INTERVAL: {"
              t1
      t3 <- replaceOnce
              "static FIC_UNUSED void fic_platform_teardown(void) {\n  int i;\n"
              "static FIC_UNUSED void fic_platform_teardown(void) {\n  int i;\n  fic_bx_teardown();                                                /* DOM-d: the listeners and frame requests */\n"
              t2
      return (header ++ t3)
  where
    header =
      "/* DOM-d: fic_sched.h with the hooks of runtime/fic_browser.h (Ficus.Mono.BrowserFx.patchSched) */\n"
      ++ "#define FIC_BIND_BX_ON 80u\n#define FIC_BIND_BX_RAF 81u\n#define FIC_BIND_BX_NOW 82u\n#define FIC_BIND_BX_NAV 83u\n#define FIC_BIND_BX_DOM 84u\n"
      ++ "#define FIC_BX_PARKED 3                      /* fic_proc.timer of a listener or a frame request (runtime/fic_browser.h) */\n"
      ++ "static void fic_bx_start(void *p, void *b);\nstatic void fic_bx_cancel(void *p);\nstatic void fic_bx_teardown(void);\n"


-- | DOM-d: in a browser program with effects, the event loop runs the lines of a replayed trace (FIC_DOM_EVENTS, natively; the
-- reactor's stubs give none) before the first timer due after each; under FIC_TIME the virtual clock moves to the line's time
patchReplay :: String -> Either String String
patchReplay text =
  do  t1 <- replaceOnce "  fic_clock_init();\n  while (fic_tm_len != 0" "  fic_clock_init();\n  while ((fic_tm_len != 0 || fic_browser_replay_at() >= 0)" text     -- also IO's condition
      if "    fic_timer t = fic_tm[0];\n" `List.isInfixOf` t1
        then replaceOnce "    fic_timer t = fic_tm[0];\n" (unlines ("    fic_timer t;" : step ++ ["    t = fic_tm[0];"])) t1
        else replaceOnce "    fic_timer t;\n" (unlines ("    fic_timer t;" : step)) t1     -- IO-c's loop patch (Ficus.Mono.Loop) declares t first
  where
    step =
      [ "    double fic_rp = fic_browser_replay_at();                     /* DOM-d: the replayed host calls (fic_vdom_event.h) */"
      , "    if (fic_rp >= 0 && (fic_tm_len == 0 || !fic_clock_virtual || fic_rp < fic_tm[0].deadline)) {"
      , "      if (fic_clock_virtual && fic_rp > fic_clock_vnow) fic_clock_vnow = fic_rp;"
      , "      fic_browser_replay_one();"
      , "      continue;"
      , "    }"
      ]


replaceOnce :: String -> String -> String -> Either String String
replaceOnce old new text =
  case breakOn old text of
    Just (before, after) | Nothing <- breakOn old after -> Right (before ++ new ++ after)
    Just _ -> Left ("DOM-d: the scheduler text has the anchor twice: " ++ take 60 old)
    Nothing -> Left ("DOM-d: the scheduler text lacks the anchor: " ++ take 60 old)
  where
    breakOn pat s = go [] s
      where
        go acc rest
          | pat `List.isPrefixOf` rest = Just (reverse acc, drop (length pat) rest)
          | otherwise = case rest of { c : cs -> go (c : acc) cs; [] -> Nothing }
