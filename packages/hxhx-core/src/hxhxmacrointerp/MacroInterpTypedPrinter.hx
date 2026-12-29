package hxhxmacrointerp;

import haxe.ds.ObjectMap;
import haxe.ds.StringMap;
import haxe.macro.Type.Ref;
import hxhxmacrointerp.MacroInterpTypedTools;
import hxhxmacrointerp.MacroInterpOps;
import hxhxmacrointerp.MacroInterpValue as Value;
import hxhxmacrointerp.MacroInterpUnsupportedError as Unsupported;

/** Print the current VM tree, including edits made by a mapper. The linked
	compiler printer is macro-only. Its default is an indented typed dump,
	while the optional pretty mode uses source-like expressions. */
class MacroInterpTypedPrinter {
	final vm:MacroTypedExprInterp;
	final pretty:Bool;
	final syntax = new MacroInterpMetadataPrinter();
	final reader:MacroInterpExprReader;
	var typeDepth = 0;
	var depth = 0;
	final locals = new haxe.ds.IntMap<String>();
	final active = new ObjectMap<StringMap<Value>, Bool>();
	final monos = new ObjectMap<Ref<Value>, Int>();
	var nextMono = 0;

	public function new(vm:MacroTypedExprInterp, pretty:Bool) {
		this.vm = vm;
		this.pretty = pretty;
		reader = new MacroInterpExprReader(vm);
	}

	function text(v:Value):String {
		return switch v {
			case VString(s): s;
			case VRef(r): r.toString();
			default: throw new Unsupported("Expected typed name");
		}
	}

	function name(v:Value)
		return text(member(v, "name"));

	function deref(v:Value):Value {
		return switch v {
			case VRef(r): r.get();
			default: throw new Unsupported("Expected declaration reference");
		}
	}

	function applied(r:Value, params:Array<Value>):String
		return text(r) + (params.length == 0 ? "" : "<" + [for (p in params) type(p)].join(", ") + ">");

	/** The statics typedef points at the implementation class. Its public
		printed type uses the abstract's qualified name. Following the typedef
		explicitly still exposes the raw anonymous statics record. */
	function aliasName(ref:Value):String {
		final label = text(ref);
		// Leave ordinary typedef references lazy.
		if (!StringTools.startsWith(label, "Class<"))
			return label;
		final status = switch member(deref(ref), "type") {
			case VEnum(_, "TAnonymous", _, [anon], _): member(deref(anon), "status");
			default: return label;
		}
		final kind = switch status {
			case VEnum(_, "AClassStatics", _, [cls], _): member(deref(cls), "kind");
			default: return label;
		}
		return switch kind {
			case VEnum(_, "KAbstractImpl", _, [owner], _): "Abstract<" + text(owner) + ">";
			default: label;
		}
	}

	function functionPart(t:Value, argument = false):String {
		final s = printType(t, true);
		return argument && s == "Void" ? "(Void)" : s;
	}

	function type(t:Value):String
		return printType(t, false);

