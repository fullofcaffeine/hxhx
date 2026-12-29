/** A record aliases the original field. Its type must never imply a conversion call at each read. */
function verify():Void {
	var declarations = '
		class Nest<T> { public var content:T; }
		abstract Pace(Int) to Int {}
		abstract Tag<T>(T) to T {}
		abstract Hidden(Int) {}
		abstract Deposit(Int) from Int {}
		abstract Scale(Int) { @:to public function units():Int return this * 3; }
		abstract Sleeve(Pace) to Pace {}
		@:transitive abstract Packet<T>(T) to T {}
	';
	function check(actual:String, expected:String, access:String, accepted:Bool, member:String = "public var ticks"):Void {
		final source = '$declarations
			class Lap { $member:$actual; }
			class Main {
				static function inspect(lap:Lap) {
					var view:{var ticks$access:$expected;} = lap;
				}
				static function main() {}
			}';
		final label = '$member:$actual as ticks$access:$expected';
		try {
			final module = new ResolvedModule("Main", "Main.hx", ParserStage.parse(source, "Main.hx"));
			TyperStage.typeResolvedModule(module, TyperIndex.build([module]));
		} catch (error:TyperError) {
			if (accepted || error.message.indexOf("class value does not satisfy its structural type") < 0)
				throw label + " " + error.message;
			return;
		}
		if (!accepted)
			throw "Unexpected structural assignment " + label;
	}
	for (access in ["", "(default,never)", "(default,null)"]) {
		check("Pace", "Int", access, true);
		check("Tag<String>", "String", access, true);
		check("Scale", "Int", access, false);
		check("Hidden", "Int", access, false);
		check("Pace", "String", access, false);
		check("Deposit", "Int", access, false);
		check("Int", "Pace", access, false);
		check("Int", "Deposit", access, true);
		check("Pace", "Float", access, access != "");
		check("Nest<Nest<Pace>>", "Nest<Nest<Int>>", access, true);
		check("Nest<Scale>", "Nest<Int>", access, false);
		check("Nest<Pace>", "Nest<Float>", access, false);
		check("Nest<Sleeve>", "Nest<Int>", access, false);
		check("Nest<Packet<Pace>>", "Nest<Int>", access, true);
		check("Sleeve", "Int", access, false);
		check("Packet<Pace>", "Int", access, true);
		check("Packet<Packet<Pace>>", "Int", access, true);
		check("Tag<Packet<Int>>", "Int", access, true);
		check("Packet<Scale>", "Int", access, false);
		check("Pace", "Int", access, access != "", "public var ticks(default,null)");
		check("Pace", "Int", access, false, "private var ticks");
		check("Pace", "Int", access, false, "public static var ticks");
	}
	check("Pace", "Int", "(get,never)", false);
	for (access in ["(never,default)", "(null,default)"]) {
		check("Pace", "Int", access, false);
		check("Deposit", "Int", access, true);
		check("Int", "Pace", access, true);
		check("Int", "Scale", access, false);
	}
	// An invalid header can reach the typer during recovery. Its arguments grow on every step.
	declarations += "@:transitive abstract Change<A>(Int) to Change<Nest<A>> {}";
	check("Change<Int>", "String", "", false);
}
