package hxhxmacrointerp;

import haxe.macro.Expr;
import hxhxmacrointerp.MacroInterpValue as Value;
import hxhxmacrointerp.MacroInterpUnsupportedError as Unsupported;

typedef MacroInterpSessionOptions = {
	/** Each request needs a new host, including its callback queues and diagnostics. */
	final ?makeHost:() -> MacroInterpHostApi;

	final ?maxSteps:Int;
	final ?maxCallDepth:Int;
}

/** One compiler request. Only the typed declarations are shared across resets.
	The caller supplies each lifecycle boundary and each newly typed batch.
	Every invocation sees the same initialized classes and the same host. */
class MacroInterpSession {
	final loader:MacroInterpLoader;
	final options:MacroInterpSessionOptions;

	public var program(default, null):MacroInterpProgram;
	public var host(default, null):MacroInterpHostApi;

	var vm:MacroTypedExprInterp;

	public function new(loader:MacroInterpLoader, ?options:MacroInterpSessionOptions) {
		this.loader = loader;
		this.options = options ?? {};
		reset();
	}

	public function reset():Void {
		final fresh = loader.load();
		final next = options.makeHost == null ? new MacroInterpMemoryHost() : options.makeHost();
		if (next == null || next == host)
			throw new Unsupported("A macro request requires a fresh host");
		program = fresh;
		host = next;
		vm = new MacroTypedExprInterp(program, options.maxSteps, options.maxCallDepth, host);
	}

	public function runInitMacro(classPath:String, methodName:String, args:Array<Value>):Value
		return vm.enterStatic(classPath, methodName, args);

	/** A null result leaves the compiler's original fields intact. Decode the
		result after leaving the scope so invalid syntax cannot leak build state. */
	public function runBuildMacro(classPath:String, methodName:String, buildFields:Array<Value>, localClass:Value, ?args:Array<Value>):Null<Array<Field>> {
		final result = vm.entry(() -> host.withBuildContext(buildFields, localClass, () -> vm.enterStatic(classPath, methodName, args ?? [])));
		return switch result {
			case VNull: null;
			case VArray(fields, _):
				vm.spend(fields.length);
				final reader = new MacroInterpExprReader(vm);
				[for (f in fields) reader.field(f)];
			default: throw new Unsupported("Expected build fields or null");
		}
	}

	public function runExprMacro(classPath:String, methodName:String, exprArgs:Array<Value>):Expr
		return new MacroInterpExprReader(vm).expr(vm.enterStatic(classPath, methodName, exprArgs));

	/** A null result allows the compiler to continue normal missing-type handling. */
	public function runTypeNotFound(name:String):Null<TypeDefinition> {
		// A host can also supply a definition without entering an interpreted callback.
		if (vm.callDepth == 0)
			vm.remaining = vm.maxSteps;
		final result = host.fireTypeNotFound(name);
		return result.match(VNull) ? null : new MacroInterpExprReader(vm).typeDefinition(result);
	}

	public function runAfterInitMacros():Void
		host.fireAfterInitMacros();

	public function runAfterTyping(moduleTypes:Array<Value>):Void
		host.fireAfterTyping(moduleTypes);

	/** A recoverable diagnostic still permits generation callbacks. Only
		successful output may trigger the after-generation phase. */
	public function runGenerate(types:Array<Value>):Void {
		if (!vm.reportedFatalError)
			host.fireGenerate(types);
	}

	public function runAfterGenerate():Void {
		if (!vm.reportedError && !vm.reportedFatalError)
			host.fireAfterGenerate();
	}
}
