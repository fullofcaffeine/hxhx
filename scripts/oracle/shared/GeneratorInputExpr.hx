import haxe.macro.Type;
import haxe.macro.TypedExprTools;

/**
	Keep tree structure and local references, dropping positions and compiler-specific ID numbers.
	Raw declaration IDs remain available for the independent check across method exports.
**/
class GeneratorInputExpr {
	public final declarations:Array<Int> = [];

	final ids:Array<Int> = [];

	public function new() {}

	function variable(v:TVar, declare:Bool):String {
		if (declare)
			declarations.push(v.id);
		if (ids.indexOf(v.id) < 0)
			ids.push(v.id);
		return v.name + "#" + ids.indexOf(v.id) + (v.capture ? " captured" : "");
	}

	public function shape(e:Null<TypedExpr>):Null<String> {
		if (e == null)
			return null;
		final tag = e.expr.getName();
		final label = switch e.expr {
			case TConst(value): Std.string(value);
			case TIdent(name): name;
			case TLocal(v): variable(v, false);
			case TVar(v, _): variable(v, true);
			case TFunction(fn): [for (arg in fn.args) variable(arg.v, true)].join(",");
			case TEnumParameter(_, field, index): field.name + "#" + index;
			case TBinop(op, _, _): Std.string(op);
			case TUnop(op, post, _): Std.string(op) + (post ? " post" : " pre");
			case TNew(ref, _, _): ref.get().name;
			case TField(_, access):
				access.getName() + "." + switch access {
					case FInstance(_, _, f) | FStatic(_, f) | FAnon(f) | FClosure(_, f): f.get().name;
					case FEnum(_, f): f.name;
					case FDynamic(name): name;
				}
			case _: "";
		}
		final children = [];
		TypedExprTools.iter(e, child -> children.push(shape(child)));
		return tag + (label == "" ? "" : "[" + label + "]") + (children.length == 0 ? "" : "(" + children.join(",") + ")");
	}
}
