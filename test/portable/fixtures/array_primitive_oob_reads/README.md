# array_primitive_oob_reads

Verifies `haxe_ocaml-dt4ij`: out-of-bounds and sparse-slot reads on typed
`Array<Int>`, `Array<Float>`, and `Array<Bool>` (including `haxe.Int32` and
value abstracts over `Int`) return the Haxe static-target default (`0`, `0.0`,
`false`) instead of reinterpreting `HxRuntime.hx_null` as a corrupted primitive,
while `Array<Null<Int>>`, `Array<Null<Float>>`, `Array<Null<Bool>>`,
`Array<String>`, and `Array<Dynamic>` preserve `null`.
