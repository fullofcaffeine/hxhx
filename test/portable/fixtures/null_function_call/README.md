# null_function_call

Verifies `haxe_ocaml-9cqxj.5`: calling a null function value — whether typed as
`Null<Int->Int>`, typed directly as `Int->Int` / `Void->Int`, moved from `Null<Int->Int>`
or `Dynamic`, or read from an uninitialized instance/static field — raises a catchable
exception instead of invoking `HxRuntime.hx_null` as a closure (undefined behavior),
while preserving Haxe callee-before-argument evaluation order and keeping normal
closures and mutually recursive local functions working.
