# `std_string_array_values`

Verifies that `Std.string(arr)`, `Array.join`, and string concatenation (`"arr=" + arr`) on typed
`Array<T>`, `Null<Array<T>>`, `Null<Null<Array<T>>>`, and array-backed value abstracts build
cleanly to OCaml and match upstream Haxe 4.3.7 (`haxe_ocaml-uo4xg`).

Covers primitive arrays (`Int`, `Float`, `Bool`, `String` with and without `null` slots),
nullable-primitive arrays (`Null<Int>`, `Null<Bool>`, `Null<String>`), enum arrays (`Color`,
`Null<Color>`), nested arrays (`Array<Array<Int>>`, `Array<Array<Bool>>`,
`Array<Array<String>>` with `null`), value abstracts (`MyBool`, `Null<MyBool>`, `MyEnum`,
`Null<MyEnum>`, `MyString`, `MyArray`, `Null<MyArray>`, `Null<MyBoolArray>`),
`Null<Null<Array<Int>>>`, `Array<Dynamic>`, arrays of classes with `toString()`, `typedef`
aliases, `null` arrays, and single evaluation of the array expression.
