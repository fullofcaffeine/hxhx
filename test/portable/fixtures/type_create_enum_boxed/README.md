# Boxed enum values from Type.createEnum and Type.createEnumIndex

Verifies `haxe_ocaml-b07mo`:

- `Type.createEnum` and `Type.createEnumIndex` invoked through a `Dynamic` enum value return `HxEnum`-boxed values so `Std.string`, `Type.enumConstructor`, `Type.getEnum`, `Type.enumParameters`, `Type.enumEq`, and constant-constructor identity match upstream Haxe 4.3.7.
- Typed `Enum<Shape>` invocations (`Type.createEnum(typedEnum, ...)`, `Type.createEnumIndex(typedEnum, ...)`) unbox cleanly via `OcamlValueConversion` (`UnboxDynamicEnum`) so native `switch` matching works on both constant and payload constructors, while `EnumValue` keeps its boxed identity for `Type.enumConstructor` and `Std.string`.
