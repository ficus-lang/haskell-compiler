# LEVEL1-CI: Level 1 on GitHub's Ubuntu 24.04 (2 Jan 2027)

## Open fault, to repair after the beta: `terminal/src/ExecHost.hs`

`fmn gui run` and `fmn gui pack` rarely end with "failed to create OS thread: Resource temporarily unavailable", exit 1. `execv`
is called while the threaded runtime may still be making a thread; Linux answers EAGAIN to a new thread during an execve. No
limit is reached. Failures in 3000 runs (Fedora 45, `elmficREL1`):

| run | failed |
|---|---|
| `gui run`, 4 CPUs | 6 |
| `gui run`, 16 CPUs | 0 |
| `gui run`, 4 CPUs, `GHCRTS=-N1` | 0 |
| C: one thread makes threads, one calls `execv` | 213 |

Repairs, none tried: the host as a child process, as on Windows (no race; signals and exit status must be passed on), or
`setNumCapabilities 1` before `execv` (small, only narrows the race). Until then `gui-cmd` runs that ending once more and prints
`known:`.

## Test repairs

- publishcmds: OpenSSL 3.0 has no `x509 -not_before`; `openssl ca` signs the expired certificate.
- fbip: Ubuntu's gcc has `-fstack-protector-strong` on: 32 bytes a step, not 24. Off in that build.
- stackmsg: tcc 0.9.27 puts constant strings into `.data`; the probe writes to a read-only page.

## Open: devbuild

The count at 4N is up to 8 MB too high on GitHub only; tcc 0.9.27 in a container gives the usual numbers. Huge pages are unlikely:
thread stacks are mapped without them. `DEVBUILD_MAP=1` prints the pages.
