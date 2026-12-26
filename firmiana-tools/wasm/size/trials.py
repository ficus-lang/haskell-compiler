#!/usr/bin/env python3
"""WASM-SIZE (docs/notes/WASM-SIZE.md): build the site and bounce (reactors) under each variant of variants.py and report
raw, gzip -9 and brotli -q 11 sizes of the .wasm and the .mjs.

  trials.py --compiler fmn --work DIR --firmiana-home DIR --out DIR VARIANT [VARIANT ...]

DIR/website and DIR/packages are a copy of the site (never the site itself: the compiler writes elm-stuff beside the source).
A variant with compiler switches is compiled in its own copy of the sources; the rest reuse the C of `base`.
Needs WASI_SDK_PATH, and WASM_OPT for the wasm-opt variants. Run it under systemd-run with a memory cap.
"""
import argparse, json, os, shutil, subprocess, sys, time

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
import variants  # noqa: E402

PROGRAMS = {'main': '.', 'bounce': 'examples/bounce'}


def flags(sdk):
    """Wasm.hs: wasmFlags, -mexec-model=reactor, linkFlags, stripFlags of a release reactor"""
    return ['--target=wasm32-wasip1', '--sysroot=' + os.path.join(sdk, 'share', 'wasi-sysroot'), '-std=c99', '-ffp-contract=off',
            '-O2', '-fno-jump-tables', '-DFMN_NO_BIG_STACK', '-mexec-model=reactor', '-Wl,--stack-first',
            '-Wl,-z,stack-size=8388608', '-Wl,--max-memory=4294967296', '-Wl,--strip-all']


def run(cmd, **kw):
    p = subprocess.run(cmd, capture_output=True, text=True, **kw)
    if p.returncode != 0:
        raise RuntimeError('%s\n%s' % (' '.join(cmd), (p.stderr or p.stdout)[-2000:]))


def size(path):
    data = open(path, 'rb').read()
    n = lambda cmd: len(subprocess.run(cmd, input=data, capture_output=True, check=True).stdout)
    return {'raw': len(data), 'gz': n(['gzip', '-9', '-c']), 'br': n(['brotli', '-q', '11', '-c'])}


def generate(a, env, key):
    """compile both programs with the compiler's switches `env`; returns {program: (native dir, mjs)}"""
    top = os.path.join(a.out, 'gen', key)
    res = {p: (os.path.join(top, 'website', d, 'elm-stuff', 'firmiana-native'), os.path.join(top, 'out', p + '.mjs'))
           for p, d in PROGRAMS.items()}
    if all(os.path.exists(m) for _, m in res.values()):
        return res
    shutil.rmtree(top, ignore_errors=True)
    ignore = shutil.ignore_patterns('elm-stuff', '.elm-home*')
    shutil.copytree(os.path.join(a.work, 'website'), os.path.join(top, 'website'), ignore=ignore)
    shutil.copytree(os.path.join(a.work, 'packages'), os.path.join(top, 'packages'), ignore=ignore)
    e = dict(os.environ, ELM_HOME=a.firmiana_home, FIRMIANA_HOME=a.firmiana_home, **env)
    for p, d in PROGRAMS.items():
        run([a.compiler, 'make', 'src/Main.elm', '--target=wasm', '--optimize', '--output=' + res[p][1]],
            cwd=os.path.join(top, 'website', d), env=e)
    return res


def build(a, name, v):
    env = v.get('env') or {}
    key = '_'.join(sorted(k.replace('FIRMIANA_', '').lower() for k in env)) or 'base'
    gen = generate(a, env, key)
    out = os.path.join(a.out, 'v', name)
    shutil.rmtree(out, ignore_errors=True)
    os.makedirs(out)
    res = {}
    for p, (native, mjs) in gen.items():
        cdir = os.path.join(out, p + '-c')
        os.makedirs(cdir)
        text = open(os.path.join(native, p + '.mjs.c'), encoding='utf-8', errors='surrogateescape').read()
        for edit in v.get('edits', []):
            text = variants.EDITS[edit](text)
        open(os.path.join(cdir, p + '.mjs.c'), 'w', encoding='utf-8', errors='surrogateescape').write(text)
        shutil.copy(os.path.join(native, p + '.mjs.reactor.c'), cdir)
        wasm = os.path.join(out, p + '.wasm')
        f = [x for x in flags(os.environ['WASI_SDK_PATH']) if x not in v.get('drop', [])]
        link = wasm + '.linked' if v.get('wasmopt') else wasm
        t0 = time.time()
        run([os.path.join(os.environ['WASI_SDK_PATH'], 'bin', 'clang')] + f + v.get('cflags', [])
            + [p + '.mjs.reactor.c', '-o', link, '-lm'], cwd=cdir)
        if v.get('wasmopt'):
            run([os.environ['WASM_OPT']] + variants.WOPT_FEATURES + v['wasmopt'] + [link, '-o', wasm])
        shutil.copy(mjs, os.path.join(out, p + '.mjs'))
        res[p] = {'wasm': size(wasm), 'mjs': size(mjs), 'seconds': round(time.time() - t0, 1)}
        shutil.rmtree(cdir)
    return res


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    for x in ('--compiler', '--work', '--firmiana-home', '--out'):
        ap.add_argument(x, required=True)
    ap.add_argument('variant', nargs='+')
    a = ap.parse_args()
    for k in ('compiler', 'work', 'firmiana_home', 'out'):
        setattr(a, k, os.path.abspath(getattr(a, k)))
    os.makedirs(a.out, exist_ok=True)
    store = os.path.join(a.out, 'sizes.json')
    results = json.load(open(store)) if os.path.exists(store) else {}
    for name in a.variant:
        try:
            results[name] = build(a, name, variants.get(name))
        except (RuntimeError, AssertionError) as e:
            print('%s FAILED: %s' % (name, e), flush=True)
            continue
        json.dump(results, open(store, 'w'), indent=1)
        line = [name]
        for p in PROGRAMS:
            r = results[name][p]
            line.append('%s wasm %d/%d/%d total %d/%d/%d' % ((p,) + tuple(r['wasm'][k] for k in ('raw', 'gz', 'br'))
                                                             + tuple(r['wasm'][k] + r['mjs'][k] for k in ('raw', 'gz', 'br'))))
        line.append('%ss' % r['seconds'])
        print(' | '.join(line), flush=True)


if __name__ == '__main__':
    main()
