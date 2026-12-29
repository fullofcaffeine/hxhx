# Choose a Reflaxe build or plugin check

## Default recommendation

Use upstream Haxe 4.3.7 with the target's documented build command for
application development. Native Reflaxe compiler promotion remains unverified.
The checks below help isolate build and loader problems. They cannot tell
you which native compiler would run your project fastest.

## Check the upstream Haxe plugin loader

Run `npm run test:rpmx:haxe-plugin`. It builds the `reflaxe.elixir` command-line
entry point `Run` without `-D reflaxe_runtime`. This excludes `ElixirCompiler`.
The eval host must load a built plugin through `eval.vm.Context.loadPlugin`
to emit `RPMX_CLI_PLUGIN_LOAD_SMOKE:PASS`.

If the host rejects both files, check `load.stdout.log` in the reported output
directory. An incompatible OCaml binary interface (`skip_host_abi`) fails the
command. Use the [matched host settings](../00-project/REFLAXE_OCAML_UPSTREAM_PLUGIN_INTEGRATION_DECISION.md#test-plan)
to select the compiler and toolchain.

## Check the hxhx backend plugin loader

Run `npm run test:rpmx:hxhx-plugin`. The [JavaScript harness](REFLAXE_ELIXIR_TODO_PROMOTION_PILOT.md)
must select the built-in JavaScript backend and print a sum of 6.
The wrapper checks the harness summary before it prints
`RPMX_HXHX_HARNESS_SMOKE:PASS`. This command never runs the Elixir compiler.

## Check an executable build

Run `npm run test:rpmx:hxhx-builtin` to build `Run` through `hxhx --ocaml`
without a runtime plugin. `RPMX_HXHX_BUILTIN:PASS` covers the build only.

## Interpret the results

`RPMX_SMOKE_MATRIX:PASS` covers these three different checks. The
[measurements and summary paths](../00-project/REFLAXE_PROMOTION_MATRIX_TRADEOFFS.md)
explain why the earlier timings cannot support a performance recommendation.
For native compiler acceptance criteria, see the
[promotion contract](../00-project/REFLAXE_PROMOTION_MATRIX_CONTRACT.md).
