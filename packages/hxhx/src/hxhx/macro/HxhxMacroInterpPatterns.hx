package hxhx.macro;

import haxe.macro.Expr;
import haxe.macro.Type;
import haxe.macro.TypedExprTools;
import hxhxmacrohost.MacroTypedExprWire;
import hxhxmacrohost.MacroTypeWire;
import TypedGuardedPatternPlan;

/** Apply the exact plan selected for each switch while method handles are live.
	The wire allocates positive IDs. Negative slots hold observations for
	this method only, including its nested functions and splice expressions. */
function method(wire:MacroTypeWire, handle:Int, plans:Map<String, TypedGuardedPatternPlan>):TypedExpr {
	final root = MacroTypedExprWire.method(wire, handle);
	var id = -1;
	function visit(e:TypedExpr):Void {
		switch e.expr {
			case TFunction(fn):
				for (arg in fn.args)
					if (arg.value != null)
						visit(arg.value);
			default:
		}
		TypedExprTools.iter(e, visit);
		switch e.expr {
			case TSwitch(subject, [{values: [{expr: TIdent(key)}], expr: {expr: TBlock(rows)}}], null):
				final plan = plans.get(key) ?? throw "Missing macro switch plan";
				e.expr = new PatternTests(wire, plan, rows, e, () -> id--).lower(subject);
			case TSwitch(_, _, _):
				throw "Missing typed macro pattern";
			default:
		}
	}
	visit(root);
	return root;
}

private typedef Branch = {
	final locals:Map<String, TVar>;
	final guard:Null<TypedExpr>;
	final body:TypedExpr;
}

/** Emit ordinary VM operations for the shared structural decision tree.
	Reads happen after their parent test and before any guard can mutate the
	source. A rejected guard resumes at the plan's next attempt. */
private class PatternTests {
	final wire:MacroTypeWire;
	final plan:TypedGuardedPatternPlan;
	final original:TypedExpr;
	final columns:Array<GuardedPatternRead>;
	final branches:Array<Branch> = [];
	final locals:Array<TVar> = [];
	final fields = new Array<{pattern:HxSwitchPattern, field:EnumField}>();
	final boolType:Type;
	final intType:Type;
	final voidType:Type;
	final fresh:() -> Int;

	public function new(wire:MacroTypeWire, plan:TypedGuardedPatternPlan, rows:Array<TypedExpr>, original:TypedExpr, fresh:() -> Int) {
		this.wire = wire;
		this.plan = plan;
		this.fresh = fresh;
		this.original = original;
		columns = plan.getColumns();
		boolType = wire.getType("Bool");
		intType = wire.getType("Int");
		voidType = wire.getType("Void");
		final patterns = plan.getPatterns();
		if (rows.length != patterns.length)
			throw "Misaligned macro switch branches";
		for (i => row in rows) {
			final parts = switch row.expr {
				case TBlock(items): items.copy();
				default: throw "Missing macro case operands";
			};
			final body = parts.pop() ?? throw "Missing macro case body";
			final count = TySwitchPatternBindings.occurrenceCount(patterns[i]);
			final guard = parts.length > count ? parts.pop() : null;
			if (parts.length != count)
				throw "Misaligned macro pattern bindings";
			final vars = new Map<String, TVar>();
			for (part in parts)
				switch part.expr {
					case TLocal(v) if (!vars.exists(v.name) || vars.get(v.name).id == v.id):
						vars.set(v.name, v);
					default:
						throw "Ambiguous macro case binding";
				}
			branches.push({body: body, guard: guard, locals: vars});
		}
	}

	function node(def:TypedExprDef, ?type:Type):TypedExpr
		return {expr: def, t: type ?? original.t, pos: original.pos};

	function bind(index:Int, value:TypedExpr):TypedExpr {
		final slot:TVar = {
			id: fresh(),
			name: "column",
			t: value.t,
			capture: false,
			extra: null,
			meta: null,
			isStatic: false
		};
		locals[index] = slot;
		return node(TVar(slot, value), voidType);
	}

	function read(index:Int):TypedExpr {
		final slot = locals[index] ?? throw "Missing macro pattern observation";
		return node(TLocal(slot), slot.t);
	}

	public function lower(subject:TypedExpr):TypedExprDef
		return TBlock([bind(0, subject), decision(plan.getRoot())]);

