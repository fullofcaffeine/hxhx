package hxhxmacrointerp;

import haxe.ds.StringMap;
import haxe.macro.Type;
import hxhxmacrointerp.MacroInterpAccess;
import hxhxmacrointerp.MacroInterpControl;
import hxhxmacrointerp.MacroInterpOps;
import hxhxmacrointerp.MacroInterpProgram;
import hxhxmacrointerp.MacroInterpTypes;
import hxhxmacrointerp.MacroInterpValue as Value;
import hxhxmacrointerp.MacroInterpUnsupportedError as Unsupported;

/** A standalone evaluator for typed macro bodies. Each entry starts a fresh step
	budget shared by nested calls, default arguments, loop tests and handlers.
	Only explicitly registered statics and bound builtins can reach the host. */
@:allow(hxhxmacrointerp)
class MacroTypedExprInterp {
	final program:MacroInterpProgram;
	final maxSteps:Int;
	final maxCallDepth:Int;
	final initCompleted:Array<MacroInterpClass> = [];
	var remaining:Int;
	var callDepth:Int;
	var initDepth = 0;

	/** The default leaves room on eval's stack for blocks, handlers and argument
		evaluation within each call. Higher limits require more host stack space. */
	public function new(?program:MacroInterpProgram, maxSteps:Int = 1000000, maxCallDepth:Int = 64) {
		this.program = program ?? new MacroInterpProgram();
		this.maxSteps = maxSteps;
		this.maxCallDepth = maxCallDepth;
	}

	/** The entry may be a typed function body. Its return belongs to the caller
		of eval, while an uncaught user throw must still propagate. */
	public function eval(expr:TypedExpr, ?env:MacroInterpEnv):Value {
		remaining = maxSteps;
		callDepth = 0;
		return try run(expr, env ?? new MacroInterpEnv()) catch (signal:MacroInterpControl) {
			switch signal {
				case ReturnSignal(value): value;
				default: throw signal;
			}
		}
	}

	function spend(steps:Int):Void {
		if (remaining < steps)
			throw new MacroInterpStepLimitError('Exceeded $maxSteps interpreter steps');
		remaining -= steps;
	}

	function sequence(exprs:Array<TypedExpr>, env:MacroInterpEnv):Value {
		var result = VNull;
		for (x in exprs)
			result = run(x, env);
		return result;
	}

