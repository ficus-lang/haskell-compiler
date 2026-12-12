-- R23: System.FilePath is T5.FilePath.
module Paths (paths) where

import System.FilePath ((</>), (<.>))
import qualified System.FilePath as FP


samples :: [FilePath]
samples =
  [ "", ".", "..", "/", "//", "///", "a", "a/", "a//", "/a", "//a", "a/b", "a//b", "a/b/", "/a/b", "./a", "a/./b", "a/.", "/.", "/./", "./", "a/..", "../a"
  , "a.b", "a.b.c", ".a", ".a.b", "a.", "a..b", "..a", "a.b/c", "a.b/c.d", "a/.b", "a/b.", "/a.b", "elm-stuff/0.19.3/d.dat", "src/Main.elm", "src/Main.fic"
  , "Foo/Bar.Baz.elmi", "é/ü.x", "a b/c d.e f", "//a//b//", "a/b/../c", "A", "/A/b" ]


paths :: [String]
paths =
  concat
    [ [ unwords (show p : map show [ FP.takeExtension p, FP.dropExtension p, FP.takeExtensions p, FP.takeFileName p, FP.dropFileName p, FP.takeBaseName p, FP.takeDirectory p
          , FP.addTrailingPathSeparator p, FP.dropTrailingPathSeparator p, FP.normalise p ])
      , show (FP.splitExtension p, FP.splitFileName p, FP.splitPath p, FP.splitDirectories p)
      , show (FP.isRelative p, FP.isAbsolute p, FP.hasTrailingPathSeparator p, FP.isExtensionOf "b" p, ".d" `FP.isExtensionOf` p, FP.joinPath (FP.splitPath p), FP.joinPath (FP.splitDirectories p))
      ]
    | p <- samples ]
    ++ [ unwords (map show [ p </> q, p <.> q, FP.replaceExtension p q, FP.replaceFileName p q, FP.makeRelative p q ]) | p <- samples, q <- samples ]
    ++ [ show (filter (FP.equalFilePath p) samples) | p <- samples ]
    ++ [ show (FP.joinPath ["a", "b/", "c"], "a" </> "b" </> "c" <.> "d", map (</> "x") ["a", "b/"], FP.pathSeparator : "x") ]
