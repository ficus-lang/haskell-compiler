{-# LANGUAGE PatternSynonyms #-}
module Generate.Mode
  ( Mode
  , pattern Dev
  , pattern Prod
  , tailLocals
  , withTailLocals
  , isDebug
  , ShortFieldNames
  , shortenFieldNames
  )
  where


import qualified Data.List as List
import qualified Data.Map as Map
import qualified Data.Maybe as Maybe

import qualified AST.Optimized as Opt
import qualified AST.Prim.Name as N
import qualified Elm.Compiler.Type.Extract as Extract
import qualified Generate.JavaScript.Name as JsName



-- MODE


-- Ficus LAZY-doc (packages request 20): the second field says that tail-call loops run on locals and clear their parameters (a program
-- that uses `Lazy`, JavaScript.generate). `Dev` and `Prod` are Elm's two modes as before, so their users do not see the field.
data Mode
  = DevMode (Maybe Extract.Types) Bool
  | ProdMode ShortFieldNames Bool


pattern Dev :: Maybe Extract.Types -> Mode
pattern Dev types <- DevMode types _
  where Dev types = DevMode types False


pattern Prod :: ShortFieldNames -> Mode
pattern Prod fields <- ProdMode fields _
  where Prod fields = ProdMode fields False


{-# COMPLETE Dev, Prod #-}


tailLocals :: Mode -> Bool
tailLocals mode =
  case mode of
    DevMode  _ flag -> flag
    ProdMode _ flag -> flag


withTailLocals :: Mode -> Mode
withTailLocals mode =
  case mode of
    DevMode  types  _ -> DevMode types True
    ProdMode fields _ -> ProdMode fields True


isDebug :: Mode -> Bool
isDebug mode =
  case mode of
    Dev mi -> Maybe.isJust mi
    Prod _ -> False



-- SHORTEN FIELD NAMES


type ShortFieldNames =
  Map.Map N.Name JsName.Name


shortenFieldNames :: Opt.GlobalGraph -> ShortFieldNames
shortenFieldNames (Opt.GlobalGraph _ frequencies) =
  Map.foldr addToShortNames Map.empty $
    Map.foldrWithKey addToBuckets Map.empty frequencies


addToBuckets :: N.Name -> Int -> Map.Map Int [N.Name] -> Map.Map Int [N.Name]
addToBuckets field frequency buckets =
  Map.insertWith (++) frequency [field] buckets


addToShortNames :: [N.Name] -> ShortFieldNames -> ShortFieldNames
addToShortNames fields shortNames =
  List.foldl' addField shortNames fields


addField :: ShortFieldNames -> N.Name -> ShortFieldNames
addField shortNames field =
  let rename = JsName.fromInt (Map.size shortNames) in
  Map.insert field rename shortNames
