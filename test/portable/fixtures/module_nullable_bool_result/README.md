# Nullable Boolean results from module-level functions

A module-level function can declare a `Null<Bool>` result while returning exact
`Bool` values and `null` across early and tail return paths. Haxe stores
module-level functions in a synthetic `KModuleFields` class, so
`OcamlFunctionResultBoundary` must apply the same declaration proof used for
non-generic static methods.

This fixture exercises public and private module-level functions with:
- early `return null;`, `return true;`, and `return false;` plus tail `return false;`,
  `return true;`, and exact `Bool` expression tails
- early returns inside loops
- tail `return null;`
- recursive `Null<Bool>` tail calls
- conditional `if`/`else if`/`else` returns
- straight-line `Null<Bool>` returns (`false`, `true`, `null`, exact `Bool` expression, and ternary `Null<Bool>`)
- caller comparisons (`== true`, `== false`, `== null`, `!= null`) and `Std.string`

Run from the repository root:

```sh
PORTABLE_FIXTURE_ALLOWLIST=module_nullable_bool_result PORTABLE_JOBS=1 bash scripts/test-portable.sh
```
