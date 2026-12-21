import haxe.macro.Expr;
import haxe.macro.Type;
import hxhx.macro.MacroCallTyper;
import hxhx.macro.MacroContextHostServices;
import hxhx.macro.MacroState;
import hxhxmacrohost.MacroContextWire;
import hxhxmacrohost.MacroTypeWire;

/**
	End-to-end tests for Gate 1 Lite Round 2 PR Slice 4: the four compiler type/resolution RPCs
	(`context.resolveType`, `context.getType`, `type.followWithAbstracts`, `type.unify`) across
	`MacroContextWire`, `MacroTypeWire`, `MacroContextHostServices`, `MacroTypeServices`, and
	`MacroTypeUnify`.

	Expected results match Haxe 4.3.7 behavior (including `Issue2521`, `Issue3346`, `Issue3365`,
	`Issue4306`, `Issue5207`, `Issue6499`, `Issue6873`, `Issue8261`, and `TestType.hx:484-486`).
**/
class M14MacroContextTypeResolutionTest {
	static final FIXTURE_SOURCE = '
import haxe.Constraints.Function;

typedef Pt = {x:Int, y:Int};
typedef AliasInt = Int;
typedef Shade<Channel> = Float;
abstract Ink(Float) to Shade<Bool> {}
typedef AliasAliasInt = AliasInt;
typedef AliasStr = String;
typedef AliasMap<V> = Map<String, V>;
typedef AliasAbstract = MyAbs;
typedef Node1 = {value:Int, next:Null<Node1>};
typedef Node2 = {value:Int, next:Null<Node2>};
typedef NodeWide = {value:Int, extra:String, next:Null<NodeWide>};

abstract MyAbs(Int) from Int to Int {
	public inline function new(v:Int) this = v;
}

abstract WrapAbs(MyAbs) from MyAbs to MyAbs {
	public inline function new(v:MyAbs) this = v;
}

abstract WrapNull(Null<Int>) {
	public inline function new(v:Null<Int>) this = v;
}

abstract WrapNullMyAbs(Null<MyAbs>) {
	public inline function new(v:Null<MyAbs>) this = v;
}

abstract DirectHeaderAbs(Int) from Int to Float {
	public inline function new(v:Int) this = v;
}

abstract CustomFromTo(String) {
	public inline function new(s:String) this = s;
	@:from public static function fromInt(i:Int):CustomFromTo return new CustomFromTo(Std.string(i));
	@:to public function toFloat():Float return Std.parseFloat(this);
}

abstract ChainB(Int) from Int to Int {
	public inline function new(v:Int) this = v;
}

abstract ChainA(ChainB) from ChainB to ChainB {
	public inline function new(v:ChainB) this = v;
}

abstract ConstrainedAbs<T:{a:Int}>({}) from T {
	public inline function new(v:{}) this = v;
}

abstract ParamAbs2<T>(T) from T to T {
	public inline function new(v:T) this = v;
}

interface IFace {
	function ping():Int;
}

class Base implements IFace {
	public var x:Int = 0;
	public function new() {}
	public function ping():Int return x;
}

class Sub extends Base {
	public var y:String = "";
	public function new() super();
}

class Brushes {
  public static function wet(@stroke(3) @wash shade:Int, label:String):Int return shade;
  public static function dry(@fine tip:Bool):Void {}
}

class PairBox<K, V> {}

class BaseBox<T> {
	public var value:T;
	public function new(v:T) value = v;
}

class SubBox extends BaseBox<String> {
	public function new(v:String) super(v);
}

class GenericHost<T, U:{a:Int}> {
	public var t:T;
	public var u:U;
	public function new() {}
}

enum Color {
	Red;
	Rgb(r:Int, g:Int, b:Int);
}

class Main {
	public static function main():Void {}
}
';

	/** Haxe 4.3.7 exposes parameter metadata on each variable, including in an empty method. */
	static function checkMethodExpressions(wire:MacroTypeWire):Void {
		switch wire.getType("IFace") {
			case TInst(contract, _):
				require(contract.get().fields.get()[0].expr() == null, "a declaration without a body has no expression");
			case _:
				throw "expected IFace";
		}
		final fields = switch wire.getType("Brushes") {
			case TInst(ref, _): ref.get().statics.get();
			case _: throw "expected Brushes class";
		};
		final rows:Array<String> = [];
		for (field in fields) {
			final typed = field.expr();
			require(typed != null, "method must have a typed expression");
			switch typed.expr {
				case TFunction(fn):
					for (arg in fn.args) {
						final names = [for (entry in arg.v.meta.get()) entry.name];
						rows.push([
							field.name,
							arg.v.name,
							wire.toString(arg.v.t),
							names.join(","),
							Type.enumConstructor(fn.expr.expr)
						].join("|"));
					}
					if (field.name == "wet") {
						switch fn.expr.expr {
							case TReturn({expr: TLocal(local)}): require(local == fn.args[0].v, "method body lost parameter identity");
							case _: throw "expected a return of the first parameter";
						}
						switch fn.args[0].v.meta.get()[0].params[0].expr {
							case EConst(CInt("3", _)):
							case _: throw "lost metadata value";
						}
					}
				case _:
					throw "expected typed function";
			}
		}
		require(rows.join("/") == "wet|shade|Int|stroke,wash|TReturn/wet|label|String||TReturn/dry|tip|Bool|fine|TBlock", rows.join("/"));
	}

	static function main():Void {
		MacroState.reset();
		final file = "Main.hx";
		final typer = buildTyper(file, FIXTURE_SOURCE);
		final services = MacroContextHostServices.forCall(file, null, typer);
		final wire = new MacroTypeWire(request -> MacroContextHostServices.handle(services, request), hxhxmacrohost.MacroTypedExprWire.method);
		final pos:Position = {file: file, min: 10, max: 20};

		checkMethodExpressions(wire);
		checkResolveType(wire, pos);
		checkGetType(wire, services, typer, pos);
		checkFollowWithAbstracts(wire, pos);
		checkUnify(wire, pos);
		require(MacroState.getContextUnsupported() == 0, "no Context answer in typed mode should be unsupported");

		checkColdStdTypesPreload(pos);
		checkNoTypingContext(file, pos);
		MacroState.reset();
		Sys.println("M14_MACRO_CONTEXT_TYPE_RESOLUTION:PASS");
	}

