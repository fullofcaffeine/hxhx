package hxhx.macro;

import haxe.macro.Type;
import hxhxmacrohost.MacroContextWire;
import hxhx.macro.MacroContextHostServices.MacroContextServices;
import hxhx.macro.HxhxMacroInterpScope.protect;
import hxhx.macro.HxhxMacroInterpScope.scoped;
import hxhxmacrohost.MacroTypeWire;
import hxhxmacrohost.MacroSyntaxWire.MacroSyntaxWireReader;
import hxhxmacrointerp.MacroInterpProgram.typeName;
import hxhxmacrointerp.MacroInterpLoader;
import hxhxmacrointerp.MacroInterpSession;

typedef InterpDeclaration = {
	final owner:String;
	final name:String;
	final source:HxFunctionDecl;
}

private typedef FieldInitializer = {
	final expression:HxExpr;
	final expected:Null<TyType>;
}

/** Only explicitly selected macro modules supply executable code. Their
	methods go through the same delayed ClassField.expr reader as compiler
	queries, while the declaring module's macro context is still available. */
class HxhxMacroInterpProgramLoader {
	final declarations = new Map<String, InterpDeclaration>();
	final types:Array<Type> = [];
	final classes = new Map<String, Ref<ClassType>>();
	final declaringModules = new Map<String, String>();
	final loadedModules = new Map<String, Bool>();
	final references = new Array<String>();
	var compiler:Null<ClassType>;

	public function new(index:TyperIndex, loader:Null<ModuleLoader>, modules:Array<String>) {
		append(index, loader, modules);
	}

	/** Follow only executable references discovered while typing bodies. In
		particular, loading a signature from the standard library never makes
		its implementation executable in the VM. */
	function append(index:TyperIndex, loader:Null<ModuleLoader>, modules:Array<String>, ?include:ResolvedModule->Bool):Void {
		references.resize(0);
		for (path in modules)
			references.push(path);
		var cursor = 0;
		while (cursor < (include == null ? modules.length : references.length)) {
			final path = references[cursor++];
			if (loadedModules.exists(path))
				continue;
			final module = index.getRegisteredModule(path) ?? throw 'Unknown macro module $path';
			if (include != null && !include(module))
				continue;
			final owners = index.getDeclaredByModulePath(path);
			checkDeclarations(module, owners);
			loadedModules.set(path, true);
			for (info in owners)
				scoped(() -> {
					load(index, loader, module, info);
					return true;
				});
		}
		// The loader can visit a superclass before its own module in the batch.
		for (r in classes) {
			final cls = r.get();
			final parent = cls.superClass;
			if (parent != null) {
				final name = typeName(parent.t.get());
				if (!builtinException(name))
					parent.t = classes.get(name) ?? throw 'Missing macro superclass $name for ${cls.name}';
			}
		}
	}

	public function find(key:String):Null<InterpDeclaration>
		return declarations.get(key);

	/** These bases already have storage and methods in MacroInterpProgram. */
	static function builtinException(name:String):Bool
		return switch name {
			case "haxe.Exception" | "haxe.ValueException" | "haxe.exceptions.PosException" | "haxe.exceptions.NotImplementedException": true;
			default: false;
		}

	/** The index coalesces repeated headers by identity. Check the original
		declarations once per module so two source definitions cannot become one.
		Aliases share the type namespace but never reach load() as runtime owners. */
	function checkDeclarations(module:ResolvedModule, owners:Array<TyNominalInfo>):Void {
		final path = ResolvedModule.getModulePath(module);
		final decl = ResolvedModule.getParsed(module).getDecl();
		final aliases = HxModuleDecl.getTypedefs(decl);
		if (owners.length == 0 && aliases.length == 0)
			throw 'No typed declarations in macro module $path';
		final names = new Map<String, Bool>();
		function check(name:String) {
			if (names.exists(name))
				throw 'Duplicate macro type $name in $path';
			names.set(name, true);
		}
		for (cls in HxModuleDecl.getClasses(decl))
			check(HxClassDecl.getName(cls));
		final pack = HxModuleDecl.getPackagePath(decl);
		final prefix = pack.length == 0 ? "" : pack + ".";
		for (alias in aliases) {
			check(alias.getName());
			final scope = alias.getVisibility() == HxVisibility.Private ? "_" + path.split(".").pop() + "." : "";
			reserveName(prefix + scope + alias.getName(), path);
		}
	}

