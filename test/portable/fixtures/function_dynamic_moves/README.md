# `function_dynamic_moves`

Verifies that function values move cleanly across `Null<A -> B>`, `Dynamic`,
optional parameters, `Array<Dynamic>`, casts, and branch joins on `reflaxe.ocaml`
(`haxe_ocaml-9cqxj.2`, Step 6).

Note: calling a `null` function value is tracked separately by `haxe_ocaml-9cqxj.5`;
this fixture only invokes non-null function values and checks `== null` on null ones.