	static function buildTyper(file:String, source:String):MacroCallTyper {
		final parsed = ParserStage.parse(source, file);
		final resolved = new ResolvedModule("Main", file, parsed);
		final index = TyperIndex.buildHeaders([resolved]);
		final std = sys.FileSystem.absolutePath(M14Stage0StdPath.locate());
		final loader = new ModuleLoader([std], new haxe.ds.StringMap<String>(), index, _ -> false);
		loader.markResolvedAlready([resolved]);
		final declaration = parsed.getDecl();
		final directives = HxModuleDecl.getDirectives(declaration);
		final resolvedDirectives = TyperStage.resolveModuleDirectives(directives, "", "Main", index, loader);
		return {
			context: new TyperContext(index, file, "Main", "", directives, "Main", loader, resolvedDirectives),
			loader: loader
		};
	}

	static function checkResolveType(wire:MacroTypeWire, pos:Position):Void {
		require(wire.toString(wire.resolveType(macro :Int, pos)) == "Int", "resolveType Int");
		require(wire.toString(wire.resolveType(macro :StdTypes.Int, pos)) == "Int", "resolveType StdTypes.Int");
		require(wire.toString(wire.resolveType(macro :Null<Int>, pos)) == "Null<Int>", "resolveType Null<Int>");
		require(wire.toString(wire.resolveType(macro :StdTypes.Null<StdTypes.Int>, pos)) == "Null<Int>", "resolveType StdTypes.Null<StdTypes.Int>");
		require(wire.toString(wire.resolveType(macro :Dynamic, pos)) == "Dynamic", "resolveType Dynamic");
		switch wire.resolveType(macro :Dynamic<Int>, pos) {
			case TDynamic(inner):
				require(inner != null && wire.toString(inner) == "Int", "resolveType Dynamic<Int> inner");
			case other:
				throw "resolveType Dynamic<Int> must return TDynamic(Int), got " + Std.string(other);
		}
		require(wire.toString(wire.resolveType(macro :Array<String>, pos)) == "Array<String>", "resolveType Array<String>");

		// Typedefs keep their `TType` wrapper (`Issue6873`: `ComplexTypeTools.toType(macro : Map<String, Int>)`).
		final mapType = wire.resolveType(macro :Map<String, Int>, pos);
		require(shape(mapType) == "TType(Map,[TInst(String,[]),TAbstract(Int,[])])", "resolveType Map<String, Int>: " + shape(mapType));
		final ptType = wire.resolveType(macro :Pt, pos);
		require(shape(ptType) == "TType(Pt,[])", "resolveType Pt: " + shape(ptType));

		// Sub-types and explicit `Module.Module` paths.
		require(shape(wire.resolveType(macro :Color, pos)) == "TEnum(Color,[])", "resolveType Color");
		require(shape(wire.resolveType(macro :Main.Color, pos)) == "TEnum(Color,[])", "resolveType Main.Color");
		require(shape(wire.resolveType(macro :Main.Main, pos)) == "TInst(Main,[])", "resolveType Main.Main");
		require(wire.toString(wire.resolveType(macro :haxe.macro.Expr.Expr, pos)) == "haxe.macro.Expr", "resolveType haxe.macro.Expr.Expr");

		// Functions, anonymous structures, TParent, TExtend, TIntersection.
		require(wire.toString(wire.resolveType(macro :(a:Int, ?b:String) -> Void, pos)) == "(a : Int, ?b : Null<String>) -> Void", "resolveType function");
		require(wire.toString(wire.resolveType(macro :{a:Int, ?b:String}, pos)) == "{ ?b : Null<String>, a : Int }", "resolveType anon");
		require(wire.toString(wire.resolveType(TParent(macro :Int), pos)) == "Int", "resolveType TParent");
		final extended = wire.resolveType(macro :{ > Pt, z:Bool}, pos);
		require(wire.toString(extended) == "{ z : Bool, y : Int, x : Int }", "resolveType TExtend: " + wire.toString(extended));
		final intersected = wire.resolveType(macro :Pt & {z: Bool}, pos);
		require(wire.toString(intersected) == "{ z : Bool, y : Int, x : Int }", "resolveType TIntersection: " + wire.toString(intersected));

		// Round-trip `toComplexType` -> `resolveType`.
		final roundTripTarget = wire.resolveType(macro :Null<Array<Int>>, pos);
		final complex = wire.toComplexType(roundTripTarget);
		require(complex != null, "toComplexType Null<Array<Int>>");
		final roundTripped = wire.resolveType(complex, pos);
		require(wire.toString(roundTripped) == "Null<Array<Int>>", "round-trip toComplexType->resolveType: " + wire.toString(roundTripped));

		// Error cases must throw catchable `haxe.macro.Expr.Error` carrying `pos`.
		checkResolveError(wire, macro :NoSuchType, pos, "Type not found : NoSuchType");
		checkResolveError(wire, macro :StdTypes.String, pos, "Type not found : StdTypes.String");
		checkResolveError(wire, TOptional(macro :Int), pos, "Optional type not allowed here");
		checkResolveError(wire, macro :Array, pos, "Not enough type parameters for Array");
		checkResolveError(wire, macro :Array<Int, String>, pos, "Too many type parameters for Array");
		checkResolveError(wire, macro :Int<String>, pos, "Too many type parameters for Int");
		checkResolveError(wire, macro :Null<Int, String>, pos, "Too many type parameters for Null");
		checkResolveError(wire, macro :Dynamic<Int, String>, pos, "Too many parameters for Dynamic");
	}

	static function checkResolveError(wire:MacroTypeWire, complex:ComplexType, pos:Position, expectedMessage:String):Void {
		final failure = try {
			wire.resolveType(complex, pos);
			null;
		} catch (error:haxe.macro.Expr.Error) {
			error;
		}
		require(failure != null, "resolveType must throw Expr.Error for " + expectedMessage);
		require(failure.message == expectedMessage, "resolveType error mismatch: got `"
			+ failure.message
			+ "`, expected `"
			+ expectedMessage
			+ "`");
		require(failure.pos.file == pos.file && failure.pos.min == pos.min && failure.pos.max == pos.max, "resolveType error must preserve supplied position");
	}

