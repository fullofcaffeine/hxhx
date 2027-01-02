<div align="center">

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/assets/hxhx-logo-dark.svg" />
  <source media="(prefers-color-scheme: light)" srcset="docs/assets/hxhx-logo-light.svg" />
  <img src="docs/assets/hxhx-logo.png" alt="hxhx logo" width="420" />
</picture>

<h1>hxhx &amp; reflaxe.ocaml</h1>

<p><strong>Compile Haxe 4.3.7 to native OCaml — and build a clean-room, MIT-licensed Haxe compiler in Haxe.</strong></p>

[![CI](https://github.com/fullofcaffeine/hxhx/actions/workflows/ci.yml/badge.svg)](https://github.com/fullofcaffeine/hxhx/actions/workflows/ci.yml)
[![License: MIT](https://img.shields.io/badge/license-MIT-green.svg)](LICENSE)
[![Version](https://img.shields.io/badge/version-0.55.1-blue)](https://github.com/fullofcaffeine/hxhx/releases)

[Quickstart](#compile-haxe-to-ocaml) · [Status](#status) · [Roadmap](#roadmap) · [Documentation](#documentation) · [Contributing](#contributing)

</div>

---

This repository builds two MIT-licensed products in priority order:

- **`reflaxe.ocaml`** compiles Haxe 4.3.7 programs to native OCaml through upstream Haxe and [Reflaxe](https://github.com/SomeRanDev/reflaxe) (the Haxe compiler target framework).
- **`hxhx`** is a Haxe compiler written in Haxe, built to an executable through `reflaxe.ocaml`, aiming for Haxe 4.3.7 compatibility.

Both products treat **practical edit-compile-test latency** as a first-class goal. Cached or incremental builds count as progress only when they produce the same output as clean builds.

## Prerequisites

- **Node.js and npm** (runs Lix, which pins Haxe 4.3.7 via `.haxerc`)
- **OCaml 5.2+**, `dune`, and `ocamlfind`

<details>
<summary>Install OCaml and clone the repository (macOS / Linux)</summary>

macOS:

```bash
brew install ocaml dune ocaml-findlib
```

Linux (opam):

```bash
sudo apt-get update && sudo apt-get install -y opam m4 pkg-config libgmp-dev
opam init -a --disable-sandboxing && opam switch create 5.2.1
eval "$(opam env)" && opam install -y dune ocamlfind
```

Clone and verify the pinned Haxe version (`4.3.7`):

```bash
git clone https://github.com/fullofcaffeine/hxhx.git && cd hxhx
npm install && npx lix download && npx haxe -version
```

If `npx haxe -version` does not print `4.3.7`, run `npx lix download haxe 4.3.7 && npx lix use haxe 4.3.7`.

</details>

## Compile Haxe to OCaml

Use `reflaxe.ocaml` with upstream Haxe (the most complete path today) to compile a Haxe program to a native OCaml executable.

1. Create `/tmp/hello/src/Main.hx`:

   ```haxe
   class Main {
   	static function main() {
   		trace("Hello from OCaml");
   	}
   }
   ```

2. From the repository root, compile and run:

   ```bash
   npx haxe -cp /tmp/hello/src -main Main -lib reflaxe.ocaml \
     -D ocaml_output=/tmp/hello/out -D ocaml_build=native --no-output
   /tmp/hello/out/_build/default/out.exe
   ```

`-D ocaml_output=<dir>` is required. For standalone projects, compiler flags (`-D ocaml_no_build`, `doctor`, `watch`), and OCaml interop, read [Using `reflaxe.ocaml` with upstream Haxe](docs/01-getting-started/REFLAXE_OCAML_WITH_UPSTREAM_HAXE.md), the [package README](packages/reflaxe.ocaml/README.md), and [OCaml-native mode](docs/02-user-guide/OCAML_NATIVE_MODE.md).

## Try hxhx

Build the `hxhx` compiler from the committed OCaml snapshot (`build-hxhx.sh` builds an OCaml bytecode executable by default; set `HXHX_BOOTSTRAP_PREFER_NATIVE=1` for native) and compile `/tmp/hello/src/Main.hx` to JavaScript without calling upstream Haxe (`stage0` = upstream Haxe):

```bash
HXHX_BIN="$(bash scripts/hxhx/build-hxhx.sh | tail -n 1)"
HXHX_FORBID_STAGE0=1 "$HXHX_BIN" --js /tmp/hello/main.js -cp /tmp/hello/src -main Main
```

`hxhx` emits `main.js`, writes work files to `out_stage3` in the current directory (use `--hxhx-out <dir>` to change it), and runs the output with Node.js (printing `Hello from OCaml` and `run=ok`; add `--hxhx-no-run` to emit only). `HXHX_FORBID_STAGE0=1` stops compilation if `hxhx` tries to fall back to upstream Haxe. For supported features and other lanes, see the [JavaScript scope](docs/02-user-guide/HXHX_JS_NATIVE_SCOPE_1_0.md), [Quickstart: native lane](docs/01-getting-started/QUICKSTART_NATIVE.md), and [Quickstart: compat lane](docs/01-getting-started/QUICKSTART_COMPAT.md).

## Status

Last update: 2026-12-25 (`main` at `5f348a21b`). **Neither product is ready for production yet.**

| Product | Status today | Best used for |
| --- | --- | --- |
| **`reflaxe.ocaml`** (with upstream Haxe) | Preview (most complete path) | Compiling Haxe 4.3.7 programs to native OCaml and checking output against upstream Haxe |
| **`hxhx`** | Experimental | Compiler development and JS builds within the [declared scope](docs/02-user-guide/HXHX_JS_NATIVE_SCOPE_1_0.md) |

### Measured progress

<!--
Update rule: change a number here only when its source changes.
- Parse oracle: npm run oracle:parse on main prints the totals. The baseline file scripts/oracle/parse-oracle-baseline.json can be lower.
- Typed oracle: npm run oracle:typed on main prints the totals. The baseline file is scripts/oracle/typed-oracle-baseline.json.
- Representation matrix: scripts/reflaxe-ocaml/representation-matrix-baseline.md
- Gate rows: the GitHub Actions history of the named workflow on main
Also change the "Last update" date.
-->

| Measure | Product | On `main` | Source |
| --- | --- | --- | --- |
| Parse oracle (field bodies matching upstream) | `hxhx` | 1847 / 1850 (99.8%) | [Oracle method](scripts/oracle/README.md) |
| Parse oracle (files with every body matching) | `hxhx` | 135 / 138 | [Oracle method](scripts/oracle/README.md) |
| Typed oracle (method signatures matching upstream) | `hxhx` | 1671 / 1671 (100.0%) | [Oracle method](scripts/oracle/README.md) |
| Representation matrix (cells matching `haxe --interp`) | `reflaxe.ocaml` | 239 / 239 (100.0%) | [Matrix baseline](scripts/reflaxe-ocaml/representation-matrix-baseline.md) |
| Upstream unit suite (milestone F2) | `hxhx` | No full JS pass count yet; stage0-free JS probe runner landed. [Gate 1 Lite](.github/workflows/gate1-lite.yml) checks macro expansion without emitting JavaScript. | [JS probe runner](scripts/hxhx/probe-upstream-unit-js.sh) |

### Roadmap

| Order | Milestone | Goal | State |
| --- | --- | --- | --- |
| 1 | **`reflaxe.ocaml` 1.0** | Native OCaml target on upstream Haxe 4.3.7 for the [1.0 contract](docs/00-project/REFLAXE_OCAML_1_0_CONTRACT.md) | In progress (239 / 239 matrix cells) |
| 2 | **F1 — Frontend parity** | `hxhx` parser and typer match upstream Haxe 4.3.7 on the stdlib oracles | Near parity (100% typed, 99.8% parse) |
| 3 | **F2 — Upstream JS unit suite** | `hxhx` compiles and passes the upstream Haxe unit suite on JavaScript | Active focus |
| 4 | **F3 — Self-hosting** | Two native `hxhx` generations build each other without upstream Haxe | Waits for F2 |
| 5 | **Full1** | Complete Haxe 4.3.7 target compatibility ([Full1 scope](docs/02-user-guide/compat/FULL1_TARGET_SCOPE.md)) | Long-term goal |

Known limits, recent progress highlights, and experimental or deferred use cases (other `hxhx` backends, plugin packaging, embedding) live in [What works today](docs/01-getting-started/WHAT_WORKS_TODAY.md). Strategic priorities live in [Goals](docs/00-project/NORTH_STAR_GOALS.md) and the [Architecture review](docs/00-project/ARCHITECTURE_REVIEW_2026_11_16.md).

## Documentation

| Need | Guide |
| --- | --- |
| Choose a workflow or lane | [Start here](docs/01-getting-started/START_HERE.md) · [Choose your lane](docs/01-getting-started/CHOOSE_YOUR_LANE.md) |
| Check current status, limits, and experimental paths | [What works today](docs/01-getting-started/WHAT_WORKS_TODAY.md) · [Expression macros](docs/02-user-guide/HXHX_EXPRESSION_MACROS.md) · [Opt-in macro interpreter](docs/02-user-guide/HXHX_EXPRESSION_MACROS.md#interpreting-project-macros) |
| Use `reflaxe.ocaml` in a standalone project | [Upstream Haxe guide](docs/01-getting-started/REFLAXE_OCAML_WITH_UPSTREAM_HAXE.md) · [Production guide](docs/01-getting-started/REFLAXE_OCAML_PRODUCTION.md) |
| Look up project terms and CI checks | [Terms you must know](docs/01-getting-started/TERMS_YOU_MUST_KNOW.md) · [Glossary](docs/00-project/GLOSSARY.md) · [CI gates](docs/00-project/CI_GATES.md) |
| Browse every document | [Documentation map](docs/README.md) |

## Contributing

Read [CONTRIBUTING.md](CONTRIBUTING.md), [AGENTS.md](AGENTS.md), and the [provenance policy](docs/00-project/PROVENANCE_POLICY.md) before sending compiler changes (this repository compares behavior with upstream Haxe and does not copy upstream compiler source).

```bash
npm run hooks:install       # install local pre-commit checks
npm run ci:guards           # run required repository guardrails
npm run test:oracle:parse   # run after hxhx parser changes
npm run test:oracle:typed   # run after hxhx typer changes
```

For full test suites and fast local checks, see [Testing](docs/01-getting-started/TESTING.md) and [Fast local validation](docs/01-getting-started/FAST_LOCAL_VALIDATION.md).

## License

MIT — see [LICENSE](LICENSE) and [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md).
