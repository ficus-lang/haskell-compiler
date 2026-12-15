# GUI-R3b and GUI-R3c: what the GUI host must provide

For the GUI planner. Compiler branch `feat/gui-r3b` (from `feat/gui-r3a`); spec: gui-host `docs/GUI-E-DESIGN.md`, sections 1, 3 and 5.

## Wrappers (R3b)

`Ficus.Host.Dialog` (`open`, `save`) and `Ficus.Host.File` (`read`, `write`), `.fic` only, written to the overlay directory only when
elm.json lists `elm/json`. They call `Ficus.Host.call` with a literal name and map the raw error with `Host.toError`. Requests, as a host
sees them (`Json.Encode.encode 0`, no spaces, this key order):

| Service | Request | Answer |
|---|---|---|
| `dialog.open` | `{"title":"T"}` | the path, `""` = cancelled (the wrapper gives `Nothing`) |
| `dialog.save` | `{"title":"T","name":"N"}` | the path, `""` = cancelled |
| `file.read` | the path, as it is | the file's text |
| `file.write` | `{"path":"P","text":"X"}` | `""` |

The text is written by elm/json's encoder (`ficus-tests/wasmports/hostapi/expected/file.out` and `ficus-tests/hostrx/expected/RxWrap.txt` show requests with quotes, a newline, a backslash and non-ASCII text); the host reads any valid JSON.

## "allow" (R3c)

`"ficus": { "gui": { "allow": [...] } }` in elm.json or ficus.json, for `--output=NAME.gui` only. The services that the compiler knows are
`dialog.open`, `dialog.save`, `file.read`, `file.write` (Ficus.Mono.HostServices.knownServices); a name that is not there stops make with
`UNKNOWN GUI SERVICE`, so a new host service needs that list changed. gui.json is still the raw bytes of `"gui"`: the host reads `"allow"`
from it as the design says. Without `"allow"` (or without `"gui"`) a program that calls a literal service does not build.