	/** The VM erases the module segment from secondary type names. */
	function reserve(t:BaseType):Void
		reserveName(typeName(t), t.module);

	function reserveName(name:String, path:String):Void {
		if (declaringModules.exists(name))
			throw 'Duplicate macro type $name in ${declaringModules.get(name)} and $path';
		declaringModules.set(name, path);
	}

	public function session(host:HxhxMacroInterpHost):MacroInterpSession {
		// Project generators can read and parse many files and trigger nested
		// builders. Keep one finite allowance across the entire entry, including
		// reentrant calls, without changing the standalone VM's default.
		final session = new MacroInterpSession(new MacroInterpLoader(types, t -> !builtinException(typeName(t))), {
			makeHost: () -> host.adapter,
			maxSteps: 2000000
		});
		bindCompiler(session, host);
		return session;
	}

	static function restoreMap<T>(target:Map<String, T>, snapshot:Map<String, T>):Void {
		target.clear();
		for (k => v in snapshot)
			target.set(k, v);
	}

	public function extend(index:TyperIndex, loader:ModuleLoader, modules:Array<String>, include:ResolvedModule->Bool, session:MacroInterpSession,
			host:HxhxMacroInterpHost):Void {
		final start = types.length;
		final prevCompiler = compiler;
		final prevLoaded = [for (k in loadedModules.keys()) k => true];
		final prevDeclaring = [for (k => v in declaringModules) k => v];
		final prevClasses = [for (k => v in classes) k => v];
		final prevDecls = [for (k => v in declarations) k => v];
		final prevParents = [for (k => r in classes) k => r.get().superClass?.t];
		protect(() -> {
			append(index, loader, modules, include);
			new MacroInterpLoader(types.slice(start), t -> !builtinException(typeName(t))).install(session.program);
			bindCompiler(session, host);
			return true;
		}, ok -> {
			if (!ok) {
				types.resize(start);
				compiler = prevCompiler;
				restoreMap(loadedModules, prevLoaded);
				restoreMap(declaringModules, prevDeclaring);
				restoreMap(classes, prevClasses);
				restoreMap(declarations, prevDecls);
				for (k => r in classes) {
					final parent = r.get().superClass;
					if (parent != null && prevParents.exists(k)) {
						final restored = prevParents.get(k);
						if (restored != null)
							parent.t = restored;
					}
				}
			}
		});
	}

	function bindCompiler(session:MacroInterpSession, host:HxhxMacroInterpHost):Void {
		// This extension belongs to the hxhx compiler, outside the portable VM.
		if (compiler != null)
			session.program.register(compiler, "emitOcamlModule", VBuiltin("Compiler.emitOcamlModule", args -> switch args {
				case [VString(name), VString(source)]:
					host.emitOcamlModule(name, source);
					VNull;
				default: throw "Compiler.emitOcamlModule expects a name and source";
			}));
	}

