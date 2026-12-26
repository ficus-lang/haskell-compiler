{-# LANGUAGE CPP #-}
-- Firmiana (T5-A4, docs/T5-TRANSLATOR-DESIGN.md): the mutable state of the type checker.
--
-- The constraint generator, the solver, the unifier and the readout run in the monad `M d` (`Check` in Type.Type, where d
-- is Descriptor) and reach their state only through the operations below.  There are two implementations with the same
-- exports; the cabal flag `persistent-types` (off) chooses one here, and no other module can tell which:
--
--   Type.Store.Mutable      a newtype over IO with IORefs and mutable vectors (the default)
--   Type.Store.Persistent   a pure state monad over IntMaps, the references are Ints: the form that Firmiana can express
--
-- The operations:
--
--   Point d     the variables: fresh, get, set, modify, union, equivalent, redundant
--   Pools d     the variables by rank: newPools, poolCount, readPool, writePool, modifyPool, growPools (more ranks,
--               empty, in place: every holder of the pools sees them), freezePools (the pools must not be used afterwards)
--   Flag        newFlag, raise, isRaised
--   Counter     newCounter, nextCount (0, 1, ...)
--   Recording d the maps of Type.Recorder: newRecording, recordNode, recordDef (False: the key was there already, and
--               nothing changed), recordedNodes, recordedDefs
--   run         a run has a store of its own; its references mean nothing outside it
--   loop        a step again and again until it gives Right (STACK-1: a loop in Firmiana, where a recursion through >>= keeps C frames)
module Type.Store
  ( M
  , run, loop
  , Point, fresh, get, set, modify, union, equivalent, redundant
  , Pools, newPools, poolCount, readPool, writePool, modifyPool, growPools, freezePools
  , Flag, newFlag, raise, isRaised
  , Counter, newCounter, nextCount
  , Recording, newRecording, recordNode, recordDef, recordedNodes, recordedDefs
  )
  where


#ifdef FIRMIANA_PERSISTENT_TYPES
import Type.Store.Persistent
#else
import Type.Store.Mutable
#endif