	static function checkGetType(wire:MacroTypeWire, services:MacroContextServices, typer:MacroCallTyper, pos:Position):Void {
		// StdTypes and primitives.
		require(shape(wire.getType("Int")) == "TAbstract(Int,[])", "getType Int");
		require(shape(wire.getType("StdTypes.Int")) == "TAbstract(Int,[])", "getType StdTypes.Int");
		require(shape(wire.getType("Float")) == "TAbstract(Float,[])", "getType Float");
		require(shape(wire.getType("Bool")) == "TAbstract(Bool,[])", "getType Bool");
		require(shape(wire.getType("String")) == "TInst(String,[])", "getType String");
		require(shape(wire.getType("Void")) == "TAbstract(Void,[])", "getType Void");
		require(shape(wire.getType("Dynamic")) == "TDynamic(null)", "getType Dynamic");
		require(shape(wire.getType("Null")) == "TAbstract(Null,[TInst(Null.T,[])])", "getType Null: " + shape(wire.getType("Null")));
		require(shape(wire.getType("Any")) == "TAbstract(Any,[])", "getType Any");

		// Issue8261: `toComplexType(getType("Int"))` produces `StdTypes.Int`.
		final intComplex = wire.toComplexType(wire.getType("Int"));
		require(intComplex != null, "Issue8261 toComplexType(getType(Int)) must be non-null");
		final writtenInt:ComplexType = intComplex;
		switch writtenInt {
			case TPath(path):
				require(path.name == "StdTypes" && path.sub == "Int", "Issue8261 toComplexType(getType(Int))");
			case other:
				throw "Issue8261 expected TPath, got " + Std.string(other);
		}

		// Generic declarations receive their own owner-qualified type parameters (`Null.T`, `Array.T`, `Map.K`/`Map.V`).
		require(shape(wire.getType("Array")) == "TInst(Array,[TInst(Array.T,[])])", "getType Array: " + shape(wire.getType("Array")));
		require(shape(wire.getType("Map")) == "TType(Map,[TInst(Map.K,[]),TInst(Map.V,[])])", "getType Map: " + shape(wire.getType("Map")));
		require(shape(wire.getType("haxe.ds.StringMap")) == "TInst(haxe.ds.StringMap,[TInst(haxe.ds.StringMap.T,[])])",
			"getType StringMap: " + shape(wire.getType("haxe.ds.StringMap")));

		// Module/sub-type paths (`Issue2521` pattern).
		require(shape(wire.getType("Main")) == "TInst(Main,[])", "getType Main");
		require(shape(wire.getType("Main.Main")) == "TInst(Main,[])", "getType Main.Main");
		require(shape(wire.getType("Color")) == "TEnum(Color,[])", "getType Color");
		require(shape(wire.getType("Main.Color")) == "TEnum(Color,[])", "getType Main.Color");
		require(shape(wire.getType("Pt")) == "TType(Pt,[])", "getType Pt");
		require(wire.toString(wire.getType("haxe.macro.Expr")) == "haxe.macro.Expr", "getType haxe.macro.Expr");
		require(wire.toString(wire.getType("haxe.macro.Expr.Expr")) == "haxe.macro.Expr", "getType haxe.macro.Expr.Expr");
		require(wire.toString(wire.getType("haxe.macro.Expr.ExprOf")) == "haxe.macro.ExprOf<T>",
			"getType haxe.macro.Expr.ExprOf: " + wire.toString(wire.getType("haxe.macro.Expr.ExprOf")));

		// Same-call `Context.defineType` visibility (`Issue5207Macro`: `defineType(td); getType("C");`).
		final definedClass:TypeDefinition = {
			pack: [],
			name: "DefinedBox",
			pos: pos,
			meta: [],
			params: [],
			isExtern: false,
			kind: TDClass(null, [], false, false, false),
			fields: [
				{
					name: "count",
					access: [APublic],
					kind: FVar(macro :Int, null),
					pos: pos
				},
				{
					name: "new",
					access: [APublic],
					kind: FFun({args: [], ret: null, expr: macro {}}),
					pos: pos
				}
			]
		};
		MacroContextWire.readUnit(MacroContextHostServices.handle(services, MacroContextWire.requestDefineType(definedClass, null)));
		final definedType = wire.getType("DefinedBox");
		require(shape(definedType) == "TInst(DefinedBox,[])", "getType after same-call defineType: " + shape(definedType));
		switch definedType {
			case TInst(c, _):
				final names = [for (field in c.get().fields.get()) field.name];
				require(names.indexOf("count") >= 0, "DefinedBox field `count` must be inspectable");
			case _:
				throw "DefinedBox must be TInst";
		}
		require(wire.toString(wire.resolveType(macro :Array<DefinedBox>, pos)) == "Array<DefinedBox>", "resolveType sees same-call defineType");
		require(wire.toString(wire.typeof(macro new DefinedBox())) == "DefinedBox", "typeof sees same-call defineType");
		require(wire.unify(definedType, wire.resolveType(macro :{count:Int}, pos)), "unify sees fields of same-call defineType");

		// Multi-type `defineModule` visibility in the same macro call (`gen.Bundle` + `gen.Bundle.Secondary`).
		final bundlePrimary:TypeDefinition = {
			pack: ["gen"],
			name: "Bundle",
			pos: pos,
			meta: [],
			params: [],
			isExtern: false,
			kind: TDClass(null, [], false, false, false),
			fields: []
		};
		final bundleSecondary:TypeDefinition = {
			pack: ["gen"],
			name: "Secondary",
			pos: pos,
			meta: [],
			params: [],
			isExtern: false,
			kind: TDClass(null, [], false, false, false),
			fields: []
		};
		MacroContextWire.readUnit(MacroContextHostServices.handle(services,
			MacroContextWire.requestDefineModule("gen.Bundle", [bundlePrimary, bundleSecondary], null, null)));
		require(shape(wire.getType("gen.Bundle")) == "TInst(gen.Bundle,[])", "getType same-call defineModule primary");
		require(shape(wire.getType("gen.Bundle.Secondary")) == "TInst(gen.Secondary,[])",
			"getType same-call defineModule secondary: " + shape(wire.getType("gen.Bundle.Secondary")));

		// Packaged `defineType` extending `Main.Base` (sub-type in `Main`) + verify `MacroState.drainDefinedModules()` stays intact.
		final definedSub:TypeDefinition = {
			pack: ["gen"],
			name: "DefinedSub",
			pos: pos,
			meta: [],
			params: [],
			isExtern: false,
			kind: TDClass({
				pack: [],
				name: "Main",
				sub: "Base",
				params: []
			}, [], false, false, false),
			fields: []
		};
		MacroContextWire.readUnit(MacroContextHostServices.handle(services, MacroContextWire.requestDefineType(definedSub, null)));
		final definedSubType = wire.getType("gen.DefinedSub");
		require(shape(definedSubType) == "TInst(gen.DefinedSub,[])", "getType packaged defineType: " + shape(definedSubType));
		require(wire.unify(definedSubType, wire.getType("Base")), "defined subclass unifies with Base");
		require(!wire.unify(wire.getType("Base"), definedSubType), "Base does not unify with defined subclass");

		// Draining defined modules still returns them for `Stage3ExprMacroPass`, and the index
		// points to the exact same `ResolvedModule` object (so `Stage3ExprMacroPass` accepts it).
		final drained = MacroState.drainDefinedModules();
		require(drained.length == 3, "drainDefinedModules must keep all three defined modules, got " + drained.length);
		for (module in drained) {
			final modulePath = ResolvedModule.getModulePath(module);
			require(typer.context.getIndex().getRegisteredModule(modulePath) == module, "synced module must share ResolvedModule identity for " + modulePath);
		}

		// Missing / malformed type paths throw plain `String` `"Type not found : ..."` (`Issue6499`).
		require(thrownString(() -> wire.getType("NoSuchType")) == "Type not found : NoSuchType", "getType missing throws String");
		require(thrownString(() -> wire.getType("StdTypes.String")) == "Type not found : StdTypes.String", "getType StdTypes.String must fail");
		require(thrownString(() -> wire.getType("any.string.which.ends.with.dot.")) == "Type not found : any.string.which.ends.with.dot.",
			"Issue6499 trailing-dot getType throws String");
		require(thrownString(() -> wire.getType("")) == "Type not found : ", "getType empty throws String");
	}

