#!/usr/bin/env python3
"""WASM-SIZE (docs/notes/WASM-SIZE.md): what a variant of variants.py costs in run time, on the 13 wasm-bench programs.

  speed.py --compiler fmn --out DIR [--repeat 5] VARIANT [VARIANT ...]        (the first variant is the reference)

Each program is built as `fmn make --target=wasm` builds a WASI command (Wasm.hs), with the variant's changes, and run under
wasmtime and node. The variants of one program take turns, so a change of machine load falls on all of them; the best of
--repeat runs counts. Every output must equal the golden file. Run it under systemd-run with a memory cap.
"""
import argparse, json, math, os, shutil, subprocess, sys, time

HERE = os.path.dirname(os.path.abspath(__file__))
RUNALL = os.path.join(HERE, '..', '..', '..', 'firmiana-tests', 'runall')
sys.path.insert(0, HERE)
sys.path.insert(0, RUNALL)
import variants  # noqa: E402
import wasm      # noqa: E402

ENGINES = {'wasmtime': wasm.wasmtime_cmd, 'node': wasm.node_cmd}


def programs():
    """one test per distinct .fmn source, as bench.py takes them"""
    seen = {}
    for t in wasm.tests_with_fmn():
        src = os.path.normpath(os.path.join(RUNALL, t['fmn']))
        if src not in seen:
            seen[src] = t
    return list(seen.items())


def c_file(a, src, env):
    """the program's C for the compiler switches `env`, from a copy of its project"""
    key = '_'.join(sorted(k.replace('FIRMIANA_', '').lower() for k in env)) or 'base'
    name = os.path.splitext(os.path.basename(src))[0]
    root = wasm.project_root(src)
    top = os.path.join(a.out, 'src', key, name)
    cfile = os.path.join(top, 'elm-stuff', 'firmiana-native', name.lower() + '.wasm.c')
    if not os.path.exists(cfile):
        shutil.rmtree(top, ignore_errors=True)
        shutil.copytree(root, top, ignore=shutil.ignore_patterns('elm-stuff'))
        ok, msg, _ = wasm.build_wasm(a.compiler, os.path.join(top, os.path.relpath(src, root)),
                                     os.path.join(a.out, 'src', key, name.lower() + '.wasm'), env=dict(os.environ, **env))
        if not ok:
            raise RuntimeError('%s: %s' % (name, msg))
    return cfile


def build(a, src, vname, out):
    v = variants.get(vname)
    text = open(c_file(a, src, v['env']), encoding='utf-8', errors='surrogateescape').read()
    for edit in v['edits']:
        text = variants.EDITS[edit](text)
    open(out + '.c', 'w', encoding='utf-8', errors='surrogateescape').write(text)
    sdk = os.environ['WASI_SDK_PATH']
    flags = ['--target=wasm32-wasip1', '--sysroot=' + os.path.join(sdk, 'share', 'wasi-sysroot'), '-std=c99', '-ffp-contract=off',
             '-O2', '-fno-jump-tables', '-DFMN_NO_BIG_STACK', '-Wl,--stack-first', '-Wl,-z,stack-size=8388608',
             '-Wl,--max-memory=4294967296', '-Wl,--strip-debug']
    flags = [f for f in flags if f not in v['drop']] + v['cflags']
    link = out + '.linked' if v['wasmopt'] else out
    subprocess.run([os.path.join(sdk, 'bin', 'clang')] + flags + [out + '.c', '-o', link, '-lm'], check=True, capture_output=True)
    if v['wasmopt']:
        subprocess.run([os.environ['WASM_OPT']] + variants.WOPT_FEATURES + v['wasmopt'] + [link, '-o', out], check=True,
                       capture_output=True)
    return os.path.getsize(out)


def geomean(xs):
    return math.exp(sum(map(math.log, xs)) / len(xs)) if xs else float('nan')


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument('--compiler', required=True)
    ap.add_argument('--out', required=True)
    ap.add_argument('--repeat', type=int, default=5)
    ap.add_argument('variant', nargs='+')
    a = ap.parse_args()
    a.compiler, a.out = os.path.abspath(a.compiler), os.path.abspath(a.out)
    os.makedirs(os.path.join(a.out, 'bin'), exist_ok=True)
    res = {}
    for src, t in programs():
        name = os.path.splitext(os.path.basename(src))[0]
        ref = wasm.golden(t)
        bins, sizes = {}, {}
        for v in a.variant:
            out = os.path.join(a.out, 'bin', '%s.%s.wasm' % (name.lower(), v))
            sizes[v] = build(a, src, v, out)
            bins[v] = out
        row = {v: {'size': sizes[v]} for v in a.variant}
        for v in a.variant:
            st, detail = wasm.check(t, wasm.wasmtime_cmd(bins[v]), ref)
            if st != 'SAME':
                row[v]['wrong'] = detail
                print('WRONG %s %s: %s' % (name, v, detail), flush=True)
        for i in range(a.repeat):
            for engine, cmd in ENGINES.items():
                order = a.variant if i % 2 == 0 else list(reversed(a.variant))
                for v in order:
                    t0 = time.perf_counter()
                    p = subprocess.run(cmd(bins[v]), stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, timeout=900)
                    ms = (time.perf_counter() - t0) * 1000
                    if p.returncode == 0:
                        row[v][engine] = min(ms, row[v].get(engine, ms))
        res[name] = row
        json.dump(res, open(os.path.join(a.out, 'speed.json'), 'w'), indent=1)
        base = a.variant[0]
        print('%-12s %s' % (name, '  '.join('%s %.0f/%.0f' % (v, row[v].get('wasmtime', 0), row[v].get('node', 0))
                                            for v in a.variant[:1])
                            + '  ' + '  '.join('%s %.2f/%.2f' % (v, row[v]['wasmtime'] / row[base]['wasmtime'],
                                                                 row[v]['node'] / row[base]['node']) for v in a.variant[1:])),
              flush=True)

    base = a.variant[0]
    # the groups of bench.py, by the reference's own time: a program under 40 ms under wasmtime is mostly start-up
    compute = [n for n in res if res[n][base].get('wasmtime', 0) >= 40]
    print('\ngeometric mean of run time over %s (compute: %d programs, all: %d)' % (base, len(compute), len(res)))
    print('| variant | wasmtime compute | node compute | wasmtime all | node all | worst compute (program, engine) |')
    print('|---|---:|---:|---:|---:|---|')
    for v in a.variant[1:]:
        ratio = lambda n, e: res[n][v][e] / res[n][base][e]
        worst = max((ratio(n, e), n, e) for n in compute for e in ENGINES)
        print('| %s | %.2f | %.2f | %.2f | %.2f | %.2f (%s, %s) |' % (
            v, geomean([ratio(n, 'wasmtime') for n in compute]), geomean([ratio(n, 'node') for n in compute]),
            geomean([ratio(n, 'wasmtime') for n in res]), geomean([ratio(n, 'node') for n in res]), worst[0], worst[1], worst[2]))


if __name__ == '__main__':
    main()
