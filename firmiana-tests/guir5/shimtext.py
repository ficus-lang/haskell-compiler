"""WASM-SIZE-1: a NAME.mjs carries the shim compacted (terminal/src/WasmSize.hs, compactShim), so the transport's text to swap is
looked for as runtime/ has it (--debug, an older binary) and then compacted the same way."""


def compact(text):
    lines = (l.lstrip(" \t") for l in text.split("\n"))
    return "".join(l + "\n" for l in lines if l and not l.startswith("//"))


def swap(mjs, wasm_t, ipc_t):
    """mjs with the WASM transport's text replaced by the IPC one, else None (the WASM text is not there exactly once)"""
    for form in (lambda t: t, compact):
        if mjs.count(form(wasm_t)) == 1:
            return mjs.replace(form(wasm_t), form(ipc_t))
    return None
