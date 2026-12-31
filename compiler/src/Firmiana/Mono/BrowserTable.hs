{-# OPTIONS_GHC -Wall #-}
-- | Firmiana (FLAGS-DOC): the functions of elm/browser that make a program, in one list. overlay/FmnOverlayBrowser.elm has a function of the
-- same name for each: Firmiana.Mono.Overlay redirects to it, Firmiana.Mono.Kernel and Firmiana.Mono.Marks key its flags by their exact type
-- (the C generator decodes them with the port decoder of that type), Firmiana.Mono.BrowserProgram names it in a message.
module Firmiana.Mono.BrowserTable
  ( programNames
  , programOverlayId
  , overlayProgram
  , flagsVariables
  )
  where


-- | the name in elm/browser's module Browser, and the index of the variable `flags` in its type (the variables in the order of the type:
-- `flags` is the argument of `init`, the first field); Browser.sandbox has () flags, no variable
programs :: [(String, Maybe Int)]
programs =
  [ ("sandbox", Nothing), ("element", Just 0), ("document", Just 0), ("application", Just 0) ]


programNames :: [String]
programNames = map fst programs


-- | the overlay's function
programOverlayId :: String -> String
programOverlayId name = "author/project:FmnOverlayBrowser." ++ name


-- | the overlay's function for a function of a package (Firmiana.Mono.Overlay.overlayId)
overlayProgram :: String -> Maybe String
overlayProgram cid =
  lookup cid [ ("elm/browser:Browser." ++ name, programOverlayId name) | name <- programNames ]


-- | the flags of the browser programs: the overlay's function and the index of the variable
flagsVariables :: [(String, Int)]
flagsVariables =
  [ (programOverlayId name, ix) | (name, Just ix) <- programs ]
