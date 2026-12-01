# null_switch_nested_struct_patterns

Verifies `haxe_ocaml-hhihe`:
1. Switching directly on a `Null<Enum>` scrutinee (including `null` and nested enum payloads) lowers cleanly without unit-typed bindings.
2. Structure patterns nested inside enum patterns (e.g. `case EBinop(OpArrow, key, {expr: EBinop(OpIn, value, iterable)}):`) lower cleanly and match upstream `haxe --interp`.
