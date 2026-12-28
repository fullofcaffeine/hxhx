package hxhx.macro;

import haxe.macro.Expr;
import hxhx.macro.ExprMacroDispatch;
import hxhx.macro.MacroRuntimeSession.BuildMacroCallContext;
import hxhx.macro.ProjectMacroArguments.ProjectMacroArgument;
import hxhxmacrointerp.MacroInterpExprCodec.encodeExpr;
import hxhxmacrointerp.MacroInterpExprCodec.decodeField;
import hxhx.macro.HxhxMacroInterpScope.atCall;
import hxhx.macro.HxhxMacroInterpHost.HookBatch;
import hxhxmacrohost.MacroDeclarationPlugin;
import hxhxmacrointerp.MacroInterpSession;
import hxhxmacrointerp.MacroInterpValue as Value;
import backend.ocaml.Stage3OcamlMacroPluginEntry;
import hxhx.macro.HxhxMacroInterpHost.InterpCallSite;

/** One VM and one compiler adapter for a single compilation request. */
class HxhxMacroInterpRunner {
	public final host:HxhxMacroInterpHost;

	final program:HxhxMacroInterpProgramLoader;
	final session:MacroInterpSession;
	var closed = false;

	public function new(index:TyperIndex, loader:Null<ModuleLoader>, modules:Array<String>, ?classPaths:Array<String>) {
		host = new HxhxMacroInterpHost(classPaths ?? []);
		program = new HxhxMacroInterpProgramLoader(index, loader, modules);
		session = program.session(host);
		host.attach(session);
	}

	public function hasDeclaration(key:String):Bool
		return program.find(key) != null;

	public function extend(index:TyperIndex, loader:ModuleLoader, modules:Array<String>, include:ResolvedModule->Bool):Void {
		if (closed)
			throw "Closed macro interpreter request";
		program.extend(index, loader, modules, include, session, host);
	}

	/** CLI Compiler calls use exactly the interpreter's compiler API and
		literal decoder. They need neither a project declaration nor a worker. */
	public function runCompilerCall(method:String, arguments:Array<ExprDef>):String {
		return invoke({file: "<--macro>"}, () -> {
			final vm = @:privateAccess session.vm;
			final args = [for (arg in arguments) constant(arg)];
			@:privateAccess vm.entry(() -> hxhxmacrointerp.MacroInterpMacroApi.invoke(vm, "haxe.macro.Compiler", method, args));
			return "ok";
		});
	}

	static function constant(def:ExprDef, ?type:String):Value
		return switch def {
			case EConst(CString(s, _)): VString(s);
			// Eval preserves an Int payload even inside VFloat unless it is
			// converted numerically. The binder supplies decimal text.
			case EConst(CInt(n, null)) if (type == "Float" || type == "Null<Float>"): VFloat(Std.parseFloat(n));
			case EConst(CInt(n, null)): VInt(Std.parseInt(n) ?? throw "Invalid integer " + n);
			case EConst(CFloat(n, null)): VFloat(Std.parseFloat(n));
			case EConst(CIdent("true")): VBool(true);
			case EConst(CIdent("false")): VBool(false);
			case EConst(CIdent("null")): VNull;
			case EArrayDecl(items):
				final element = type == "Array<Float>" || type == "Null<Array<Float>>" ? "Float" : null;
				VArray([for (e in items) constant(e.expr, element)]);
			case EObjectDecl(fields): VObject([for (f in fields) f.field => constant(f.expr.expr)]);
			default: throw "Expected a macro constant";
		}

	function invoke<T>(site:InterpCallSite, body:() -> T):T {
		if (closed)
			throw "Closed macro interpreter request";
		return host.invoke(site, body);
	}

