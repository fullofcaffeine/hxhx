# Writes to type-parameter instance fields at concrete types

Assigning or updating a class field whose declared type is a class type
parameter (`class Holder<T> { public var value:T; }`, `class IntBox<T:Int>`,
`class NumBox<T:Float>`) must store the boxed `Obj.t` carrier — including
`HxRuntime.box_bool` / `TagNullableBool` for `Bool` and `Null<Bool>` and
`HxEnum.box_if_needed` for ordinary Haxe enums and `Null<Enum>` — while keeping
expression results in the expected Haxe carrier and preserving generic-body
inspection (`Std.string`, `Std.isOfType`, `Type.getEnum`, `Type.enumConstructor`,
dynamic equality), matching upstream Haxe 4.3.7.

Previously (`haxe_ocaml-9cqxj.1`), `OcamlPlaceInputPolicy` admitted concrete
`Int`/`Bool`/`String` writes on type-parameter fields onto the unboxed direct
record-field place path (causing OCaml type errors), and `OcamlBuilder`'s
generic field-assignment, compound-assignment (`+=`/`-=`), update (`++`/`--`),
and type-parameter constructor/method argument coercion paths did not unbox
reads or box writes consistently for `TypeParameterValue` fields, constrained
numeric type parameters (`T:Int`/`T:Float`), `Holder<Null<Int|Float>>`,
`Holder<Dynamic>`, `Holder<Color>`, or `Holder<Null<Bool>>`.

Run `PORTABLE_FIXTURE_ALLOWLIST=generic_field_writes bash scripts/test-portable.sh`.