	static function checkFollowWithAbstracts(wire:MacroTypeWire, pos:Position):Void {
		final cases:Array<{
			label:String,
			type:Type,
			full:String,
			once:String
		}> = [
			{
				label: "Int",
				type: wire.resolveType(macro :Int, pos),
				full: "TAbstract(Int,[])",
				once: "TAbstract(Int,[])"
			},
			{
				label: "Null<Int>",
				type: wire.resolveType(macro :Null<Int>, pos),
				full: "TAbstract(Int,[])",
				once: "TAbstract(Null,[TAbstract(Int,[])])"
			},
			{
				label: "Null<MyAbs>",
				type: wire.resolveType(macro :Null<MyAbs>, pos),
				full: "TAbstract(Int,[])",
				once: "TAbstract(Null,[TAbstract(MyAbs,[])])"
			},
			{
				label: "AliasInt",
				type: wire.resolveType(macro :AliasInt, pos),
				full: "TAbstract(Int,[])",
				once: "TAbstract(Int,[])"
			},
			{
				label: "AliasAliasInt",
				type: wire.resolveType(macro :AliasAliasInt, pos),
				full: "TAbstract(Int,[])",
				once: "TType(AliasInt,[])"
			},
			{
				label: "MyAbs",
				type: wire.resolveType(macro :MyAbs, pos),
				full: "TAbstract(Int,[])",
				once: "TAbstract(Int,[])"
			},
			{
				label: "WrapAbs",
				type: wire.resolveType(macro :WrapAbs, pos),
				full: "TAbstract(Int,[])",
				once: "TAbstract(Int,[])"
			},
			{
				label: "AliasAbstract",
				type: wire.resolveType(macro :AliasAbstract, pos),
				full: "TAbstract(Int,[])",
				once: "TAbstract(MyAbs,[])"
			},
			{
				label: "WrapNull",
				type: wire.resolveType(macro :WrapNull, pos),
				full: "TAbstract(Int,[])",
				once: "TAbstract(Null,[TAbstract(Int,[])])"
			},
			{
				label: "WrapNullMyAbs",
				type: wire.resolveType(macro :WrapNullMyAbs, pos),
				full: "TAbstract(Int,[])",
				once: "TAbstract(Null,[TAbstract(Int,[])])"
			},
			{
				label: "Map<String,String>",
				type: wire.resolveType(macro :Map<String, String>, pos),
				full: "TInst(haxe.ds.StringMap,[TInst(String,[])])",
				once: "TAbstract(haxe.ds.Map,[TInst(String,[]),TInst(String,[])])"
			},
			{
				label: "haxe.ds.Map<String,Int>",
				type: wire.resolveType(macro :haxe.ds.Map<String, Int>, pos),
				full: "TInst(haxe.ds.StringMap,[TAbstract(Int,[])])",
				once: "TInst(haxe.ds.StringMap,[TAbstract(Int,[])])"
			},
			{
				label: "AliasMap<String>",
				type: wire.resolveType(macro :AliasMap<String>, pos),
				full: "TInst(haxe.ds.StringMap,[TInst(String,[])])",
				once: "TType(Map,[TInst(String,[]),TInst(String,[])])"
			},
			{
				label: "Map<Int,String>",
				type: wire.resolveType(macro :Map<Int, String>, pos),
				full: "TInst(haxe.ds.IntMap,[TInst(String,[])])",
				once: "TAbstract(haxe.ds.Map,[TAbstract(Int,[]),TInst(String,[])])"
			},
			{
				label: "Map<AliasStr,Int>",
				type: wire.resolveType(macro :Map<AliasStr, Int>, pos),
				full: "TInst(haxe.ds.StringMap,[TAbstract(Int,[])])",
				once: "TAbstract(haxe.ds.Map,[TType(AliasStr,[]),TAbstract(Int,[])])"
			},
			{
				label: "getType(Map)",
				type: wire.getType("Map"),
				full: "TInst(haxe.IMap,[TInst(Map.K,[]),TInst(Map.V,[])])",
				once: "TAbstract(haxe.ds.Map,[TInst(Map.K,[]),TInst(Map.V,[])])"
			},
			{
				label: "Any",
				type: wire.resolveType(macro :Any, pos),
				full: "TDynamic(null)",
				once: "TDynamic(null)"
			},
			{
				label: "Dynamic",
				type: wire.resolveType(macro :Dynamic, pos),
				full: "TDynamic(null)",
				once: "TDynamic(null)"
			}
		];
		for (item in cases) {
			final gotFull = shape(wire.followWithAbstracts(item.type, false));
			require(gotFull == item.full, "followWithAbstracts(" + item.label + ", false): got " + gotFull + ", expected " + item.full);
			final gotOnce = shape(wire.followWithAbstracts(item.type, true));
			require(gotOnce == item.once, "followWithAbstracts(" + item.label + ", true): got " + gotOnce + ", expected " + item.once);
		}
	}

