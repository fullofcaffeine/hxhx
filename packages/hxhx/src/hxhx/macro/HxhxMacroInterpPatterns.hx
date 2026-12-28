package hxhx.macro;

using Lambda;

import haxe.macro.Expr;
import haxe.macro.Type;
import haxe.macro.TypedExprTools;
import hxhxmacrohost.MacroTypedExprWire;
import hxhxmacrohost.MacroTypeWire;

private typedef Arm = {
	final values:Array<TypedExpr>;
	final expr:TypedExpr;
}

/**
	The public field wire carries switch values, but represents a destructuring
	pattern as an unresolved identifier. Keep the original typed branch bodies
	and recover only the tests on enum payloads while the method handle is live.
	Ordinary switches and unresolved identifiers elsewhere retain their usual path.
**/
private function unwrapTyped(e:TypedExpr):TypedExpr {
	return switch e.expr {
		case TParenthesis(inner): unwrapTyped(inner);
		default: e;
	}
}

function method(wire:MacroTypeWire, handle:Int):TypedExpr {
	final root = MacroTypedExprWire.method(wire, handle);
	function visit(e:TypedExpr):Void {
		TypedExprTools.iter(e, visit);
		switch e.expr {
			case TSwitch(subject, arms, fallback) if (arms.exists(a -> a.values.exists(v -> v.expr.match(TIdent("_"))))):
				final inner = unwrapTyped(subject);
				switch [inner.expr, subject.t] {
					case [TLocal(local), TEnum(owner, _)]:
						final patterns = casesFor(handle, local.name, fallback != null);
						final tests = new EnumTests(wire, owner.get(), inner);
						e.expr = tests.branches(patterns, arms, fallback, e).expr;
					default:
				}
			default:
		}
	}
	visit(root);
	return root;
}

/** The wire can inherit a lambda's position for an entire subtree.
	Use the actual declaration selected by this handle, and require a
	unique local subject. Reject ambiguity instead of guessing by offset. */
private function casesFor(handle:Int, name:String, hasDefault:Bool):Array<Array<HxSwitchPattern>> {
	final declaration = switch MacroTypeHandles.get(handle) {
		case MethodExpression(_, d): d.getSourceDeclaration();
		default: throw "Expected a macro method handle";
	};
	var found:Null<Array<HxSwitchPattern>> = null;
	function record(subject:HxExpr, patterns:Array<HxSwitchPattern>):Void {
		switch subject {
			case EParenthesized(inner, _) | EUntyped(inner) | ECheckType(inner, _) | EPrivateAccess(inner, _):
				record(inner, patterns);
			case ECall(EIdent(marker), [EString(_), EString(_), inner]) if (marker == "__hxhx_expr_meta" || marker == HxAuthoredSyntax.META):
				record(inner, patterns);
			case EIdent(id) if (id == name):
				if (found != null)
					throw 'Ambiguous macro switch subject $name';
				found = patterns;
			default:
		}
	}
	function walkExpr(node:Null<HxExpr>):Void {
		if (node == null)
			return;
		switch node {
			case EMacroExpr(inner, wrappers):
				for (payload in new QuotationHoles().collect(inner, wrappers))
					walkExpr(payload);
			case ESwitch(subject, patterns, _):
				record(subject, patterns);
				TypedBackendSourceWalk.expressionChildren(node, walkExpr);
			default:
				TypedBackendSourceWalk.expressionChildren(node, walkExpr);
		}
	}
	function walkStmt(node:HxStmt):Void {
		switch node {
			case SSwitch(subject, patterns, _, _):
				record(subject, patterns);
			default:
		}
		TypedBackendSourceWalk.statementChildren(node, walkExpr, walkStmt);
	}
	for (argument in HxFunctionDecl.getArgs(declaration))
		switch HxFunctionArg.getDefaultValue(argument) {
			case NoDefault:
			case Default(value):
				walkExpr(value);
		}
	for (stmt in HxFunctionDecl.getBody(declaration))
		walkStmt(stmt);
	final source = found ?? throw 'Missing macro switch subject $name';
	if (TypedSwitchGuards.has(source))
		throw "Unsupported guarded macro pattern";
	final result = new Array<Array<HxSwitchPattern>>();
	var fallback = false;
	for (i => pattern in source) {
		if (pattern.match(PWildcard)) {
			if (i != source.length - 1)
				throw "Expected a final macro switch default";
			fallback = true;
			continue;
		}
		final alternatives = new Array<HxSwitchPattern>();
		flatten(pattern, alternatives);
		result.push(alternatives);
	}
	if (hasDefault != fallback)
		throw "Macro switch default differs from its source";
	return result;
}

private function flatten(pattern:HxSwitchPattern, out:Array<HxSwitchPattern>):Void {
	switch pattern {
		case POr(items, _):
			for (item in items)
				flatten(item, out);
		default:
			out.push(pattern);
	}
}

