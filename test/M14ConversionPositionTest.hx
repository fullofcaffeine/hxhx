/** Each implicit call owns its written operand's location and evaluates that operand once. */
function verify():Void {
	final invalid = 'abstract Pitch(Int) { @:to static function text(self:Pitch, ?site:haxe.PosInfos):String return "pitch"; } class Main {}';
	final fixture = new ResolvedModule("Main", "Main.hx", ParserStage.parse(invalid, "Main.hx"));
	final pitch = TyType.nominal(new TyNominalTypeId("Main.Pitch"), []);
	if (TyAbstractMethodConversion.select(TyperIndex.build([fixture]), TyType.fromHintText("String"), pitch) != null)
		throw "static conversion accepted the abstract instead of its storage";
	final expected = ("sound main-23 sound main-24 sound main-26 sound make-20 replay main-28 replay main-29 replay main-30 "
		+ "note8 label-21 note8 note8note8 main-33 main-34 main-35 main-36 main-36 main-37 main-38 main-39").split(" ")
		.map(event -> event.indexOf("-") < 0 ? event : "Main.hx-Main-" + event)
		.join("\n") + "\n";
	for (variant in ["instance", "inline", "static", "default"]) {
		final modifier = variant == "inline" || variant == "default" ? "inline " : "";
		final receiver = variant == "static" || variant == "default";
		final location = variant == "default" ? "site:haxe.PosInfos = null" : variant == "inline" ? "?site:Spot" : "?site:haxe.PosInfos";
		final step = variant == "inline" ? "?step" : "step";
		final source = [
			'abstract Pitch(Int) {',
			' public function new(step:Int) { this = step; }',
			' @:from public static ${modifier}function wrap($step:Int, $location):Pitch {',
			'  Main.log(site);',
			'  return new Pitch(step);',
			' }',
			' @:to public ${receiver ? "static " : ""}${modifier}function print(${receiver ? "self:Int, " : ""}$location):String {',
			'  Main.log(site);',
			'  return "note" + ' + (receiver ? "self" : "this") + ';',
			' }',
			'}',
			'class Main {',
			' public static function log(site:haxe.PosInfos):Void {',
			'  Sys.println(site.fileName + "-" + site.className + "-" + site.methodName + "-" + site.lineNumber);',
			' }',
			' static function sound():Int { Sys.println("sound"); return 8; }',
			' static function replay(p:Pitch):Pitch { Sys.println("replay"); return p; }',
			' static function take(p:Pitch):Void {}',
			' static function hear(s:String):Void { Sys.println(s); }',
			' static function make():Pitch { return sound(); }',
			' static function label(p:Pitch):String { return p; }',
			' static function main():Void {',
			'  var a:Pitch = sound();',
			'  var b = (sound() : Pitch);',
			'  take(',
			'   sound());',
			'  var c = make();',
			'  var x:String = replay(a);',
			'  var y = (replay(b) : String);',
			'  hear(replay(c));',
			'  hear(label(c));',
			'  Sys.println(x + y);',
			'  var plain:Pitch = 42;',
			'  plain = 43;',
			'  var check = (44 : Pitch);',
			variant == "instance" ? '  var other:Pitch = 45; other = 46;' : '  var composed:Array<Pitch> = [45, 46];',
			'  var pick:Pitch = true ? 47 : 48;',
			'  var direct = (check : String);',
			'  take(49);',
			' }',
			'}',
			variant == "inline" ? 'typedef Spot = haxe.PosInfos;' : ''
		].join("\n");
		if (variant == "instance") {
			final module = new ResolvedModule("Main", "Main.hx", ParserStage.parse(source, "Main.hx"));
			JsRuntimeFixture.assertRuntime(TyperStage.typeResolvedModule(module, TyperIndex.build([module])), "Main", expected);
		} else if (variant == "default") {
			final program = JsSourceProgramFixture.build({sources: [{path: "Main.hx", source: source}], requiredModules: ["haxe.PosInfos"]});
			JsRuntimeFixture.assertProgramRuntime(program, "Main", expected);
		} else {
			final typed = M14Stage3RuntimeFixture.typeMain({source: source, path: "Main.hx", root: "."});
			JsRuntimeFixture.assertRuntime(typed, "Main", expected);
		}
	}
	indexed();
	sites();
	for (tail in [
		"?extra:Int",
		"?extra:String",
		"extra:Int = 5",
		"extra:Int",
		"site:haxe.PosInfos",
		"?site:{fileName:String,lineNumber:Int,methodName:String,className:String}",
		"?extra:Int, ?site:haxe.PosInfos",
		"?a:haxe.PosInfos, ?b:haxe.PosInfos"
	]) {
		for (method in [
			'@:from static function wrap(step:Int, $tail):Pitch return new Pitch(step);',
			'@:to function print($tail):String return "pitch";',
			'@:to static function print(self:Int, $tail):String return "pitch";'
		]) {
			final source = 'abstract Pitch(Int) {public function new(step:Int) this = step; $method} class Main {static function main() {}}';
			final module = new ResolvedModule("Main", "Main.hx", ParserStage.parse(source, "Main.hx"));
			try {
				TyperIndex.build([module]);
			} catch (error:TyperError) {
				if (Std.string(error).indexOf(method.substr(0, 4)) < 0)
					throw error;
				continue;
			}
			throw "invalid conversion accepted: " + method;
		}
	}
}

