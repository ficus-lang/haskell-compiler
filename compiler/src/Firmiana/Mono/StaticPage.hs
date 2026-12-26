{-# OPTIONS_GHC -Wall #-}
module Firmiana.Mono.StaticPage
  ( definitions
  , mainCall
  )
  where


-- Firmiana COMPAT-a (item P): a static view (`main : Html msg`, Firmiana.Mono.VDom) in a page. A WASM reactor (NAME.mjs, the HTML
-- pages of WEB-html) draws it into the page's node with the diff of the browser programs (runtime/fmn_vdom_diff.h), as
-- `Elm.Main.init({node})` does for Elm's static program; its events go nowhere (Elm's static `sendToApp` does nothing). A
-- command (a native executable or NAME.wasm) prints the HTML, as before.


-- | the functions the diff runtime wants of a program, for the view in the global `view`
definitions :: String -> [String]
definitions view =
  [ "/* COMPAT-a: a static view in a page (runtime/fmn_vdom_diff.h); a command prints its HTML */"
  , "static fmn_ref fmn_browser_view(void) { FMN_RC_DUP(" ++ view ++ "); return " ++ view ++ "; }"
  , "static FMN_UNUSED int fmn_browser_kind_of(void) { return 0; }"
  , "static void fmn_browser_send(fmn_word fmn_w) { FMN_RC_DROP(fmn_w.p); }     /* Elm's static program ignores messages */"
  , ""
  ]


-- | the lines of `fmn_main` that show the view
mainCall :: String -> [String]
mainCall view =
  [ "#ifdef FMN_WASM_REACTOR"
  , "fmn_browser_start();"
  , "#else"
  , "fmn_vdom_print_html(" ++ view ++ ");"
  , "#endif"
  ]
