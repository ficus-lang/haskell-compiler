-- | What HeldPlugin puts in the place of library functions that leave elements for later: the same results, with every element
-- computed at once, as the lists, Maybes and maps of Firmiana have them.
module HeldRuntime (mapList, mapMaybe_, mapPair, mapRight, zipWithList, zipWith3List) where

mapList :: (a -> b) -> [a] -> [b]
mapList f xs = case xs of { [] -> []; a : as -> let b = f a; bs = mapList f as in b `seq` bs `seq` (b : bs) }
{-# NOINLINE mapList #-}

mapMaybe_ :: (a -> b) -> Maybe a -> Maybe b
mapMaybe_ f m = case m of { Nothing -> Nothing; Just a -> let b = f a in b `seq` Just b }
{-# NOINLINE mapMaybe_ #-}

mapPair :: (a -> b) -> (c, a) -> (c, b)
mapPair f (c, a) = let b = f a in b `seq` (c, b)
{-# NOINLINE mapPair #-}

mapRight :: (a -> b) -> Either c a -> Either c b
mapRight f e = case e of { Left c -> Left c; Right a -> let b = f a in b `seq` Right b }
{-# NOINLINE mapRight #-}

zipWithList :: (a -> b -> c) -> [a] -> [b] -> [c]
zipWithList f xs ys = case xs of { [] -> []; a : as -> case ys of { [] -> []; b : bs -> let { c = f a b; cs = zipWithList f as bs } in c `seq` cs `seq` (c : cs) } }
{-# NOINLINE zipWithList #-}

zipWith3List :: (a -> b -> c -> d) -> [a] -> [b] -> [c] -> [d]
zipWith3List f xs ys zs = case (xs, ys, zs) of { (a : as, b : bs, c : cs) -> let { d = f a b c; ds = zipWith3List f as bs cs } in d `seq` ds `seq` (d : ds); _ -> [] }
{-# NOINLINE zipWith3List #-}
