package hxhxmacrointerp;

import haxe.ds.StringMap;
import haxe.macro.Type;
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

	final source:Null<ClassType>;
	final methods = new StringMap<TFunc>();
	final fields:Array<ClassField> = [];
	var state = Uninitialized;

	/** Only the two exception primitives omit a typed declaration. */
	@:allow(hxhxmacrointerp.MacroInterpProgram)
	function new(name:String, base:Null<MacroInterpClass>, ?source:ClassType) {
		this.source = source;
		this.name = name;
		this.base = base;
		if (source == null) {
			state = Ready;
			return;
		}
		for (f in source.fields.get().concat(source.constructor == null ? [] : [source.constructor.get()])) {
			switch f.kind {
				case FVar(_, _):
					fields.push(f);
				case FMethod(_):
					switch f.expr()?.expr {
						case TFunction(fn): methods.set(f.name, fn);
						default: throw new Unsupported('Missing body for $name.${f.name}');
					}
			}
		}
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
		state = Uninitialized;
	}

	/** Publish methods and empty slots before any initializer can reenter the class. */
	function initializeStatics(vm:MacroTypedExprInterp) {
		final env = new MacroInterpEnv();
		final vars = [];
		for (f in source.statics.get()) {
			switch f.kind {
				case FMethod(_):
					final expr = f.expr();
					if (expr == null)
						throw new Unsupported('Missing body for $name.${f.name}');
					statics.set(f.name, vm.run(expr, env));
				case FVar(_, _):
					statics.set(f.name, VNull);
					vars.push(f);
			}
		}
		for (f in vars) {
			final expr = f.expr();
			if (expr != null)
				statics.set(f.name, vm.run(expr, env));
		}
		if (source.init != null) {
			final init = vm.run(source.init, env);
			if (source.init.expr.match(TFunction(_)))
				vm.call(init, []);
		} else if (statics.exists("__init__"))
			vm.call(statics.get("__init__"), []);
	}

	public function bind(receiver:Value, field:String):Null<Value> {
		if (source == null)
			return MacroInterpExceptions.member(receiver, field);
		final fn = methods.get(field);
		return fn != null ? VBoundMethod(receiver, this, fn) : base?.bind(receiver, field);
	}

	/** At macro typing time Haxe 4.3.7 still exposes initializers on fields.
		Run each class's expressions at its own constructor entry in reverse
		declaration order to match upstream Haxe 4.3.7 field-initializer order.
		An explicit super() enters the base later, while a missing constructor
		forwards now. Fields without expressions retain values written before super(). */
	public function prepareConstructor(vm:MacroTypedExprInterp, receiver:Value):Null<Value> {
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
		return ctor == null ? base?.prepareConstructor(vm, receiver) : VBoundMethod(receiver, this, ctor);
	}

	public function create(vm:MacroTypedExprInterp, args:Array<Value>):Value {
		initialize(vm);
		final receiver = VInstance(this, new StringMap());
		final ctor = prepareConstructor(vm, receiver);
		if (ctor != null)
			vm.call(ctor, args);
		return receiver;
	}
}
