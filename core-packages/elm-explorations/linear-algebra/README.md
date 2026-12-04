# elm-explorations/linear-algebra, Ficus core package

The four modules (`Math.Vector2/3/4`, `Math.Matrix4`) of `elm-explorations/linear-algebra` **1.0.3** without kernel code,
copied unchanged from the package repository `FiccusDevel/packages/linear-algebra`, commit `ebb2410` (PKG-la). Its README
there has the representation, the differences from the original (only visible through `Debug`) and the tests.

In a build to C or WASM of a project whose `elm.json` depends on `elm-explorations/linear-algebra` at a version in
**`1.0.0 <= v < 2.0.0`** (table: `builder/src/Ficus/CorePackages.hs`), these modules are compiled in place of the Elm package.
JavaScript builds use the original package. `"ficus-core-packages": false` in the project's `elm.json` turns this off.

Gate step: `corepkg-la` (`ficus-tests/corepkg-la/`). Licence: BSD-3-Clause (`LICENSE`).

The arithmetic is translated from the original's `src/Elm/Kernel/MJS.js`, which carries this notice:

    Copyright (c) 2010 Mozilla Corporation
    Copyright (c) 2010 Vladimir Vukicevic
    Copyright (c) 2013 John Mayer
    Copyright (c) 2018 Andrey Kuzmin
    
    Permission is hereby granted, free of charge, to any person
    obtaining a copy of this software and associated documentation
    files (the "Software"), to deal in the Software without
    restriction, including without limitation the rights to use,
    copy, modify, merge, publish, distribute, sublicense, and/or sell
    copies of the Software, and to permit persons to whom the
    Software is furnished to do so, subject to the following
    conditions:
    
    The above copyright notice and this permission notice shall be
    included in all copies or substantial portions of the Software.
    
    THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND,
    EXPRESS OR IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES
    OF MERCHANTABILITY, FITNESS FOR A PARTICULAR PURPOSE AND
    NONINFRINGEMENT. IN NO EVENT SHALL THE AUTHORS OR COPYRIGHT
    HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER LIABILITY,
    WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING
    FROM, OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR
    OTHER DEALINGS IN THE SOFTWARE.
