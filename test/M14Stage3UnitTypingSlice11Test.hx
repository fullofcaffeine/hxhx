import sys.FileSystem;
import sys.io.File;

/**
	TDD regressions for Stage3 typer slice 11 (haxe_ocaml-9sj5p.9.11):
	1. Abstract value `for` loops via `length:Int` + `@:arrayAccess`/`@:op([])` (abstract-only,
	   value-only, single target evaluation, per-step `length` check, `continue`/`break`,
	   closure captures, comprehensions, `using iterator()` precedence, and broken `iterator()`
	   fallback) and representation-preserving `to Iterator<T>` / `@:to` -> `Iterator<T>`
	   (including inherited `hasNext`/`next` and ambiguity/non-preserving rejection).
	2. Enum-abstract constant folding (bitwise/arithmetic/unary/parenthesized), cross-type and
	   same-module constant aliases (with visibility & implicit conversion validation), transitive
	   abstract backing types (`from Int`/`from String`/parameterized `Wrap<Int>`/`Flag(UInt)`),
	   cycle protection, and `static public inline var` fields on scanned enum abstracts and helper
	   classes.
	3. Non-inline `static final`, `(default, never)`, and `(null, never)` switch patterns
	   (primitive, reference, unannotated under `Dynamic`/`Null<T>`, abstract `@:op(A == B)`
	   underlying equality, statement-position loop `break`/`continue`, `POr`, nested, guarded,
	   type-checked, and failing closed on `Unresolved` enum-abstract constants), lowered cleanly
	   through `TypedGuardedSwitch`.
**/
class M14Stage3UnitTypingSlice11Test {
	static function typeMain(source:String, path:String = "Main.hx"):TypedModule {
		return M14Stage3RuntimeFixture.typeMain({source: source, path: path, root: "."});
	}

	static function assertUpstreamMatches(source:String, expected:String):Void {
		final dir = ".tmp/slice11_upstream_" + Std.string(Std.random(1000000));
		FileSystem.createDirectory(dir);
		try {
			File.saveContent(dir + "/Main.hx", source);
			final cmd = FileSystem.exists("node_modules/.bin/haxe") ? "node_modules/.bin/haxe" : "haxe";
			final process = new sys.io.Process(cmd, ["-cp", dir, "-main", "Main", "--interp"]);
			final stdout = process.stdout.readAll().toString();
			final stderr = process.stderr.readAll().toString();
			final code = process.exitCode();
			process.close();
			if (code != 0)
				throw "upstream Haxe 4.3.7 failed (exit=" + code + "): " + stderr;
			if (stdout != expected)
				throw "expected output differs from upstream Haxe 4.3.7:\nExpected: " + expected + "\nUpstream: " + stdout;
		} catch (error:haxe.Exception) {
			cleanupDir(dir);
			throw error;
		}
		cleanupDir(dir);
	}

	static function cleanupDir(dir:String):Void {
		if (!FileSystem.exists(dir))
			return;
		for (entry in FileSystem.readDirectory(dir)) {
			final full = dir + "/" + entry;
			if (FileSystem.isDirectory(full))
				cleanupDir(full);
			else
				FileSystem.deleteFile(full);
		}
		FileSystem.deleteDirectory(dir);
	}

	static function assertJsRuntime(source:String, expected:String):Void {
		assertUpstreamMatches(source, expected);
		final program = M14Stage3RuntimeFixture.prepareProgram({source: source, path: "Main.hx", root: "."});
		JsRuntimeFixture.assertProgramRuntime(MacroStage.expandProgram(program, []), "Main", expected);
	}

	static function assertRejected(label:String, source:String, expectedSubstrings:Array<String>):Void {
		try {
			typeMain(source);
		} catch (e:haxe.Exception) {
			for (expectedSubstring in expectedSubstrings)
				if (e.message.indexOf(expectedSubstring) >= 0)
					return;
			throw label + ": wrong error: " + e.message;
		}
		throw label + ": expected rejection containing one of " + expectedSubstrings.join(" | ");
	}