	/** Null has already been tested by the shared plan. Follow transparent
		aliases only, without choosing a representation for user abstracts. */
	function concrete(t:Type):Type {
		for (_ in 0...80)
			switch t {
				case TType(ref, _):
					t = ref.get().type;
				case TAbstract(ref, [inner]) if (ref.get().name == "Null"):
					t = inner;
				default:
					return t;
			}
		throw "Cyclic macro pattern type";
	}

	function project(index:Int):TypedExpr {
		return switch columns[index] {
			case Input: throw "Repeated macro switch input";
			case ObjectField(parent, name):
				final value = read(parent);
				final record = switch concrete(value.t) {
					case TAnonymous(ref): ref.get();
					default: throw "Expected a macro record";
				}
				final field = Lambda.find(record.fields, f -> f.name == name) ?? throw 'Missing macro pattern field $name';
				node(TField(value, FAnon({get: () -> field, toString: () -> name})), field.type);
			case ArrayItem(parent, i):
				final value = read(parent);
				final item = switch concrete(value.t) {
					case TInst(c, [t]) if (c.get().name == "Array"): t;
					default: throw "Expected a macro array";
				}
				node(TArray(value, node(TConst(TInt(i)), intType)), item);
			case EnumArgument(parent, source, i):
				final field = Lambda.find(fields, f -> f.pattern == source)?.field ?? throw "Missing macro constructor";
				switch field.type {
					case TFun(params, _) if (i < params.length): node(TEnumParameter(read(parent), field, i), params[i].t);
					default: throw "Missing macro enum payload";
				}
		}
	}

	function condition(value:TypedExpr, test:GuardedPatternTest):TypedExpr {
		function equal(left:TypedExpr, constant:TConstant):TypedExpr
			return node(TBinop(OpEq, left, node(TConst(constant), left.t)), boolType);
		return switch test {
			case IsNull: equal(value, TNull);
			case IsBool(b): equal(value, TBool(b));
			case IsInt(n): equal(value, TInt(n));
			case IsFloat(f): equal(value, TFloat(f));
			case IsString(s): equal(value, TString(s));
			case ArrayLength(n): equal(node(TField(value, FDynamic("length")), intType), TInt(n));
			case EnumConstructor(source, selection):
				switch selection.getKind() {
					case Constructor(owner, name, index, _):
						var subject = value;
						final declared = switch concrete(value.t) {
							case TEnum(ref, _): ref.get();
							case TDynamic(_):
								// An inferred field can lose its type on the wire. Require
								// the selected enum's runtime identity before reading its tag.
								final selected = wire.getType(owner.getCanonicalName());
								switch selected {
									case TEnum(ref, _):
										subject = node(TCast(value, TEnumDecl(ref)), selected);
										ref.get();
									default: throw 'Missing selected enum for $name';
								}
							default: throw 'Missing enum type for $name';
						};
						final path = declared.module.split(".").pop() == declared.name ? declared.module : declared.module + "." + declared.name;
						final field = declared.constructs.get(name);
						if (owner.getCanonicalName() != path || field == null || field.index != index)
							throw 'Invalid macro constructor $name';
						fields.push({pattern: source, field: field});
						equal(node(TEnumIndex(subject), intType), TInt(index));
					default: throw "Expected an enum constructor";
				}
		}
	}

	function decision(step:GuardedPatternDecision):TypedExpr {
		return switch step {
			case Exhausted: node(TConst(TNull));
			case NullAccess: node(TThrow(node(TConst(TString("Null Access")), wire.getType("String"))));
			case Test(column, test, yes, no):
				final predicate = condition(read(column), test);
				node(TIf(predicate, decision(yes), decision(no)));
			case Read(indices, next):
				final steps = [for (i in indices) bind(i, project(i))];
				steps.push(decision(next));
				node(TBlock(steps));
			case Attempt(i, captures, rejected):
				final branch = branches[i];
				final steps = [
					for (capture in captures) {
						final name = switch capture.source {
							case PBind(n) | PCapture(n, _): n;
							default: throw "Invalid macro capture";
						};
						final v = branch.locals.get(name) ?? throw 'Missing macro capture $name';
						node(TVar(v, read(capture.column)), voidType);
					}
				];
				steps.push(branch.guard == null ? branch.body : node(TIf(branch.guard, branch.body, decision(rejected))));
				node(TBlock(steps));
		}
	}
}