/** Reuse the quotation lowerer to collect every executable splice payload,
	including `macro class` / `macro interface`, `@:pos(...)`, and quoted
	metadata/extractor arguments, while skipping inert quoted switches. */
private class QuotationHoles extends MacroReificationLowering {
	public function new() {
		super(new MacroSyntaxPositions("?"), {file: "?", min: 0, max: 0}, _ -> TyType.unknown(), true, true, false);
	}

	public function collect(quoted:HxExpr, wrappers:Null<Array<String>>):Array<HxExpr> {
		if (wrappers != null && wrappers.contains("class"))
			classConstruction(quoted, wrappers.contains("authored"));
		else
			construction(quoted, wrappers);
		return [
			for (entry in holes)
				switch entry {
					case ExpressionHole(p) | IdentifierHole(p) | BlockHole(p) | ArrayHole(p) | ValueHole(p) | PathHole(p) | TypePathHole(p) |
						ComplexTypeHole(p) | PositionHole(p):
						p;
				}
		];
	}

	override function value(payload:HxExpr, at:HxExpr, positionOverridden:Bool):HxExpr {
		return payload;
	}
}

/** Emit ordinary VM operations. The subject is a local read, so short-circuit
	tests cannot repeat side effects. Never project an argument until the
	constructor has matched, and keep the original source order for overlaps. */
private class EnumTests {
	final owner:EnumType;
	final subject:TypedExpr;
	final boolType:Type;
	final intType:Type;

	public function new(wire:MacroTypeWire, owner:EnumType, subject:TypedExpr) {
		this.owner = owner;
		this.subject = subject;
		boolType = wire.getType("Bool");
		intType = wire.getType("Int");
	}

	function node(def:TypedExprDef, type:Type):TypedExpr
		return {expr: def, t: type, pos: subject.pos};

	function test(op:Binop, left:TypedExpr, right:TypedExpr):TypedExpr
		return node(TBinop(op, left, right), boolType);

	public function branches(patterns:Array<Array<HxSwitchPattern>>, arms:Array<Arm>, fallback:Null<TypedExpr>, original:TypedExpr):TypedExpr {
		if (patterns.length != arms.length)
			throw "Macro switch case count differs from its source";
		// Only a switch with a null arm may bypass the enum index on null.
		final handlesNull = patterns.exists(row -> row.exists(p -> p.match(PNull)));
		var next = fallback;
		var i = arms.length;
		while (i > 0) {
			final arm = arms[--i];
			final values = patterns[i];
			if (values.length == 0 || values.length != arm.values.length)
				throw "Macro switch alternatives differ from their source";
			var condition:Null<TypedExpr> = null;
			for (j => pattern in values) {
				final part = switch [pattern, arm.values[j].expr] {
					case [PEnumExtract(name, args, suffix), TIdent("_")]: matchConstructor(name, args, suffix == true, handlesNull);
					case [PNull, TConst(TNull)] | [PEnumValue(_, _), TField(_, FEnum(_, _))]: test(OpEq, subject, arm.values[j]);
					default: throw "Unsupported macro enum pattern";
				};
				condition = condition == null ? part : test(OpBoolOr, condition, part);
			}
			next = {expr: TIf(condition, arm.expr, next), t: original.t, pos: original.pos};
		}
		return next ?? throw "Missing macro switch cases";
	}

	function matchConstructor(path:String, args:Array<HxSwitchPattern>, suffix:Bool, handlesNull:Bool):TypedExpr {
		final name = path.split(".").pop();
		final field = owner.constructs.get(name) ?? throw 'Unknown constructor $path on ${owner.name}';
		final params = switch field.type {
			case TFun(formals, _): formals;
			default: throw 'Expected payload for $path';
		};
		if (args.length > params.length || (!suffix && args.length < params.length && params.slice(args.length).exists(p -> !p.opt)))
			throw 'Invalid macro pattern arity for $path';
		final present = test(OpNotEq, subject, node(TConst(TNull), subject.t));
		final tag = test(OpEq, node(TEnumIndex(subject), intType), node(TConst(TInt(field.index)), intType));
		var matched = handlesNull ? test(OpBoolAnd, present, tag) : tag;
		for (i => arg in args) {
			if (arg.match(PWildcard))
				continue;
			final constant:TConstant = switch arg {
				case PString(s): TString(s);
				case PInt(n, _): TInt(n);
				case PFloat(s): TFloat(s);
				case PBool(b): TBool(b);
				case PNull: TNull;
				default: throw 'Unsupported macro payload pattern for $path';
			};
			final type = params[i].t;
			final value = node(TEnumParameter(subject, field, i), type);
			matched = test(OpBoolAnd, matched, test(OpEq, value, node(TConst(constant), type)));
		}
		return matched;
	}
}
