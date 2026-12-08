# generic_container_and_callback_carriers

Regression fixture for `haxe_ocaml-9cqxj.9`: verifies that concrete `Array<T>`,
`Map<K, T>`, `IMap<K, T>`, `Iterator<T>`, `Lambda`, and generic callback
(`T -> U`) boundaries agree with the `TypeParameterValue` boxed carrier across
`Bool`, `Null<Bool>`, ordinary constant and payload Haxe enums, and
`Null<Enum>`, while keeping `Int`/`Float`/`String`/reference containers working
identically to upstream Haxe 4.3.7 `--interp`.

## What previously failed

Before `haxe_ocaml-9cqxj.9`, bare type-parameter arguments (`T`) boxed `Bool`
(`HxRuntime.box_bool`), `Null<Bool>` (`TagNullableBool`), and ordinary enums /
`Null<Enum>` (`HxEnum.box_if_needed`), while concrete `Array<T>` and `Map<K, T>`
kept unboxed native `bool` and OCaml variants, and generic `T -> U` callbacks
were not wrapped at concrete call sites. Passing a concrete `Array<Enum>` or
`Array<Bool>` through generic code could corrupt payload variants into segfaults
(such as `TyCallArgumentProjection.project<HxExpr>` in `hxhx`), break
`Lambda.has`, or fail OCaml compilation for generic callbacks.

## Run

Run `PORTABLE_FIXTURE_ALLOWLIST=generic_container_and_callback_carriers bash scripts/test-portable.sh`.
