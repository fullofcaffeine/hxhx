# Representation matrix baseline

Measured on 2026-12-03 with `node scripts/reflaxe-ocaml/representation-matrix.js` on `main`
(`003379235`, `reflaxe.ocaml` hosted by upstream Haxe 4.3.7, macOS, OCaml 5.4.0) in one full run.

**239 of 239 cells pass (100.0%).** Every measured cell builds natively and prints the same line as
`haxe --interp` (`wrong=0`, `ocaml_build=0`, `compile=0`, `crash=0`, `upstream_reject=0`).

## Recorded progression

- **2026-11-16 (initial baseline):** 203 of 239 cells passed (84.9%), with 19 cells that did not
  build and 1 silently wrong cell (`null_bool` at `dynamic_observed`).
- **2026-11-17 (`haxe_ocaml-9cqxj`, steps 1, 3, and 4):** Casts, nullable assignments, `Null<Bool>`
  moves into `Dynamic`/`Any`, and concrete reads of generic class fields (`Holder<Int>.value`)
  moved to one conversion table (`OcamlValueConversion`). Passing cells rose to 219 of 239 (91.6%),
  and silent wrong output dropped to 0.
- **2026-11-19 (`haxe_ocaml-9cqxj.2`, PR 1):** Unplanned nullable-primitive moves (`Null<Int>` to
  `Float`, assignment tails, direct function results, branch joins) adopted default-value unboxing.
  Passing cells rose to 220 of 239 (92.1%), with 3 build failures and 16 refused cells.
- **2026-12-01 to 2026-12-02 (`haxe_ocaml-9cqxj.2` steps 1–6, `#327`, `#332`, `#335`, `#337`,
  `#339`):** Call-planner conversions moved through `OcamlValueConversion`. `Null<Bool>` tagging
  and anonymous-field untagging aligned through `coerceToObjCarrier`. Planned nullable primitive
  boundaries and exact-`Int` `String.charCodeAt` adopted default-value unboxing. `NullableFunction`
  routed function moves across `Dynamic`, `Null`, and `Any`.
- **2026-12-02 (`haxe_ocaml-9cqxj`, `#341`):** Generic identity (`same<T>(x:T):T`) preserved all
  concrete value carriers, and callback-return call handling resolved the final 14 refused cells,
  reaching 239 of 239 (100.0%).
- **2026-12-03 (`haxe_ocaml-pqeom`, `#343`, `003379235`):** PR `#343` limited the
  `TMono`-as-`Dynamic` rule to runtime equality. A fresh full run on `main` measured 239 of 239
  (100.0%).

## Matrix table (`003379235`)

Each row passes one value type through each boundary and prints the result. A cell passes when
the native program prints the same line as `haxe --interp`.

| Mark | Meaning |
| --- | --- |
| ok | Same output as upstream Haxe |
| **WRONG** | Builds and runs, but prints a different value (silent wrong output) |
| build | `reflaxe.ocaml` emits OCaml that does not type-check |
| refused | `reflaxe.ocaml` stops with a named unsupported-conversion error |
| - | Not measured (Haxe does not define how a function prints) |

| value \ boundary | local | static_field | instance_field | argument | return | optional_argument | generic_function | generic_class | dynamic | dynamic_observed | array_dynamic | anon_field | closure_capture | method_value | callback_argument |
|---|---|---|---|---|---|---|---|---|---|---|---|---|---|---|---|
| `int` | ok | ok | ok | ok | ok | ok | ok | ok | ok | ok | ok | ok | ok | ok | ok |
| `float` | ok | ok | ok | ok | ok | ok | ok | ok | ok | ok | ok | ok | ok | ok | ok |
| `bool` | ok | ok | ok | ok | ok | ok | ok | ok | ok | ok | ok | ok | ok | ok | ok |
| `string` | ok | ok | ok | ok | ok | ok | ok | ok | ok | ok | ok | ok | ok | ok | ok |
| `null_int` | ok | ok | ok | ok | ok | ok | ok | ok | ok | ok | ok | ok | ok | ok | ok |
| `null_int_null` | ok | ok | ok | ok | ok | ok | ok | ok | ok | ok | ok | ok | ok | ok | ok |
| `null_float` | ok | ok | ok | ok | ok | ok | ok | ok | ok | ok | ok | ok | ok | ok | ok |
| `null_bool` | ok | ok | ok | ok | ok | ok | ok | ok | ok | ok | ok | ok | ok | ok | ok |
| `enum_const` | ok | ok | ok | ok | ok | ok | ok | ok | ok | ok | ok | ok | ok | ok | ok |
| `enum_args` | ok | ok | ok | ok | ok | ok | ok | ok | ok | ok | ok | ok | ok | ok | ok |
| `null_enum` | ok | ok | ok | ok | ok | ok | ok | ok | ok | ok | ok | ok | ok | ok | ok |
| `class` | ok | ok | ok | ok | ok | ok | ok | ok | ok | ok | ok | ok | ok | ok | ok |
| `anon` | ok | ok | ok | ok | ok | ok | ok | ok | ok | ok | ok | ok | ok | ok | ok |
| `array` | ok | ok | ok | ok | ok | ok | ok | ok | ok | ok | ok | ok | ok | ok | ok |
| `function` | ok | ok | ok | ok | ok | ok | ok | ok | ok | - | ok | ok | ok | ok | ok |
| `dynamic` | ok | ok | ok | ok | ok | ok | ok | ok | ok | ok | ok | ok | ok | ok | ok |

## Resolved failure classes and remaining work outside the matrix

All six original failure classes in this matrix now pass:

- **Silent wrong output (fixed 2026-11-17):** `Null<Bool>` observed through `Dynamic`
  (`dynamic_observed`) now prints `true`.
- **`Null<Enum>` crossings (fixed 2026-11-17):** plain enum values convert cleanly into
  `Null<Color>` places.
- **Generic class field reads (fixed 2026-11-17):** `Holder<T>.value` converts back from `Obj.t`
  for every concrete type in the matrix.
- **Optional arguments (fixed 2026-11-19 to 2026-12-02):** `Float`, `Bool`, `Function`, and
  `Dynamic` optional arguments build and pass.
- **Generic identity function (fixed 2026-12-02):** `same<T>(x:T):T` passes for all 16 value
  types.
- **Function values through `Dynamic`, arrays, and callbacks (fixed 2026-12-02):** all 14 measured
  `function` cells build and pass.

Passing this 239-cell matrix does not close every conversion boundary in `reflaxe.ocaml`. Open
follow-up work outside the matrix:

- `haxe_ocaml-9cqxj.2` Step 8: bootstrap snapshot import (Step 7 `nullable_bool_unwrap` cleanup is done).
- `haxe_ocaml-9cqxj.1`: post-construction writes to generic class fields.
- `haxe_ocaml-9cqxj.5`: calls through nullable function values (`Null<A->B>`).
- `haxe_ocaml-9cqxj.7`: remaining generic field read patterns outside `Holder<T>.value`.

Printing convention in the matrix script: to keep runs directly comparable, the harness still
prints enums through a typed `switch` (`showColor`) and arrays through `join`. Native
`Std.string` on enums now prints constructor names (`#204`, `haxe_ocaml-oxjcd`). Native
`Std.string` on arrays remains tracked in `haxe_ocaml-uo4xg`.
