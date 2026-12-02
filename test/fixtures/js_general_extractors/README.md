# General switch extractors

Run `haxe test/m14_js_general_extractor_runtime_test.hxml` from the repository root.
Upstream Haxe 4.3.7 and `hxhx` JS-native both pass the same source and its
independently stated assertions under `node --use-strict`.

An extension method (`using Extractors; _.isEven()`) runs first. A later extractor
calls an ordinary function (`pick(_)`) and matches its enum result (`Some(value)`).
Assertions check selected values, captured results, fallback behavior, call order,
and exactly one call per selected extractor.
