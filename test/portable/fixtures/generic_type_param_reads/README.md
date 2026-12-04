# Generic type-parameter reads

Covers remaining generic type-parameter reads at concrete types (`haxe_ocaml-9cqxj.7`):

- Generic fields holding abstract types (`Map<String, Int>`, custom abstracts over `Int` and `String`, and `Null<MyInt>`).
- Property getters and methods declared with a class type parameter `T` (`get_value():T`, `peek():T`) called at concrete types (`Int`, `Float`, `Bool`, `String`, abstracts, and `Map`).
- Constrained type-parameter fields (`T:Float`, `T:Int`) used in arithmetic, negation, and comparisons inside the generic class.
