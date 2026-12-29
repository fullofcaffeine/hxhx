/** A record aliases the original field. Its type must never imply a conversion call at each read. */
function verify():Void {
	var declarations = '
		class Nest<T> { public var content:T; }
		abstract Pace(Int) to Int {}
		abstract Tag<T>(T) to T {}
		abstract Hidden(Int) {}
		abstract Deposit(Int) from Int {}
		abstract Scale(Int) { @:to public function units():Int return this * 3; }
		abstract Credit(Int) {
			public function new(n:Int) this = n;
			@:from public static function book(n:Int):Credit return new Credit(n + 1);
		}
		abstract Sleeve(Pace) to Pace {}
		@:transitive abstract Mid(Pace) to Pace {}
		abstract Outer(Mid) to Mid {}
		@:transitive abstract Packet<T>(T) to T {}
		typedef Bundle = Packet<Pace>;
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
		check("Int", "Credit", access, false);
		check("Pace", "Float", access, access != "");
		check("Nest<Nest<Pace>>", "Nest<Nest<Int>>", access, true);
		check("Nest<Scale>", "Nest<Int>", access, false);
		check("Nest<Pace>", "Nest<Float>", access, false);
		check("Nest<Sleeve>", "Nest<Int>", access, false);
		check("Nest<Packet<Pace>>", "Nest<Int>", access, true);
		check("Sleeve", "Int", access, false);
		check("Packet<Pace>", "Int", access, true);
		check("Packet<Packet<Pace>>", "Int", access, true);
		check("Packet<Bundle>", "Int", access, true);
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
		check("Credit", "Int", access, false);
	}
	final record = declarations
		+ 'class Main {
		static function inspect(lap:{var ticks:Pace;}) {
			var view:{var ticks:Int;} = lap;
		}
		static function main() {}
	}';
	final module = new ResolvedModule("Main", "Main.hx", ParserStage.parse(record, "Main.hx"));
	TyperStage.typeResolvedModule(module, TyperIndex.build([module]));
	check("Outer", "Int", "", false);
	declarations += "typedef Loop = Packet<Loop>; typedef Grow<A> = Packet<Grow<Nest<A>>>;";
	check("Loop", "String", "", false);
	check("Grow<Int>", "String", "", false);
	// Fixed backing lets the storage check finish even while the header repeats.
	declarations += "@:transitive abstract Relay<A>(Int) to A {} typedef Spin = Relay<Spin>;";
	check("Spin", "String", "", false);
	// An invalid header can reach the typer during recovery. Its arguments grow on every step.
	declarations += "@:transitive abstract Change<A>(Int) to Change<Nest<A>> {}";
	check("Change<Int>", "String", "", false);

	// Build the malformed graph explicitly. Normal resolution rejects it before header lookup.
	final broken = new ResolvedModule("Broken", "Broken.hx", ParserStage.parse("typedef Bad = Bad;", "Broken.hx"));
	final declaration = TyperIndex.buildHeaders([broken]).getTypeDeclaration("Broken.Bad");
	if (declaration == null)
		throw "Missing recovery alias";
	final definition = new TyAliasDefinition(declaration);
	final bad = TyType.aliasApplication(definition, []);
	definition.bind(bad);
	TyAliasDefinition.seal([definition]);
	final headers = new ResolvedModule("Types", "Types.hx", ParserStage.parse(declarations, "Types.hx"));
	final index = TyperIndex.build([headers]);
	for (name in ["Packet", "Change"]) {
		final source = TyType.nominal(new TyNominalTypeId("Types." + name), [bad]);
		if (TyImplicitConversionPlan.storedHeader(index, TyType.fromHintText("String"), source, false))
			throw "Invalid alias supplied a stored conversion through " + name;
	}
}