	static function checkUnify(wire:MacroTypeWire, pos:Position):Void {
		final open = wire.makeMonomorph();
		final separate = wire.makeMonomorph();
		final binding = switch open {
			case TMono(ref): ref;
			case _: throw "expected a fresh monomorph";
		};
		require(binding.get() == null, "fresh monomorph starts unbound");
		final destination = switch wire.getType("Shade") {
			case TType(ref, _): TType(ref, [open]);
			case _: throw "expected a typedef";
		};
		require(wire.unify(wire.getType("Ink"), destination), "abstract converts through a parameterized alias");
		require(wire.toString(open) == "Bool"
			&& shape(binding.get()) == "TAbstract(Bool,[])", "conversion must retain the alias argument");
		require(!wire.unify(open, wire.getType("String")), "bound monomorph cannot change type");
		require(wire.unify(separate, wire.getType("String")) && wire.toString(separate) == "String", "fresh monomorphs are independent");

		final repeated = wire.makeMonomorph();
		final pair = switch wire.getType("PairBox") {
			case TInst(ref, _): TInst(ref, [repeated, repeated]);
			case _: throw "expected a class";
		};
		require(!wire.unify(wire.resolveType(macro :PairBox<Bool, String>, pos), pair), "one variable cannot have two types");
		require(wire.unify(repeated, wire.getType("Int")), "a failed match must leave the ref unbound");

		final tInt = wire.resolveType(macro :Int, pos);
		final tFloat = wire.resolveType(macro :Float, pos);
		final tStr = wire.resolveType(macro :String, pos);
		final tVoid = wire.resolveType(macro :Void, pos);
		final tDyn = wire.resolveType(macro :Dynamic, pos);
		final tDynInt = wire.resolveType(macro :Dynamic<Int>, pos);
		final tAny = wire.resolveType(macro :Any, pos);
		final tNullInt = wire.resolveType(macro :Null<Int>, pos);
		final tNullFloat = wire.resolveType(macro :Null<Float>, pos);
		final tAliasInt = wire.resolveType(macro :AliasInt, pos);
		final tBase = wire.resolveType(macro :Base, pos);
		final tSub = wire.resolveType(macro :Sub, pos);
		final tIFace = wire.resolveType(macro :IFace, pos);
		final tBaseBoxStr = wire.resolveType(macro :BaseBox<String>, pos);
		final tBaseBoxInt = wire.resolveType(macro :BaseBox<Int>, pos);
		final tSubBox = wire.resolveType(macro :SubBox, pos);
		final tArrInt = wire.resolveType(macro :Array<Int>, pos);
		final tArrNullInt = wire.resolveType(macro :Array<Null<Int>>, pos);
		final tArrFloat = wire.resolveType(macro :Array<Float>, pos);
		final tArrDyn = wire.resolveType(macro :Array<Dynamic>, pos);
		final tArrBase = wire.resolveType(macro :Array<Base>, pos);
		final tArrSub = wire.resolveType(macro :Array<Sub>, pos);
		final tAnonX = wire.resolveType(macro :{x:Int}, pos);
		final tAnonXY = wire.resolveType(macro :{x:Int, y:String}, pos);
		final tAnonXOptY = wire.resolveType(macro :{x:Int, ?y:String}, pos);
		final tAnonXFloat = wire.resolveType(macro :{x:Float}, pos);
		final tAnonFinalInt = wire.resolveType(macro :{final x:Int;}, pos);
		final tAnonFinalFloat = wire.resolveType(macro :{final x:Float;}, pos);
		final tAnonReadOnlyFloat = wire.resolveType(macro :{var x(default, null):Float;}, pos);
		final tAnonEmpty = wire.resolveType(macro :{}, pos);
		final tAnonBStr = wire.typeof(macro {b: ""});
		final tAnonAInt = wire.typeof(macro {a: 1});
		final tAnonAOnly = wire.resolveType(macro :{a:Int}, pos);
		final tFnBaseToSub = wire.resolveType(macro :Base->Sub, pos);
		final tFnSubToBase = wire.resolveType(macro :Sub->Base, pos);
		final tFnIntToInt = wire.resolveType(macro :Int->Int, pos);
		final tFnIntToVoid = wire.resolveType(macro :Int->Void, pos);
		final tFnOpt = wire.resolveType(macro :(?a:Int) -> Int, pos);
		final tConstraintFn = wire.resolveType(macro :Function, pos);
		final tColor = wire.resolveType(macro :Color, pos);
		final tEnumValue = wire.resolveType(macro :EnumValue, pos);
		final tMyAbs = wire.resolveType(macro :MyAbs, pos);
		final tDirectHeader = wire.resolveType(macro :DirectHeaderAbs, pos);
		final tCustom = wire.resolveType(macro :CustomFromTo, pos);
		final tChainA = wire.resolveType(macro :ChainA, pos);
		final tConstrainedAbs = wire.getType("ConstrainedAbs");
		final tParamAbs2 = wire.getType("ParamAbs2");
		final tParamAbs2Int = wire.resolveType(macro :ParamAbs2<Int>, pos);
		final tParamAbs2Str = wire.resolveType(macro :ParamAbs2<String>, pos);
		final tMono = wire.typeof(macro null);

		final genericHost = switch wire.getType("GenericHost") {
			case TInst(c, _): c.get();
			case _: throw "GenericHost must be TInst";
		};
		final tParamT = genericHost.params[0].t;
		final tParamU = genericHost.params[1].t;

		final matrix:Array<{
			label:String,
			a:Type,
			b:Type,
			expected:Bool
		}> = [
			// Identity, primitives, typedefs, Null, Void, Dynamic, Any, TMono
			{
				label: "Int -> Int",
				a: tInt,
				b: tInt,
				expected: true
			},
			{
				label: "Int -> Float",
				a: tInt,
				b: tFloat,
				expected: true
			},
			{
				label: "Float -> Int",
				a: tFloat,
				b: tInt,
				expected: false
			},
			{
				label: "Int -> String",
				a: tInt,
				b: tStr,
				expected: false
			},
			{
				label: "AliasInt -> Int",
				a: tAliasInt,
				b: tInt,
				expected: true
			},
			{
				label: "Int -> AliasInt",
				a: tInt,
				b: tAliasInt,
				expected: true
			},
			{
				label: "AliasInt -> Float",
				a: tAliasInt,
				b: tFloat,
				expected: true
			},
			{
				label: "Void -> Void",
				a: tVoid,
				b: tVoid,
				expected: true
			},
			{
				label: "Int -> Void",
				a: tInt,
				b: tVoid,
				expected: false
			},
			{
				label: "Void -> Int",
				a: tVoid,
				b: tInt,
				expected: false
			},
			{
				label: "Void -> Dynamic",
				a: tVoid,
				b: tDyn,
				expected: false
			},
			{
				label: "Dynamic -> Void",
				a: tDyn,
				b: tVoid,
				expected: false
			},
			{
				label: "Void -> Any",
				a: tVoid,
				b: tAny,
				expected: false
			},
			{
				label: "Any -> Void",
				a: tAny,
				b: tVoid,
				expected: true
			},
			{
				label: "Int -> Dynamic",
				a: tInt,
				b: tDyn,
				expected: true
			},
			{
				label: "Dynamic -> Int",
				a: tDyn,
				b: tInt,
				expected: true
			},
			{
				label: "Int -> Any",
				a: tInt,
				b: tAny,
				expected: true
			},
			{
				label: "Any -> Int",
				a: tAny,
				b: tInt,
				expected: true
			},
			{
				label: "Int -> Null<Int>",
				a: tInt,
				b: tNullInt,
				expected: true
			},
			{
				label: "Null<Int> -> Int",
				a: tNullInt,
				b: tInt,
				expected: true
			},
			{
				label: "Int -> Null<Float>",
				a: tInt,
				b: tNullFloat,
				expected: true
			},
			{
				label: "TMono -> Int",
				a: tMono,
				b: tInt,
				expected: true
			},
			{
				label: "Int -> TMono",
				a: tInt,
				b: tMono,
				expected: true
			},
			{
				label: "TMono -> Void",
				a: tMono,
				b: tVoid,
				expected: true
			},
			{
				label: "Void -> TMono",
				a: tVoid,
				b: tMono,
				expected: true
			},
			{
				label: "{x:Int} -> Dynamic<Int>",
				a: tAnonX,
				b: tDynInt,
				expected: true
			},
			{
				label: "{b:String} -> Dynamic<Int>",
				a: tAnonBStr,
				b: tDynInt,
				expected: false
			},
			// Class inheritance & interfaces & generic ancestors
			{
				label: "Sub -> Base",
				a: tSub,
				b: tBase,
				expected: true
			},
			{
				label: "Base -> Sub",
				a: tBase,
				b: tSub,
				expected: false
			},
			{
				label: "Sub -> IFace",
				a: tSub,
				b: tIFace,
				expected: true
			},
			{
				label: "Base -> IFace",
				a: tBase,
				b: tIFace,
				expected: true
			},
			{
				label: "IFace -> Base",
				a: tIFace,
				b: tBase,
				expected: false
			},
			{
				label: "SubBox -> BaseBox<String>",
				a: tSubBox,
				b: tBaseBoxStr,
				expected: true
			},
			{
				label: "SubBox -> BaseBox<Int>",
				a: tSubBox,
				b: tBaseBoxInt,
				expected: false
			},
			// Generic invariance
			{
				label: "Array<Int> -> Array<Float>",
				a: tArrInt,
				b: tArrFloat,
				expected: false
			},
			{
				label: "Array<Sub> -> Array<Base>",
				a: tArrSub,
				b: tArrBase,
				expected: false
			},
			{
				label: "Array<Int> -> Array<Dynamic>",
				a: tArrInt,
				b: tArrDyn,
				expected: true
			},
			{
				label: "Array<Dynamic> -> Array<Int>",
				a: tArrDyn,
				b: tArrInt,
				expected: false
			},
			{
				label: "Array<Int> -> Array<Null<Int>>",
				a: tArrInt,
				b: tArrNullInt,
				expected: true
			},
			{
				label: "Array<Null<Int>> -> Array<Int>",
				a: tArrNullInt,
				b: tArrInt,
				expected: true
			},
			// Structural subtyping & field access variance
			{
				label: "{x,y} -> {x}",
				a: tAnonXY,
				b: tAnonX,
				expected: true
			},
			{
				label: "{x} -> {x,y}",
				a: tAnonX,
				b: tAnonXY,
				expected: false
			},
			{
				label: "{x:1} -> {x,?y}",
				a: wire.typeof(macro {x: 1}),
				b: tAnonXOptY,
				expected: true
			},
			{
				label: "{x,y} -> {x,?y}",
				a: tAnonXY,
				b: tAnonXOptY,
				expected: true
			},
			{
				label: "{x:Int} -> {x:Float}",
				a: tAnonX,
				b: tAnonXFloat,
				expected: false
			},
			{
				label: "{final x:Int} -> {final x:Float}",
				a: tAnonFinalInt,
				b: tAnonFinalFloat,
				expected: true
			},
			{
				label: "{x:Int} -> {final x:Int}",
				a: tAnonX,
				b: tAnonFinalInt,
				expected: false
			},
			{
				label: "{final x:Int} -> {x:Int}",
				a: tAnonFinalInt,
				b: tAnonX,
				expected: false
			},
			{
				label: "{x:Int} -> {var x(default,null):Float}",
				a: tAnonX,
				b: tAnonReadOnlyFloat,
				expected: true
			},
			{
				label: "Sub -> {x:Int}",
				a: tSub,
				b: tAnonX,
				expected: true
			},
			{
				label: "Sub -> {x:Int, y:String}",
				a: tSub,
				b: tAnonXY,
				expected: true
			},
			{
				label: "Base -> {x:Int, y:String}",
				a: tBase,
				b: tAnonXY,
				expected: false
			},
			{
				label: "Sub -> {}",
				a: tSub,
				b: tAnonEmpty,
				expected: true
			},
			{
				label: "String -> {}",
				a: tStr,
				b: tAnonEmpty,
				expected: true
			},
			{
				label: "Int -> {}",
				a: tInt,
				b: tAnonEmpty,
				expected: false
			},
			// Functions & special built-in constraints
			{
				label: "(Base->Sub) -> (Sub->Base)",
				a: tFnBaseToSub,
				b: tFnSubToBase,
				expected: true
			},
			{
				label: "(Sub->Base) -> (Base->Sub)",
				a: tFnSubToBase,
				b: tFnBaseToSub,
				expected: false
			},
			{
				label: "(Int->Int) -> (Int->Void)",
				a: tFnIntToInt,
				b: tFnIntToVoid,
				expected: true
			},
			{
				label: "(Int->Void) -> (Int->Int)",
				a: tFnIntToVoid,
				b: tFnIntToInt,
				expected: false
			},
			{
				label: "((?a:Int)->Int) -> (Int->Int)",
				a: tFnOpt,
				b: tFnIntToInt,
				expected: true
			},
			{
				label: "(Int->Int) -> ((?a:Int)->Int)",
				a: tFnIntToInt,
				b: tFnOpt,
				expected: false
			},
			{
				label: "(Int->Int) -> Function",
				a: tFnIntToInt,
				b: tConstraintFn,
				expected: true
			},
			{
				label: "Int -> Function",
				a: tInt,
				b: tConstraintFn,
				expected: false
			},
			{
				label: "Color -> EnumValue",
				a: tColor,
				b: tEnumValue,
				expected: true
			},
			{
				label: "Int -> EnumValue",
				a: tInt,
				b: tEnumValue,
				expected: false
			},
			// Rigid type parameters & constraints (`Issue4306` `T -> T`)
			{
				label: "T -> T",
				a: tParamT,
				b: tParamT,
				expected: true
			},
			{
				label: "T -> U",
				a: tParamT,
				b: tParamU,
				expected: false
			},
			{
				label: "Int -> T",
				a: tInt,
				b: tParamT,
				expected: false
			},
			{
				label: "T -> Int",
				a: tParamT,
				b: tInt,
				expected: false
			},
			{
				label: "T -> Dynamic",
				a: tParamT,
				b: tDyn,
				expected: true
			},
			{
				label: "Dynamic -> T",
				a: tDyn,
				b: tParamT,
				expected: true
			},
			{
				label: "T -> Any",
				a: tParamT,
				b: tAny,
				expected: true
			},
			{
				label: "Any -> T",
				a: tAny,
				b: tParamT,
				expected: true
			},
			{
				label: "U:{a:Int} -> {a:Int}",
				a: tParamU,
				b: tAnonAOnly,
				expected: true
			},
			{
				label: "{a:Int} -> U:{a:Int}",
				a: tAnonAOnly,
				b: tParamU,
				expected: false
			},
			// Abstract implicit conversions (headers, @:from/@:to, constrained generic, no chaining)
			{
				label: "Int -> MyAbs",
				a: tInt,
				b: tMyAbs,
				expected: true
			},
			{
				label: "MyAbs -> Int",
				a: tMyAbs,
				b: tInt,
				expected: true
			},
			{
				label: "MyAbs -> Float",
				a: tMyAbs,
				b: tFloat,
				expected: true
			},
			{
				label: "Int -> DirectHeaderAbs",
				a: tInt,
				b: tDirectHeader,
				expected: true
			},
			{
				label: "DirectHeaderAbs -> Float",
				a: tDirectHeader,
				b: tFloat,
				expected: true
			},
			{
				label: "DirectHeaderAbs -> Int",
				a: tDirectHeader,
				b: tInt,
				expected: false
			},
			{
				label: "Int -> CustomFromTo",
				a: tInt,
				b: tCustom,
				expected: true
			},
			{
				label: "CustomFromTo -> Float",
				a: tCustom,
				b: tFloat,
				expected: true
			},
			{
				label: "CustomFromTo -> String",
				a: tCustom,
				b: tStr,
				expected: false
			},
			{
				label: "String -> CustomFromTo",
				a: tStr,
				b: tCustom,
				expected: false
			},
			{
				label: "ChainA -> Int (no 2-hop cast)",
				a: tChainA,
				b: tInt,
				expected: false
			},
			{
				label: "Int -> ChainA (no 2-hop cast)",
				a: tInt,
				b: tChainA,
				expected: false
			},
			{
				label: "Issue5207 {b:String} -> ConstrainedAbs<T:{a:Int}>",
				a: tAnonBStr,
				b: tConstrainedAbs,
				expected: false
			},
			{
				label: "Issue5207 {a:Int} -> ConstrainedAbs<T:{a:Int}>",
				a: tAnonAInt,
				b: tConstrainedAbs,
				expected: true
			},
			{
				label: "Int -> ParamAbs2<T>",
				a: tInt,
				b: tParamAbs2,
				expected: true
			},
			{
				label: "Int -> ParamAbs2<Int>",
				a: tInt,
				b: tParamAbs2Int,
				expected: true
			},
			{
				label: "Int -> ParamAbs2<String>",
				a: tInt,
				b: tParamAbs2Str,
				expected: false
			},
			{
				label: "ParamAbs2<Int> -> Int",
				a: tParamAbs2Int,
				b: tInt,
				expected: true
			},
			{
				label: "ParamAbs2<Int> -> Float",
				a: tParamAbs2Int,
				b: tFloat,
				expected: true
			},
			{
				label: "ParamAbs2<String> -> Float",
				a: tParamAbs2Str,
				b: tFloat,
				expected: false
			},
			// Recursive typedefs & nested structural variance
			{
				label: "Node1 -> Node2",
				a: wire.resolveType(macro :Node1, pos),
				b: wire.resolveType(macro :Node2, pos),
				expected: true
			},
			{
				label: "Node2 -> Node1",
				a: wire.resolveType(macro :Node2, pos),
				b: wire.resolveType(macro :Node1, pos),
				expected: true
			},
			{
				label: "NodeWide -> Node1",
				a: wire.resolveType(macro :NodeWide, pos),
				b: wire.resolveType(macro :Node1, pos),
				expected: true
			},
			{
				label: "Node1 -> NodeWide",
				a: wire.resolveType(macro :Node1, pos),
				b: wire.resolveType(macro :NodeWide, pos),
				expected: false
			},
			{
				label: "Array<{x,y}> -> Array<{x}>",
				a: wire.resolveType(macro :Array<{x:Int, y:String}>, pos),
				b: wire.resolveType(macro :Array<{x:Int}>, pos),
				expected: true
			},
			{
				label: "Array<{x}> -> Array<{x,y}>",
				a: wire.resolveType(macro :Array<{x:Int}>, pos),
				b: wire.resolveType(macro :Array<{x:Int, y:String}>, pos),
				expected: false
			},
			{
				label: "{a:{x,y}} -> {a:{x}}",
				a: wire.resolveType(macro :{a:{x:Int, y:String}}, pos),
				b: wire.resolveType(macro :{a:{x:Int}}, pos),
				expected: true
			},
			{
				label: "{a:{x}} -> {a:{x,y}}",
				a: wire.resolveType(macro :{a:{x:Int}}, pos),
				b: wire.resolveType(macro :{a:{x:Int, y:String}}, pos),
				expected: false
			},
			// Optional anonymous fields (verified against Haxe 4.3.7 `--interp` and static `--hl`)
			{
				label: "{x:Int, ?y:String} -> {x:Int, y:String}",
				a: tAnonXOptY,
				b: tAnonXY,
				expected: true
			},
			{
				label: "{?y:String} -> {y:Null<String>}",
				a: wire.resolveType(macro :{?y:String}, pos),
				b: wire.resolveType(macro :{y:Null<String>}, pos),
				expected: true
			},
			{
				label: "Array<{?y:String}> -> Array<{y:String}>",
				a: wire.resolveType(macro :Array<{?y:String}>, pos),
				b: wire.resolveType(macro :Array<{y:String}>, pos),
				expected: true
			},
			{
				label: "{x:Int, y:Null<String>} -> {x:Int, ?y:String}",
				a: wire.resolveType(macro :{x:Int, y:Null<String>}, pos),
				b: tAnonXOptY,
				expected: true
			},
			{
				label: "{x:Int, y:String} -> {x:Int, ?y:String}",
				a: tAnonXY,
				b: tAnonXOptY,
				expected: true
			},
			{
				label: "typeof({x:1}) -> {x:Int, y:Null<String>}",
				a: wire.typeof(macro {
					x: 1
				}),
				b: wire.resolveType(macro :{x:Int, y:Null<String>}, pos),
				expected: false
			}
		];
		for (entry in matrix) {
			final got = wire.unify(entry.a, entry.b);
			require(got == entry.expected, "unify(" + entry.label + "): got " + got + ", expected " + entry.expected);
		}
	}

