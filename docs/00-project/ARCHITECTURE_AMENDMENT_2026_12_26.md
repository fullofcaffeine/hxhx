# Architecture Amendment: Native Macro-Based Compilers & Portable Macro Engine (2026-12-26)

Status: Owner-approved strategic amendment to
[`docs/00-project/ARCHITECTURE_REVIEW_2026_11_16.md`](ARCHITECTURE_REVIEW_2026_11_16.md)
(accepted on 2026-12-26; planning contract, not a release claim).

Baseline reviewed: `origin/main` at `411446d89` (with read-only behavior checks against upstream
Haxe 4.3.7 and sibling Reflaxe/Genes compiler repositories).

Tracking bead: `haxe_ocaml-lvysd`.

---

## 1. Organizing Strategic Goal

Compile macro-based Haxe compilers (`reflaxe.ocaml`, `reflaxe.elixir`, `genes`, Cafetera, and
future targets such as `reflaxe.rust`) from one portable Haxe source into **standalone native
executables via `reflaxe.ocaml`** (Mode A: AOT-linked compiler binary), and then prove the exact
same pure-Haxe compiler core and macro engine on **non-OCaml execution hosts** starting with
JavaScript/Node.js.

This separates three independent dimensions so scope stays bounded:

| Dimension | Examples | Strategic posture |
| --- | --- | --- |
| **Compiler implementation** | `reflaxe.ocaml`, `reflaxe.elixir`, `genes`, future `reflaxe.rust` | One portable Haxe codebase (author once; never fork compiler logic per host). |
| **Compiler execution host** | Stock Haxe 4.3.7 `eval` -> native OCaml -> JS/Node -> future Rust/WASM | Prove OCaml first (Gear 2), then JS/Node (Gear 3); defer Rust-hosted `hxhx` until Node proves the seam. |
| **Generated application target** | OCaml, Elixir, TypeScript/JS, Rust, Go, C++ | Orthogonal to host: an OCaml-native `reflaxe.rust` binary ships native Rust compilation without waiting for a Rust-hosted `hxhx`. |

### Three-Gear Compiler Factory

1. **Gear 1 — Eval Dev Loop:** Author and iterate on Haxe/Reflaxe/Genes compiler passes under
   stock Haxe 4.3.7 `eval` (fast edit-test loop, live behavior oracle).
2. **Gear 2 — Native OCaml Box (Primary Product, Mode A):** AOT-link `hxhx` frontend + unified
   `IMacroHost` + target compiler via `reflaxe.ocaml` into a standalone native binary
   (`hxhx-ocaml`, `hxhx-elixir`, `hxhx-genes`, `hxhx-rust`). Mode C (`WireHost`, driving a native
   target core from stock Haxe over IPC) is kept strictly as an internal bisection harness to
   separate `reflaxe.ocaml` AOT bugs from `hxhx` frontend/`TypedExpr` parity bugs.
