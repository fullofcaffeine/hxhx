package hxhxmacrointerp;

import haxe.ds.StringMap;
import haxe.macro.Type;
import hxhxmacrointerp.MacroInterpAlloc;
import hxhxmacrointerp.MacroInterpValue.MacroInterpIdentity;
import hxhxmacrointerp.MacroInterpValue as Value;
import hxhxmacrointerp.MacroInterpUnsupportedError as Unsupported;

private enum InitState {
	Uninitialized;
	Running;
	Ready;
}

/** One definition per program. A method retains its declaring class even when
	invoked on a descendant, so nested functions can resolve both this and super. */
class MacroInterpClass {
	public final name:String;
	public final base:Null<MacroInterpClass>;
	public final statics = new StringMap<Value>();

	/** Macro bodies are compiler entry points. A static read by interpreted
		code must fail only when reached, even in a shared target module. */
	@:allow(hxhxmacrointerp.MacroTypedExprInterp)
	final macroEntries = new StringMap<Value>();

	final source:Null<ClassType>;
	final interfaces = new StringMap<Bool>();
	final excludedBase:Bool;
	final methods = new StringMap<Null<TFunc>>();
	final fields:Array<ClassField> = [];
	var state = Uninitialized;

	/** Excluded ancestors contribute their nominal links, but never retain
		a declaration from which methods or initializers could be loaded. */
	@:allow(hxhxmacrointerp.MacroInterpProgram)
	function new(name:String, base:Null<MacroInterpClass>, ?source:ClassType, excludedBase:Bool = false) {
		this.excludedBase = excludedBase;
		this.source = excludedBase ? null : source;
		this.name = name;
		this.base = base;
		if (source != null)
			collectInterfaces(source);
		if (excludedBase && source != null)
			for (field in source.fields.get())
				if (field.kind.match(FMethod(_)))
					methods.set(field.name, null);
		if (this.source == null) {
			state = Ready;
			return;
		}
		for (f in source.fields.get().concat(source.constructor == null ? [] : [source.constructor.get()])) {
			switch f.kind {
				case FVar(_, _):
					if (physical(f, false))
						fields.push(f);
				case FMethod(_):
					methods.set(f.name, switch methodBody(f)?.expr {
						case TFunction(fn): fn;
						default: null;
					});
			}
		}
	}

	/** Computed accessors have methods but no storage. Eval also exposes
		static inline constants through class reflection. */
	static function physical(f:ClassField, statics:Bool):Bool {
		return switch f.kind {
			case FMethod(_): true;
			case FVar(AccNormal | AccNo | AccCtor, _) | FVar(_, AccNormal | AccNo | AccCtor): true;
			case FVar(AccInline, _): statics;
			case FVar(_, _): f.meta != null && f.meta.has(":isVar");
		}
	}

	function collectInterfaces(source:ClassType) {
		final pending = source.interfaces.copy();
		while (pending.length > 0) {
			final iface = pending.pop().t.get();
			final path = MacroInterpProgram.typeName(iface);
			if (!interfaces.exists(path)) {
				interfaces.set(path, true);
				for (parent in iface.interfaces)
					pending.push(parent);
			}
		}
	}

	function methodBody(f:ClassField):Null<TypedExpr> {
		if (source.isExtern || f.isExtern)
			return null;
		final body = f.expr();
		return body != null && body.expr.match(TFunction(_)) ? body : null;
	}

	/** An extern may be passed around as a method value. Only a call needs its body. */
	function unavailable(field:String):Value {
		final reason = 'Missing body for $name.$field';
		return VNative(field, (_, _) -> throw new Unsupported(reason));
	}

	public function implementsType(name:String):Bool
		return interfaces.exists(name);

	/** Instance listings need every ancestor's declaration. VM exceptions
		and excluded bases retain only nominal links, so a list would be
		incomplete. Static fields belong to the requested class alone. */
	public function names(statics:Bool):Array<String> {
		if (source == null)
			throw new Unsupported('Missing field declarations for $name');
		final result = statics || base == null ? [] : base.names(false);
		for (f in (statics ? source.statics : source.fields).get())
			if (physical(f, statics) && !result.contains(f.name))
				result.push(f.name);
		return result;
	}

	/** Recursive reads see the current slots. Only a complete initialization
		survives a later access, even when the caller catches a user throw.
		Every other class that completed while this class was running is also
		rolled back on failure so cyclic reads of discarded slots cannot stick. */
	public function initialize(vm:MacroTypedExprInterp) {
		if (state != Uninitialized)
			return;
		base?.initialize(vm);
		// A base initializer can itself trigger this class.
		if (state != Uninitialized)
			return;
		final mark = vm.initCompleted.length;
		vm.initDepth++;
		state = Running;
		try {
			initializeStatics(vm);
			state = Ready;
			vm.initDepth--;
			if (vm.initDepth == 0)
				vm.initCompleted.resize(0);
			else
				vm.initCompleted.push(this);
		} catch (signal:MacroInterpControl) {
			rollbackInit(vm, mark);
			throw signal;
		} catch (error:haxe.Exception) {
			rollbackInit(vm, mark);
			throw error;
		}
	}

