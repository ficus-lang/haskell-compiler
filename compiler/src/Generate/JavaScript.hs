{-# LANGUAGE OverloadedStrings, QuasiQuotes, TemplateHaskell #-}
module Generate.JavaScript
  ( generate
  , generateForRepl
  , generateForReplEndpoint
  )
  where


import Prelude hiding (cycle, print)
import qualified Data.ByteString.Builder as B
import qualified Data.List as List
import qualified Data.Map as Map
import qualified Data.Map.Utils as Map
import qualified Data.Set as Set

import qualified Crash
import qualified String as S

import qualified AST.Canonical as Can
import qualified AST.Constraints as Constraints
import qualified AST.Optimized as Opt
import qualified AST.Prim.Module as Module
import qualified AST.Prim.Name as N
import qualified Data.Index as Index
import qualified Elm.Kernel as K
import qualified Elm.ModuleName as ModuleName
import qualified Elm.Package as Pkg
import qualified Generate.JavaScript.Builder as JS
import qualified Generate.JavaScript.Expression as Expr
import qualified Generate.JavaScript.Functions as Functions
import qualified Generate.JavaScript.Name as JsName
import qualified Generate.Mode as Mode
import qualified Firmiana.JsDomPatch as JsDomPatch
import qualified Firmiana.JsLinkPatch as JsLinkPatch
import qualified Firmiana.JsOverlay as JsO
import qualified Firmiana.Ports as Ports
import qualified Reporting.Doc as D
import qualified Reporting.Render.Type as RT
import qualified Reporting.Render.Type.Localizer as L



-- GENERATE


type Graph = Map.Map Opt.Global Opt.Node
type Mains = Map.Map ModuleName.Canonical Opt.Main


generate :: Maybe Bool -> Mode.Mode -> Opt.GlobalGraph -> Mains -> B.Builder
generate domRecover givenMode (Opt.GlobalGraph givenGraph _) mains =     -- domRecover: --dom-recover (Firmiana.JsDomPatch)
  let
    -- Firmiana COMPAT-2 (#2149): `target="_self"` links of a Browser.application go to onUrlRequest
    -- Firmiana COMPAT-3: elm/virtual-dom's kernel survives setters the DOM refuses (#2032 #2060 #2144 #2245)
    graph = JsDomPatch.patchDom domRecover (JsLinkPatch.selfLinks givenGraph (Map.keys mains)) (Map.keys mains)
    mode = if usesLazy graph then Mode.withTailLocals givenMode else givenMode
    state = Map.foldrWithKey (addMain mode graph) emptyState mains
    -- Firmiana COMPAT-2 (#2357): several programs in one file: each has the ports its own main reaches
    portScopes = Ports.scopes graph (Map.keys mains)
  in
  "(function(scope){\n'use strict';"
  <> Functions.functions
  <> perfNote mode
  <> stateToBuilder state
  <> (if Map.null portScopes then mempty else Ports.scopeHelper)
  <> toMainExports mode portScopes mains
  <> "}(this));"


-- Firmiana LAZY-doc (packages request 20): the program has the `Lazy` overlay (its marker constructor, as in jsKernelOf)
usesLazy :: Graph -> Bool
usesLazy graph =
  or [ True
     | (Opt.Global (ModuleName.Canonical p h) n) <- Map.keys graph
     , Just o <- [JsO.overlayOf (Pkg.toChars p) (Module.toChars h)]
     , JsO.joRuntimeId o == "fmn_lazy.js"
     , JsO.joMarker o == Just (N.toChars n)
     ]


addMain :: Mode.Mode -> Graph -> ModuleName.Canonical -> Opt.Main -> State -> State
addMain mode graph home _ state =
  addGlobal mode graph state (Opt.Global home N.main)


perfNote :: Mode.Mode -> B.Builder
perfNote mode =
  case mode of
    Mode.Prod _ ->
      ""

    Mode.Dev Nothing ->
      "console.warn('Compiled in DEV mode. Follow the advice at "
      <> B.stringUtf8 (D.makeNakedLink "optimize")
      <> " for better performance and smaller assets.');"

    Mode.Dev (Just _) ->
      "console.warn('Compiled in DEBUG mode. Follow the advice at "
      <> B.stringUtf8 (D.makeNakedLink "optimize")
      <> " for better performance and smaller assets.');"



-- GENERATE FOR REPL


generateForRepl :: Bool -> L.Localizer -> Opt.GlobalGraph -> ModuleName.Canonical -> N.Name -> Can.Annotation -> B.Builder
generateForRepl ansi localizer (Opt.GlobalGraph graph _) home name (Can.Forall _ tipe) =
  let
    mode = Mode.Dev Nothing
    debugState = addGlobal mode graph emptyState (Opt.Global ModuleName.debug [N.ascii|toString|])
    evalState = addGlobal mode graph debugState (Opt.Global home name)
  in
  "process.on('uncaughtException', function(err) { process.stderr.write(err.toString() + '\\n'); process.exit(1); });"
  <> Functions.functions
  <> stateToBuilder evalState
  <> print ansi localizer home name tipe


print :: Bool -> L.Localizer -> ModuleName.Canonical -> N.Name -> Can.Type -> B.Builder
print ansi localizer home name tipe =
  let
    value = JsName.toBuilder (JsName.fromGlobal home name)
    toString = JsName.toBuilder (JsName.fromKernel Module.kernel_debug [N.ascii|toAnsiString|])
    tipeDoc = RT.canToDoc localizer RT.None shown
    -- REPL-FMN: a definition without annotation whose requirements were inferred shows its type, not its `$where` scheme
    shown = case Constraints.unwrap tipe of
      Just (real, _) | Constraints.isInferred tipe -> real
      _ -> tipe
    bool = if ansi then "true" else "false"
  in
  "var _value = " <> toString <> "(" <> bool <> ", " <> value <> ");\n\
  \var _type = " <> B.stringUtf8 (show (D.toString tipeDoc)) <> ";\n\
  \function _print(t) { console.log(_value + (" <> bool <> " ? '\x1b[90m' + t + '\x1b[0m' : t)); }\n\
  \if (_value.length + 3 + _type.length >= 80 || _type.indexOf('\\n') >= 0) {\n\
  \    _print('\\n    : ' + _type.split('\\n').join('\\n      '));\n\
  \} else {\n\
  \    _print(' : ' + _type);\n\
  \}\n"



-- GENERATE FOR REPL ENDPOINT


generateForReplEndpoint :: L.Localizer -> Opt.GlobalGraph -> ModuleName.Canonical -> Maybe N.Name -> Can.Annotation -> B.Builder
generateForReplEndpoint localizer (Opt.GlobalGraph graph _) home maybeName (Can.Forall _ tipe) =
  let
    name = maybe N.replValueToPrint id maybeName
    mode = Mode.Dev Nothing
    debugState = addGlobal mode graph emptyState (Opt.Global ModuleName.debug [N.ascii|toString|])
    evalState = addGlobal mode graph debugState (Opt.Global home name)
  in
  Functions.functions
  <> stateToBuilder evalState
  <> postMessage localizer home maybeName tipe


postMessage :: L.Localizer -> ModuleName.Canonical -> Maybe N.Name -> Can.Type -> B.Builder
postMessage localizer home maybeName tipe =
  let
    name = maybe N.replValueToPrint id maybeName
    value = JsName.toBuilder (JsName.fromGlobal home name)
    toString = JsName.toBuilder (JsName.fromKernel Module.kernel_debug [N.ascii|toAnsiString|])
    tipeDoc = RT.canToDoc localizer RT.None tipe
    toName n = "\"" <> N.toBuilder n <> "\""
  in
  "self.postMessage({\n\
  \  name: " <> maybe "null" toName maybeName <> ",\n\
  \  value: " <> toString <> "(true, " <> value <> "),\n\
  \  type: " <> B.stringUtf8 (show (D.toString tipeDoc)) <> "\n\
  \});\n"



-- GRAPH TRAVERSAL STATE


data State =
  State
    { _revKernels :: [B.Builder]
    , _revBuilders :: [B.Builder]
    , _seenGlobals :: Set.Set Opt.Global
    }


emptyState :: State
emptyState =
  State mempty [] Set.empty


stateToBuilder :: State -> B.Builder
stateToBuilder (State revKernels revBuilders _) =
  prependBuilders revKernels (prependBuilders revBuilders mempty)


prependBuilders :: [B.Builder] -> B.Builder -> B.Builder
prependBuilders revBuilders monolith =
  List.foldl' (\m b -> b <> m) monolith revBuilders



-- ADD DEPENDENCIES


addGlobal :: Mode.Mode -> Graph -> State -> Opt.Global -> State
addGlobal mode graph state@(State revKernels builders seen) global =
  if Set.member global seen then
    state
  else
    addGlobalHelp mode graph global $
      State revKernels builders (Set.insert global seen)


addGlobalHelp :: Mode.Mode -> Graph -> Opt.Global -> State -> State
addGlobalHelp mode graph global state =
  case jsKernelOf graph global of
    Just (o, t) -> addJsKernel mode graph global o t state
    Nothing -> addGlobalHelp0 mode graph global state


-- Firmiana JS-a (generalises T1a-2): a definition of a JavaScript overlay module (Firmiana.JsOverlay: Concurrent, the sized integers,
-- Float32) whose marker constructor is in the program is redirected to its kernel; the module's runtime file (runtime/fmn_conc.js,
-- runtime/fmn_sized.js) is emitted once, after the globals it refers to (for Concurrent the kernels of elm/core's Scheduler and
-- Platform, reached through Task.succeed and Platform.sendToSelf)
jsKernelOf :: Graph -> Opt.Global -> Maybe (JsO.JsOverlay, JsO.Target)
jsKernelOf graph (Opt.Global home@(ModuleName.Canonical p h) n) =
  do  o <- JsO.overlayOf (Pkg.toChars p) (Module.toChars h)
      t <- lookup (N.toChars n) (JsO.joKernels o)
      m <- JsO.joMarker o
      if Map.member (Opt.Global home (N.fromString (S.fromChars m))) graph then Just (o, t) else Nothing


addJsKernel :: Mode.Mode -> Graph -> Opt.Global -> JsO.JsOverlay -> JsO.Target -> State -> State
addJsKernel mode graph global o target state0 =
  let
    named pkg m v = [ g | g@(Opt.Global (ModuleName.Canonical p h) n) <- Map.keys graph, Pkg.toChars p == pkg, Module.toChars h == m, N.toChars n == v ]
    -- a marker constructor is never built, so it is never added as a global: the keys in `seen` of the markers of the modules that
    -- share the runtime file say that the file is emitted
    markers =
      concat [ named "author/project" (JsO.joModule o') mk | o' <- JsO.jsOverlays, JsO.joRuntimeId o' == JsO.joRuntimeId o, Just mk <- [JsO.joMarker o'] ]
    own = [ g | Just mk <- [JsO.joMarker o], g <- named "author/project" (JsO.joModule o) mk ]
    seenNow (State _ _ seen) = any (`Set.member` seen) own
    -- (JS-b) the globals a row needs come first even when another row of its runtime file emitted that file (Word64's Maybe)
    withKernel st0 =
      let st = List.foldl' (addGlobal mode graph) st0 (concat [ named pkg m v | (pkg, m, v) <- JsO.joBefore o ]) in
      if seenNow st then st else
        let
          State ks bs seen = st
          seen' = foldr Set.insert seen markers
        in
        addKernel (State ks bs seen') (B.stringUtf8 (JsO.joRuntime o))
    Opt.Global home name = global
    lhs = "var " <> JsName.toBuilder (JsName.fromGlobal home name) <> " = "
  in
  case target of
    JsO.Runtime expr ->
      addBuilder (withKernel state0) (lhs <> B.stringUtf8 expr <> ";\n")

    -- (JS-c2) the chunks (the kind instances of runtime/fmn_vector_kind.js) each once, after the module's runtime file; a key in `seen`
    -- under the module's home says that a chunk is emitted
    JsO.RuntimeWith chunks expr ->
      let
        addOne st (cid, text, before) =
          -- (JS-c3) one key for every module: the chunk of the port converters is shared by the sized rows and Vector
          let key = Opt.Global ModuleName.basics (N.fromString (S.fromChars ("$jsChunk$" ++ cid))) in
          if Set.member key (_seenGlobals st) then st else
            let State ks bs seen = List.foldl' (addGlobal mode graph) st (concat [ named pkg m v | (pkg, m, v) <- before ]) in
            addKernel (State ks bs (Set.insert key seen)) (B.stringUtf8 text)
      in
      addBuilder (List.foldl' addOne (withKernel state0) chunks) (lhs <> B.stringUtf8 expr <> ";\n")

    JsO.Alias pkg m v ->
      case named pkg m v of
        g@(Opt.Global ahome aname) : _ ->
          addBuilder (addGlobal mode graph state0 g) (lhs <> JsName.toBuilder (JsName.fromGlobal ahome aname) <> ";\n")
        [] ->
          error ("Firmiana.JsOverlay: " ++ pkg ++ ":" ++ m ++ "." ++ v ++ " is not in the program")


addGlobalHelp0 :: Mode.Mode -> Graph -> Opt.Global -> State -> State
addGlobalHelp0 mode graph global state =
  let
    addDeps deps someState =
      Set.foldl' (addGlobal mode graph) someState deps

    globalToChars (Opt.Global (ModuleName.Canonical p h) n) =
      Module.toChars h ++ "." ++ N.toChars n ++ " in " ++ Pkg.toChars p
  in
  case $(Map.require 'addGlobalHelp) global graph globalToChars of
    Opt.Define expr deps ->
      addStmt (addDeps deps state) (
        var global (Expr.generate mode expr)
      )

    Opt.DefineTailFunc argNames body deps ->
      addStmt (addDeps deps state) (
        let (Opt.Global _ name) = global in
        var global (Expr.generateTailDef mode name argNames body)
      )

    Opt.Ctor index arity ->
      addStmt state (
        var global (Expr.generateCtor mode global index arity)
      )

    Opt.Link linkedGlobal ->
      addGlobal mode graph state linkedGlobal

    Opt.Cycle names values functions deps ->
      addStmt (addDeps deps state) (
        generateCycle mode global names values functions
      )

    Opt.Manager effectsType ->
      generateManager mode graph global effectsType state

    Opt.Kernel chunks deps ->
      if isDebugger global && not (Mode.isDebug mode) then
        state
      else
        addKernel (addDeps deps state) (generateKernel mode chunks)

    Opt.Enum index ->
      addStmt state (
        generateEnum mode global index
      )

    Opt.Box ->
      addStmt (addGlobal mode graph state identity) (
        generateBox mode global
      )

    Opt.PortIncoming decoder deps ->
      addStmt (addDeps deps state) (
        generatePort mode global [N.ascii|incomingPort|] decoder
      )

    Opt.PortOutgoing encoder deps ->
      addStmt (addDeps deps state) (
        generatePort mode global [N.ascii|outgoingPort|] encoder
      )


addStmt :: State -> JS.Stmt -> State
addStmt state stmt =
  addBuilder state (JS.stmtToBuilder stmt)


addBuilder :: State -> B.Builder -> State
addBuilder (State revKernels revBuilders seen) builder =
  State revKernels (builder:revBuilders) seen


addKernel :: State -> B.Builder -> State
addKernel (State revKernels revBuilders seen) kernel =
  State (kernel:revKernels) revBuilders seen


var :: Opt.Global -> Expr.Code -> JS.Stmt
var (Opt.Global home name) code =
  JS.Var (JsName.fromGlobal home name) (Expr.codeToExpr code)


isDebugger :: Opt.Global -> Bool
isDebugger (Opt.Global (ModuleName.Canonical _ home) _) =
  Module.toString home == Module.kernelToString Module.kernel_debugger



-- GENERATE CYCLES


generateCycle :: Mode.Mode -> Opt.Global -> [N.Name] -> [(N.Name, Opt.Expr)] -> [Opt.Def] -> JS.Stmt
generateCycle mode (Opt.Global home _) names values functions =
  JS.Block
    [ JS.Block $ map (generateCycleFunc mode home) functions
    , JS.Block $ map (generateSafeCycle mode home) values
    , case map (generateRealCycle home) values of
        [] ->
          JS.EmptyStmt

        realBlock@(_:_) ->
            case mode of
              Mode.Prod _ ->
                JS.Block realBlock

              Mode.Dev _ ->
                JS.Try (JS.Block realBlock) JsName.dollar $ JS.Throw $ JS.String $
                  "Some top-level definitions from `" <> Module.toBuilder (ModuleName._module home) <> "` are causing infinite recursion:\\n"
                  <> drawCycle names
                  <> "\\n\\nThese errors are very tricky, so read "
                  <> B.stringUtf8 (D.makeNakedLink "bad-recursion")
                  <> " to learn how to fix it!"
    ]


generateCycleFunc :: Mode.Mode -> ModuleName.Canonical -> Opt.Def -> JS.Stmt
generateCycleFunc mode home def =
  case def of
    Opt.Def name expr ->
      JS.Var (JsName.fromGlobal home name) (Expr.codeToExpr (Expr.generate mode expr))

    Opt.TailDef name args expr ->
      JS.Var (JsName.fromGlobal home name) (Expr.codeToExpr (Expr.generateTailDef mode name args expr))


generateSafeCycle :: Mode.Mode -> ModuleName.Canonical -> (N.Name, Opt.Expr) -> JS.Stmt
generateSafeCycle mode home (name, expr) =
  JS.FunctionStmt (JsName.fromCycle home name) [] $
    Expr.codeToStmtList (Expr.generate mode expr)


generateRealCycle :: ModuleName.Canonical -> (N.Name, expr) -> JS.Stmt
generateRealCycle home (name, _) =
  let
    safeName = JsName.fromCycle home name
    realName = JsName.fromGlobal home name
  in
  JS.Block
    [ JS.Var realName (JS.Call (JS.Ref safeName) [])
    , JS.ExprStmt $ JS.Assign (JS.LRef safeName) $
        JS.Function Nothing [] [ JS.Return (JS.Ref realName) ]
    ]


drawCycle :: [N.Name] -> B.Builder
drawCycle names =
  let
    topLine       = "\\n  ┌─────┐"
    nameLine name = "\\n  │    " <> N.toBuilder name
    midLine       = "\\n  │     ↓"
    bottomLine    = "\\n  └─────┘"
  in
  mconcat (topLine : List.intersperse midLine (map nameLine names) ++ [ bottomLine ])



-- GENERATE KERNEL


generateKernel :: Mode.Mode -> [K.Chunk] -> B.Builder
generateKernel mode chunks =
  List.foldr (addChunk mode) mempty chunks


addChunk :: Mode.Mode -> K.Chunk -> B.Builder -> B.Builder
addChunk mode chunk builder =
  case chunk of
    K.JS javascript ->
      B.byteString javascript <> builder

    K.ElmVar home name ->
      JsName.toBuilder (JsName.fromGlobal home name) <> builder

    K.JsVar home name ->
      JsName.toBuilder (JsName.fromKernel home name) <> builder

    K.ElmField name ->
      JsName.toBuilder (Expr.generateField mode name) <> builder

    K.JsField int ->
      JsName.toBuilder (JsName.fromInt int) <> builder

    K.JsEnum int ->
      B.intDec int <> builder

    K.Debug ->
      case mode of
        Mode.Dev _ ->
          builder

        Mode.Prod _ ->
          "_UNUSED" <> builder

    K.Prod ->
      case mode of
        Mode.Dev _ ->
          "_UNUSED" <> builder

        Mode.Prod _ ->
          builder



-- GENERATE ENUM


generateEnum :: Mode.Mode -> Opt.Global -> Index.ZeroBased -> JS.Stmt
generateEnum mode global@(Opt.Global home name) index =
  JS.Var (JsName.fromGlobal home name) $
    case mode of
      Mode.Dev _ ->
        Expr.codeToExpr (Expr.generateCtor mode global index 0)

      Mode.Prod _ ->
        JS.Int (Index.toMachine index)



-- GENERATE BOX


generateBox :: Mode.Mode -> Opt.Global -> JS.Stmt
generateBox mode global@(Opt.Global home name) =
  JS.Var (JsName.fromGlobal home name) $
    case mode of
      Mode.Dev _ ->
        Expr.codeToExpr (Expr.generateCtor mode global Index.first 1)

      Mode.Prod _ ->
        JS.Ref (JsName.fromGlobal ModuleName.basics N.identity)


{-# NOINLINE identity #-}
identity :: Opt.Global
identity =
  Opt.Global ModuleName.basics N.identity



-- GENERATE PORTS


generatePort :: Mode.Mode -> Opt.Global -> N.Name -> Opt.Expr -> JS.Stmt
generatePort mode (Opt.Global home name) makePort converter =
  JS.Var (JsName.fromGlobal home name) $
    JS.Call (JS.Ref (JsName.fromKernel Module.kernel_platform makePort))
      [ JS.String (N.toBuilder name)
      , Expr.codeToExpr (Expr.generate mode converter)
      ]



-- GENERATE MANAGER


generateManager :: Mode.Mode -> Graph -> Opt.Global -> Opt.EffectsType -> State -> State
generateManager mode graph (Opt.Global home@(ModuleName.Canonical _ moduleName) _) effectsType state =
  let
    managerLVar =
      JS.LBracket
        (JS.Ref (JsName.fromKernel Module.kernel_platform [N.ascii|effectManagers|]))
        (JS.String (Module.toBuilder moduleName))

    (deps, args, stmts) =
      generateManagerHelp home effectsType

    createManager =
      JS.ExprStmt $ JS.Assign managerLVar $
        JS.Call (JS.Ref (JsName.fromKernel Module.kernel_platform [N.ascii|createManager|])) args
  in
  addStmt (List.foldl' (addGlobal mode graph) state deps) $
    JS.Block (createManager : stmts)


generateLeaf :: ModuleName.Canonical -> N.Name -> JS.Stmt
generateLeaf home@(ModuleName.Canonical _ moduleName) name =
  JS.Var (JsName.fromGlobal home name) $
    JS.Call leaf [ JS.String (Module.toBuilder moduleName) ]



{-# NOINLINE leaf #-}
leaf :: JS.Expr
leaf =
  JS.Ref (JsName.fromKernel Module.kernel_platform [N.ascii|leaf|])


generateManagerHelp :: ModuleName.Canonical -> Opt.EffectsType -> ([Opt.Global], [JS.Expr], [JS.Stmt])
generateManagerHelp home effectsType =
  let
    dep name = Opt.Global home name
    ref name = JS.Ref (JsName.fromGlobal home name)
  in
  case effectsType of
    Opt.Cmd ->
      ( [ dep [N.ascii|init|], dep [N.ascii|onEffects|], dep [N.ascii|onSelfMsg|], dep [N.ascii|cmdMap|] ]
      , [ ref [N.ascii|init|], ref [N.ascii|onEffects|], ref [N.ascii|onSelfMsg|], ref [N.ascii|cmdMap|] ]
      , [ generateLeaf home [N.ascii|command|] ]
      )

    Opt.Sub ->
      ( [ dep [N.ascii|init|], dep [N.ascii|onEffects|], dep [N.ascii|onSelfMsg|], dep [N.ascii|subMap|] ]
      , [ ref [N.ascii|init|], ref [N.ascii|onEffects|], ref [N.ascii|onSelfMsg|], JS.Int 0, ref [N.ascii|subMap|] ]
      , [ generateLeaf home [N.ascii|subscription|] ]
      )

    Opt.Fx ->
      ( [ dep [N.ascii|init|], dep [N.ascii|onEffects|], dep [N.ascii|onSelfMsg|], dep [N.ascii|cmdMap|], dep [N.ascii|subMap|] ]
      , [ ref [N.ascii|init|], ref [N.ascii|onEffects|], ref [N.ascii|onSelfMsg|], ref [N.ascii|cmdMap|], ref [N.ascii|subMap|] ]
      , [ generateLeaf home [N.ascii|command|]
        , generateLeaf home [N.ascii|subscription|]
        ]
      )



-- MAIN EXPORTS


toMainExports :: Mode.Mode -> PortScopes -> Mains -> B.Builder
toMainExports mode portScopes mains =
  let
    export = JsName.fromKernel Module.kernel_platform [N.ascii|export|]
    exports = generateExports mode portScopes (Map.foldrWithKey addToTrie emptyTrie mains)
  in
  JsName.toBuilder export <> "(" <> exports <> ");"


type PortScopes = Map.Map ModuleName.Canonical [N.Name]


generateExports :: Mode.Mode -> PortScopes -> Trie -> B.Builder
generateExports mode portScopes (Trie maybeMain subs) =
  let
    starter end =
      case maybeMain of
        Nothing ->
          "{"

        Just (home, main) ->
          let initial = JS.exprToBuilder (Expr.generateMain mode home main) in
          "{'init':"
          <> maybe initial (\names -> Ports.scopeInit names initial) (Map.lookup home portScopes)
          <> end
    in
    case Map.toList subs of
      [] ->
        starter "" <> "}"

      (name, subTrie) : otherSubTries ->
        starter "," <>
        "'" <> S.toBuilder name <> "':"
        <> generateExports mode portScopes subTrie
        <> List.foldl' (addSubTrie mode portScopes) "}" otherSubTries


addSubTrie :: Mode.Mode -> PortScopes -> B.Builder -> (S.String, Trie) -> B.Builder
addSubTrie mode portScopes end (name, trie) =
  ",'" <> S.toBuilder name <> "':" <> generateExports mode portScopes trie <> end



-- BUILD TRIES


data Trie =
  Trie
    { _main :: Maybe (ModuleName.Canonical, Opt.Main)
    , _subs :: Map.Map S.String Trie
    }


emptyTrie :: Trie
emptyTrie =
  Trie Nothing Map.empty


addToTrie :: ModuleName.Canonical -> Opt.Main -> Trie -> Trie
addToTrie home@(ModuleName.Canonical _ h) main trie =
  merge trie $ segmentsToTrie home (S.split 0x2E {-.-} (Module.toString h)) main


segmentsToTrie :: ModuleName.Canonical -> [S.String] -> Opt.Main -> Trie
segmentsToTrie home segments main =
  case segments of
    []       -> Trie (Just (home, main)) Map.empty
    seg:segs -> Trie Nothing (Map.singleton seg (segmentsToTrie home segs main))


merge :: Trie -> Trie -> Trie
merge (Trie main1 subs1) (Trie main2 subs2) =
  Trie
    (checkedMerge main1 main2)
    (Map.unionWith merge subs1 subs2)


checkedMerge :: Maybe a -> Maybe a -> Maybe a
checkedMerge a b =
  case (a, b) of
    (Nothing, main)  -> main
    (main, Nothing)  -> main
    (Just _, Just _) -> $(Crash.crash 'checkedMerge) "cannot have two modules with the same name"