/** A trailing caller position never turns an indexed reader into a writer. */
function indexed():Void {
	final source = [
		'abstract Rack(Int) {',
		' public function new(){this=4;}',
		' @:op([]) public function read(slot:Int, ?where:haxe.PosInfos):Int { Main.notice(where); return this + slot; }',
		' @:op([]) public function write(slot:Int, n:Int, ?where:haxe.PosInfos):Int { Main.notice(where); return n - slot; }',
		'}',
		'class Main {',
		' public static function notice(where:haxe.PosInfos) {Sys.println(where.methodName + "-" + where.lineNumber);}',
		' static function main() {',
		'  var rack = new Rack();',
		'  var seen:Int = rack[2];',
		'  var sent:Int = rack[3] = 11;',
		'  rack[4] += 2;',
		'  Sys.println(seen + sent);',
		' }',
		'}'
	].join("\n");
	final program = JsSourceProgramFixture.build({sources: [{path: "Main.hx", source: source}], requiredModules: ["haxe.PosInfos"]});
	JsRuntimeFixture.assertProgramRuntime(program, "Main", "main-10\nmain-11\nmain-12\nmain-12\n14\n");
}

/** Compare the member and line observed by each conversion with the stock eval and JS runs. */
function sites():Void {
	final sample = 'package demo.sub;
		abstract Pitch(Int) {
		 public function new(n:Int) this=n;
		 @:from public static function wrap(n:Int,?p:haxe.PosInfos):Pitch { Sample.log(p); return new Pitch(n); }
		 @:to public function text(?p:haxe.PosInfos):String { Sample.log(p); return "played"; }
		 @:op(A-B) public static function minus(a:Pitch,b:Pitch):Int return 5;
		 @:op(A+B) public static function plus(a:Pitch,b:Pitch):Pitch return a;
		 @:op(A+=B) public static function step(a:Pitch,b:Pitch):Pitch return b;
		 @:op([]) public function read(slot:Int, ?p:haxe.PosInfos):Int { Sample.log(p); return slot; }
		}
		class Holder<T> { @:overload(function(text:String):Void {}) public function new(?skip:String, p:T, count:Int=1) {} }
		class Sample extends Holder<Pitch> {
		 static var sf:Pitch =
		  11;
		 static var xs:Array<Pitch> = [12];
		 static var check = (13:Pitch);
		 static var s:String = make();
		 var f:Pitch = 14;
		 var ys:Array<Pitch> = [15];
		 public function new() { super(
		  16); }
		 static function make():Pitch return new Pitch(17);
		 public static function log(p:haxe.PosInfos) {
		  if (p.fileName != "demo/sub/Sample.hx" || p.className != "demo.sub.Sample") throw p.fileName + p.className;
		  Sys.println(p.methodName + "-" + p.lineNumber);
		 }
		 static function take(p:Pitch) {}
		 static function sound():Int return 8;
		 static function ret():Pitch {return
		  18;}
		 public static function play() {
		  var p:Pitch =
		   19;
		  p =
		   20;
		  var b = (
		   21 : Pitch);
		  ret();
		  var x = p +
		   22;
		  p += 23;
		  p -= 2;
		  var fn:()->Pitch = () -> 24;
		  fn();
		  var g = function():Pitch return
		   25;
		  g();
		  function local():Pitch {if (true) return 26; return 0;}
		  local();
		  new Holder<Pitch>(
		   27);
		  new Sample();
		  take(
		   (sound()));
		  take(
		   @:privateAccess sound());
		  take(
		   if (true)
		    sound() else 0);
		  take(
		   try
		    sound() catch(e:String) 0);
		  var map:Map<Pitch,Pitch> = new Map();
		  map[
		   33] =
		   34;
		  var seen = map[
		   33];
		  map[
		   33] +=
		   36;
		  var comp:Map<Pitch,String> = [for (i in [37]) if (i==0) new Pitch(i) => "x" else
		   i => "a"];
		  function run(n:Int, ?last:Bool) {
		   var tone:Pitch =
		    38;
		   if (n > 0) run(n - 1, true);
		  }
		  run(1);
		  var left = 39 + p;
		  var seenSlot = p[0];
		 }
		 static var sum:Pitch = new Pitch(1) + 2;
		 static var raw:Plain = 40;
		 static var title:String = new Plain(41);
		 var other:Plain = 42;
		}
		abstract Plain(Int) {
		 public function new(i:Int) this=i;
		 @:from public static function ofInt(n:Int):Plain { Sys.println("wrap"+n); return new Plain(n); }
		 @:to public function text():String { Sys.println("text"+this);return "ok"; }
		}';
	final program = JsSourceProgramFixture.build({
		sources: [
			{path: "Main.hx", source: "class Main { static function main() demo.sub.Sample.play(); }"},
			{path: "demo/sub/Sample.hx", source: sample}
		],
		requiredModules: ["haxe.PosInfos", "haxe.ds.Map"]
	});
	final expected = "sf-13 xs-15 check-16 s-17 sum-83 wrap40 text41 play-32 play-34 play-36 ret-29 play-39 play-41 play-42 play-42 play-43 play-45 play-48 play-51 "
		+ "wrap42 ys-19 f-18 new-21 play-54 play-56 play-59 play-62 play-64 play-64 play-67 play-69 play-69 play-73 play-75 play-75 play-80 play-81";
	JsRuntimeFixture.assertProgramRuntime(program, "Main", expected.split(" ").join("\n") + "\n");

	// Stock Haxe infers the map from its first yield, before assigning the whole collection.
	final invalid = 'abstract Key(Int) {
		@:from static function wrap(i:Int, ?pos:haxe.PosInfos):Key return new Key(i);
		public function new(i:Int) this=i;
	}
	class Main {static function main() {var m:Map<Key,String> = [for (i in [42]) i => "a"];}}';
	try {
		JsSourceProgramFixture.build({sources: [{path: "Main.hx", source: invalid}], requiredModules: ["haxe.PosInfos", "haxe.ds.Map"]});
	} catch (error:TyperError) {
		if (error.message.indexOf("Int should be Key") < 0)
			throw error;
		return;
	}
	throw "a map comprehension converted its first key from the destination";
}