	/** Ordinary blocks allocate a scope on each visit. A merge block only groups
		statements, so its declarations must remain visible to the enclosing block. */
	function run(e:TypedExpr, env:MacroInterpEnv):Value {
		spend(1);
		return switch e.expr {
			case TConst(c): switch c {
					case TInt(i): VInt(i);
					case TFloat(s): VFloat(Std.parseFloat(s));
					case TString(s): VString(s);
					case TBool(b): VBool(b);
					case TNull: VNull;
					case TThis: env.receiver ?? throw new Unsupported("Missing this");
					case TSuper:
						if (env.owner?.base == null)
							throw new Unsupported("Missing superclass");
						VSuper(env.receiver, env.owner.base);
				}
			case TMeta({name: ":mergeBlock"}, {expr: TBlock(exprs)}):
				spend(1); // Account for the inner block without entering a child scope.
				sequence(exprs, env);
			case TParenthesis(x) | TMeta(_, x) | TCast(x, null): run(x, env);
			case TCast(x, target):
				final value = run(x, env);
				final t = typeValue(target);
				if (value != VNull && !compatible(value, t)) {
					final action = e.expr.getName().substr(1).toLowerCase();
					throw ThrowSignal(VString('Cannot $action ${render(value, this)} to ${typeLabel(t)}'));
				}
				value;
			case TTypeExpr(m):
				final value = typeValue(m);
				switch value {
					case VClass(name): program.find(name)?.initialize(this);
					default:
				}
				value;
			case TNew(c, _, args): program.construct(this, typeName(c.get()), [for (arg in args) run(arg, env)]);
			case TVar(v, init):
				final cell = env.bind(v.id, VNull);
				if (init != null)
					cell.value = run(init, env);
				VNull;
			case TBlock(exprs): sequence(exprs, new MacroInterpEnv(env));
			case TField(_, FEnum(owner, field)):
				final name = typeName(owner.get());
				function construct(args:Array<Value>):Value {
					return VEnum(name, field.name, field.index, args);
				}
				switch field.type {
					case TFun(_, _): VBuiltin(field.name, construct);
					default: construct([]);
				}
			case TLocal(_) | TArray(_, _) | TField(_, _): read(this, resolve(e, env));
			case TArrayDecl(items): VArray([for (item in items) run(item, env)]);
			case TObjectDecl(fields):
				final values = new StringMap<Value>();
				for (field in fields)
					values.set(field.name, run(field.expr, env));
				VObject(values);
			case TUnop(op, post, x): switch op {
					case OpIncrement | OpDecrement:
						final target = resolve(x, env);
						final old = read(this, target);
						final next = write(target, binary(OpAdd, old, VInt(op == OpIncrement ? 1 : -1)));
						post ? old : next;
					case OpNot: VBool(!boolean(run(x, env)));
					case OpNeg: negate(run(x, env));
					case OpNegBits: VInt(~integer(run(x, env)));
					default: throw new Unsupported("Unsupported unary operator " + op.getName());
				}
			case TBinop(OpBoolAnd, a, b): VBool(boolean(run(a, env)) && boolean(run(b, env)));
			case TBinop(OpBoolOr, a, b): VBool(boolean(run(a, env)) || boolean(run(b, env)));
			case TBinop(OpAssign, a, b):
				final target = resolve(a, env);
				write(target, run(b, env));
			case TBinop(OpAssignOp(op), a, b):
				final target = resolve(a, env);
				final old = read(this, target);
				write(target, binary(op, old, run(b, env), this));
			case TBinop(op, a, b):
				final left = run(a, env);
				binary(op, left, run(b, env), this);
			case TIf(cond, yes, no):
				if (boolean(run(cond, env))) run(yes, env) else if (no != null) run(no, env) else VNull;
			case TFor(v, iterable, body):
				for (value in MacroInterpCollections.iterate(this, run(iterable, env))) {
					final scope = new MacroInterpEnv(env);
					scope.bind(v.id, value);
					if (!loopBody(body, scope))
						break;
				}
				VNull;
			case TWhile(cond, body, normal):
				var first = !normal;
				while (first || boolean(run(cond, env))) {
					first = false;
					if (!loopBody(body, env))
						break;
				}
				VNull;
			case TFunction(fn): closure(fn, env);
			case TCall(fn, args):
				final callee = run(fn, env);
				call(callee, [for (arg in args) run(arg, env)]);
			case TReturn(x): throw ReturnSignal(x == null ? VNull : run(x, env));
			case TBreak: throw BreakSignal;
			case TContinue: throw ContinueSignal;
			case TThrow(x): throw ThrowSignal(run(x, env));
			case TTry(body, catches):
				try run(body, env) catch (signal:MacroInterpControl) {
					switch signal {
						case ThrowSignal(value):
							for (handler in catches) {
								if (!matches(program, handler.v.t, value))
									continue;
								final scope = new MacroInterpEnv(env);
								scope.bind(handler.v.id, value);
								return run(handler.expr, scope);
							}
						default:
					}
					throw signal;
				}
			case TSwitch(subject, cases, fallback):
				final value = run(subject, env);
				for (branch in cases) {
					for (pattern in branch.values) {
						if (equal(value, run(pattern, env)))
							return run(branch.expr, env);
					}
				}
				fallback == null ? VNull : run(fallback, env);
			case TEnumIndex(x): switch run(x, env) {
					case VEnum(_, _, index, _): VInt(index);
					default: throw new Unsupported("TEnumIndex requires an enum");
				}
			case TEnumParameter(x, field, index): switch run(x, env) {
					case VEnum(_, name, _, args) if (name == field.name && index >= 0 && index < args.length): args[index];
					default: throw new Unsupported("Invalid TEnumParameter for " + field.name);
				}
			default: throw new Unsupported("Unsupported typed expression " + e.expr.getName());
		}
	}