	function load(index:TyperIndex, loader:Null<ModuleLoader>, module:ResolvedModule, info:TyNominalInfo):Void {
		final file = ResolvedModule.getFilePath(module);
		final decl = ResolvedModule.getParsed(module).getDecl();
		final path = info.getModulePath();
		final pack = HxModuleDecl.getPackagePath(decl);
		final dirs = HxModuleDecl.getDirectives(decl);
		final owner = info.getFullName();
		final context = new TyperContext(index, file, path, pack, dirs, owner, loader, TyperStage.resolveModuleDirectives(dirs, pack, path, index, loader));
		final services = MacroContextHostServices.forCall(file, null, {context: context, loader: loader});
		final records = new ProgramRecords(owner, services, resolve);
		final wire = records.wire;
		final sourceType = wire.getType(owner);
		final t = switch sourceType {
			case TAbstract(abstractRef, _) if (info.getDeclarations().length > 0 || info.getFieldInfos().length > 0):
				reserve(abstractRef.get());
				// The public abstract record omits its implementation. Ask
				// the expression exporter for the same owner as FStatic.
				final writer = MacroContextWire.response();
				@:privateAccess new MacroTypedExprExport(services.types.typedExprExportHost(), writer, false, null).writeClassRef(info);
				final reader = MacroContextWire.value(writer.toString());
				final impl = @:privateAccess wire.classRef(reader);
				reader.finish();
				TInst(impl, []);
			default: sourceType;
		};
		switch t {
			case TEnum(ref, _):
				reserve(ref.get());
				types.push(t);
			case TAbstract(ref, _):
				reserve(ref.get());
				types.push(t);
			case TInst(ref, params):
				final cls = ref.get();
				reserve(cls);
				resolveAncestors(cls);
				TyperStage.prepareMacroFieldInference(context, loader);
				prepareFields(services.types, info, cls, module, wire);
				final classRef:Ref<ClassType> = {get: () -> cls, toString: ref.toString};
				classes.set(typeName(cls), classRef);
				types.push(TInst(classRef, params));
				// Count source implementations independently of the single field selected by the wire.
				if (info.getDeclarations().filter(d -> d.getImplementation() == d && !d.getIsStatic() && d.getSignature().getName() == "new").length > 1)
					throw 'Ambiguous macro declaration $owner.new';
				if (cls.constructor != null) {
					final field = cls.constructor.get();
					final constructor = member(owner, "new", () -> materialize(field, field.expr()));
					cls.constructor = {get: () -> constructor, toString: () -> "new"};
				}
				final abstractInfo = Std.downcast(info, TyAbstractInfo);
				for (d in info.getDeclarations()) {
					if (d.getImplementation() != d)
						continue;
					// The public abstract record exposes only statics. The VM also needs
					// the instance helpers selected by indexed reads and writes.
					if (abstractInfo != null && !d.getIsStatic() && abstractInfo.getIndexedDeclarations().contains(d))
						cls.fields.get().push(member(owner, d.getSignature().getName(), () -> readMethod(services, wire, info, d, cls.pos)));
					if (!d.getIsStatic())
						continue;
					final name = d.getSignature().getName();
					final key = owner + "." + name;
					if (declarations.exists(key))
						throw 'Ambiguous macro declaration $key';
					declarations.set(key, {owner: typeName(cls), name: name, source: d.getSourceDeclaration()});
				}
			default:
				throw 'Unsupported macro declaration $owner';
		}
		records.freeze();
	}

	/** Resolve the same nominal links that the VM traverses during registration. */
	function resolveAncestors(cls:ClassType):Void {
		if (cls.superClass != null)
			reference(cls.superClass.t.get());
		final pending = cls.interfaces.copy();
		final visited = new Map<String, Bool>();
		while (pending.length > 0) {
			final iface = pending.pop().t.get();
			if (visited.exists(typeName(iface)))
				continue;
			visited.set(typeName(iface), true);
			for (parent in iface.interfaces)
				pending.push(parent);
		}
	}

	/** Restore backing storage on the executable copy when the variable
		record omitted metadata. Field metadata has no writable host handle. */
	static function restoreIsVar(field:ClassField):Void {
		if (!field.meta.has(":isVar")) {
			final entries = field.meta.get();
			entries.push({name: ":isVar", params: [], pos: field.pos});
			final meta = new hxhxmacrohost.MacroTypeMetaAccess(_ -> "", -1, entries);
			field.meta = {
				get: () -> meta.get(),
				extract: name -> meta.extract(name),
				add: (name, params, pos) -> meta.add(name, params, pos),
				remove: name -> meta.remove(name),
				has: name -> meta.has(name)
			};
		}
	}