	/** Reuse the project's existing declaration and constant checks, without
		emitting a plugin or ever evaluating the CLI arguments as code. */
	public function runInitDeclaration(key:String, arguments:Array<ExprDef>, filePath:String = "<--macro>", ?typer:MacroCallTyper):String {
		return atCall('$filePath: init macro $key: ', () -> {
			final decl = program.find(key) ?? throw 'Missing init macro $key';
			return invoke({file: filePath, typer: typer}, () -> {
				final signature = Stage3OcamlMacroPluginEntry.initSignature(key, decl.source);
				if (arguments.length != signature.parameters.length)
					throw 'Invalid argument count for $key';
				final args:Array<Value> = [
					for (i => def in arguments) {
						final arg:Expr = {expr: def, pos: host.adapter.currentPos()};
						switch signature.parameters[i] {
							case ConstantParameter("String", _):
								VString(MacroDeclarationPlugin.stringArgument(arg));
							case ConstantParameter("Int", _):
								VInt(MacroDeclarationPlugin.intArgument(arg));
							case ConstantParameter("Float", _):
								VFloat(MacroDeclarationPlugin.floatArgument(arg));
							case ConstantParameter("Bool", _):
								VBool(MacroDeclarationPlugin.boolArgument(arg));
							default:
								throw 'Unsupported init parameter for $key';
						}
					}
				];
				final result = session.runInitMacro(decl.owner, decl.name, args);
				return switch [signature.returnKind, result] {
					case [StringReturn, VString(s)]: s;
					case [StringReturn, VNull]: "";
					case [VoidReturn, _]: "ok";
					default: throw 'Expected String from $key';
				}
			});
		});
	}

	/** The binder decides which arguments are syntax. In particular, a
		variadic syntax parameter is a VM array of expressions. */
	static function values(bound:Array<ProjectMacroArgument>, file:String, parameters:Array<MacroPluginParameter>, export:(HxExpr, Int) -> Expr):Array<Value> {
		return [
			for (i => arg in bound)
				switch arg {
					case Syntax(e):
						encodeExpr(export(e, i));
					case SyntaxArray(items):
						VArray([for (offset => e in items) encodeExpr(export(e, i + offset))]);
					case Constant(EConst(CIdent(name))) if (name == MacroDeclarationPlugin.OMITTED_DEFAULT_SENTINEL):
						VNull;
					// The binder uses a null literal for both omitted constants and
					// omitted syntax. Only the latter receives an expression node.
					case Constant(def = EConst(CIdent("null"))) if (parameters[i].match(SyntaxParameter(_, _))):
						encodeExpr({expr: def, pos: {file: file, min: 0, max: 0}});
					case Constant(def):
						switch parameters[i] {
							case ConstantParameter(t, _): constant(def, t);
							default: throw "Expected a constant parameter";
						}
				}
		];
	}

	public function runBuildDeclaration(key:String, arguments:Array<HxExpr>, site:BuildMacroCallContext):Null<Array<Field>> {
		return atCall('${site.filePath}: build macro $key: ', () -> {
			final decl = program.find(key) ?? throw 'Missing build macro $key';
			final source = site.declaration ?? decl.source;
			if (site.typer == null || (site.typer.buildFields == null && site.typer.buildTargetClass == null))
				throw 'No build target for $key';
			final bound = ProjectMacroArguments.bindBuild(key, source, arguments ?? [], site.filePath);
			final exporter = new MacroSyntaxExport(new MacroSyntaxPositions(site.filePath));
			return invoke({file: site.filePath, anchor: site.anchor, typer: site.typer}, () -> {
				final pos:Position = host.adapter.currentPos();
				final args = values(bound, site.filePath, Stage3OcamlMacroPluginEntry.buildParameters(key, source), (e, _) -> exporter.quotation(e, pos));
				// Build queries must always reach the innermost compiler frame.
				return switch session.runInitMacro(decl.owner, decl.name, args) {
					case VNull: null;
					case VArray(fields): [for (field in fields) host.expandField(decodeField(field))];
					default: throw "Expected build fields or null";
				};
			});
		});
	}

	/** The type-use frame supplies constructor arguments and live fields
		through buildTargetClass. Enter directly so session.runBuildMacro's
		field snapshot cannot shadow that frame. Expand stored syntax before exit. */
	public function runGenericBuildDeclaration(key:String, arguments:Array<HxExpr>, site:BuildMacroCallContext):Null<ComplexType> {
		return atCall('${site.filePath}: genericBuild macro $key: ', () -> {
			final decl = program.find(key) ?? throw 'Missing genericBuild macro $key';
			final source = site.declaration ?? decl.source;
			final bound = ProjectMacroArguments.bindGenericBuild(key, source, arguments ?? [], site.filePath);
			final exporter = new MacroSyntaxExport(new MacroSyntaxPositions(site.filePath));
			return invoke({
				file: site.filePath,
				anchor: site.anchor,
				typer: site.typer,
				arguments: site.typer?.callArguments
			}, () -> {
				final pos = host.adapter.currentPos();
				final args = values(bound, site.filePath, Stage3OcamlMacroPluginEntry.genericBuildParameters(key, source),
					(e, _) -> exporter.quotation(e, pos));
				return switch session.runInitMacro(decl.owner, decl.name, args) {
					case VNull: null;
					case value: host.expandComplex(value);
				};
			});
		});
	}

