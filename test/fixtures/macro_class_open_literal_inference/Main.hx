import haxe.macro.Expr;

/**
	Exercises three macro-authoring patterns that all rely on preserving concrete or solver-owned
	types for object literals and quoted classes (upstream `Issue3183Macro` shape):

	1. `macro class` quotations have type `haxe.macro.Expr.TypeDefinition`, so reading `.fields[0]`
	   and pushing it into an unannotated `[]` yields `Array<Field>` instead of an incomplete
	   record whose `meta` stays `Array<Unknown>`.
	2. Pushing an object literal containing empty arrays (`{name: ..., constraints: [], params: []}`)
	   into an unannotated `[]` preserves the empty arrays' inference variables so a later
	   `Array<TypeParamDecl>` context solves them.
	3. Returning an object literal with `null` and `[]` fields from a function expression, arrow
	   function, or method preserves those field variables across `Array.map(...)` and `FFun(...)`.
**/
class Main {
	static function buildTypeDef(pack:Array<String>, pos:Position):TypeDefinition {
		var typeParams = [];
		var tupleFields = [];
		for (i in 0...2) {
			var fieldName = 'v$i';
			var typeParamName = 'T$i';
			var typeParam = TPath({
				pack: [],
				name: typeParamName,
				sub: null,
				params: []
			});
			typeParams.push({
				name: typeParamName,
				constraints: [],
				params: []
			});
			var field = (macro class X {
				public var $fieldName:$typeParam;
			}).fields[0];
			tupleFields.push(field);
		}
		var names = tupleFields.map(function(field) return field.name);
		var directArgs:Array<FunctionArg> = tupleFields.map(function(field) {
			return {
				name: field.name,
				type: null,
				opt: false,
				value: null,
				meta: []
			};
		});
		var arrowArgs:Array<FunctionArg> = tupleFields.map(field -> ({
			name: field.name,
			type: null,
			opt: false,
			value: null,
			meta: []
		}));
		var constructor:Field = {
			name: "new",
			pos: pos,
			access: [APublic, AInline],
			kind: FFun({
				ret: null,
				expr: null,
				params: [],
				args: tupleFields.map(function(field) {
					return {
						name: field.name,
						type: null,
						opt: false,
						value: null,
						meta: []
					};
				})
			})
		};
		if (names.length != 2 || directArgs.length != 2 || arrowArgs.length != 2)
			throw "unexpected arity";
		return {
			pack: pack,
			name: "Tuple_2",
			pos: pos,
			kind: TDClass(),
			params: typeParams,
			fields: tupleFields.concat([constructor])
		};
	}

	static function maybeName(flag:Bool):Null<String> {
		if (!flag)
			return null;
		return "ok";
	}

	static function main():Void {
		final pos:Position = cast {file: "Main.hx", min: 0, max: 0};
		final td = buildTypeDef(["demo"], pos);
		final paramNames = [for (p in td.params) p.name].join(",");
		final fieldNames = [for (f in td.fields) f.name].join(",");
		final ctorArgNames = switch td.fields[2].kind {
			case FFun(fn): [for (a in fn.args) a.name].join(",");
			case _: "bad";
		};
		Sys.println(td.name + ":" + paramNames + ":" + fieldNames + ":" + ctorArgNames + ":" + maybeName(false) + ":" + maybeName(true));
	}
}