	/** Carry the nesting context through deferred types so a lazy function
		is forced just once and gets the same parentheses as a direct one. */
	function printType(t:Value, nested:Bool):String {
		vm.spend(1);
		if (++typeDepth > 80)
			throw new Unsupported("Cyclic or deeply nested printed type");
		MacroInterpTypeCodec.requireType(t);
		final result = switch t {
			case VEnum(_, "TType", _, [r, VArray([], _)], _): aliasName(r);
			case VEnum(_, _, _, [r = VRef(_), VArray(params, _)], _): applied(r, params);
			case VEnum(_, "TFun", _, [VArray(args, _), ret], _):
				final parts = [
					for (arg in args) {
						final label = name(arg);
						(boolean(member(arg, "opt")) ? "?" : "") + (label == "" ? "" : label + " : ") + functionPart(member(arg, "t"), true);
					}
				];
				final input = args.length == 1 && name(args[0]) == "" ? parts[0] : "(" + parts.join(", ") + ")";
				final signature = input + " -> " + functionPart(ret);
				nested ? "(" + signature + ")" : signature;
			case VEnum(_, "TMono", _, [VRef(r)], _):
				final resolved = r.get();
				if (resolved.match(VNull)) {
					if (!monos.exists(r))
						monos.set(r, nextMono++);
					"Unknown<" + monos.get(r) + ">";
				} else printType(resolved, nested);
			case VEnum(_, "TAnonymous", _, [ref], _):
				final a = deref(ref);
				switch member(a, "status") {
					case VEnum(_, "AClassStatics", _, [r], _): "{ Statics " + text(r) + " }";
					case VEnum(_, "AEnumStatics", _, [r], _): "{ EnumStatics " + text(r) + " }";
					case VEnum(_, "AAbstractStatics", _, [r], _): "{ AbstractStatics " + text(r) + " }";
					default:
						final fs = items(member(a, "fields")).copy();
						fs.reverse();
						final parts = [
							for (f in fs) {
								final optional = switch member(f, "meta") {
									case VMeta(m): m.has(":optional");
									default: false;
								}
									(optional ? "?" : "") + name(f) + " : " + type(member(f, "type"));
							}
						];
						parts.length == 0 ? "{ }" : "{ " + parts.join(", ") + " }";
				}
			case VEnum(_, "TLazy", _, [fn], _): printType(vm.call(fn, []), nested);
			case VEnum(_, tag, _, [inner], _): tag.substr(1) + (inner.match(VNull) ? "" : "<" + type(inner) + ">");
			default: throw new Unsupported("Invalid printed type");
		}
		typeDepth--;
		return result;
	}

	function local(v:Value) {
		final id = integer(member(v, "id"));
		if (!locals.exists(id))
			locals.set(id, name(v) + "(" + id + "):" + type(member(v, "t")));
		return locals.get(id);
	}

	function module(v:Value):String {
		return switch v {
			case VEnum("haxe.macro.ModuleType", _, _, [ref], _): text(ref);
			default: throw new Unsupported("Invalid module type");
		}
	}

	function constant(v:Value):String {
		return switch v {
			case VEnum("haxe.macro.TConstant", "TString", _, [VString(s)], _): MacroInterpMetadataPrinter.quoted(s);
			case VEnum("haxe.macro.TConstant", "TInt" | "TBool" | "TFloat", _, [n], _): render(n);
			case VEnum("haxe.macro.TConstant", tag, _, [], _): tag.substr(1).toLowerCase();
			default: throw new Unsupported("Invalid typed constant");
		}
	}

	static function indent(s:String)
		return "\n\t" + StringTools.replace(s, "\n", "\n\t");

	static function dump(label:String, t:String, lines:Array<String>):String {
		final head = "[" + label + ":" + t + "]";
		if (lines.length == 0)
			return head;
		if (lines.length == 1 && lines[0].indexOf("\n") < 0)
			return head + " " + lines[0];
		return head + indent(lines.join("\n"));
	}

	function field(access:Value, actual:Value):String {
		return switch access {
			case VEnum("haxe.macro.FieldAccess", kind, _, args, _):
				final parts = [];
				var declared:Null<Value> = null;
				function memberName(ref:Value):String {
					final f = deref(ref);
					declared = member(f, "type");
					return name(f);
				}
				final key = switch args {
					case [r, f] if (kind == "FEnum"):
						parts.push(text(r));
						name(f);
					case [r] if (kind == "FAnon"):
						memberName(r);
					case [r, VArray(params, _), f] if (kind == "FInstance"):
						if (!pretty)
							parts.push(applied(r, params));
						memberName(f);
					case [r, f] if (kind == "FStatic"):
						parts.push(text(r));
						memberName(f);
					case [owner, f] if (kind == "FClosure"):
						if (!pretty)
							parts.push(owner.match(VNull) ? "None" : applied(member(owner, "c"), items(member(owner, "params"))));
						memberName(f);
					case [VString(s)]: s;
					default: throw new Unsupported("Invalid field access");
				}
				if (pretty) key else {
					parts.push(declared == null ? key : key + ":" + type(declared));
					dump(kind, type(actual), parts);
				}
			default: throw new Unsupported("Invalid field access");
		}
	}

