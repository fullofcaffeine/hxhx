# `std_string_array_values`

Verifies that `Std.string(arr)` and string concatenation (`"arr=" + arr`) on typed
`Array<T>` and `Null<Array<T>>` values build cleanly to OCaml and match upstream Haxe 4.3.7
(`haxe_ocaml-uo4xg`).

Covers primitive arrays (`Int`, `Float`, `Bool`, `String`), nullable-primitive arrays
(`Null<Int>`, `Null<Bool>`), enum arrays (`Color`, `Null<Color>`), nested arrays
(`Array<Array<Int>>`, `Array<Array<Bool>>`), `Array<Dynamic>`, arrays of classes with
`toString()`, `typedef` aliases, `null` arrays, and single evaluation of the array expression.
