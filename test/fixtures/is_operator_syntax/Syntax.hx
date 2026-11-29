import haxe.macro.Expr;

/** Prints a macro argument and the structure of each `is` type in it. */
class Syntax {
	public static macro function show(e:Expr):Expr {
		return macro $v{describe(e)};
	}

	public static function describe(e:Expr):String {
		final types = [];
		function visit(value:Expr):Void {
			switch value.expr {
				case EIs(_, type):
					types.push(typeStructure(type));
				case _:
			}
			haxe.macro.ExprTools.iter(value, visit);
		}
		visit(e);
		return new haxe.macro.Printer().printExpr(e) + " | " + astShape(e) + " | " + types.join(" ; ");
	}

	/** Explicit AST grouping so precedence and postfix boundaries cannot be masked by Printer output. */
	static function astShape(e:Expr):String {
		return switch e.expr {
			case EParenthesis(inner): "Paren(" + astShape(inner) + ")";
			case EIs(lhs, type): "EIs(" + astShape(lhs) + "," + typeStructure(type) + ")";
			case EUnop(op, post, inner): "EUnop(" + Std.string(op) + "," + post + "," + astShape(inner) + ")";
			case EBinop(op, a, b): "EBinop(" + Std.string(op) + "," + astShape(a) + "," + astShape(b) + ")";
			case EField(a, f, _): "EField(" + astShape(a) + "," + f + ")";
			case ECall(a, args): "ECall(" + astShape(a) + ",[" + args.map(astShape).join(",") + "])";
			case EArray(a, i): "EArray(" + astShape(a) + "," + astShape(i) + ")";
			case EIf(c, t, f): "EIf(" + astShape(c) + "," + astShape(t) + "," + (f == null ? "null" : astShape(f)) + ")";
			case ETernary(c, t, f): "ETernary(" + astShape(c) + "," + astShape(t) + "," + astShape(f) + ")";
			case EConst(CIdent(s)): s;
			case EConst(CInt(s, _)): s;
			case _: Std.string(e.expr);
		};
	}

	static function typeStructure(type:ComplexType):String {
		return switch type {
			case TPath(path):
				final parameters = path.params == null ? [] : [
					for (parameter in path.params)
						switch parameter {
							case TPType(inner):
								typeStructure(inner);
							case TPExpr(_):
								"expr";
						}
				];
				"TPath("
				+ path.pack.join(".")
				+ "|"
				+ path.name
				+ "|"
				+ (path.sub == null ? "" : path.sub)
				+ "|["
				+ parameters.join(",")
				+ "])";
			case _:
				"other";
		}
	}
}
