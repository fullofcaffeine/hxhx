/** Each implicit call owns its written operand's location and evaluates that operand once. */
function verify():Void {
	final invalid = 'abstract Pitch(Int) { @:to static function text(self:Pitch, ?site:haxe.PosInfos):String return "pitch"; } class Main {}';
	final fixture = new ResolvedModule("Main", "Main.hx", ParserStage.parse(invalid, "Main.hx"));
	final pitch = TyType.nominal(new TyNominalTypeId("Main.Pitch"), []);
	if (TyAbstractMethodConversion.select(TyperIndex.build([fixture]), TyType.fromHintText("String"), pitch) != null)
		throw "static conversion accepted the abstract instead of its storage";
	final expected = [
		"sound",
		"Main.hx-Main-main-23",
		"sound",
		"Main.hx-Main-main-24",
		"sound",
		"Main.hx-Main-main-26",
		"sound",
		"Main.hx-Main-make-20",
		"replay",
		"Main.hx-Main-main-28",
		"replay",
		"Main.hx-Main-main-29",
		"replay",
		"Main.hx-Main-main-30",
		"note8",
		"Main.hx-Main-label-21",
		"note8",
		"note8note8",
		"Main.hx-Main-main-33",
		"Main.hx-Main-main-34",
		"Main.hx-Main-main-35",
		"Main.hx-Main-main-36",
		"Main.hx-Main-main-36",
		"Main.hx-Main-main-37",
		"Main.hx-Main-main-38",
		"Main.hx-Main-main-39",
		""
	].join("\n");
	for (variant in ["instance", "inline", "static", "default"]) {
		final modifier = variant == "inline" || variant == "default" ? "inline " : "";
		final receiver = variant == "static" || variant == "default";
		final location = variant == "default" ? "site:haxe.PosInfos = null" : variant == "inline" ? "?site:Spot" : "?site:haxe.PosInfos";
		final step = variant == "inline" ? "?step" : "step";
		final source = ['abstract Pitch(Int) {',
			' public function new(step:Int) { this = step; }',
			' @:from public static ${modifier}function wrap($step:Int, $location):Pitch {',
			'  Main.log(site);',
			'  return new Pitch(step);',
			' }',
			' @:to public '
			+ (receiver ? "static " : "")
			+ modifier
			+ 'function print('
			+ (receiver ? "self:Int, " : "")
			+ location
			+ '):String {',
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