	/** The field wire has no initializer bodies. Export them in their declaring
		class, with the same expression typer and codec as a Context query. */
	function prepareFields(types:MacroTypeServices, info:TyNominalInfo, cls:ClassType, module:ResolvedModule, wire:MacroTypeWire):Void {
		final index = types.getActiveContext().getIndex();
		final owner = info.getFullName();
		final decl = ResolvedModule.getParsed(module).getDecl();
		final source = [
			for (c in HxModuleDecl.getClasses(decl))
				if (index.getForSourceClass(c) == info) c
		][0];
		if (source == null)
			throw 'Missing source class $owner';
		final instanceInitializers = new Map<String, FieldInitializer>();
		final staticInitializers = new Map<String, FieldInitializer>();
		final fieldTypes = index.getFieldInitializerTypes();
		final instanceFields = cls.fields.get();
		final staticFields = cls.statics.get();
		for (f in HxClassDecl.getFields(source)) {
			final indexed = info.fieldInfo(f.name);
			if (indexed != null && indexed.getIsStatic() != f.isStatic)
				(f.isStatic ? staticFields : instanceFields).push(shadowedField(types, wire, info, f, cls.pos));
			if (@:privateAccess TyperIndex.hasMetadata(f.metadata, "isVar")) {
				for (field in (f.isStatic ? staticFields : instanceFields))
					if (field.name == f.name && field.kind.match(FVar(_, _)))
						restoreIsVar(field);
			}
			if (f.init != null) {
				// The index has only one slot per name. Never borrow a shadowing field's type.
				final expected = indexed != null
					&& indexed.getIsStatic() == f.isStatic ? TypedFieldInitialization.expectedType(indexed, fieldTypes.initializerExpectedType(indexed)) : null;
						(f.isStatic ? staticInitializers : instanceInitializers).set(f.name, {expression: f.init, expected: expected});
			}
		}
		function prepare(field:ClassField, initializers:Map<String, FieldInitializer>):ClassField {
			// Metadata adds signatures to a single executable field. Distinct bodies still conflict.
			if (field.overloads.get().length != 0
				&& info.getDeclarations()
					.filter(d -> d.getImplementation() == d
						&& d.getIsStatic() == (initializers == staticInitializers)
						&& d.getSignature().getName() == field.name)
					.length != 1)
				throw "overloaded methods are unsupported";
			final init = initializers.get(field.name);
			if (init == null)
				return materialize(field, field.expr());
			initializers.remove(field.name);
			return materialize(field, HxhxMacroInterpMethod.initializer(types, wire, module, init.expression, field.pos, init.expected));
		}
		function fields(raw:Array<ClassField>, initializers:Map<String, FieldInitializer>):Ref<Array<ClassField>> {
			final out = [for (field in raw) member(owner, field.name, () -> prepare(field, initializers))];
			for (name in initializers.keys())
				throw '$owner.$name: missing field for initializer';
			return {get: () -> out, toString: () -> "class fields"};
		}
		cls.fields = fields(instanceFields, instanceInitializers);
		cls.statics = fields(staticFields, staticInitializers);
		// The field wire exposes ordinary methods. Restore the macro modifier
		// on our materialized copies so only the compiler can enter them.
		final macros = [
			for (d in info.getDeclarations())
				if (d.getIsStatic() && TyMacroCallSignature.isMacro(d)) d.getSignature().getName()
		];
		for (field in cls.statics.get())
			if (macros.contains(field.name))
				field.kind = FMethod(MethMacro);
	}

	/** TyNominalInfo indexes variables by name alone. When the opposite
		namespace occupies that slot, recover the other declaration with its
		own type and access flags through the same field codec. */
	function shadowedField(types:MacroTypeServices, wire:MacroTypeWire, info:TyNominalInfo, f:HxFieldDecl, pos:haxe.macro.Expr.Position):ClassField {
		final context = types.getActiveContext();
		final type = context.getIndex().resolveTypeUse(TyType.fromHintText(f.typeHint), {
			packagePath: context.getPackagePath(),
			modulePath: context.getModulePath(),
			directives: context.getDirectives(),
			filePath: context.getFilePath(),
			position: f.pos,
			parameters: TyNominalApplication.parameterIds(info)
		}).getType();
		final isInline = @:privateAccess TyperIndex.hasMetadata(f.metadata, "inline");
		final field = new TyFieldInfo(info.getIdentity(), info.getModulePath(), f.name, type, f.isStatic, f.visibility == Public, f.isFinal, isInline,
			f.init != null, false, f.propertyGet, f.propertySet);
		final writer = MacroContextWire.response();
		@:privateAccess types.writeVariableField(writer, field, pos);
		final reader = MacroContextWire.value(writer.toString());
		final result = @:privateAccess wire.classField(reader);
		reader.finish();
		return result;
	}

	/** Report unsupported members at load time, even for an uncalled method. */
	function member(owner:String, name:String, read:() -> ClassField):ClassField {
		final label = owner + "." + name + ": ";
		try
			return read()
		catch (signal:hxhxmacrointerp.MacroInterpControl)
			throw signal
		catch (error:MacroTypeUnsupported)
			throw label + error.message
		catch (error:TyperError)
			throw label + error.message
		catch (error:haxe.Exception)
			throw label + error.message;
	}

