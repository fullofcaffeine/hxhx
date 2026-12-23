/**
	Switch expressions as Haxe 4.3.7 parses them: `ESwitch(subject, cases, default)`, where each case
	has pattern expressions, an optional guard and an optional body. A macro sees the syntax before
	typing.
**/
class Main {
	static function main() {
		final lines = [
			Syntax.show((switch (x) {
				case 1: "one";
				case "s": 2;
				case null: 3;
				case true: 4;
				case false: 5;
				case -1: 6;
				case 1.5: 7;
				case -2.5: 8;
				case _: 9;
			})),
			Syntax.show((switch x {
				case A: 1;
				case B(v): v;
				case B(_): 2;
				case foo(1): 8;
				case C(v, _): v;
				case haxe.ds.Option.Some(o): o;
				case Foo.code: 3;
			})),
			Syntax.show((switch x {
				case A | B: 1;
				case C(v) | D(v): v;
				case(E | F) | G: 2;
			})),
			Syntax.show((switch x {
				case 2, 3: 1;
				case A, B(_): 2;
				case 4, 5 if (ok): 3;
			})),
			Syntax.show((switch x {
				case v if (v > 1): v;
				case B(w) if (w == 0): w;
			})),
			Syntax.show((switch x {
				case [a, b]: a;
				case [1, _]: 1;
				case []: 0;
			})),
			Syntax.show((switch x {
				case {name: n, age: 3}: n;
				case {}: "";
			})),
			Syntax.show((switch x {
				case var y: y;
				case a = B(_): a;
			})),
			Syntax.show((switch x {
				case 1: "a";
				default: "b";
			})),
			Syntax.show((switch x {
				case 1: "a";
				default:
			})),
			Syntax.show((switch x {
				case 10, 11:
				case 12 if (flag):
				case 13:
			})),
			Syntax.show((switch x {})),
			Syntax.show((switch x {
				default:
			})),
			Syntax.show((switch (x) {
				case(a(_) => 1) | (b(_) => 2): 0;
				case x = f(_) => 2: x;
				case(_ + 1) * 2 => 0: 1;
				case f(-(a + b)) => 0: 2;
				case ~/a\/b/i.match(_) => true: 3;
				case(_ : Int) => 0: 4;
				case(a => b) => c: c;
			}))
		];
		for (line in lines)
			Sys.println(line);
	}
}
