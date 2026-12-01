# `Null<Bool>` values stored through `coerceToObjCarrier`

`Null<Bool>` values stored in `Array<Dynamic>`, anonymous objects (`HxAnon`), or
via `Reflect.setField` must remain Booleans when observed through `Dynamic`:
`Std.string` prints `true`/`false`/`null`, `Std.isOfType(_, Bool)` is `true` for
non-null values, and `Std.isOfType(_, Int)` is `false`, matching upstream Haxe
4.3.7. Typed reads and mutations of `Null<Bool>` fields on anonymous objects
(including typedef aliases of `Null<Bool>`) must also preserve plain nullable
Boolean equality.

Previously, `OcamlBuilder.coerceToObjCarrier` returned nullable primitives
unchanged, so a `Null<Bool>` placed into `HxAnon` or via `Reflect.setField`
printed `1`/`0` and tested as `Int` (`haxe_ocaml-9cqxj.4`). Routing
`coerceToObjCarrier` through `OcamlValueConversion` (`TagNullableBool`),
matching `UntagNullableBool` on typed `FAnon` reads, and handling
`NullablePrimitive -> NullablePrimitive` (`SameCarrier`) in
`coerceForAssignment` closes both directions cleanly.

Run `PORTABLE_FIXTURE_ALLOWLIST=null_bool_dynamic_containers bash scripts/test-portable.sh`.
