{-# LANGUAGE RankNTypes #-}
-- | Generic queries over the GHC syntax tree (what the syb package offers, which is not in the global database).
module T5.Generic (foldTree, foldTreeUntil, on) where

import Data.Data (Data, cast, gmapQ)
import Data.Typeable (Typeable)

import GHC.Data.FastString (FastString)
import GHC.Types.SrcLoc (SrcSpan, RealSrcSpan)


-- | Collect the results of a query at every node, outside first.
foldTree :: Data a => (forall d. Data d => d -> [r]) -> a -> [r]
foldTree q = foldTreeUntil (\x -> (q x, False))


-- | The query also says whether to stop below the node.
foldTreeUntil :: forall a r. Data a => (forall d. Data d => d -> ([r], Bool)) -> a -> [r]
foldTreeUntil q top = go top []
  where
    go :: forall d. Data d => d -> [r] -> [r]
    go x rest
      | leaf x = rest
      | otherwise =
          let (rs, stop) = q x
          in rs ++ (if stop then rest else foldr (\k acc -> k acc) rest (gmapQ go x))


leaf :: forall d. Data d => d -> Bool
leaf x =
  case (cast x :: Maybe SrcSpan, cast x :: Maybe RealSrcSpan, cast x :: Maybe FastString) of
    (Nothing, Nothing, Nothing) -> False
    _ -> True


on :: (Typeable a, Typeable b) => (b -> [r]) -> a -> [r]
on f x = maybe [] f (cast x)
