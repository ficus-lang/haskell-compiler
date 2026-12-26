{-# OPTIONS_GHC -Wall #-}
{-# LANGUAGE TemplateHaskell, PatternGuards #-}
module Firmiana.Mono.BrowserFx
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


-- Firmiana DOM-d (docs/DOM-DESIGN.md section 8): the kernels of elm/browser's effect modules and of the navigation commands.
--
-- Browser.Events and Browser.AnimationManager are compiled from elm/browser's source (effect managers, Firmiana.Mono.Effects); their
-- `Elm.Kernel.Browser.*` calls are kernels of this table by the direct ids `elm/core:Browser.<name>` (Kernel.directKernelIds): `doc` and
-- `window` the strings "d" and "w", `visibilityInfo` (`isVisibilityInfo`) the strings of every current browser, `decodeEvent` (keyed by the class of its
-- message, Spec) decodes the event through DOM-c's misses (runtime/fmn_browser.h fmn_bx_decode) and builds the Maybe. Browser.Navigation's
-- functions are redirected to overlay/FmnOverlayBrowser.elm (Firmiana.Mono.Overlay), which calls the kernel `navigate`.
--
-- The bindings (runtime/fmn_browser.h) are new kinds of runtime/fmn_sched.h's async bindings; `patchSched` adds them to the scheduler
-- text only in programs that call `fmn_bx_`, so the C of every other program is unchanged.


import qualified Data.List as List

import qualified AST.Canonical as Can
import qualified AST.Prim.Name as N
import qualified AST.Prim.Module as Module
import qualified String

import qualified Reporting.Annotation as A

import Firmiana.Mono.Embed (embedFiles)
import Data.List.Utils (breakOn)


-- | (callee id, arity, ownership signature) of the kernels
browserFxKernels :: [(String, Int, String)]
browserFxKernels =
  [ ("elm/core:Browser.on", 3, "bbo"), ("elm/core:Browser.rAF", 1, "s"), ("elm/core:Browser.now", 1, "s")
  , ("author/project:FmnOverlayBrowser.locationHref", 1, "s"), ("author/project:FmnOverlayBrowser.navKey", 1, "s")
  , ("author/project:FmnOverlayBrowser.navigate", 2, "so")
  , ("elm/core:Browser.doc", 0, ""), ("elm/core:Browser.window", 0, "")
  , (decodeEventId, 2, "bb"), ("author/project:FmnOverlayBrowser.domCall", 2, "bb")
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
  $(embedFiles [ "runtime/fmn_bx_live.h", "runtime/fmn_browser.h" ])     -- R2 #2: the live events first


bodyUsesBrowserFx :: String -> Bool
bodyUsesBrowserFx body = "fmn_bx_" `List.isInfixOf` body


-- | runtime/fmn_sched.h with the hooks of runtime/fmn_browser.h (anchors that the other patches keep)
patchSched :: String -> Either String String
patchSched text =
  do  t1 <- replaceOnce
              "static void fmn_sched_bind_async(fmn_proc *p, fmn_task_bind *b) {\n"
              "static void fmn_sched_bind_async(fmn_proc *p, fmn_task_bind *b) {\n  if (b == NULL && p->timer == FMN_BX_PARKED) { fmn_bx_cancel(p); return; }   /* DOM-d: a listener or a frame request */\n"
              text
      t2 <- replaceOnce
              "  case FMN_BIND_INTERVAL: {"
              "  case FMN_BIND_BX_ON: case FMN_BIND_BX_RAF: case FMN_BIND_BX_NOW: case FMN_BIND_BX_NAV: case FMN_BIND_BX_DOM: fmn_bx_start(p, b); break;   /* DOM-d */\n  case FMN_BIND_INTERVAL: {"
              t1
      t3 <- replaceOnce
              "static FMN_UNUSED void fmn_platform_teardown(void) {\n  int i;\n"
              "static FMN_UNUSED void fmn_platform_teardown(void) {\n  int i;\n  fmn_bx_teardown();                                                /* DOM-d: the listeners and frame requests */\n"
              t2
      return (header ++ t3)
  where
    header =
      "/* DOM-d: fmn_sched.h with the hooks of runtime/fmn_browser.h (Firmiana.Mono.BrowserFx.patchSched) */\n"
      ++ "#define FMN_BIND_BX_ON 80u\n#define FMN_BIND_BX_RAF 81u\n#define FMN_BIND_BX_NOW 82u\n#define FMN_BIND_BX_NAV 83u\n#define FMN_BIND_BX_DOM 84u\n"
      ++ "#define FMN_BX_PARKED 3                      /* fmn_proc.timer of a listener or a frame request (runtime/fmn_browser.h) */\n"
      ++ "static void fmn_bx_start(void *p, void *b);\nstatic void fmn_bx_cancel(void *p);\nstatic void fmn_bx_teardown(void);\n"


-- | DOM-d: in a browser program with effects, the event loop runs the lines of a replayed trace (FMN_DOM_EVENTS, natively; the
-- reactor's stubs give none) before the first timer due after each; under FMN_TIME the virtual clock moves to the line's time
patchReplay :: String -> Either String String
patchReplay text =
  do  t1 <- replaceOnce "  fmn_clock_init();\n  while (fmn_tm_len != 0" "  fmn_clock_init();\n  while ((fmn_tm_len != 0 || fmn_browser_replay_at() >= 0)" text     -- also IO's condition
      if "    fmn_timer t = fmn_tm[0];\n" `List.isInfixOf` t1
        then replaceOnce "    fmn_timer t = fmn_tm[0];\n" (unlines ("    fmn_timer t;" : step ++ ["    t = fmn_tm[0];"])) t1
        else replaceOnce "    fmn_timer t;\n" (unlines ("    fmn_timer t;" : step)) t1     -- IO-c's loop patch (Firmiana.Mono.Loop) declares t first
  where
    step =
      [ "    double fmn_rp = fmn_browser_replay_at();                     /* DOM-d: the replayed host calls (fmn_vdom_event.h) */"
      , "    if (fmn_rp >= 0 && (fmn_tm_len == 0 || !fmn_clock_virtual || fmn_rp < fmn_tm[0].deadline)) {"
      , "      if (fmn_clock_virtual && fmn_rp > fmn_clock_vnow) fmn_clock_vnow = fmn_rp;"
      , "      fmn_browser_replay_one();"
      , "      continue;"
      , "    }"
      ]


replaceOnce :: String -> String -> String -> Either String String
replaceOnce old new text =
  case breakOn old text of
    Just (before, after) | Nothing <- breakOn old after -> Right (before ++ new ++ after)
    Just _ -> Left ("DOM-d: the scheduler text has the anchor twice: " ++ take 60 old)
    Nothing -> Left ("DOM-d: the scheduler text lacks the anchor: " ++ take 60 old)
