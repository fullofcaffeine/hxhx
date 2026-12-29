package hxhxmacrointerp;

import haxe.macro.Expr;
import haxe.macro.Printer;

/** Metadata parameters are syntax inside a typed print. Their string
	literals use double quotes and switch arms have implicit blocks. */
class MacroInterpMetadataPrinter extends Printer {
	public static function quoted(s:String):String {
		final out = new StringBuf();
		out.add('"');
		for (i in 0...s.length) {
			final c = s.charAt(i);
			out.add(switch c {
				case '"', "\\": "\\" + c;
				case "\n": "\\n";
				case "\r": "\\r";
				case "\t": "\\t";
				default: s.charCodeAt(i) < 32 ? "\\x" + StringTools.hex(s.charCodeAt(i), 2) : c;
			});
		}
		out.add('"');
		return out.toString();
	}

	override public function printBinop(op:Binop):String
		return op == OpIn ? " in " : super.printBinop(op);

	/** Preserve syntax line breaks while indenting the enclosing typed tree.
		String controls are escaped before layout. */
	override public function printMetadata(m:MetadataEntry):String
		return StringTools.replace(super.printMetadata(m), "\n", "\x00");

	/** Both type hints and constructor calls use compact type arguments. */
	override public function printTypePath(path:TypePath):String {
		final base = path.pack.concat([path.name]);
		if (path.sub != null)
			base.push(path.sub);
		final params = path.params;
		return base.join(".") + (params == null || params.length == 0 ? "" : "<" + [for (p in params) printTypeParam(p)].join(",") + ">");
	}

	override public function printFunctionArg(arg:FunctionArg):String
		return arg.opt ? "?" : super.printFunctionArg(arg);

	function anonymousField(field:Field):String {
		if (field.meta == null || !Lambda.exists(field.meta, m -> m.name == ":optional"))
			return printField(field);
		return printField({
			name: "?" + field.name,
			kind: field.kind,
			pos: field.pos,
			access: field.access,
			meta: [for (m in field.meta) if (m.name != ":optional") m]
		});
	}

	/** Only a zero-input function includes its result in syntax metadata. */
	override public function printComplexType(t:ComplexType):String {
		return switch t {
			case TFunction([], ret): "Void -> " + printComplexType(ret);
			case TFunction(args, _): [for (arg in args) printComplexType(arg)].join(" -> ");
			case TAnonymous(fields): "{ " + [for (f in fields) anonymousField(f)].join("; ") + "}";
			default: super.printComplexType(t);
		}
	}

	override public function printExpr(e:Expr):String {
		return switch e.expr {
			case EConst(CString(s, _)): quoted(s);
			case EConst(CRegexp(pattern, _)): "~/" + StringTools.replace(pattern, "\n", "\x00") + "/";
			case EVars(vars): "var " + [for (v in vars) printVar(v)].join(", ");
			case EMeta(m = {name: ":implicitReturn"}, body): printMetadata(m) + " " + printExpr(body);
			case EFunction(FArrow, f):
				// Keep the implicit return metadata in the body.
				"function" + printFunction({
					args: f.args,
					params: f.params,
					ret: f.ret,
					expr: null
				}) + " ->  " + printExpr(f.expr);
			case ECast(value, t) if (t != null):
				e.expr.getName().substr(1).toLowerCase()
				+ " ("
				+ printExpr(value)
				+ ", "
				+ printComplexType(t)
				+ ")";
			case ESwitch(subject, cases, other):
				final out = new StringBuf();
				out.add("switch " + printExpr(subject) + " {");
				function arm(header:String, body:Null<Expr>) {
					out.add("\n" + tabs + "\t" + header + ":");
					if (body != null && body.expr != null) {
						final statements:Array<Expr> = switch body.expr {
							case EBlock(items): items;
							default: [body];
						}
						final base = tabs;
						tabs += "\t\t";
						for (item in statements)
							out.add("\n" + tabs + printExpr(item) + ";");
						tabs = base;
						if (statements.length > 0)
							out.add(tabs + "\t");
					}
				}
				for (c in cases) {
					final guard = c.guard == null ? "" : " if (" + printExpr(c.guard) + ")";
					arm("case " + [for (v in c.values) printExpr(v)].join(", ") + guard, c.expr);
				}
				if (other != null)
					arm("default", other);
				if (cases.length == 0 && other == null)
					out.add("\n" + tabs + "\t");
				out.add("\n" + tabs + "}");
				out.toString();
			default: super.printExpr(e);
		}
	}
}