	/**
		Verify cold-index `StdTypes` preloading before any earlier call loads `StdTypes`:
		- `resolveType(macro :Int<String>, pos)` reports `"Too many type parameters for Int"`
		  instead of `"Type not found : Int"`.
		- Importing a parameterized `TDynamic(Int)` in `type.unify` lazily loads `StdTypes.Dynamic`.
	**/
	static function checkColdStdTypesPreload(pos:Position):Void {
		final coldTyper = buildTyper("Main.hx", "class Main { public static function main():Void {} }");
		final coldServices = MacroContextHostServices.forCall("Main.hx", null, coldTyper);
		final coldWire = new MacroTypeWire(request -> MacroContextHostServices.handle(coldServices, request));
		checkResolveError(coldWire, macro :Int<String>, pos, "Too many type parameters for Int");

		final coldDynTyper = buildTyper("Main.hx", "class Main { public static function main():Void {} }");
		final coldDynServices = MacroContextHostServices.forCall("Main.hx", null, coldDynTyper);
		final coldDynWire = new MacroTypeWire(request -> MacroContextHostServices.handle(coldDynServices, request));
		final intType = coldDynWire.resolveType(macro :Int, pos);
		final anonType = coldDynWire.resolveType(macro :{x:Int}, pos);
		require(coldDynWire.unify(anonType, TDynamic(intType)), "cold TDynamic(Int) import must preload StdTypes.Dynamic");
	}

