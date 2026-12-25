# Map key-value entries escaping their loop local

Exercises `Map.keyValueIterator()` entries across `StringMap`, `IntMap`,
`ObjectMap`, and `IMap` when entries escape their loop local
into arrays, `Array.sort`, helper functions, return values, local aliases,
mutable locals, object fields, object literals, closures, direct `next()` calls,
and iterator values passed across function boundaries, alongside non-escaping
direct loops.

Run the upstream behavior check from the repository root:

```sh
haxe -cp test/portable/fixtures/map_key_value_entry_escape/src --run Main
```

Run the native compile, build, and stdout comparison:

```sh
PORTABLE_FIXTURE_ALLOWLIST=map_key_value_entry_escape bash scripts/test-portable.sh
```

This focused regression does not establish full compiler or target-suite parity.
Public README readiness is unchanged.