	static function testAbstractAndIndexedForLoops():Void {
		final source = '
using Main.UsingOverrideTools;

class UsingOverrideTools {
	public static function iterator(box:OverriddenBox):Iterator<Int> return [99].iterator();
}

private abstract OverriddenBox(String) from String {
	public var length(get, never):Int;
	function get_length():Int return this.length;
	@:arrayAccess function at(index:Int):String return this.charAt(index);
}

private abstract OpIndexedBox<T>(Array<T>) {
	public function new(items:Array<T>) this = items;
	public var length(get, never):Int;
	inline function get_length():Int return this.length;
	@:op([]) inline function get(index:Int):T return this[index];
}

private abstract BrokenFallbackBox(Array<Int>) {
	public function new(items:Array<Int>) this = items;
	public function iterator():Int return 1;
	public var length(get, never):Int;
	function get_length():Int return this.length;
	@:arrayAccess function at(index:Int):Int return this[index];
}

private class BaseStepIter {
	var pos:Int = 0;
	final items:Array<Int>;
	public function new(items:Array<Int>) this.items = items;
	public function hasNext():Bool return pos < items.length;
	public function next():Int return items[pos++];
}

private class SubStepIter extends BaseStepIter {
	public function new(items:Array<Int>) super(items);
}

private abstract SubIterWrap(SubStepIter) to SubStepIter {
	public function new(items:Array<Int>) this = new SubStepIter(items);
}

private abstract IndexedBox<T>(Array<T>) {
	public static var lenCalls = 0;

	public function new(items:Array<T>) {
		this = items;
	}

	public var length(get, never):Int;
	inline function get_length():Int {
		lenCalls++;
		return this.length;
	}

	@:arrayAccess inline function at(index:Int):T return this[index];
}

private abstract DirectIter<T>(Iterator<T>) from Iterator<T> to Iterator<T> {}

private abstract MethodIter<T>(Array<T>) {
	public function new(items:Array<T>) this = items;

	@:to public function asIterator():Iterator<T> return this.iterator();
}

class Main {
	static var factoryCalls = 0;

	static function makeBox():IndexedBox<Int> {
		factoryCalls++;
		return new IndexedBox([10, 20, 30]);
	}

	static function main() {
		var sum = 0;
		for (v in makeBox()) {
			if (v == 20)
				continue;
			sum += v;
		}
		final lenAfterLoop = IndexedBox.lenCalls;
		final comp = [for (v in new IndexedBox([2, 4, 6])) v + 1];
		var closures:Array<Void->Int> = [];
		for (v in new IndexedBox([7, 8]))
			closures.push(() -> v);
		final cap = closures[0]() + ":" + closures[1]();

		final it:DirectIter<Int> = [1, 2, 3].iterator();
		var directOut = "";
		for (item in it)
			directOut += Std.string(item);
		final directComp = [for (item in ([4, 5].iterator() : DirectIter<Int>)) item * 10];

		final wrapped = new MethodIter(["a", "b"]);
		var methodOut = "";
		for (s in wrapped)
			methodOut += s;

		var opOut = 0;
		for (n in new OpIndexedBox([5, 6]))
			opOut += n;

		var usingOut = 0;
		for (n in ("hi" : OverriddenBox))
			usingOut += n;

		var fallbackOut = 0;
		for (n in new BrokenFallbackBox([3, 4]))
			fallbackOut += n;

		var subIterOut = 0;
		for (n in new SubIterWrap([11, 22]))
			subIterOut += n;

		Sys.println(sum + "|" + factoryCalls + "|" + lenAfterLoop + "|" + comp.join(",") + "|" + cap + "|" + directOut + "|" + directComp.join(",")
			+ "|" + methodOut + "|" + opOut + "|" + usingOut + "|" + fallbackOut + "|" + subIterOut);
	}
}
';
		assertJsRuntime(source, "40|1|4|3,5,7|7:8|123|40,50|ab|11|99|7|33\n");

		assertRejected("plain class with length+arrayAccess is not iterable", '
class PlainBox {
	public var length:Int = 2;
	public function new() {}
	@:arrayAccess public function at(index:Int):Int return index;
}
class Main {
	static function main() {
		for (x in new PlainBox()) {}
	}
}
', ["has no field iterator"]);

		assertRejected("indexed abstract does not support key=>value loop", '
abstract IndexedBox<T>(Array<T>) {
	public function new(items:Array<T>) this = items;
	public var length(get, never):Int;
	function get_length():Int return this.length;
	@:arrayAccess function at(index:Int):T return this[index];
}
class Main {
	static function main() {
		for (k => v in new IndexedBox([1])) {}
	}
}
', ["has no field keyValueIterator"]);

		assertRejected("abstract to Array<T> is not iterable", '
abstract WrapArr<T>(Array<T>) to Array<T> {
	public function new(items:Array<T>) this = items;
}
class Main {
	static function main() {
		for (x in new WrapArr([1, 2])) {}
	}
}
', ["has no field iterator"]);

		assertRejected("abstract to Iterable<T> is not iterable", '
abstract WrapIterable<T>(Array<T>) to Iterable<T> {
	public function new(items:Array<T>) this = items;
}
class Main {
	static function main() {
		for (x in new WrapIterable([1, 2])) {}
	}
}
', ["has no field iterator"]);

		assertRejected("broken iterator without fallback is rejected", '
abstract BrokenOnly(Array<Int>) {
	public function new(items:Array<Int>) this = items;
	public function iterator():Int return 1;
}
class Main {
	static function main() {
		for (x in new BrokenOnly([1])) {}
	}
}
', ["iterator protocol", "has no field"]);

		assertRejected("ambiguous @:to iterator methods are rejected", '
abstract AmbIter(Array<Int>) {
	public function new(items:Array<Int>) this = items;
	@:to public function asInts():Iterator<Int> return this.iterator();
	@:to public function asStrings():Iterator<String> return ["a"].iterator();
}
class Main {
	static function main() {
		for (x in new AmbIter([1])) {}
	}
}
', ["has no field iterator", "iterator protocol"]);

		assertRejected("non-representation-preserving header to Iterator is rejected", '
abstract BadHeaderIter(Int) to Iterator<Int> {
	public function new(v:Int) this = v;
}
class Main {
	static function main() {
		for (x in new BadHeaderIter(1)) {}
	}
}
', ["has no field iterator", "iterator protocol"]);
	}

	static function testEnumAbstractConstantsBackingAndInlineSwitch():Void {
		final source = '
private enum abstract BaseMask(Int) from Int to Int {
	var Base = 16;
}

private enum abstract DerivedMask(Int) from Int to Int {
	var Shl = BaseMask.Base << 1;
	var Shr = BaseMask.Base >> 1;
	var Ushr = BaseMask.Base >>> 1;
	var OrBit = BaseMask.Base | 1;
	var AndBit = BaseMask.Base & 1;
	var XorBit = BaseMask.Base ^ 1;
	var Neg = -BaseMask.Base;
	var BitNot = ~BaseMask.Base;
	var Grouped = (BaseMask.Base + 4) << 1;
}

private enum abstract ForwardAlias(Int) {
	var Dim = Low;
	var Bright = High;
}

private enum abstract SourceTone(Int) to Int {
	var Low = 0;
	var High = 1;
}

abstract NumWrap(Int) from Int to Int {}
abstract DeepNum(NumWrap) from Int to Int {}

private enum abstract DeepRank(DeepNum) to Int {
	var Zero;
	var Five = 5;
	var Six;
}

abstract GenericWrap<T>(T) from T to T {}

private enum abstract GenericRank(GenericWrap<Int>) to Int {
	var First;
	var Ten = 10;
	var Eleven;
}

abstract FlagUInt(UInt) from UInt to UInt {}

private enum abstract FlagRank(FlagUInt) to UInt {
	var ZeroFlag;
	var ThreeFlag = 3;
	var FourFlag;
}

abstract StrWrap(String) from String to String {}

private enum abstract TagKind(StrWrap) to String {
	var Alpha;
	var Beta = "b";
}

enum abstract StaticHolder(Int) {
	static public inline var Code = 7;
}

class HelperConsts {
	static public inline var Label = "ok";
}

class Main {
	static function matchPair(v:Int):Int {
		return switch [StaticHolder.Code, v] {
			case [StaticHolder.Code, 0] | [StaticHolder.Code, 1]: 1;
			case _: 2;
		};
	}

	static function main() {
		final a:ForwardAlias = Bright;
		final aliasHit = switch (a) {
			case Dim: "dim";
			case Bright: "bright";
		};
		final labelHit = switch ("ok") {
			case HelperConsts.Label: "matched";
			default: "miss";
		};
		final bits = [Shl, Shr, Ushr, OrBit, AndBit, XorBit, Neg, BitNot, Grouped].join(",");
		final ranks = [DeepRank.Zero, DeepRank.Five, DeepRank.Six].join(",");
		final genRanks = [GenericRank.First, GenericRank.Ten, GenericRank.Eleven].join(",");
		final flagRanks = [FlagRank.ZeroFlag, FlagRank.ThreeFlag, FlagRank.FourFlag].join(",");
		final tags = TagKind.Alpha + ":" + TagKind.Beta;
		Sys.println(bits + "|" + aliasHit + "|" + ranks + "|" + genRanks + "|" + flagRanks + "|" + tags + "|" + matchPair(1) + ":" + matchPair(2)
			+ "|" + labelHit);
	}
}
';
		assertJsRuntime(source, "32,8,8,17,0,17,-16,-17,40|bright|0,5,6|0,10,11|0,3,4|Alpha:b|1:2|matched\n");

		assertRejected("enum abstract backed by abstract without from Int fails", '
abstract OpaqueInt(Int) {}
enum abstract BadRank(OpaqueInt) {
	var One = 1;
}
class Main {
	static function main() {
		var x = BadRank.One;
	}
}
', ["does not match", "backing type", "OpaqueInt"]);

		assertRejected("enum abstract aliasing another enum abstract without to Int fails", '
enum abstract SourceNoTo(Int) {
	var First = 1;
}
enum abstract BadAlias(Int) {
	var Copy = SourceNoTo.First;
}
class Main {
	static function main() {
		var x = BadAlias.Copy;
	}
}
', ["does not match", "backing type", "Unresolved", "should be"]);

		assertRejected("enum abstract referencing private static inline constant from another class fails", '
class HiddenConsts {
	static inline var SECRET = 7;
}
enum abstract BadPrivateRef(Int) {
	var Leak = HiddenConsts.SECRET;
}
class Main {
	static function main() {
		var x = BadPrivateRef.Leak;
	}
}
', ["Cannot access private field SECRET", "Unresolved"]);

		assertRejected("same-enum constant cycle fails closed", '
enum abstract CyclicOne(Int) {
	var A = B;
	var B = A;
}
class Main {
	static function main() {
		var x = CyclicOne.A;
	}
}
', ["cyclic constant initializer", "Unresolved"]);

		assertRejected("cross-enum constant cycle fails closed", '
enum abstract CycleLeft(Int) to Int {
	var L = CycleRight.R;
}
enum abstract CycleRight(Int) to Int {
	var R = CycleLeft.L;
}
class Main {
	static function main() {
		var x = CycleLeft.L;
	}
}
', ["cyclic constant initializer", "Unresolved"]);

		assertRejected("unresolved enum abstract constant in switch fails closed", '
enum abstract BadConst(Int) {
	var Broken = Std.random(2);
}
class Main {
	static function main() {
		final v:BadConst = cast 0;
		switch (v) {
			case Broken:
			default:
		}
	}
}
',
			["Unresolved", "Cannot analyze enum-abstract switch", "shared evaluation support"]);
	}

	static function testRuntimeStaticFinalSwitchPatterns():Void {
		final source = '
private class Token {
	public static final FIRST:Token = new Token("first");
	public static final SECOND = new Token("second");
	public static var READ_ONLY(default, never):Int = 44;
	public static var NULL_READ(null, never):Int = 55;

	public final label:String;

	public function new(label:String) {
		this.label = label;
	}

	public function describe():String {
		switch (this) {
			case FIRST:
				return "1:" + label;
			case SECOND:
				return "2:" + label;
			default:
				return "other";
		}
	}
}

abstract AbsConst(Int) from Int to Int {
	public static final MARK:Int = 88;
}

abstract EqAbs(Int) {
	public static var eqCalls = 0;
	public static final TARGET:EqAbs = new EqAbs(1);

	public function new(v:Int) this = v;

	@:op(A == B) public static function eq(a:EqAbs, b:EqAbs):Bool {
		eqCalls++;
		return (cast a : Int) == (cast b : Int);
	}
}

class Main {
	static final LIMIT:Int = 33;

	static function main() {
		final r1 = switch (33) {
			case 1: "one";
			case LIMIT: "limit";
			default: "none";
		};
		final r2 = Token.SECOND.describe();
		final r3 = switch [Token.FIRST, 1] {
			case [Token.FIRST | Token.SECOND, 1]: "pair-hit";
			default: "pair-miss";
		};
		final flag = false;
		final r4 = switch (Token.FIRST) {
			case Token.FIRST if (flag): "guarded-true";
			case Token.FIRST: "unguarded";
			default: "miss";
		};
		final r5 = switch (44) {
			case Token.READ_ONLY: "ro";
			case Token.NULL_READ: "nr";
			default: "d";
		};
		final r6 = switch (55) {
			case Token.READ_ONLY: "ro";
			case Token.NULL_READ: "nr";
			default: "d";
		};
		final r7 = switch (88) {
			case AbsConst.MARK: "abs";
			default: "d";
		};
		final dynScrut:Dynamic = Token.SECOND;
		final r8 = switch (dynScrut) {
			case Token.SECOND: "dyn-ok";
			default: "dyn-miss";
		};
		final nullableScrut:Null<Token> = Token.SECOND;
		final r9 = switch (nullableScrut) {
			case Token.SECOND: "null-ok";
			default: "null-miss";
		};
		var loopOut = "";
		for (item in [Token.FIRST, Token.SECOND, new Token("third")]) {
			switch (item) {
				case Token.FIRST:
					loopOut += "F";
					continue;
				case Token.SECOND:
					loopOut += "S";
					break;
				default:
					loopOut += "X";
			}
			loopOut += "!";
		}
		final eqTarget = new EqAbs(1);
		final r10 = switch (eqTarget) {
			case EqAbs.TARGET: "eq-hit:" + EqAbs.eqCalls;
			default: "eq-miss";
		};
		Sys.println(r1 + "|" + r2 + "|" + r3 + "|" + r4 + "|" + r5 + "|" + r6 + "|" + r7 + "|" + r8 + "|" + r9 + "|" + loopOut + "|" + r10);
	}
}
';
		assertJsRuntime(source, "limit|2:second|pair-hit|unguarded|ro|nr|abs|dyn-ok|null-ok|FS|eq-hit:0\n");

		assertRejected("static var (default, null) rejected in switch", '
class Main {
	static var MUT(default, null):Int = 7;
	static function main() {
		switch (7) {
			case MUT: "hit";
			default: "miss";
		}
	}
}
', ["Only inline or read-only"]);

		assertRejected("static var (get, never) rejected in switch", '
class Main {
	static var GET(get, never):Int;
	static function get_GET():Int return 7;
	static function main() {
		switch (7) {
			case GET: "hit";
			default: "miss";
		}
	}
}
', ["Only inline or read-only"]);

		assertRejected("static final type mismatch rejected in switch", '
class K {
	public static final TEXT:String = "hi";
}
class Main {
	static function main() {
		switch (1) {
			case K.TEXT: "hit";
			default: "miss";
		}
	}
}
', ["String should be Int"]);

		assertRejected("private static final rejected from outside class", '
class K {
	static final SECRET:Int = 9;
}
class Main {
	static function main() {
		switch (9) {
			case K.SECRET: "hit";
			default: "miss";
		}
	}
}
', ["Cannot access private field SECRET"]);

		assertRejected("non-inline static final does not make enum-abstract switch exhaustive", '
enum abstract Mode(Int) {
	var A = 0;
	var B = 1;
}
class K {
	public static final FALLBACK:Mode = Mode.B;
}
class Main {
	static function main() {
		final m:Mode = Mode.A;
		switch (m) {
			case A:
			case K.FALLBACK:
		}
	}
}
', ["Unmatched patterns"]);
	}

	public static function main():Void {
		testAbstractAndIndexedForLoops();
		testEnumAbstractConstantsBackingAndInlineSwitch();
		testRuntimeStaticFinalSwitchPatterns();
		Sys.println("STAGE3_UNIT_TYPING_SLICE11:PASS");
	}
}
