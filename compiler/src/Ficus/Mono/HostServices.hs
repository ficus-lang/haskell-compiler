{-# OPTIONS_GHC -Wall #-}
{-# LANGUAGE TemplateHaskell #-}
module Ficus.Mono.HostServices
  ( knownServices
  , wrapperFiles
  , wrapperModuleNames
  , wrapperNeedsJson
  )
  where


-- Ficus GUI-R3b (gui-host docs/GUI-E-DESIGN.md, section 1): the wrappers of the GUI host's services, `Ficus.Host.Dialog` (open, save)
-- and `Ficus.Host.File` (read, write), and the one list of the service names that the GUI host knows (used by the "allow" decoder and
-- the collector, Ficus.Mono.GuiAllow).
--
-- The wrappers are overlay modules like `Ficus.Host`, importable from `.fic` modules only. They use elm/json, so they are written
-- only to projects whose manifest lists it; a module of the same name in the project wins (the project's source directories come
-- first).


import Ficus.Mono.Embed (embedFiles)


-- | the services of the GUI host (section 1 of the design); a name that is not here is no service
knownServices :: [String]
knownServices =
  [ "dialog.open", "dialog.save", "file.read", "file.write" ]


-- | (file below the overlay directory, source)
wrapperFiles :: [(FilePath, String)]
wrapperFiles =
  [ ("Ficus/Host/Dialog.fic", $(embedFiles [ "overlay/Ficus/Host/Dialog.fic" ]))
  , ("Ficus/Host/File.fic", $(embedFiles [ "overlay/Ficus/Host/File.fic" ]))
  ]


-- | the modules of the wrappers
wrapperModuleNames :: [String]
wrapperModuleNames =
  [ "Ficus.Host.Dialog", "Ficus.Host.File" ]


-- | the hint of the import error for a wrapper that was not written because the project does not list elm/json
wrapperNeedsJson :: String -> String
wrapperNeedsJson name =
  "`" ++ name ++ "` is a Ficus module of the GUI host's services. It uses elm/json, so it is there only when the \"dependencies\" of\
  \ your elm.json list \"elm/json\" (`elm install elm/json`), and only for `.fic` modules."