	function rollbackInit(vm:MacroTypedExprInterp, mark:Int) {
		vm.initDepth--;
		resetStatics();
		while (vm.initCompleted.length > mark)
			vm.initCompleted.pop().resetStatics();
	}

	function resetStatics() {
		statics.clear();
		macroEntries.clear();
		state = Uninitialized;
	}

	/** Publish methods and empty slots before any initializer can reenter the class. */
	function initializeStatics(vm:MacroTypedExprInterp) {
		final env = new MacroInterpEnv();
		final vars = [];
		for (f in source.statics.get()) {
			switch f.kind {
				case FMethod(kind):
					final expr = methodBody(f);
					final method = expr == null ? unavailable(f.name) : vm.run(expr, env);
					if (kind == MethMacro) {
						macroEntries.set(f.name, method);
						statics.set(f.name, VUnsupportedField('macro-in-macro: macro code cannot call $name.${f.name}'));
					} else
						statics.set(f.name, method);
				case FVar(_, _):
					if (!physical(f, true))
						continue;
					if (source.isExtern || f.isExtern) {
						statics.set(f.name, VUnsupportedField('Missing value for $name.${f.name}'));
					} else {
						statics.set(f.name, VNull);
						vars.push(f);
					}
			}
		}
		for (f in vars) {
			final expr = f.expr();
			if (expr != null)
				statics.set(f.name, vm.run(expr, env));
		}
		if (source.isExtern)
			return;
		if (source.init != null) {
			final init = vm.run(source.init, env);
			if (source.init.expr.match(TFunction(_)))
				vm.call(init, []);
		} else if (statics.exists("__init__"))
			vm.call(statics.get("__init__"), []);
	}

	public function bind(receiver:Value, field:String):Null<Value> {
		if (methods.exists(field) && methods.get(field) == null)
			return unavailable(field);
		if (excludedBase)
			return base?.bind(receiver, field);
		if (source == null)
			return MacroInterpExceptions.member(receiver, field);
		final fn = methods.get(field);
		return fn != null ? VBoundMethod(receiver, this, fn, new MacroInterpIdentity()) : base?.bind(receiver, field);
	}

	/** At macro typing time Haxe 4.3.7 still exposes initializers on fields.
		Run each class's expressions at its own constructor entry in reverse
		declaration order to match upstream Haxe 4.3.7 field-initializer order.
		An explicit super() enters the base later, while a missing constructor
		forwards now. Fields without expressions retain values written before super(). */
	public function prepareConstructor(vm:MacroTypedExprInterp, receiver:Value):Null<Value> {
		if (!instantiable(true) || (methods.exists("new") && methods.get("new") == null))
			throw new Unsupported('Cannot construct $name');
		if (source == null)
			return VNative(name, (runtime, args) -> MacroInterpExceptions.initialize(runtime, receiver, name, args));
		final env = new MacroInterpEnv(null, receiver, this);
		var index = fields.length;
		while (index > 0) {
			final f = fields[--index];
			final expr = f.expr();
			if (expr != null)
				vm.write(Field(receiver, f.name), vm.run(expr, env));
		}
		final ctor = methods.get("new");
		return ctor == null ? base?.prepareConstructor(vm, receiver) : VBoundMethod(receiver, this, ctor, new MacroInterpIdentity());
	}

	function instantiable(asBase:Bool = false):Bool
		return !excludedBase && (source == null || (!source.isExtern && !source.isInterface && (asBase || !source.isAbstract)));

	function slots(vm:MacroTypedExprInterp, values:StringMap<Value>) {
		base?.slots(vm, values);
		vm.spend(fields.length);
		for (field in fields)
			values.set(field.name, VNull);
	}

	/** Allocate the whole instance before running any constructor. A later
		super call must not clear a slot already written by the descendant. */
	public function empty(vm:MacroTypedExprInterp, ?storage:StringMap<Value>):Value {
		if (!instantiable())
			throw MacroInterpControl.ThrowSignal(VString('Cannot construct $name'));
		initialize(vm);
		final values = storage ?? new StringMap<Value>();
		slots(vm, values);
		return instanceValue(this, values);
	}

	public function create(vm:MacroTypedExprInterp, args:Array<Value>):Value {
		if (!instantiable())
			throw new Unsupported('Cannot construct $name');
		final receiver = empty(vm);
		final ctor = prepareConstructor(vm, receiver);
		if (ctor != null)
			vm.call(ctor, args);
		return receiver;
	}
}
