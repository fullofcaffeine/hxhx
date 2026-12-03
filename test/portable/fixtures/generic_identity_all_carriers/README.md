# `generic_identity_all_carriers`

Verifies that a static generic identity function `same<T>(x:T):T` preserves every concrete OCaml
carrier (Float, Null<Int>, Null<Float>, Null<Bool>, native enums, Null<Enum>, classes, anonymous
structures, arrays, functions, and Dynamic) alongside the sealed Int/Bool/String slice, and that
a higher-order callback method returning a call through a function parameter
(`call(f:(Int->Int)->(Int->Int), x:Int->Int):Int->Int return f(x)`) compiles and matches
upstream Haxe 4.3.7 (`haxe_ocaml-9cqxj`).
