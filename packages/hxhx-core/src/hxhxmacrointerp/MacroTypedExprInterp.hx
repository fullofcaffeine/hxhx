package hxhxmacrointerp;

import haxe.ds.StringMap;
import haxe.macro.Type;
import hxhxmacrointerp.MacroInterpAlloc;
import hxhxmacrointerp.MacroInterpValue.MacroInterpIdentity;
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
	final host:Null<MacroInterpHostApi>;
	final initCompleted:Array<MacroInterpClass> = [];
	var remaining:Int;
	var inEntry = false;
	var callDepth = 0;
	var initDepth = 0;
	var reportedError = false;
	var reportedFatalError = false;

	/** The default leaves room on eval's stack for blocks, handlers and argument
		evaluation within each call. Higher limits require more host stack space. */
	public function new(?program:MacroInterpProgram, maxSteps:Int = 1000000, maxCallDepth:Int = 64, ?host:MacroInterpHostApi) {
		this.program = program ?? new MacroInterpProgram();
		this.maxSteps = maxSteps;
		this.maxCallDepth = maxCallDepth;
		this.host = host;
	}

	/** Live compiler diagnostics can exit without running Haxe handlers.
		The outer entry owns the budget and reports only after all nested
		calls, class initializers and temporary build contexts have unwound. */
	function entry(execute:() -> Value):Value {
		if (inEntry || callDepth > 0 || initDepth > 0)
			return execute();
		remaining = maxSteps;
		inEntry = true;
		final result = try execute() catch (signal:MacroInterpControl) {
			inEntry = false;
			switch signal.kind {
				case Diagnostic(error):
					if (error.fatal)
						host.fatalError(error.message, error.pos);
					else
						host.error(error.message, error.pos);
					throw error;
				default: throw signal;
			}
		} catch (message:String) {
			inEntry = false;
			throw message;
		} catch (error:haxe.Exception) {
			inEntry = false;
			throw error;
		}
		inEntry = false;
		return result;
	}

	/** The entry may be a typed function body. Its return belongs to the caller
		of eval, while an uncaught user throw must still propagate. */
	public function eval(expr:TypedExpr, ?env:MacroInterpEnv):Value {
		return try entry(() -> run(expr, env ?? new MacroInterpEnv())) catch (signal:MacroInterpControl) {
			switch signal.kind {
				case ReturnSignal(value): value;
				default: throw signal;
			}
		}
	}

	/** Resolve the entry after starting its budget so first-use class
		initializers and the method body consume the same allowance. */
	function enterStatic(classPath:String, methodName:String, args:Array<Value>):Value {
		return entry(() -> {
			spend(1);
			final cls = program.find(classPath) ?? throw new Unsupported('Unregistered macro class $classPath');
			cls.initialize(this);
			return call(cls.macroEntries.get(methodName) ?? program.lookup(classPath, methodName), args);
		});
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

	/** Eval treats null as false only when choosing control flow. */
	static function condition(value:Value):Bool
		return !value.match(VNull) && boolean(value);

	/** A reached right operand is the result itself, including null. */
	static function logicalResult(value:Value):Value {
		return switch value {
			case VBool(_) | VNull: value;
			default: throw new Unsupported("Expected Bool");
		}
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
						VSuper(env.receiver, env.owner.base, new MacroInterpIdentity());
				}
			case TMeta({name: ":mergeBlock"}, {expr: TBlock(exprs)}):
				spend(1); // Account for the inner block without entering a child scope.
				sequence(exprs, env);
			case TParenthesis(x) | TMeta(_, x): run(x, env);
			case TCast(x, null): asDeclared(run(x, env), e.t);
			// Reified source positions enter the VM as a checked record.
			case TCast(x = {expr: TObjectDecl(_)}, TAbstract(a)) if (typeName(a.get()) == "haxe.macro.Position"
				&& a.get().module == "haxe.macro.Expr"):
				MacroInterpMacroApi.makePosition(run(x, env));
			case TCast(x, target): checked(run(x, env), typeValue(target));
			case TTypeExpr(m):
				final value = typeValue(m);
				switch value {
					case VClass(name): program.find(name)?.initialize(this);
					default:
				}
				value;
			// The JS typer inlines allocation through a private bytes constructor.
			// Only the paired constructors denote a VM buffer.
			case TNew(c, _, [{expr: TNew(buffer, _, [length])}]) if (typeName(c.get()) == "haxe.io.Bytes"
				&& typeName(buffer.get()) == "js.lib.ArrayBuffer"):
				MacroInterpBinary.invoke(this, "haxe.io.Bytes.alloc", [run(length, env)]);
			case TNew(c, [key, _], []) if (typeName(c.get()) == "haxe.ds._Map.Map_Impl_"):
				program.construct(this, MacroInterpKeyMap.storage(key), []);
			case TNew(c, _, args): program.construct(this, typeName(c.get()), arguments(args, env));
			case TVar(v, init):
				final cell = env.bind(v.id, VNull);
				if (init != null)
					cell.value = asDeclared(run(init, env), v.t);
				VNull;
			case TBlock(exprs): sequence(exprs, new MacroInterpEnv(env));
			case TField(_, FEnum(owner, field)):
				final name = program.enumName(owner.get());
				switch field.type {
					case TFun(params, _):
						// JS typing can omit trailing optional arguments. Enum patterns
						// and Type.enumParameters still observe the full payload.
						VBuiltin(field.name, args -> {
							if (args.length > params.length)
								throw new Unsupported("Extra enum argument for " + field.name);
							while (args.length < params.length) {
								if (!params[args.length].opt)
									throw new Unsupported("Missing enum argument for " + field.name);
								args.push(VNull);
							}
							return enumInstance(name, field.name, field.index, args);
						});
					default: enumInstance(name, field.name, field.index, []);
				}
			case TField({expr: TArray({expr: TField({expr: TArray({expr: TIdent("$hxEnums")}, tag)}, FAnon(table))}, index)}, FAnon(label))
				if (table.get().name == "__constructs__" && label.get().name == "_hx_name"):
				// JS inlines Type.enumConstructor. Resolve only the enum lookup,
				// never the runtime global or its backing array.
				switch [tag.expr, index.expr] {
					case [TField(owner, FDynamic("__enum__")), TField(item, FDynamic("_hx_index"))]:
						final first = run(owner, env);
						switch [first, run(item, env)] {
							case [VEnum(a, _, _, _, _), VEnum(b, ctor, _, _, _)] if (a == b): VString(ctor);
							default: throw new Unsupported("Mismatched enum constructor lookup");
						}
					default: throw new Unsupported("Invalid enum constructor lookup");
				}
			// JS inlines ObjectMap reads through its private id table. Keep
			// identities inside the VM instead of attaching ids to user objects.
			case TArray({expr: TField(map, FInstance(owner, _, field))}, {expr: TField(key, FDynamic("__id__"))})
				if (typeName(owner.get()) == "haxe.ds.ObjectMap" && field.get().name == "h"):
				MacroInterpCollections.container(this, run(map, env), "get", [run(key, env)]);
			case TBinop(op = OpNotEq | OpEq, {
				expr: TArray({expr: TField({expr: TField(map, FInstance(owner, _, field))}, FAnon(keys))}, {expr: TField(key, FDynamic("__id__"))})
			},
				{expr: TConst(TNull)}) if (typeName(owner.get()) == "haxe.ds.ObjectMap"
					&& field.get().name == "h"
					&& keys.get().name == "__keys__"):
				final exists = MacroInterpCollections.container(this, run(map, env), "exists", [run(key, env)]);
				op == OpEq ? VBool(!boolean(exists)) : exists;
			// Only the inliner's empty table replacement denotes ObjectMap.clear().
			case TBinop(OpAssign, {expr: TField(map, FInstance(owner, _, field))}, {expr: TObjectDecl([{name: "__keys__", expr: {expr: TObjectDecl([])}}])})
				if (typeName(owner.get()) == "haxe.ds.ObjectMap" && field.get().name == "h"):
				MacroInterpCollections.container(this, run(map, env), "clear", []);
			// An abstract instance helper belongs to the implementation, while
			// its receiver is the erased value and has no corresponding field.
			case TField(base, FInstance(owner, _, field)) if (owner.get().kind.match(KAbstractImpl(_))
				&& field.get().kind.match(FMethod(_))):
				final impl = program.find(typeName(owner.get()));
				final receiver = run(base, env);
				final name = field.get().name;
				impl?.initialize(this);
				// Excluded standard implementations still use the receiver's builtin.
				impl?.bind(receiver, name) ?? read(this, Field(receiver, name));
			case TLocal(_) | TArray(_, _) | TField(_, _): read(this, resolve(e, env));
			case TArrayDecl(items):
				final storage = MacroInterpKeyMap.literalStorage(e.t);
				if (storage == null) arrayValue([for (item in items) run(item, env)]); else {
					final map = program.construct(this, storage, []);
					for (item in items) {
						spend(1);
						switch item.expr {
							case TBinop(OpArrow, key, value):
								final k = run(key, env);
								final v = run(value, env);
								MacroInterpCollections.container(this, map, "set", [k, v]);
							default: throw new Unsupported("Expected a map entry");
						}
					}
					map;
				}
			case TObjectDecl(fields):
				final values = new StringMap<Value>();
				for (field in fields)
					values.set(field.name, run(field.expr, env));
				// Reified Expr literals on standalone targets carry a source
				// record where macro code expects an opaque Position.
				if (values.exists("expr") && values.exists("pos"))
					switch [values.get("expr"), values.get("pos")] {
						case [VEnum("haxe.macro.ExprDef", _, _, _, _), pos = VObject(p, _)] if (p.exists("min") && p.exists("max") && p.exists("file")):
							values.set("pos", MacroInterpMacroApi.makePosition(pos));
						default:
					}
				objectValue(values);
			case TUnop(op, post, x): switch op {
					case OpIncrement | OpDecrement:
						final target = resolve(x, env);
						final old:Value = read(this, target);
						final next = write(target, binary(OpAdd, old, VInt(op == OpIncrement ? 1 : -1)));
						post ? old : next;
					case OpNot: VBool(!condition(run(x, env)));
					case OpNeg: negate(run(x, env));
					case OpNegBits: VInt(~integer(run(x, env)));
					default: throw new Unsupported("Unsupported unary operator " + op.getName());
				}
			case TBinop(OpArrow, _, _): throw new Unsupported("OpArrow outside a map literal");
			case TBinop(OpBoolAnd, a, b): condition(run(a, env)) ? logicalResult(run(b, env)) : VBool(false);
			case TBinop(OpBoolOr, a, b): condition(run(a, env)) ? VBool(true) : logicalResult(run(b, env));
			case TBinop(OpAssign, a, b):
				final target = resolve(a, env);
				write(target, run(b, env));
			case TBinop(OpAssignOp(op), a, b):
				final target = resolve(a, env);
				switch target {
					case Field(VStringBuf(buf, _), "b") if (op == OpAdd):
						// JavaScript inlines StringBuf.add in vector joins.
						buf.add(render(run(b, env), this));
						VNull;
					default:
						final old:Value = read(this, target);
						write(target, binary(op, old, run(b, env), this));
				}
			// JS inlines the brackets around the native array method. The VM
			// already renders them, so consume the one compiler-generated pair.
			case TBinop(OpAdd, {
				expr: TBinop(OpAdd, {expr: TConst(TString("["))}, call = {
					expr: TCall({expr: TField({expr: TCast(_, null)}, FInstance(owner, _, method))}, [])
				})
			},
				{expr: TConst(TString("]"))}) if (typeName(owner.get()) == "Array"
					&& method.get().name == "toString"
					&& MacroInterpExprCodec.sameSpan(call.pos, e.pos)):
				run(call, env);
			case TBinop(op, a, b):
				final left = run(a, env);
				binary(op, left, run(b, env), this);
			case TIf(cond, yes, no):
				if (condition(run(cond, env))) run(yes, env) else if (no != null) run(no, env) else VNull;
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
				while (first || condition(run(cond, env))) {
					first = false;
					if (!loopBody(body, env))
						break;
				}
				VNull;
			case TFunction(fn): closure(fn, env);
			case TCall({expr: TIdent("trace")}, args) if (args.length > 0):
				final sink = host ?? throw new Unsupported("trace requires a macro host");
				final values = arguments(args, env);
				final message = [for (value in values) render(value, this)].join(",");
				spend(message.length);
				final position:MacroInterpPosInfos = MacroInterpExprCodec.unpackPosition(MacroInterpExprCodec.encodePosition(e.pos));
				sink.emitTrace(message, position);
				VNull;
			// Accept only the linked JS inliner's code-point intrinsic.
			case TCall({expr: TIdent("__define_feature__")}, [
				{expr: TConst(TString("String.fromCharCode"))},
				{expr: TCall({expr: TField(_, FStatic(owner, field))}, [{expr: TConst(TString("String.fromCodePoint({0})"))}, code])}
			]) if (typeName(owner.get()) == "js.Syntax" && field.get().name == "code"):
				VString(String.fromCharCode(integerArgument(run(code, env))));
			case TCall({expr: TIdent("__define_feature__")}, [{expr: TConst(TString(feature))}, inner]):
				MacroInterpJsIntrinsics.feature(this, env, feature, inner);
			case TCall({expr: TIdent(name = "encodeURIComponent" | "decodeURIComponent")}, [s]):
				call(MacroInterpStdlib.lookup("StringTools", name == "encodeURIComponent" ? "urlEncode" : "urlDecode"), [run(s, env)]);
			case TCall({expr: TField(_, FStatic(owner, field))}, [{expr: TField(cls, FAnon(proto))}])
				if (typeName(owner.get()) == "js.lib.Object" && field.get().name == "create" && proto.get().name == "prototype"):
				MacroInterpReflection.invoke(this, "createEmptyInstance", [run(cls, env)]);
			// Inlined fastCodeAt pairs the host's out-of-range marker with a self-inequality test.
			case TCall({expr: TField({expr: TCast(s, null)}, FAnon(f))}, [i]) if (f.get().name == "charCodeAt"):
				switch run(s, env) {
					case VString(text):
						final code:Value = MacroInterpAccess.charCode(text, run(i, env));
						code.match(VNull) ? VFloat(Math.NaN) : code;
					default: throw new Unsupported("Expected String");
				}
			// Macro-context reification builds opaque positions with this intrinsic.
			case TCall({expr: TIdent("$__mk_pos__")}, [file, min, max]):
				switch [run(file, env), run(min, env), run(max, env)] {
					case [VString(path), VInt(start), VInt(end)]: VPosition({file: path, min: start, max: end});
					default: throw new Unsupported("Invalid position arguments");
				}
			// JS lowers regex replacement to a string call on the input. Keep the
			// engine and its internal fields out of general member lookup.
			case TCall({expr: TField(input, FAnon(method))}, [{expr: TField(rx, FInstance(owner, _, field))}, by])
				if (method.get().name == "replace" && typeName(owner.get()) == "EReg" && field.get().name == "r"):
				final subject = run(input, env);
				switch run(rx, env) {
					case value = VEReg(r): MacroInterpRegex.method(this, value, r, "replace", [subject, run(by, env)]);
					default: throw new Unsupported("Expected EReg");
				}
			case TCall({expr: TField(input, FAnon(method))}, [{expr: TField(_, FStatic(owner, field))}, {expr: TConst(TString("\\$&"))}])
				if (method.get().name == "replace" && typeName(owner.get()) == "EReg" && field.get().name == "escapeRe"):
				MacroInterpRegex.escapeString(this, [run(input, env)]);
			case TCall(fn, args):
				final callee = run(fn, env);
				call(callee, arguments(args, env));
			case TReturn(x): throw new MacroInterpControl(ReturnSignal(x == null ? VNull : run(x, env)));
			case TBreak: throw new MacroInterpControl(BreakSignal);
			case TContinue: throw new MacroInterpControl(ContinueSignal);
			case TThrow(x): throw MacroInterpControl.ThrowSignal(MacroInterpExceptions.throwValue(x, run(x, env)));
			case TTry(body, catches):
				final value = try {
					return run(body, env);
				} catch (signal:MacroInterpControl) {
					switch signal.kind {
						case ThrowSignal(v): v;
						default: throw signal;
					}
				}
				for (handler in catches) {
					final caught = catchValue(this, handler.v.t, value);
					if (caught == null)
						continue;
					final scope = new MacroInterpEnv(env);
					scope.bind(handler.v.id, caught);
					return run(handler.expr, scope);
				}
				throw MacroInterpControl.ThrowSignal(value);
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
					case VEnum(_, _, index, _, _): VInt(index);
					case VNull: throw MacroInterpControl.ThrowSignal(VString("Null Access"));
					default: throw new Unsupported("TEnumIndex requires an enum");
				}
			case TEnumParameter(x, field, index): switch run(x, env) {
					case VEnum(_, name, _, args, _) if (name == field.name && index >= 0): index < args.length ? args[index] : VNull;
					default: throw new Unsupported("Invalid TEnumParameter for " + field.name);
				}
			default: throw new Unsupported("Unsupported typed expression " + e.expr.getName());
		}
	}

	/** Both the upstream inliner and local declarations can erase Rest.of.
		Only the destination type distinguishes that conversion from an array element. */
	function asDeclared(value:Value, type:Type):Value {
		return switch value {
			case VArray(items, id) if (isRest(type)): VRest(items, id);
			default: value;
		}
	}

	/** Spread is legal only in argument position. Evaluate each operand once,
		after the callee, and account for the slots before copying them. */
	function arguments(nodes:Array<TypedExpr>, env:MacroInterpEnv):Array<Value> {
		final values = new Array<Value>();
		for (node in nodes)
			switch node.expr {
				case TUnop(OpSpread, false, operand):
					spend(1);
					switch run(operand, env) {
						case VArray(items, _) | VRest(items, _):
							spend(items.length);
							for (item in items)
								values.push(item);
						default: throw new Unsupported("Expected Array or Rest spread");
					}
				default:
					values.push(run(node, env));
			}
		return values;
	}

	function loopBody(body:TypedExpr, env:MacroInterpEnv):Bool {
		try {
			run(body, env);
			return true;
		} catch (signal:MacroInterpControl) {
			return switch signal.kind {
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
			// The JS typer inlines Bytes.get and set as indexing the
			// backing storage. Bind the byte once for compound updates.
			case TArray({expr: TField(base, FInstance(owner, _, field))}, index) if (typeName(owner.get()) == "haxe.io.Bytes"
				&& field.get().name == "b"):
				switch run(base, env) {
					case VBytes(b, _):
						Byte(b, integer(run(index, env)));
					default: throw new Unsupported("Expected Bytes");
				}
			// JS inlines both reads and writes through the map storage.
			case TArray({expr: TField(base, FInstance(owner, _, field))}, index)
				if (field.get().name == "h" && ["haxe.ds.StringMap", "haxe.ds.IntMap"].contains(typeName(owner.get()))):
				MapIndex(run(base, env), run(index, env));
			case TArray(base, index): switch run(base, env) {
					case map = VIntMap(_, _) | VStringMap(_, _) | VKeyMap(_): MapIndex(map, run(index, env));
					case VArray(items, _): Index(items, integerArgument(run(index, env)));
					case VRest(items, _): RestIndex(items, integer(run(index, env)));
					case VVector(vector): VectorIndex(vector, integer(run(index, env)));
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
			case Byte(b, i):
				MacroInterpByteStreams.writeByte(b, i, integer(value));
			case Index(items, i):
				if (i < 0)
					throw MacroInterpControl.ThrowSignal(VString('Negative array index: $i'));
				if (i > items.length) {
					spend(i - items.length);
					while (items.length < i)
						items.push(VNull);
				}
				items[i] = value;
			case VectorIndex(vector, i):
				vector.set(i, value);
			case MapIndex(map, key):
				MacroInterpCollections.container(this, map, "set", [key, value]);
			case Field(VStack(stack), "head"):
				stack.head = value;
			case Field(VCell(fields, _), name):
				fields.set(name, value);
			case Field(VClass("haxe.Serializer"), "USE_CACHE"):
				program.serializerCache = boolean(value);
			case Field(VClass("haxe.Serializer"), "USE_ENUM_INDEX"):
				program.serializerEnumIndex = boolean(value);
			case Field(VSerializer(s), "useCache"):
				s.useCache = boolean(value);
			case Field(VSerializer(s), "useEnumIndex"):
				s.useEnumIndex = boolean(value);
			case Field(VCrc32(c), "crc"):
				@:privateAccess c.crc = integer(value);
			case Field(VInt64(c), "high"):
				c.high = integer(value) | 0;
				return VInt(c.high);
			case Field(VInt64(c), "low"):
				c.low = integer(value) | 0;
				return VInt(c.low);
			case Field(VXml(x), name):
				MacroInterpXml.write(x, name, value);
			case Field(VInput(input), "position"):
				input.seek(integer(value));
			case Field(VInput(input), "bigEndian"):
				input.bigEndian = boolean(value);
			case Field(VOutput(output), "bigEndian") if (!output.buffer):
				output.data.bigEndian = boolean(value);
			case Field(VArray(items, _), "length"):
				// The JavaScript typer lowers resize to a length assignment.
				MacroInterpCollections.resize(this, items, integer(value));
			case Field(VClass(cls), name) if (program.find(cls)?.statics.exists(name)):
				program.find(cls).statics.set(name, value);
			case Field(VMacroError(e), "pos"):
				if (!value.match(VNull))
					MacroInterpExprCodec.unpackPosition(value);
				e.position = value;
			case Field(VMacroError(e), "childErrors"):
				switch value {
					case VNull:
					case VArray(items, _):
						spend(items.length);
						for (child in items)
							if (!child.match(VMacroError(_) | VNull))
								throw new Unsupported("Expected a child error");
					default: throw new Unsupported("Expected an error array");
				}
				e.childErrors = value;
			case Field(receiver = VInstance(_, fields, _, _), name) if (!fields.exists(name)
				&& compatible(receiver, VClass("haxe.Exception"))):
				throw new Unsupported('Unknown exception field $name');
			case Field(VInstance(_, fields, _, _) | VObject(fields, _), name):
				fields.set(name, value);
			default:
				throw new Unsupported("Invalid write target");
		}
		return value;
	}

	/** A deferred event is a fresh entry. A host that fires synchronously must
		share the active call's remaining budget and depth. */
	function callback(fn:Value, args:Array<Value>):Value {
		return entry(() -> {
			spend(1);
			return call(fn, args);
		});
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
			case VSuper(receiver, base, _):
				final ctor = base.prepareConstructor(this, receiver);
				ctor == null ? VNull : invoke(ctor, args);
			case VBoundMethod(receiver, owner, fn, _):
				invoke(closure(fn, new MacroInterpEnv(null, receiver, owner)), args);
			case VClosure(params, body, captured, _):
				final frame = new MacroInterpEnv(captured);
				for (i in 0...params.length) {
					final p = params[i];
					if (p.isRest) {
						// Eval already packed its tail. An ordinary array can itself be one element.
						if (args.length == i + 1 && args[i].match(VRest(_, _))) {
							frame.bind(p.id, args[i]);
							continue;
						}
						if (args.length > i)
							spend(args.length - i);
						frame.bind(p.id, restValue(args.slice(i)));
						continue;
					}
					var value = args[i] ?? VNull;
					if (value.match(VNull) && p.defaultValue != null)
						value = run(p.defaultValue, frame);
					frame.bind(p.id, value);
				}
				try {
					run(body, frame);
					VNull;
				} catch (signal:MacroInterpControl) {
					switch signal.kind {
						case ReturnSignal(value): value;
						default: throw signal;
					}
				}
			default: throw new Unsupported("Cannot call " + fn.getName());
		}
	}
}

private function closure(fn:TFunc, env:MacroInterpEnv):Value {
	final params = [
		for (i => a in fn.args)
			{
				id: a.v.id,
				name: a.v.name,
				defaultValue: a.value,
				isRest: i == fn.args.length - 1 && isRest(a.v.t)
			}
	];
	return VClosure(params, fn.expr, env, new MacroInterpIdentity());
}
