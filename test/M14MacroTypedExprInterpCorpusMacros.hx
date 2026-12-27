import haxe.macro.Context;
import haxe.macro.Compiler;
import haxe.macro.Expr;
import haxe.macro.Printer;
import M14MacroTypedExprInterpCorpusModel as Model;

/** Entry points shared by compiler macro expansion and the standalone sessions. */
class M14MacroTypedExprInterpCorpusMacros {
	public static macro function expectedEval():Expr
		return macro $v{Model.evalCases()};

	public static macro function apply():Array<Field>
		return build();

	public static macro function generate(input:Expr):Expr
		return expand(input);

	#if (macro || eval)
	#if macro
	public static function init() {
		M14MacroTypedExprInterpApisTest.configure();
		configure(Compiler);
		M14MacroTypedExprInterpCorpusTest.observeCompiler();
	}
	#end

	/** Compiler's static API is only available inside a macro. The eval
		typer can retain the same body through this structural parameter. */
	public static function configure(compiler:{
		function addGlobalMetadata(pathFilter:String, meta:String, ?recursive:Bool, ?toTypes:Bool, ?toFields:Bool):Void;
	}) {
		compiler.addGlobalMetadata("CorpusGenerated", "@:keep", false, true, false);
	}

	public static function build():Array<Field> {
		final fields = Context.getBuildFields();
		final pos = Context.makePosition({file: "RowInput.hx", min: 3, max: 8});
		final info = Context.getPosInfos(pos);
		final name = switch Context.getType("String") {
			case TInst(c, _): c.get().name;
			default: "missing";
		}
		final other = switch Context.resolveType(macro :String, pos) {
			case TInst(c, _): c.get().name;
			default: "missing";
		}
		final result = name + "/" + other + "/" + info.file + "/" + info.min + "/" + info.max;
		final generated = macro class CorpusGenerated {
			public static var summary:String = $v{result};
		};
		Context.defineModule("CorpusGenerated", [generated], [{path: [{name: "StringTools", pos: pos}], mode: INormal}], [{pack: [], name: "StringTools"}]);
		Context.registerModuleDependency(Context.getLocalModule(), "test/M14MacroTypedExprInterpCorpusModel.hx");
		final extra = macro class Extra {
			public static function summary():String
				return $v{result};
		};
		fields.push(extra.fields[0]);
		return fields;
	}

	public static function expand(input:Expr):Expr {
		final text = new Printer().printExpr(input) + "|" + Model.collections() + "|" + Model.printer();
		return macro $v{text};
	}
	#end
}
