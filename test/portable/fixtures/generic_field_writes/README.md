# Writes to type-parameter instance fields at concrete types

Assigning or updating a class field whose declared type is a class type
parameter (`class Holder<T> { public var value:T; }`) at concrete types
(`Int`, `Float`, `Bool`, `String`, `Array<Int>`, `Int->Int`, classes, enums,
`Null<Bool>`, `Null<Color>`) must store the boxed `Obj.t` carrier while keeping
the Haxe expression result in the concrete instantiated type, matching upstream
Haxe 4.3.7.

Previously (`haxe_ocaml-9cqxj.1`), `OcamlPlaceInputPolicy` admitted concrete
`Int`/`Bool`/`String` writes on type-parameter fields onto the unboxed direct
record-field place path (causing OCaml type errors), and `OcamlBuilder`'s
generic field-assignment, compound-assignment (`+=`/`-=`), and update (`++`/`--`)
paths did not unbox reads or box writes consistently for `TypeParameterValue`
fields.

Run `PORTABLE_FIXTURE_ALLOWLIST=generic_field_writes bash scripts/test-portable.sh`.