	/** A repeated child is legal outside the active path. Keep the expression
		limit independent of type recursion and preserve metadata line breaks. */
	public function print(e:Value):String {
		vm.spend(1);
		if (depth == 0) {
			monos.clear();
			locals.clear();
			nextMono = 0;
		}
		final record = fields(e);
		if (active.exists(record) || ++depth > 256)
			throw new Unsupported("Cyclic or deeply nested typed expression");
		active.set(record, true);
		final d = definition(e);
		final actual = member(e, "t");
		final label = d.name.substr(1);
		// Dump numbering follows the order in which the compiler renders
		// children. Lists run forward, paired operands and branches right to left.
		function node(parts:Array<String>)
			return dump(label, type(actual), parts);
		function branch(tag:String, v:Value) {
			final rendered = print(v);
			return pretty ? rendered : "[" + tag + ":" + type(member(v, "t")) + "] " + rendered;
		}
		final result = switch d.args {
			case [c] if (d.name == "TConst"):
				final s = constant(c);
				pretty ? s : node([s]);
			case [v] if (d.name == "TIdent"): pretty ? text(v) : node([text(v)]);
			case [v] if (d.name == "TLocal"):
				if (pretty) name(v) else {
					final t = type(actual);
					dump("Local " + local(v), t, []);
				}
			case [m] if (d.name == "TTypeExpr"): pretty ? module(m) : dump("TypeExpr " + module(m), type(actual), []);
			case [a, i] if (d.name == "TArray"):
				final index = print(i);
				pretty ? print(a) + "[" + index + "]" : node([print(a), index]);
			case [op, a, b] if (d.name == "TBinop"):
				final symbol = syntax.printBinop(reader.binop(op));
				final right = print(b);
				pretty ? print(a) + " " + symbol + " " + right : node([print(a), symbol, right]);
			case [e, access] if (d.name == "TField"):
				final description = field(access, actual);
				pretty ? print(e) + "." + description : node([print(e), description]);
			case [e] if (d.name == "TParenthesis"): pretty ? "(" + print(e) + ")" : node([print(e)]);
			case [VArray(fs, _)] if (d.name == "TObjectDecl"):
				final parts = [for (f in fs) name(f) + (pretty ? " : " : ": ") + print(member(f, "expr"))];
				pretty ? "{" + parts.join(", ") + "}" : node(parts);
			case [VArray(xs, _)] if (d.name == "TArrayDecl"):
				final parts = [for (x in xs) print(x)];
				pretty ? "[" + parts.join(", ") + "]" : node(parts);
			case [fn, VArray(args, _)] if (d.name == "TCall"):
				final values = [for (arg in args) print(arg)];
				pretty ? print(fn) + "(" + values.join(", ") + ")" : node([print(fn)].concat(values));
			case [r, VArray(params, _), VArray(args, _)] if (d.name == "TNew"):
				final values = [for (arg in args) print(arg)];
				pretty ? "new " + text(r) + "(" + values.join(", ") + ")" : node([applied(r, params)].concat(values));
			case [op, VBool(post), e] if (d.name == "TUnop"):
				final symbol = syntax.printUnop(reader.unop(op));
				pretty ? (post ? print(e) + " " + symbol : symbol + " " + print(e)) : node([symbol, post ? "Postfix" : "Prefix", print(e)]);
			case [v, init] if (d.name == "TVar"):
				final value = init.match(VNull) ? "" : print(init);
				if (pretty) "var " + name(v) + (init.match(VNull) ? "" : " = " + value) else "[Var " + local(v) + "]"
					+ (init.match(VNull) ? "" : suffix(value));
			case [f] if (d.name == "TFunction"):
				final args = [
					for (a in items(member(f, "args"))) {
						final v = member(a, "v");
						final initial = member(a, "value");
						final argType = type(member(v, "t"));
						if (pretty) name(v) + ":" + argType + (initial.match(VNull) ? "" : " = " + print(initial)) else {
							final parts = ["[Local " + local(v) + "]"];
							if (!initial.match(VNull))
								parts.push(print(initial));
							dump("Arg", argType, parts);
						}
					}
				];
				final body = print(member(f, "expr"));
				pretty ? "function(" + args.join(", ") + ") " + body : node(args.concat([body]));
			case [VArray(xs, _)] if (d.name == "TBlock"):
				final parts = [for (x in xs) print(x)];
				pretty ? (parts.length == 0 ? "{}" : "{" + indent(parts.join(";\n") + ";") + "\n}") : node(parts);
			case [v, it, body] if (d.name == "TFor"):
				final loop = print(body);
				final iterator = print(it);
				pretty ? "for (" + name(v) + " in " + iterator + ") " + loop : node(["[Local " + local(v) + "]", iterator, loop]);
			case [cond, yes, no] if (d.name == "TIf"):
				final otherwise = no.match(VNull) ? null : branch("Else", no);
				final then = branch("Then", yes);
				final parts = [print(cond), then];
				if (otherwise != null)
					parts.push(otherwise);
				pretty ? "if ("
				+ parts[0]
				+ ") "
				+ parts[1]
				+ (no.match(VNull) ? "" : " else " + parts[2]) : node(parts);
			case [test, body, VBool(normal)] if (d.name == "TWhile"):
				final loop = print(body);
				final condition = print(test);
				if (!pretty) {
					dump(normal ? "While" : "Do", type(actual), [condition, loop]);
				} else {
					normal ? 'while ($condition) $loop' : 'do ($loop) while($condition)';
				}
			case [e, VArray(cases, _), other] if (d.name == "TSwitch"):
				final parts = [
					for (c in cases) {
						final body = member(c, "expr");
						final rendered = print(body);
						final values = [for (v in items(member(c, "values"))) print(v)];
						pretty ? "case " + values.join(", ") + ": " + rendered + ";" : dump("Case", type(member(body, "t")), values.concat([rendered]));
					}
				];
				if (!other.match(VNull)) {
					final rendered = print(other);
					parts.push(pretty ? "default: " + rendered : dump("Default", type(member(other, "t")), [rendered]));
				}
				pretty ? "switch ("
				+ print(e)
				+ ") {"
				+ indent(parts.join("\n"))
				+ "\n}" : node([print(e)].concat(parts));
			case [e, VArray(catches, _)] if (d.name == "TTry"):
				final parts:Array<String> = [];
				for (c in catches) {
					final v = member(c, "v");
					final body = print(member(c, "expr"));
					parts.push(pretty ? "catch (" + name(v) + ":" + type(member(v, "t")) + ") " + body : "Catch [Local "
						+ local(v)
						+ "]"
						+ suffix(body));
				}
				final body = print(e);
				pretty ? "try " + body + " " + parts.join(",  ") : node([body].concat(parts));
			case [VNull] if (d.name == "TReturn"): pretty ? label.toLowerCase() : node([]);
			case [] if (d.name == "TBreak" || d.name == "TContinue"): pretty ? label.toLowerCase() : node([]);
			case [e] if (d.name == "TReturn" || d.name == "TThrow"): pretty ? label.toLowerCase() + " " + print(e) : node([print(e)]);
			case [e, m] if (d.name == "TCast"):
				final value = print(e);
				if (pretty) {
					label.toLowerCase() + (m.match(VNull) ? " " + value : " (" + value + "," + module(m) + ")");
				} else {
					node(m.match(VNull) ? [value] : [value, dump("TypeExpr " + module(m), type(actual), [])]);
				}
			case [meta, e] if (d.name == "TMeta"):
				final m = syntax.printMetadata(reader.metadataEntry(meta));
				pretty ? m + " " + print(e) : node([m.substr(1), print(e)]);
			case [e] if (d.name == "TEnumIndex"): pretty ? "enumIndex " + print(e) : node([print(e)]);
			case [e, f, VInt(i)] if (d.name == "TEnumParameter"):
				pretty ? print(e) + "[" + i + "]" : node([print(e), name(f), Std.string(i)]);
			default: throw new Unsupported("Invalid typed expression " + d.name);
		}
		active.remove(record);
		depth--;
		return depth == 0 ? StringTools.replace(result, "\x00", "\n") : result;
	}

	static function suffix(s:String)
		return s.indexOf("\n") < 0 ? " " + s : indent(s);
}