	public function expandSelected(request:ExprMacroDispatchRequest):ExprMacroDispatchResult {
		final selected = request.getDeclaration();
		final key = selected.getOwner().getCanonicalName() + "." + selected.getSignature().getName();
		final decl = program.find(key);
		if (decl == null)
			return Unavailable("No interpreted macro declaration " + key);
		final file = request.getFilePath();
		return atCall('$file: expression macro $key: ', () -> {
			final arguments = request.getArguments();
			final source = selected.getSourceDeclaration();
			final bound = ProjectMacroArguments.bind(key, source, arguments, file);
			final positions = new MacroSyntaxPositions(file);
			final exporter = new MacroSyntaxExport(positions);
			final range = request.getCallRange();
			final args = values(bound, file, Stage3OcamlMacroPluginEntry.parameters(key, source), (e, i) -> exporter.argument(e, i, range));
			if (positions.getAnchor() == null && range != null && !range.isUnknown())
				positions.exportRange(range);
			final result = invoke({
				file: file,
				anchor: positions.getAnchor(),
				typer: request.getTyper(),
				arguments: arguments
			}, () -> host.expand(session.runExprMacro(decl.owner, decl.name, args)));
			return ExprMacroDispatchResult.Expanded(new MacroSyntaxImport(positions).result(result));
		});
	}

	public function runHook(kind:String, id:Int, ?batch:HookBatch):Void {
		if (closed)
			throw "Closed macro interpreter request";
		host.runHook(kind, id, batch);
	}

	public function runTypeNotFoundHook(id:Int, typePath:String):Bool {
		if (closed)
			throw "Closed macro interpreter request";
		return host.runTypeNotFoundHook(id, typePath);
	}

	public function runAfterInitMacros():Void {
		if (closed)
			throw "Closed macro interpreter request";
		host.runAfterInitMacros();
	}

	/** Accept project init calls and structured macro dispatch. Native
		artifacts and text-only expressions cannot enter the interpreter. */
	public function asMacroRuntimeSession(?runtime:HxhxMacroInterpRuntime):MacroRuntimeSession {
		function rejectPlugin(path:String, id:String):Array<String>
			throw "Native plugin loading is unavailable in the interpreter";
		return {
			interp: runtime,
			bindHookProgram: runtime == null ? null : (modules, index, loader) -> {
				runtime.builtins.bindHookProgram(modules, index, loader);
				runtime.bindProject(index, loader, modules);
			},
			run: expr -> runtime != null ? runtime.run(expr) : switch InitMacroCallParser.parse(expr) {
				case ProjectCall(key, args): runInitDeclaration(key, args);
				case Unsupported(reason): throw reason;
				case Builtin(_): throw "Expected a project init macro";
			},
			runHook: (kind, id) -> {
				if (runtime != null && id >= 0)
					runtime.builtins.runHook(kind, id);
				else
					runHook(kind, id);
			},
			runTypeNotFoundHook: runTypeNotFoundHook,
			expandExpr: expr -> runtime != null ? runtime.builtins.expandExpr(expr) : throw "Use selected expression macro dispatch",
			expandSelected: expandSelected,
			loadProjectMacroPlugin: rejectPlugin,
			loadInitMacroPlugin: rejectPlugin,
			runInitDeclaration: (key, args) -> {
				if (runtime != null)
					runtime.ensure([key], "init");
				return runInitDeclaration(key, args);
			},
			runBuildDeclaration: runBuildDeclaration,
			runGenericBuildDeclaration: runGenericBuildDeclaration,
			close: () -> {
				closed = true;
				host.close();
				if (runtime != null)
					runtime.builtins.close();
			}
		};
	}
}
