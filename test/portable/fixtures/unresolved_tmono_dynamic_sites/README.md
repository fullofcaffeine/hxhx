# Unresolved TMono values at non-equality Dynamic sites

Verifies `haxe_ocaml-pqeom`:

- An expression whose Haxe type remains an unresolved `TMono` (such as `cast(__ocaml__("\"hello\""))`) carries a native OCaml value rather than `Obj.t`.
- Limiting the `TMono`-as-Dynamic rule to runtime equality keeps `Map<String, Dynamic>.get(...) == ...` using `HxRuntime.dynamic_equals` while ensuring `Std.string`, `Std.isOfType`, and `Type.typeof` wrap unresolved `TMono` values with `Obj.repr` instead of passing a raw OCaml `string` where `Obj.t` is expected.
