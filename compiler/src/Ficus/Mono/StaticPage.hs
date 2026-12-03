{-# OPTIONS_GHC -Wall #-}
module Ficus.Mono.StaticPage
  ( definitions
  , mainCall
  )
  where


-- Ficus COMPAT-a (item P): a static view (`main : Html msg`, Ficus.Mono.VDom) in a page. A WASM reactor (NAME.mjs, the HTML
-- pages of WEB-html) draws it into the page's node with the diff of the browser programs (runtime/fic_vdom_diff.h), as
-- `Elm.Main.init({node})` does for Elm's static program; its events go nowhere (Elm's static `sendToApp` does nothing). A
-- command (a native executable or NAME.wasm) prints the HTML, as before.


-- | the functions the diff runtime wants of a program, for the view in the global `view`
definitions :: String -> [String]
definitions view =
  [ "/* COMPAT-a: a static view in a page (runtime/fic_vdom_diff.h); a command prints its HTML */"
  , "static fic_ref fic_browser_view(void) { FIC_RC_DUP(" ++ view ++ "); return " ++ view ++ "; }"
  , "static FIC_UNUSED int fic_browser_kind_of(void) { return 0; }"
  , "static void fic_browser_send(fic_word fic_w) { FIC_RC_DROP(fic_w.p); }     /* Elm's static program ignores messages */"
  , ""
  ]


-- | the lines of `fic_main` that show the view
mainCall :: String -> [String]
mainCall view =
  [ "#ifdef FIC_WASM_REACTOR"
  , "fic_browser_start();"
  , "#else"
  , "fic_vdom_print_html(" ++ view ++ ");"
  , "#endif"
  ]