	static function checkNoTypingContext(file:String, pos:Position):Void {
		final before = MacroState.getContextUnsupported();
		final services = MacroContextHostServices.forCall(file, null);
		final requests = [
			{
				final w = MacroContextWire.request(MacroContextWire.RESOLVE_TYPE);
				w.complexType(macro :Int);
				w.position(pos);
				w.toString();
			},
			{
				final w = MacroContextWire.request(MacroContextWire.GET_TYPE);
				w.string("Int");
				w.toString();
			},
			MacroContextWire.request(MacroContextWire.FOLLOW_WITH_ABSTRACTS).toString(),
			MacroContextWire.request(MacroContextWire.UNIFY).toString()
		];
		for (request in requests) {
			final failure = MacroContextWire.failureOf(MacroContextHostServices.handle(services, request));
			require(failure.failed && failure.kind == MacroContextWire.UNSUPPORTED, "without typer must answer unsupported");
		}
		require(MacroState.getContextUnsupported() - before == requests.length, "each unsupported answer must be counted");
	}

	static function shape(t:Type):String {
		return switch t {
			case TInst(c, params): "TInst(" + c.toString() + ",[" + [for (p in params) shape(p)].join(",") + "])";
			case TAbstract(a, params): "TAbstract(" + a.toString() + ",[" + [for (p in params) shape(p)].join(",") + "])";
			case TEnum(en, params): "TEnum(" + en.toString() + ",[" + [for (p in params) shape(p)].join(",") + "])";
			case TType(td, params): "TType(" + td.toString() + ",[" + [for (p in params) shape(p)].join(",") + "])";
			case TDynamic(inner): "TDynamic(" + (inner == null ? "null" : shape(inner)) + ")";
			case TAnonymous(_): "TAnonymous";
			case TFun(_, _): "TFun";
			case TMono(_): "TMono";
			case TLazy(_): "TLazy";
		};
	}

	static function thrownString(run:() -> Void):String {
		try {
			run();
		} catch (error:String) {
			return error;
		}
		return "";
	}

	static function require(condition:Bool, message:String):Void {
		if (!condition)
			throw message;
	}
}
