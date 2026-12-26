# What the Reflaxe plugin and build checks measure

Native Reflaxe compiler promotion remains unverified. The three commands
exercise different programs. A shared checkout identifies the input revision
but cannot make these timings comparable measures of compiler performance.

## Choosing a check

| Command | Success marker | What must work |
| --- | --- | --- |
| `npm run test:rpmx:haxe-plugin` | `RPMX_CLI_PLUGIN_LOAD_SMOKE:PASS` | Upstream Haxe builds the command-line entry point `Run` without `-D reflaxe_runtime`. Its eval host loads one of the two plugin files. |
| `npm run test:rpmx:hxhx-plugin` | `RPMX_HXHX_HARNESS_SMOKE:PASS` | The plugin harness selects the built-in `backend.js.JsBackend` and runs a small JavaScript sum in Node. |
| `npm run test:rpmx:hxhx-builtin` | `RPMX_HXHX_BUILTIN:PASS` | The built-in OCaml target builds an executable from `Run`. The check stops before running the executable. |

The upstream check requires a compatible Haxe host and OCaml toolchain.
A binary interface mismatch can prevent both plugin files from loading.
The script then records `skip_host_abi`, exits nonzero and emits no pass marker.
A successful load still excludes `ElixirCompiler`.

The `hxhx` harness checks manifest handling and backend selection. It puts
the external source directory on the classpath and hashes a sample file.
It never compiles the todo app or runs `reflaxe.elixir`. The built-in check
avoids plugin loading but requires a native build.

## Historical measurements and evidence paths

The April 18 runs used checkout `5b322236e0627f8322394e819cf28ba6c1271a83`.
Both `hxhx` runs reused a bytecode host. These old summaries cannot establish
a current pass. In particular, the upstream load **skipped**.

| Historical summary | Elapsed time | Observation |
| --- | ---: | --- |
| `.artifacts/rpmx/haxe-plugin/20260418-060631/rpmx-haxe-plugin.summary.json` | 3.969 s | The load probe took 0.599 s and reported an incompatible host. |
| `.artifacts/rpmx/hxhx-builtin/20260418-120644/rpmx-hxhx-builtin.summary.json` | 17.365 s | Compilation and native build took 17.137 s. |
| `.artifacts/rpmx/hxhx-plugin/20260418-060711/rpmx-hxhx-plugin.summary.json` | 3.911 s | The JavaScript harness compiled in 2.281 s and ran in 0.044 s. |

## Checking a new set of results

Run all three commands against the same checkout. Update the table with
the exact summary paths, revision, measurements and load outcome.
Run `npm run test:rpmx:matrix-evidence` where those files exist.

The checker reads the documented files and rejects missing or obsolete
summaries, inconsistent revisions, invalid timings, skipped loads and incorrect
scope. Only a complete set of smoke results can emit `RPMX_SMOKE_MATRIX:PASS`.
The [promotion contract](REFLAXE_PROMOTION_MATRIX_CONTRACT.md) still requires
execution of a real compiler before recommending a native compiler path.