	function loopBody(body:TypedExpr, env:MacroInterpEnv):Bool {
		try {
			run(body, env);
			return true;
		} catch (signal:MacroInterpControl) {
			return switch signal {
				case BreakSignal: false;
				case ContinueSignal: true;
				default: throw signal;
			}
		}
	}

	/** Resolve only assignable expressions. Evaluate the base before the index. */
	function resolve(e:TypedExpr, env:MacroInterpEnv):MacroInterpAccess {
		return switch e.expr {
			case TLocal(v): Local(env.lookup(v.id));
			case TParenthesis(x) | TMeta(_, x) | TCast(x, null): resolve(x, env);
			case TArray(base, index): switch run(base, env) {
					case VArray(items): Index(items, integer(run(index, env)));
					default: throw new Unsupported("TArray requires an array");
				}
			case TField(_, FStatic(owner, f)):
				final name = typeName(owner.get());
				program.find(name)?.initialize(this);
				Field(VClass(name), f.get().name);
			case TField(base, FAnon(f) | FInstance(_, _, f) | FClosure(_, f)): Field(run(base, env), f.get().name);
			case TField(base, FDynamic(name)): Field(run(base, env), name);
			default: throw new Unsupported("Invalid assignment target " + e.expr.getName());
		}
	}

	/** Sparse stores create explicit VNull elements. Charge for the gap before allocation
		so one large index cannot start an unbounded fill loop. */
	function write(target:MacroInterpAccess, value:Value):Value {
		switch target {
			case Local(cell):
				cell.value = value;
			case Index(items, i) if (i >= 0):
				if (i > items.length) {
					spend(i - items.length);
					while (items.length < i)
						items.push(VNull);
				}
				items[i] = value;
			case Field(VClass(cls), name) if (program.find(cls)?.statics.exists(name)):
				program.find(cls).statics.set(name, value);
			case Field(VInstance(_, fields) | VObject(fields), name):
				fields.set(name, value);
			default:
				throw new Unsupported("Invalid write target");
		}
		return value;
	}

	/** One interpreted call can consume several host stack frames. Bound nesting
		separately from steps and release the slot before a caller handles a throw. */
	function call(fn:Value, args:Array<Value>):Value {
		if (callDepth >= maxCallDepth)
			throw new MacroInterpStepLimitError('Exceeded interpreter call depth $maxCallDepth');
		callDepth++;
		final result = try invoke(fn, args) catch (signal:MacroInterpControl) {
			callDepth--;
			throw signal;
		} catch (e:haxe.Exception) {
			callDepth--;
			throw e;
		}
		callDepth--;
		return result;
	}

	/** Each call chains to its definition scope. The typer may pad omitted arguments
		with null, which selects a declared default just like an omitted argument. */
	function invoke(fn:Value, args:Array<Value>):Value {
		return switch fn {
			case VBuiltin(_, invoke): invoke(args);
			case VNative(_, impl): impl(this, args);
			case VSuper(receiver, base):
				final ctor = base.prepareConstructor(this, receiver);
				ctor == null ? VNull : invoke(ctor, args);
			case VBoundMethod(receiver, owner, fn):
				invoke(closure(fn, new MacroInterpEnv(null, receiver, owner)), args);
			case VClosure(params, body, captured):
				final frame = new MacroInterpEnv(captured);
				for (i in 0...params.length) {
					final p = params[i];
					var value = args[i] ?? VNull;
					if (value == VNull && p.defaultValue != null)
						value = run(p.defaultValue, frame);
					frame.bind(p.id, value);
				}
				try {
					run(body, frame);
					VNull;
				} catch (signal:MacroInterpControl) {
					switch signal {
						case ReturnSignal(value): value;
						default: throw signal;
					}
				}
			default: throw new Unsupported("Cannot call " + fn.getName());
		}
	}
}

private function closure(fn:TFunc, env:MacroInterpEnv):Value {
	final params = [for (a in fn.args) {id: a.v.id, name: a.v.name, defaultValue: a.value}];
	return VClosure(params, fn.expr, env);
}