	/** Use the normal delayed method codec for helpers omitted from public class records. */
	function readMethod(services:MacroContextServices, wire:MacroTypeWire, info:TyNominalInfo, d:TyDeclarationInfo, at:haxe.macro.Expr.Position):ClassField {
		final writer = MacroContextWire.response();
		@:privateAccess services.types.writeMethodField(writer, info, d, [], at);
		final reader = MacroContextWire.value(writer.toString());
		final field = @:privateAccess wire.classField(reader);
		reader.finish();
		return materialize(field, field.expr());
	}

	/** Retain the typed body, never a closure over a call-scoped method handle. */
	function materialize(f:ClassField, body:Null<TypedExpr>):ClassField {
		if (f.kind.match(FMethod(_)) && (body == null || !body.expr.match(TFunction(_))))
			throw "missing method body";
		if (body != null)
			resolve(body);
		return {
			name: f.name,
			type: f.type,
			kind: f.kind,
			isPublic: f.isPublic,
			isExtern: f.isExtern,
			isFinal: f.isFinal,
			isAbstract: f.isAbstract,
			params: f.params,
			meta: f.meta,
			pos: f.pos,
			doc: f.doc,
			overloads: f.overloads,
			expr: () -> body
		};
	}

	function resolveType(t:Type, depth:Int = 0):Void {
		if (depth >= 80)
			throw "Cyclic or deeply nested runtime type";
		switch t {
			case TMono(r):
				final binding = r.get();
				if (binding != null)
					resolveType(binding, depth + 1);
			case TType(d, _):
				resolveType(d.get().type, depth + 1);
			case TInst(c, _):
				c.get();
			case TEnum(e, _):
				e.get();
			case TAbstract(a, params):
				if (a.get().name == "Null" && params.length == 1)
					resolveType(params[0], depth + 1);
			default:
		}
	}

	function reference(owner:BaseType):Void {
		if (owner.module.length > 0 && !loadedModules.exists(owner.module) && !references.contains(owner.module))
			references.push(owner.module);
	}

	/** Reject repeated literal keys while loading the body. Computed keys
		must still execute, even when they overwrite the same entry. */
	function resolveEntries(items:Array<TypedExpr>):Void {
		final integers = new Map<Int, Bool>();
		final strings = new Map<String, Bool>();
		final floats = new Map<String, Bool>();
		var hasNull = false;
		var hasThis = false;
		var hasTrue = false;
		var hasFalse = false;
		for (item in items)
			switch item.expr {
				case TBinop(OpArrow, key, value):
					switch key.expr {
						case TConst(TInt(n)):
							if (integers.exists(n))
								throw "Duplicate key";
							integers.set(n, true);
						case TConst(TString(s)):
							if (strings.exists(s))
								throw "Duplicate key";
							strings.set(s, true);
						case TConst(TFloat(s)):
							if (floats.exists(s))
								throw "Duplicate key";
							floats.set(s, true);
						case TConst(TBool(true)):
							if (hasTrue)
								throw "Duplicate key";
							hasTrue = true;
						case TConst(TBool(false)):
							if (hasFalse)
								throw "Duplicate key";
							hasFalse = true;
						case TConst(TNull):
							if (hasNull)
								throw "Duplicate key";
							hasNull = true;
						case TConst(TThis):
							if (hasThis)
								throw "Duplicate key";
							hasThis = true;
						default:
					}
					resolve(key);
					resolve(value);
				default:
					throw "Expected a map entry";
			}
	}