3. **Gear 3 — Portable Any-Target Host (Post-F3):** Compile the exact same pure-Haxe `hxhx`
   frontend + `IMacroHost` + pure-Haxe `TypedExpr` macro interpreter + target compiler to JS/Node
   (Proof #3) before considering WASM or Rust compiler hosts.

---

## 2. Ratified Amendments to Owner Decisions (D1–D8)

Where this table amends sections 6 or 9 of `ARCHITECTURE_REVIEW_2026_11_16.md`, this table takes
precedence.

| ID | 2026-11-16 Status | Ratified 2026-12-26 Decision |
| --- | --- | --- |
| **D1** | `reflaxe.ocaml` 1.0 first product | **Keep and sharpen.** Close fail-closed runtime/build boundaries (`haxe_ocaml-0uwin`), eliminate remaining `hxhx` bootstrap crutches (interface vtables, `hx_null` string sentinel, control plans), and hit the compile-cost budget so `reflaxe.ocaml` 1.0 RC serves as the Gear-2 native compiler engine. |
| **D2** | F1 -> F2 -> F3 -> Full1 | **Extend with F4 before Full1 non-JS builtin targets:** F1 (frontend parity) -> F2 (upstream JS unit suite) -> **F3 / Proof #1** (`reflaxe.ocaml` native inside `hxhx`, two stage0-free generations) -> **F4 / Proofs #2–#3** (`reflaxe.elixir` native, `genes` native, JS/Node portable compiler) -> Full1. |
| **D3** | Open (`haxe.macro.Type` vs `target/`) | **Closed -> `haxe.macro.Type` + `TypedExpr` via unified `IMacroHost` (`InMemoryHost` + `WireHost`) and request-scoped `TypedProgramGraph`.** Delete `packages/reflaxe.ocaml/src/reflaxe/ocaml/target/` and `OcamlNativeTargetCore` during `haxe_ocaml-38gsp.1`. |
| **D4** | Defer M22, SDK, customization, non-JS backends until F2 | **Amend narrowly (post-F2/F3):** Keep frozen: non-JS `hxhx` builtin backends, broad stock-Haxe `.cmxs` plugin ABI (`haxe_ocaml-c4czv`), plugin SDK/manifest v2, dialects/customization (`haxe_ocaml-h5jta`), and Bend2 research. **Unfreeze:** Mode A AOT-linked native compiler composition (`reflaxe.ocaml`, `reflaxe.elixir`, `genes`) and JS/Node host portability proof. |
| **D5** | Open (evolve vs re-base frontend) | **Closed -> Evolve frontend in place.** Flip `TyperStage` to strict-by-default (`HXHX_TYPER_STRICT` as default), self-type-check `hxhx`, and perform `haxe.macro` projection at the `TypedProgramGraph` boundary. |
| **D6–D7** | Beads discipline (<= 3 active fronts), short `AGENTS.md`, bounded daily PRs, 14-day CI rule | **Keep in force.** Retire or relabel misleading promotion markers (`haxe_ocaml-pgmff`) and close legacy policy cleanup (`haxe_ocaml-zikyf`). |
| **D8** | Open (native plugins vs interpreter) | **Closed -> Two-Tier Hybrid** (reversing the 2026-10-29 "plugins only" rule): **Tier 1** = AOT-linked native compiler packages obeying the **One-Tier Rule** (a compiler's `@:build` macros and generator share one native process/state with explicit per-request reset); **Tier 2** = clean-room pure-Haxe `TypedExpr` macro interpreter behind `IMacroHost` for arbitrary user macros, `--interp`/`--run`, `--connect` server mode, and Gear-3 portable hosts. Existing Stage3 plugins remain temporary until Tier 2 passes F2 + Gate 1 Lite, after which Stage3 OCaml and `.cmxs` macro builds are deleted. |

---

## 3. Verified Upstream Haxe 4.3.7 Lifecycle Contract

Behavior-level verification against upstream Haxe 4.3.7 establishes the exact phase order required
by Reflaxe and Genes (correcting an earlier inverted entry in
`docs/00-project/NATIVE_GENES_HOST_CONTRACT_INVENTORY.md`):

1. Init macros (`--macro ...`, `Context.onAfterInitMacros`).
2. Typing (`@:build`, `@:autoBuild`, `@:genericBuild`, expression macros).
3. Finalization -> `Context.onAfterTyping(Array<ModuleType>)` in **reverse registration order**.
4. Pre-save expression and type filters.
5. `Context.onGenerate(Array<Type>, persistent = true)` in registration order (nested registration allowed).
6. Save class state.
7. `Context.onGenerate(Array<Type>, persistent = false)` in registration order (Reflaxe captures the program here).
8. Dead Code Elimination (`Dce.run`) and post-DCE filters (runs **after** `onGenerate`, **before** target generation).
9. Target generation (builtin target or `Compiler.setCustomJSGenerator` receiving post-DCE `JSGenApi.types`, with the typer still live).
10. `Context.onAfterGenerate()` (Reflaxe emits under `--no-output`; Genes cleans up its output sentinel).
11. Request teardown (reset per-request compiler and library statics; clear handles only after step 10).

### AOT Macro Portability Rule (`-D reflaxe_host`)

Because AOT native compilation evaluates build-time `#if` conditionals once when building the
compiler binary rather than per user build:

- Never fake `-D eval` or `-D macro` inside AOT-compiled targets.
- Gate host-mode compiler code behind an explicit `-D reflaxe_host` define (leaving `#if macro`
  intact for Gear-1 stock Haxe eval).
- Convert user-build-dependent `#if flag` checks inside promoted compilers to runtime
  `Context.defined("flag")` queries behind `IMacroHost`, enforced by CI allowlist checks.

---

## 4. Updated Stop List

These rules supersede section 6 of `ARCHITECTURE_REVIEW_2026_11_16.md`:

1. No new semantics in the Stage3 OCaml emitter (`packages/hxhx-core/src/EmitterStage.hx` and
   `packages/hxhx-core/src/backend/ocaml/Stage3Ocaml*.hx`), except minimal fixes that keep F2, the
   temporary macro-plugin path, and bootstrap working. Delete Stage3 completely after F3 + Tier-2
   interpreter parity.
2. No new node kinds under `packages/reflaxe.ocaml/src/reflaxe/ocaml/target/`. Delete `target/`
   during `haxe_ocaml-38gsp.1`.
3. No new feature work on non-JavaScript `hxhx` builtin application backends (C++, Cppia, HashLink,
   Neko, PHP, Lua, Python, Java, C#) until F4 closes. Fix regressions only.
4. No `.cmxs` cross-host plugin SDK, manifest v2, `eval.vm.Context.loadPlugin` ABI, universal IR,
   compiler customization / Haxe-family dialect platform (`haxe_ocaml-h5jta`), or Bend2 research.
5. No Rust, WASM, or C++ compiler-host port of `hxhx` before JS/Node Proof #3 (`haxe_ocaml-c0z0x`)
   passes.
6. No second external compiler promotion pilot until the preceding proof meets its exit gate
   (`reflaxe.ocaml` -> `reflaxe.elixir` -> `genes`).
7. No new evidence bureaucracy (receipts, collectors, ledgers, policy guards, or proof/digest
   records on individual lowering decisions); extend differential oracles and phase-separated
   benchmarks only.
8. No release or promotion claim based on wrapper scripts, matrix percentages alone, or emit-only
   runs; retire or relabel false-green promotion markers (`haxe_ocaml-pgmff`).
9. Keep at most three active implementation fronts/editing lanes, bounded PRs, unclaimed newly
   filed beads, and honest bead titles matching delivered scope.
10. No further whole-project review until **F3** closes.

---

## 5. Five-Phase Execution Ladder & Tracked Beads

| Phase | Core Deliverables | Primary Beads |
| --- | --- | --- |
| **Phase 0: Drain, Baseline & Honesty Reset** | Drain staged F2 JS PR queue, refresh bootstrap snapshot, close Gate 1 Lite, ratify D1–D8 + Caf CML seats, retire mirage promotion markers, refresh `reflaxe.ocaml` compile-cost profile. | `haxe_ocaml-lvysd`, `haxe_ocaml-pgmff`, `haxe_ocaml-9sj5p.8`, `haxe_ocaml-zikyf` |
| **Phase 1: Foundations (F2, `reflaxe.ocaml` 1.0, Host Seam)** | Burn down remaining live F2 JS unit failures, flip `TyperStage` strict-by-default, finish `reflaxe.ocaml` 1.0 fail-closed/crutch removal, build Generator-Input Oracle and `IMacroHost` + `TypedProgramGraph`. | `haxe_ocaml-0uwin`, `haxe_ocaml-s7jry`, `haxe_ocaml-8hpia`, `haxe_ocaml-kofb4` |
| **Phase 2: Proof #1 (`reflaxe.ocaml` Native) + F3 + Tier-2 Interpreter** | Prove self-compiled `reflaxe.ocaml` via stock-Haxe `WireHost` on 239-cell matrix, switch `hxhx` to `InMemoryHost` (`38gsp.1`), pass two stage0-free native generations (F3 / `38gsp.2`), pass F2 + Gate 1 Lite on clean-room pure-Haxe `TypedExpr` interpreter, delete Stage3 + `target/`. | `haxe_ocaml-qld4p`, `haxe_ocaml-38gsp.1`, `haxe_ocaml-38gsp.2`, `haxe_ocaml-bkooh` |
| **Phase 3: Proof #2 (External Compilers: `reflaxe.elixir` -> `genes`)** | Promote external `reflaxe.elixir` to standalone native `hxhx-elixir` (One-Tier shared statics + per-request reset), implement `Compiler.setCustomJSGenerator`/`JSGenApi` and promote external `genes` to `hxhx-genes`, prove >= 30% median 1-file edit speedup and zero leak across 100 server requests. | `haxe_ocaml-h88vg`, `haxe_ocaml-0xhvr` |
| **Phase 4: Proof #3 (Gear 3 Portable Compiler: JS/Node First)** | Decouple `hxhx` OCaml externs and host IO (`CompilerHostIO`), prove same Haxe compiler source produces byte-identical output across eval, native OCaml, and JS/Node (`F4`), leaving `hxhx` ready for future Rust/WASM horizons. | `haxe_ocaml-c0z0x` |
