# Constructor and Call Argument Evaluation Order

Verifies that multi-argument constructor (`new`), instance method, and static method calls evaluate their arguments from left to right on native OCaml, matching Haxe 4.3.7.

Specifically covers the `HxTypedefParser` pattern (`new SyntaxNode(TypePath("Iterator", parseArgs()), start, end)` where `parseArgs()` mutates `this.end` read by the third argument), nested constructor calls (`new SyntaxNode(Optional(parseInner()), start, end)`), and local variable mutation across sibling arguments (`new Pair(x, (x = 2))`).