	function resolve(e:TypedExpr):Void {
		switch e.expr {
			// Only a nonempty language call has a synthetic callee. Its
			// operands must still resolve before the program can be installed.
			case TCall({expr: TIdent("trace")}, args) if (args.length > 0):
				for (arg in args)
					resolve(arg);
				return;
			case TArrayDecl(items) if (hxhxmacrointerp.MacroInterpKeyMap.literalStorage(e.t) != null):
				resolveEntries(items);
				return;
			case TBinop(OpArrow, _, _):
				throw "OpArrow outside a map literal";
			case TVar(v, _):
				hxhxmacrointerp.MacroInterpTypes.isRest(v.t);
			case TCast(_, null):
				hxhxmacrointerp.MacroInterpTypes.isRest(e.t);
			case TFunction(fn):
				// Resolve the final abstract while its type handle is still live.
				// The VM checks the same formal when it creates the closure.
				if (fn.args.length > 0)
					hxhxmacrointerp.MacroInterpTypes.isRest(fn.args[fn.args.length - 1].v.t);
				// TypedExprTools.iter visits only the function body.
				for (arg in fn.args)
					if (arg.value != null)
						resolve(arg.value);
			case TNew(c, params, _):
				reference(c.get());
				for (param in params)
					resolveType(param);
			case TField(_, FInstance(c, _, _) | FStatic(c, _) | FClosure({c: c}, _)):
				final cls = c.get();
				reference(cls);
				if (typeName(cls) == "haxe.macro.Compiler")
					compiler = cls;
			case TField(_, FEnum(r, _)):
				reference(r.get());
			case TTypeExpr(m) | TCast(_, m) if (m != null):
				switch m {
					case TClassDecl(c): reference(c.get());
					case TEnumDecl(r): reference(r.get());
					case TTypeDecl(d): d.get();
					case TAbstract(a): a.get();
				}
			case TTry(_, catches):
				for (handler in catches)
					resolveType(hxhxmacrointerp.MacroInterpTypes.catchType(handler.v.t));
			case TIdent(name):
				throw 'unresolved identifier $name';
			default:
		}
		haxe.macro.TypedExprTools.iter(e, resolve);
	}
}

/** Each Ref.get() decodes a fresh record. Qualify the executable copy on
	every read so declaration storage, method bodies and deferred lookups agree.
	The compiler reports the source package. Eval also includes _Module for
	private types and for the implementation of every abstract. */
private class ProgramTypes extends MacroTypeWire {
	static function qualify(t:BaseType):Void {
		if (t.module.length == 0)
			return;
		final parts = t.module.split(".");
		if (parts.length == t.pack.length + 1)
			t.pack.push("_" + parts.pop());
	}

	override function baseType(reader:MacroSyntaxWireReader, handle:Int):BaseType {
		final t = super.baseType(reader, handle);
		if (t.isPrivate)
			qualify(t);
		return t;
	}

	override function classType(reader:MacroSyntaxWireReader, handle:Int):ClassType {
		final cls = super.classType(reader, handle);
		if (cls.kind.match(KAbstractImpl(_)) && !cls.isPrivate) {
			cls.isPrivate = true;
			qualify(cls);
		}
		return cls;
	}
}

/** A program outlives the call that typed it. Keep only the immutable
	declaration records used by the VM, never a live lookup into a later
	handle epoch. Method bodies and initializers are already materialized. */
private class ProgramRecords {
	public final wire:MacroTypeWire;

	final owner:String;
	final records = new Map<String, String>();
	final patterns = new Map<String, TypedGuardedPatternPlan>();
	var services:Null<MacroContextServices>;
	var resolveOperand:Null<TypedExpr->Void>;

	public function new(owner:String, services:MacroContextServices, resolve:TypedExpr->Void) {
		this.owner = owner;
		this.services = services;
		resolveOperand = resolve;
		wire = new ProgramTypes(answer,
			(wire, handle) -> HxhxMacroInterpPatterns.method(wire, handle, patterns, resolveOperand ?? throw "Expired macro operand resolver"));
	}

	public function freeze():Void {
		patterns.clear();
		resolveOperand = null;
		services = null;
	}

	function answer(request:String):String {
		final known = records.get(request);
		if (known != null)
			return known;
		if (services == null)
			throw 'Unresolved program reference in $owner';
		final query = MacroContextWire.openRequest(request);
		if (query.name != MacroContextWire.REF_GET)
			return MacroContextHostServices.handle(services, request);
		switch MacroTypeHandles.get(query.reader.int()) {
			case MethodExpression(_, declaration):
				return HxhxMacroInterpMethod.executableMethod(services.types, declaration, patterns);
			case Fields(_, _) | Overloads(_, _):
				return MacroContextHostServices.handle(services, request);
			default:
		}
		final response = MacroContextHostServices.handle(services, request);
		records.set(request, response);
		return response;
	}
}
