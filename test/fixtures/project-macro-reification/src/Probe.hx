import haxe.macro.Expr;

/**
	Print the structure of the expression `Macros.build` returns and of the `Shadowing` quotations,
	without positions.

	Upstream runs it in the macro context (`haxe -cp src --macro Probe.main() --no-output`);
	hxhx compiles it natively through its Stage3 emitter. Both must print `probe-expected.stdout`.
**/
class Probe {
	public static function main():Void {
		// Positions are not printed: upstream's eval keeps them opaque, so only the shape is comparable.
		Sys.println(shape(Macros.build(macro ["alpha", "beta"])));
		for (quoted in Shadowing.cases())
			Sys.println(shape(quoted));
		Sys.println(classQuoteSummary());
		final parts = ["pkg", "Mod", "member"];
		Sys.println(shape(macro $p{parts}(1)));
	}

	static function classQuoteSummary():String {
		final label = "native-value";
		final fnName = "run";
		final argType = macro :Int;
		final retType = macro :String;
		final bodyStmts = [macro return "ok"];
		final td:TypeDefinition = macro class Generated<@:tag T:String = Int> extends pack.Base<Int> implements I1 {
			public static var result = $v{label};

			final tag:String;
			private var prop(get, never):Int = 7;

			public function $fnName(v : $argType):$retType {
				$b{bodyStmts};
			}

			function decl():Void;
		};
		final iface:TypeDefinition = macro interface Proto
		extends BaseI
		extends ExtraI
		{
			function ping():Void;
		};
		return formatTypeDef(td) + " || " + formatTypeDef(iface);
	}

	static function formatTypeDef(td:TypeDefinition):String {
		final kindText = switch td.kind {
			case TDClass(superClass, interfaces, isInterface, isFinal, isAbstract):
				final sup = superClass == null ? "-" : (superClass.pack.length > 0 ? superClass.pack.join(".") + "." : "") + superClass.name;
				final ifaces = interfaces == null ? "" : [for (i in interfaces) i.name].join(",");
					(isInterface ? "interface" : "class") + "(" + sup + "|" + ifaces + "|" + isFinal + "|" + isAbstract + ")";
			case _: "<other-kind>";
		};
		final paramsText = td.params == null ? "" : [
			for (p in td.params)
				p.name + (p.defaultType == null ? "" : "=" + typeName(p.defaultType))
		].join(",");
		final fieldTexts = [for (f in td.fields) formatField(f)];
		return td.name + "<" + paramsText + ">:" + kindText + "[" + fieldTexts.join("; ") + "]";
	}

	static function formatField(f:Field):String {
		final accessText = f.access == null ? "" : [for (a in f.access) Std.string(a)].join(",");
		final kindText = switch f.kind {
			case FVar(t, e): "FVar(" + typeName(t) + "," + (e == null ? "-" : shape(e)) + ")";
			case FProp(g, s, t, e): "FProp(" + g + "," + s + "," + typeName(t) + "," + (e == null ? "-" : shape(e)) + ")";
			case FFun(fn):
				final argText = [for (a in fn.args) a.name + ":" + typeName(a.type)].join(",");
				"FFun((" + argText + "):" + typeName(fn.ret) + "=" + (fn.expr == null ? "-" : shape(fn.expr)) + ")";
		};
		return f.name + "{" + accessText + "}:" + kindText;
	}

	static function typeName(t:Null<ComplexType>):String {
		if (t == null)
			return "-";
		return switch t {
			case TPath(p): (p.pack.length > 0 ? p.pack.join(".") + "." : "") + p.name;
			case _: "<ct>";
		};
	}

	static function shape(e:Expr):String {
		return switch e.expr {
			case EConst(CInt(v, _)): v;
			case EConst(CFloat(v, _)): v;
			case EConst(CString(v, _)): '"' + v + '"';
			case EConst(CIdent(v)): v;
			case EConst(CRegexp(_, _)): "~";
			case EBlock(entries): "{" + [for (entry in entries) shape(entry)].join("; ") + "}";
			case EArrayDecl(values): "[" + [for (value in values) shape(value)].join(", ") + "]";
			case ECall(callee, arguments): shape(callee) + "(" + [for (argument in arguments) shape(argument)].join(", ") + ")";
			case EField(owner, name, _): shape(owner) + "." + name;
			case EBinop(OpAdd, left, right): "(" + shape(left) + " + " + shape(right) + ")";
			case EBinop(_, left, right): "(" + shape(left) + " ? " + shape(right) + ")";
			case EIf(condition, whenTrue, whenFalse): "if " + shape(condition) + " " + shape(whenTrue) + (whenFalse == null ? "" : " else " + shape(whenFalse));
			case EVars(declarations): "var " + [
					for (declaration in declarations)
						declaration.name + " = " + (declaration.expr == null ? "?" : shape(declaration.expr))
				].join(", ");
			case EMeta(entry, inner): "@" + entry.name + " " + shape(inner);
			case EParenthesis(inner): "(" + shape(inner) + ")";
			case _: "<other>";
		};
	}
}
